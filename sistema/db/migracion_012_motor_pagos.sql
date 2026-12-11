-- =============================================================================
-- Migración 012 · Motor financiero y acceso del portal de pagos
-- -----------------------------------------------------------------------------
-- Aquí vive la regla más importante del dinero:
--
--   UNA FOTO DE TRANSFERENCIA NO ES DINERO RECIBIDO.
--
-- Cuando el huésped sube su comprobante, se crea un movimiento en estado
-- 'pendiente'. El saldo oficial NO cambia. Cambia hasta que una persona del
-- equipo, con permiso de dinero, confirma que el dinero llegó al banco.
--
-- Todo el cálculo se hace en el servidor, a partir de los movimientos válidos.
-- El navegador nunca decide cuánto se debe, solo lo muestra.
--
-- Qué entra:
--   1. dinero_reserva()        · el estado financiero, calculado
--   2. recalcular_estado_pago()· mantiene al día la reservación
--   3. portal_datos()          · lo único que puede leer un huésped, por token
--   4. portal_comprobante()    · registrar un comprobante, sin duplicar
--   5. validar_pago() / rechazar_pago()
--   6. registrar_pago_manual() · efectivo y capturas del equipo
--   7. v_comprobantes_pendientes · la bandeja del equipo
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. El estado financiero de una reservación, calculado
-- ---------------------------------------------------------------------------
-- Convenio de signos: monto positivo = dinero que entra.
--                     monto negativo = devolución al cliente.
-- Así el neto cobrado es una simple suma y no hay dos formas de leerlo.
create or replace function dinero_reserva(p_reserva uuid)
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare
  r             reservaciones;
  total         numeric(12,2);
  descuento     numeric(12,2);
  servicios     numeric(12,2) := 0;
  cobrado       numeric(12,2);
  devuelto      numeric(12,2);
  reportado     numeric(12,2);
  rechazado     numeric(12,2);
  saldo         numeric(12,2);
  anticipo      numeric(12,2);
  vence         date;
  estado_fin    text;        -- ojo: no se puede llamar `estado`, choca con pagos.estado
  avance        int;
begin
  select * into r from reservaciones where id = p_reserva;
  if not found then return null; end if;

  descuento := coalesce(r.descuento, 0);
  total     := round(coalesce(r.total, 0) + servicios - descuento, 2);

  -- Solo los movimientos validados mueven el saldo. Los pendientes se informan
  -- aparte, para que el huésped vea que su comprobante ya llegó sin que eso
  -- parezca un pago aplicado.
  select coalesce(sum(p.monto) filter (where p.estado = 'validado' and p.monto > 0), 0),
         coalesce(-sum(p.monto) filter (where p.estado = 'validado' and p.monto < 0), 0),
         coalesce(sum(p.monto) filter (where p.estado = 'pendiente'), 0),
         coalesce(sum(p.monto) filter (where p.estado = 'rechazado'), 0)
    into cobrado, devuelto, reportado, rechazado
    from pagos p where p.reservacion_id = p_reserva;

  saldo    := round(total - (cobrado - devuelto), 2);
  anticipo := coalesce(r.anticipo_requerido,
                       case when total > 0 then round(total * 0.30, 2) else 0 end);

  -- Qué fecha límite le toca ver al cliente ahora mismo.
  vence := case
    when (cobrado - devuelto) < anticipo then r.limite_anticipo
    when saldo > 0                       then coalesce(r.limite_liquidacion, r.fecha_llegada)
    else null end;

  estado_fin := case
    when r.estado_comercial = 'cancelada' and saldo < 0            then 'reembolso_pendiente'
    when r.estado_comercial = 'cancelada'                          then 'cancelada'
    when total > 0 and saldo <= 0 and devuelto >= cobrado and cobrado > 0 then 'reembolsada'
    when saldo <= 0 and total > 0                                  then 'pagada'
    when reportado > 0 and (cobrado - devuelto) < total            then 'por_validar'
    when vence is not null and vence < current_date and saldo > 0  then 'vencida'
    when (cobrado - devuelto) > 0                                  then 'parcial'
    else 'sin_pago' end;

  avance := case when total > 0
                 then greatest(0, least(100, round(100 * (cobrado - devuelto) / total)))
                 else 0 end;

  return jsonb_build_object(
    'total',            total,
    'hospedaje',        round(coalesce(r.total, 0), 2),
    'servicios',        servicios,
    'descuento',        descuento,
    'cobrado',          cobrado,
    'devuelto',         devuelto,
    'neto',             round(cobrado - devuelto, 2),
    'reportado',        reportado,
    'rechazado',        rechazado,
    'saldo',            greatest(saldo, 0),
    'a_favor',          greatest(-saldo, 0),     -- pagó de más
    'anticipo',         anticipo,
    'anticipo_cubierto', (cobrado - devuelto) >= anticipo,
    'vence',            vence,
    'vencido',          (vence is not null and vence < current_date and saldo > 0),
    'estado',           estado_fin,
    'avance',           avance,
    'moneda',           'MXN');
end $$;

-- ---------------------------------------------------------------------------
-- 2. Mantener al día la columna estado_pago de la reservación
-- ---------------------------------------------------------------------------
create or replace function recalcular_estado_pago(p_reserva uuid)
returns void language plpgsql security definer set search_path = public as $$
declare d jsonb; nuevo text;
begin
  d := dinero_reserva(p_reserva);
  if d is null then return; end if;
  nuevo := case d->>'estado'
    when 'pagada'              then 'pagada'
    when 'parcial'             then 'parcial'
    when 'por_validar'         then 'parcial'
    when 'vencida'             then 'vencida'
    when 'reembolso_pendiente' then 'reembolso_pendiente'
    when 'reembolsada'         then 'reembolsada'
    else 'sin_pago' end;
  -- 'por_validar' con cero cobrado sigue siendo sin pago: el comprobante
  -- todavía no es dinero.
  if nuevo = 'parcial' and (d->>'neto')::numeric <= 0 then nuevo := 'sin_pago'; end if;

  perform set_config('app.migracion', 'on', true);   -- no dispara anti-traslape
  update reservaciones set estado_pago = nuevo where id = p_reserva and estado_pago is distinct from nuevo;
end $$;

create or replace function pagos_tocados() returns trigger
language plpgsql security definer set search_path = public as $$
declare rid uuid;
begin
  -- Ojo: en un DELETE no existe NEW, así que la condición no puede ir en el
  -- WHEN del disparador; se revisa aquí dentro.
  rid := coalesce(case when tg_op = 'DELETE' then null else new.reservacion_id end,
                  case when tg_op = 'INSERT' then null else old.reservacion_id end);
  if rid is not null then perform recalcular_estado_pago(rid); end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;

drop trigger if exists zz_recalcular_pago on pagos;
create trigger zz_recalcular_pago after insert or update or delete on pagos
for each row execute function pagos_tocados();

-- ---------------------------------------------------------------------------
-- 3. Lo único que puede ver un huésped, y solo con su enlace
-- ---------------------------------------------------------------------------
-- Esta función es la puerta del portal. Es la ÚNICA forma en que alguien sin
-- cuenta puede leer algo de la base.
--
-- Por qué es segura:
--   · El token son 32 bytes al azar. No es el folio, ni el teléfono, ni un
--     número consecutivo: cambiar un carácter en la URL no lleva a la
--     reservación de otra persona, lleva a nada.
--   · Devuelve EXCLUSIVAMENTE la reservación de ese token.
--   · No devuelve costos, utilidad, lo que se le paga al propietario, notas
--     internas ni nada de otros huéspedes. Lo que no está en este jsonb, no
--     sale de la base.
create or replace function portal_datos(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a    reserva_acceso;
  r    reservaciones;
  c    cabanas;
  cli  clientes;
  d    jsonb;
  movs jsonb;
  ctas jsonb;
  foto text;
  tel  text;
begin
  select * into a from reserva_acceso where token = p_token;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  if a.revocado then return jsonb_build_object('error', 'revocado'); end if;
  if a.vence_en is not null and a.vence_en < now() then
    return jsonb_build_object('error', 'vencido');
  end if;

  update reserva_acceso
     set ultimo_acceso = now(), accesos = accesos + 1
   where token = p_token;

  select * into r from reservaciones where id = a.reservacion_id;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  select * into c   from cabanas  where id = r.cabana_id;
  select * into cli from clientes where id = r.cliente_id;

  d := dinero_reserva(r.id);

  -- La primera foto de la cabaña, de las que ya subió el equipo. Si no hay,
  -- el portal muestra un fondo de la marca: nunca una foto genérica de
  -- internet, que crearía una expectativa falsa de la cabaña contratada.
  -- Ojo con el alias: `a` ya es la variable reserva_acceso de arriba, así que
  -- la tabla va con otro nombre o PL/pgSQL lee la variable.
  select ar.ruta into foto
    from archivos ar
   where ar.cabana_id = r.cabana_id and ar.tipo = 'foto'
   order by ar.orden, ar.subido_en limit 1;

  -- El WhatsApp de atención sale de Ajustes, no está escrito en el código.
  select j.valor #>> '{}' into tel from ajustes j where j.clave = 'whatsapp_atencion';

  -- Historial que ve el cliente: sin notas internas, sin motivos sin autorizar.
  select coalesce(jsonb_agg(x order by x->>'fecha' desc), '[]'::jsonb) into movs from (
    select jsonb_build_object(
             'id',         p.id,
             'fecha',      p.fecha,
             'monto',      p.monto,
             'concepto',   coalesce(p.tipo::text, 'pago'),
             'metodo',     p.metodo,
             'referencia', p.referencia,
             'estado',     p.estado,
             'motivo',     case when p.estado = 'rechazado' then p.motivo_rechazo else null end
           ) as x
      from pagos p
     where p.reservacion_id = r.id
       and p.estado in ('pendiente','validado','rechazado')
  ) s;

  -- Las cuentas se muestran solo si todavía hay algo que pagar.
  if (d->>'saldo')::numeric > 0 and r.estado_comercial <> 'cancelada' then
    select coalesce(jsonb_agg(jsonb_build_object(
             'banco', b.banco, 'beneficiario', b.beneficiario,
             'clabe', b.clabe, 'cuenta', b.cuenta,
             'moneda', b.moneda, 'instrucciones', b.instrucciones)
             order by b.orden, b.id), '[]'::jsonb)
      into ctas from cuentas_bancarias b where b.activa;
  else
    ctas := '[]'::jsonb;
  end if;

  return jsonb_build_object(
    'ok',        true,
    'folio',     r.folio,
    'nombre',    coalesce(cli.nombre, r.nombre),
    'cabana',    coalesce(c.nombre, 'Por definir'),
    'zona',      c.zona,
    'llegada',   r.fecha_llegada,
    'salida',    r.fecha_salida,
    'noches',    case when r.fecha_llegada is not null and r.fecha_salida is not null
                      then (r.fecha_salida - r.fecha_llegada) else null end,
    'personas',  r.personas,
    'hora_entrada', c.hora_entrada,
    'hora_salida',  c.hora_salida,
    'estado_comercial', r.estado_comercial,
    'cancelada', (r.estado_comercial = 'cancelada'),
    'dinero',    d,
    'movimientos', movs,
    'cuentas',   ctas,
    'foto',      foto,
    'contacto',  tel,
    'referencia_pago', r.folio);
end $$;

-- ---------------------------------------------------------------------------
-- 4. El huésped registra su comprobante
-- ---------------------------------------------------------------------------
-- Crea un movimiento PENDIENTE. No mueve el saldo. La idempotencia evita que
-- un doble clic, una conexión que se cae o un reintento creen dos pagos.
create or replace function portal_comprobante(
  p_token      text,
  p_monto      numeric,
  p_fecha      date,
  p_metodo     text,
  p_referencia text default null,
  p_ruta       text default null,
  p_tipo       text default null,
  p_nota       text default null,
  p_idem       text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a   reserva_acceso;
  r   reservaciones;
  v_idem text;   -- `idem` a secas chocaría con la columna pagos.idem
  ya  pagos;
  nid bigint;    -- pagos.id es bigint, no uuid
begin
  select * into a from reserva_acceso where token = p_token;
  if not found or a.revocado
     or (a.vence_en is not null and a.vence_en < now()) then
    return jsonb_build_object('error', 'sin_acceso');
  end if;

  select * into r from reservaciones where id = a.reservacion_id;
  if not found then return jsonb_build_object('error', 'sin_acceso'); end if;
  if r.estado_comercial = 'cancelada' then
    return jsonb_build_object('error', 'cancelada');
  end if;

  if p_monto is null or p_monto <= 0 then
    return jsonb_build_object('error', 'monto_invalido');
  end if;
  if p_monto > 1000000 then
    return jsonb_build_object('error', 'monto_invalido');
  end if;

  -- Llave de idempotencia: si no viene del cliente, se arma una con los datos
  -- del movimiento. Mandar dos veces lo mismo devuelve el mismo registro.
  v_idem := coalesce(nullif(p_idem, ''),
                   'p:' || a.reservacion_id::text || ':' || p_monto::text || ':' ||
                   coalesce(p_fecha::text, '') || ':' || coalesce(p_referencia, ''));

  select * into ya from pagos where pagos.idem = v_idem;
  if found then
    return jsonb_build_object('ok', true, 'repetido', true, 'id', ya.id,
                              'estado', ya.estado);
  end if;

  insert into pagos (reservacion_id, fecha, monto, tipo, metodo, referencia,
                     comprobante_ruta, comprobante_tipo, nota,
                     estado, subido_por, idem, clave)
  values (r.id, coalesce(p_fecha, current_date), round(p_monto, 2),
          (case when (dinero_reserva(r.id)->>'anticipo_cubierto')::boolean
                then 'liquidacion' else 'anticipo' end)::tipo_pago_t,
          coalesce(p_metodo, 'transferencia'), nullif(p_referencia, ''),
          nullif(p_ruta, ''), nullif(p_tipo, ''), nullif(p_nota, ''),
          'pendiente', 'huesped', v_idem,
          'pg-' || replace(gen_random_uuid()::text, '-', ''))
  returning id into nid;

  return jsonb_build_object('ok', true, 'id', nid, 'estado', 'pendiente',
                            'mensaje', 'Comprobante recibido. Lo revisamos y te confirmamos.');
end $$;

-- ---------------------------------------------------------------------------
-- 5. El equipo valida o rechaza
-- ---------------------------------------------------------------------------
create or replace function validar_pago(p_pago bigint, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p pagos; d jsonb;
begin
  if not puedo('dinero') then
    raise exception 'No tienes permiso para validar pagos';
  end if;
  select * into p from pagos where id = p_pago for update;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  if p.estado = 'validado' then
    return jsonb_build_object('ok', true, 'repetido', true);
  end if;
  if p.estado = 'revertido' then
    return jsonb_build_object('error', 'revertido');
  end if;

  update pagos
     set estado = 'validado', validado_por = mi_correo(), validado_en = now(),
         motivo_rechazo = null,
         nota = coalesce(nullif(p_nota, ''), nota)
   where id = p_pago;

  d := dinero_reserva(p.reservacion_id);

  -- Si con esto queda cubierto el anticipo y la reserva seguía esperándolo,
  -- avanza sola. No se toca nada más: una reserva pagada NO es una reserva
  -- preparada, y eso se decide en otro lado.
  perform set_config('app.migracion', 'on', true);
  update reservaciones
     set estado_comercial = 'confirmada'
   where id = p.reservacion_id
     and estado_comercial in ('esperando_anticipo', 'disponible')
     and (d->>'anticipo_cubierto')::boolean;

  return jsonb_build_object('ok', true, 'dinero', d,
                            'a_favor', (d->>'a_favor')::numeric);
end $$;

create or replace function rechazar_pago(p_pago bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p pagos;
begin
  if not puedo('dinero') then
    raise exception 'No tienes permiso para rechazar pagos';
  end if;
  if coalesce(trim(p_motivo), '') = '' then
    raise exception 'Hay que decir por qué se rechaza, para que el cliente pueda corregirlo';
  end if;
  select * into p from pagos where id = p_pago for update;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  if p.estado = 'validado' then
    return jsonb_build_object('error', 'ya_validado',
      'mensaje', 'Este pago ya está validado. Para corregirlo hay que revertirlo, no rechazarlo.');
  end if;

  update pagos
     set estado = 'rechazado', motivo_rechazo = trim(p_motivo),
         validado_por = mi_correo(), validado_en = now()
   where id = p_pago;
  return jsonb_build_object('ok', true);
end $$;

-- Un pago validado NO se borra: se revierte, y queda el rastro de los dos.
create or replace function revertir_pago(p_pago bigint, p_motivo text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare p pagos; nid bigint;
begin
  if not puedo('dinero') or not soy_dueno() then
    raise exception 'Revertir un pago validado solo lo puede hacer el dueño';
  end if;
  if coalesce(trim(p_motivo), '') = '' then
    raise exception 'Hay que decir por qué se revierte';
  end if;
  select * into p from pagos where id = p_pago for update;
  if not found or p.estado <> 'validado' then
    return jsonb_build_object('error', 'solo_validados');
  end if;

  insert into pagos (reservacion_id, fecha, monto, tipo, metodo, nota, estado,
                     registrado_por, validado_por, validado_en, revertido_de, clave)
  values (p.reservacion_id, current_date, -p.monto, p.tipo, p.metodo,
          'Reversa: ' || trim(p_motivo), 'validado',
          mi_correo(), mi_correo(), now(), p.id,
          'pg-' || replace(gen_random_uuid()::text, '-', ''))
  returning id into nid;

  update pagos set estado = 'revertido',
                   nota = coalesce(nota || ' · ', '') || 'Revertido: ' || trim(p_motivo)
   where id = p_pago;

  return jsonb_build_object('ok', true, 'reversa', nid);
end $$;

-- Efectivo y capturas del equipo: nacen validados porque quien los registra
-- tiene el dinero en la mano.
create or replace function registrar_pago_manual(
  p_reserva uuid, p_monto numeric, p_fecha date, p_metodo text,
  p_tipo text default 'anticipo', p_referencia text default null,
  p_nota text default null, p_idem text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare v_idem text; ya pagos; nid bigint;
begin
  if not puedo('dinero') then
    raise exception 'No tienes permiso para registrar pagos';
  end if;
  if p_monto is null or p_monto = 0 then
    raise exception 'El importe no puede ser cero';
  end if;
  v_idem := coalesce(nullif(p_idem, ''),
                   'm:' || p_reserva::text || ':' || p_monto::text || ':' ||
                   coalesce(p_fecha::text, '') || ':' || coalesce(p_referencia, ''));
  select * into ya from pagos where pagos.idem = v_idem;
  if found then return jsonb_build_object('ok', true, 'repetido', true, 'id', ya.id); end if;

  insert into pagos (reservacion_id, fecha, monto, tipo, metodo, referencia, nota,
                     estado, registrado_por, validado_por, validado_en, idem, clave)
  values (p_reserva, coalesce(p_fecha, current_date), round(p_monto, 2),
          p_tipo::tipo_pago_t, coalesce(p_metodo, 'efectivo'), nullif(p_referencia, ''),
          nullif(p_nota, ''), 'validado', mi_correo(), mi_correo(), now(), v_idem,
          'pg-' || replace(gen_random_uuid()::text, '-', ''))
  returning id into nid;
  return jsonb_build_object('ok', true, 'id', nid, 'dinero', dinero_reserva(p_reserva));
end $$;

-- ---------------------------------------------------------------------------
-- 6. La bandeja del equipo
-- ---------------------------------------------------------------------------
create or replace view v_comprobantes_pendientes as
select p.id,
       p.reservacion_id,
       r.folio,
       coalesce(cl.nombre, r.nombre)           as cliente,
       cl.celular,
       cb.nombre                                as cabana,
       r.fecha_llegada,
       p.monto,
       p.fecha                                  as fecha_transferencia,
       p.metodo,
       p.referencia,
       p.comprobante_ruta,
       p.comprobante_tipo,
       p.nota,
       p.subido_por,
       p.creado_en,
       round(extract(epoch from (now() - p.creado_en)) / 3600)::int as horas_esperando,
       (dinero_reserva(r.id) ->> 'saldo')::numeric                  as saldo_actual,
       -- posible duplicado: mismo importe y misma referencia en otra fila
       exists (select 1 from pagos q
                where q.reservacion_id = p.reservacion_id and q.id <> p.id
                  and q.monto = p.monto
                  and (q.referencia is not null and q.referencia = p.referencia
                       or q.fecha = p.fecha)
                  and q.estado in ('pendiente','validado'))         as posible_duplicado
from pagos p
join reservaciones r on r.id = p.reservacion_id
left join clientes cl on cl.id = r.cliente_id
left join cabanas  cb on cb.id = r.cabana_id
where p.estado = 'pendiente'
order by p.creado_en;

alter view v_comprobantes_pendientes set (security_invoker = true);

-- ---------------------------------------------------------------------------
-- 7. Permisos de las funciones
-- ---------------------------------------------------------------------------
do $permisos$
begin
  if not exists (select 1 from pg_roles where rolname = 'anon') then return; end if;
  -- limpiar firmas viejas, de cuando se creyó que los ids de pago eran uuid
  drop function if exists validar_pago(uuid, text);
  drop function if exists rechazar_pago(uuid, text);
  drop function if exists revertir_pago(uuid, text);

  -- Las dos del portal son las únicas que puede llamar alguien sin cuenta.
  -- Todo lo demás queda cerrado a anon de forma explícita.
  revoke execute on function portal_datos(text) from public;
  revoke execute on function portal_comprobante(text, numeric, date, text, text, text, text, text, text) from public;
  grant  execute on function portal_datos(text) to anon, authenticated;
  grant  execute on function portal_comprobante(text, numeric, date, text, text, text, text, text, text) to anon, authenticated;

  revoke execute on function dinero_reserva(uuid) from public, anon;
  revoke execute on function validar_pago(bigint, text) from public, anon;
  revoke execute on function rechazar_pago(bigint, text) from public, anon;
  revoke execute on function revertir_pago(bigint, text) from public, anon;
  revoke execute on function registrar_pago_manual(uuid, numeric, date, text, text, text, text, text) from public, anon;
  revoke execute on function nuevo_token_acceso(uuid, text, int) from public, anon;

  grant execute on function dinero_reserva(uuid) to authenticated;
  grant execute on function validar_pago(bigint, text) to authenticated;
  grant execute on function rechazar_pago(bigint, text) to authenticated;
  grant execute on function revertir_pago(bigint, text) to authenticated;
  grant execute on function registrar_pago_manual(uuid, numeric, date, text, text, text, text, text) to authenticated;
  grant execute on function nuevo_token_acceso(uuid, text, int) to authenticated;

  -- La tabla de accesos NO se expone: solo se toca por las funciones de arriba.
  revoke all on reserva_acceso from anon;

  -- El huésped necesita poder dejar su comprobante, pero NADA más: puede
  -- escribir dentro de 'entrada/', y no puede leer, listar ni borrar nada.
  -- Así no ve los comprobantes de otros ni los suyos una vez subidos.
  if exists (select 1 from information_schema.tables
              where table_schema = 'storage' and table_name = 'objects') then
    begin
      execute 'drop policy if exists "comprobantes deja el huesped" on storage.objects';
      execute 'create policy "comprobantes deja el huesped" on storage.objects
                 for insert to anon
                 with check (bucket_id = ''comprobantes'' and name like ''entrada/%'')';
    exception when others then
      raise notice 'No se pudo abrir la entrada de comprobantes: %', sqlerrm;
    end;
  end if;
end $permisos$;

-- Que la capa web vuelva a leer el esquema, si no las funciones nuevas no
-- aparecen hasta que el proyecto se reinicia.
notify pgrst, 'reload schema';

-- Poner al día el estado de pago de todo lo que ya existe.
do $aldia$
declare r record;
begin
  for r in select id from reservaciones loop
    perform recalcular_estado_pago(r.id);
  end loop;
end $aldia$;

-- ---------------------------------------------------------------------------
-- 8. Comprobación
-- ---------------------------------------------------------------------------
select
  (select count(*) from pagos where estado = 'validado')  as pagos_validados,
  (select count(*) from pagos where estado = 'pendiente') as por_validar,
  (select count(*) from reservaciones where estado_pago = 'pagada')  as reservas_pagadas,
  (select count(*) from reservaciones where estado_pago = 'parcial') as reservas_parciales,
  (select count(*) from reservaciones where estado_pago = 'sin_pago')as reservas_sin_pago;
