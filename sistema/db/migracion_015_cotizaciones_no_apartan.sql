-- ============================================================================
--  Migración 015 · Una cotización no aparta la cabaña
--  ---------------------------------------------------------------------------
--  Desde el cotizador se puede generar la página del cliente. Eso crea una
--  reservación marcada como BORRADOR: sirve para que el cliente vea su
--  cotización, las políticas y los datos de pago, pero NO debe bloquear la
--  cabaña, porque todavía no ha pagado nada. La cabaña se aparta cuando
--  alguien convierte esa cotización en reservación de verdad.
--
--  Antes de esto, generar dos cotizaciones de las mismas fechas fallaba con
--  "La cabaña ya está reservada".
-- ============================================================================
set search_path = public;

-- 1. La disponibilidad ignora los borradores.
create or replace function cabana_disponible(
  p_cabana  integer,
  p_llegada date,
  p_salida  date,
  p_excluir uuid default null
) returns boolean
language sql stable
set search_path = public
as $$
  select not exists (
    select 1 from reservaciones r
    where r.cabana_id = p_cabana
      and r.estado <> 'cancelada'
      and coalesce(r.borrador, false) = false       -- una cotización no aparta
      and r.fecha_llegada is not null and r.fecha_salida is not null
      and (p_excluir is null or r.id <> p_excluir)
      and daterange(r.fecha_llegada, r.fecha_salida, '[)') && daterange(p_llegada, p_salida, '[)')
  ) and not exists (
    select 1 from bloqueos b
    where b.cabana_id = p_cabana
      and daterange(b.desde, b.hasta, '[)') && daterange(p_llegada, p_salida, '[)')
  )
$$;

-- 2. Al guardar un borrador no se revisa el traslape.
create or replace function reservaciones_sin_traslape() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_setting('app.migracion', true) = 'on' then return new; end if;
  if coalesce(new.borrador, false) then return new; end if;     -- cotización
  if new.cabana_id is null or new.fecha_llegada is null
     or new.fecha_salida is null or new.estado = 'cancelada' then
    return new;
  end if;
  if not cabana_disponible(new.cabana_id, new.fecha_llegada, new.fecha_salida, new.id) then
    raise exception 'La cabaña ya está reservada entre % y %', new.fecha_llegada, new.fecha_salida
      using errcode = 'exclusion_violation';
  end if;
  return new;
end $$;

-- 3. Para encontrar rápido las cotizaciones pendientes.
create index if not exists reservaciones_borrador_idx
  on reservaciones (borrador) where borrador;

-- ============================================================================
--  Y de paso: los pendientes de cada reservación sí se guardan
--  ---------------------------------------------------------------------------
--  Cuando nace una reservación, un disparador le copia los pendientes del
--  catálogo, pero los dejaba SIN clave. El panel guarda por clave, así que al
--  palomear un pendiente chocaba con la fila que ya existía y el guardado
--  fallaba en silencio. Ahora el disparador pone la clave igual que el panel
--  (clave de la reserva + '#' + número del paso) y se reparan las que ya están.
-- ============================================================================
create or replace function reservaciones_checklist() returns trigger
language plpgsql
set search_path = public
as $$
begin
  insert into checklist_reserva (reservacion_id, catalogo_id, clave)
  select new.id, c.id, coalesce(new.clave, new.id::text) || '#' || c.id::text
    from checklist_catalogo c
   where c.activo
  on conflict (reservacion_id, catalogo_id) do nothing;
  return new;
end $$;

update checklist_reserva ch
   set clave = coalesce(r.clave, r.id::text) || '#' || ch.catalogo_id::text
  from reservaciones r
 where r.id = ch.reservacion_id
   and ch.clave is null;

-- ============================================================================
--  El portal sabe si lo que está viendo es una cotización
--  ---------------------------------------------------------------------------
--  Misma función de siempre, con un dato más: 'cotizacion'. Así la página le
--  puede hablar distinto a quien todavía no ha apartado nada.
-- ============================================================================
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
    'referencia_pago', r.folio,
    'cotizacion', coalesce(r.borrador, false));
end $$;
revoke execute on function portal_datos(text) from public;
grant  execute on function portal_datos(text) to anon, authenticated;

notify pgrst, 'reload schema';
