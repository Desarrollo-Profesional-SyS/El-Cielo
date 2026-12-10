-- =============================================================================
-- Migración 011 · Cimientos del nuevo módulo de Reservaciones
-- -----------------------------------------------------------------------------
-- Primera fase del rediseño. Esta migración NO borra nada: solo agrega tablas y
-- columnas nuevas, y rellena las nuevas a partir de lo que ya existe.
--
-- La columna `estado` de siempre se queda tal cual y se sigue usando. Las
-- columnas nuevas se calculan a partir de ella. Así el panel que está en
-- producción sigue funcionando mientras se construye el nuevo.
--
-- Qué entra aquí:
--   1. Esquema `respaldos`, cerrado, con copia de lo que se va a tocar.
--   2. `clientes`: el huésped deja de ser un nombre suelto en cada reservación.
--   3. Propietarios de cabañas, separados de los proveedores de servicio.
--   4. Las seis dimensiones de estado de una reservación.
--   5. Folio legible por reservación.
--   6. Pagos con validación de verdad: comprobante, quién valida, estado.
--   7. Cuentas bancarias configurables.
--   8. Acceso privado por reservación (portal del huésped).
--   9. Cajón privado para los comprobantes.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 0. Respaldo de lo que se va a tocar, en un esquema cerrado
-- ---------------------------------------------------------------------------
-- OJO: va en el esquema `respaldos`, NO en `public`. Las tablas de `public`
-- quedan expuestas por PostgREST aunque tengan RLS; las de otro esquema no.
create schema if not exists respaldos;
revoke all on schema respaldos from public, anon, authenticated;

do $respaldo$
declare
  sello text := to_char(now(), 'YYYYMMDD_HH24MI');
  t text;
begin
  foreach t in array array['reservaciones', 'pagos', 'cabanas', 'proveedores'] loop
    if not exists (select 1 from information_schema.tables
                    where table_schema = 'respaldos' and table_name = t || '_antes_011') then
      execute format('create table respaldos.%I as select * from public.%I', t || '_antes_011', t);
      raise notice 'Respaldada public.% -> respaldos.%_antes_011', t, t;
    end if;
  end loop;
end $respaldo$;

-- ---------------------------------------------------------------------------
-- 1. Clientes
-- ---------------------------------------------------------------------------
-- Hoy el huésped vive como texto suelto dentro de cada reservación: su nombre y
-- su celular se vuelven a capturar cada vez. Con esto, un cliente que vuelve se
-- reconoce, y se puede medir cuántos son recurrentes.
create table if not exists clientes (
  id           uuid primary key default gen_random_uuid(),
  nombre       text not null,
  lada_pais    text not null default '52',
  celular      text,
  correo       text,
  notas        text,
  origen       text,                      -- de dónde llegó la primera vez
  primera_vez  date,
  creado_en    timestamptz not null default now(),
  creado_por   text,
  clave        text
);
create unique index if not exists clientes_clave_idx on clientes (clave);
create index if not exists clientes_celular_idx on clientes (celular);
create index if not exists clientes_nombre_idx on clientes (lower(nombre));

-- ---------------------------------------------------------------------------
-- 2. Propietarios de cabañas
-- ---------------------------------------------------------------------------
-- Un propietario NO es lo mismo que un proveedor de transporte o limpieza, pero
-- comparten casi todos los datos. En lugar de duplicar la tabla, se marca cuál
-- es cuál. Así los saldos y contactos que ya existen se siguen aprovechando.
do $prov$
begin
  if not exists (select 1 from information_schema.columns
                  where table_name = 'proveedores' and column_name = 'es_propietario') then
    alter table proveedores add column es_propietario boolean not null default false;
  end if;
  if not exists (select 1 from information_schema.columns
                  where table_name = 'proveedores' and column_name = 'correo') then
    alter table proveedores add column correo text;
  end if;
end $prov$;

-- Cada cabaña sabe si es nuestra o de alguien más, y de quién.
do $cab$
declare
  faltan text[][] := array[
    ['es_propia',            'boolean not null default true'],
    ['propietario_id',       'int references proveedores (id) on delete set null'],
    ['zona',                 'text'],
    ['comision_pct',         'numeric(5,2)'],
    ['costo_noche',          'numeric(10,2)'],
    ['hora_entrada',         'text'],
    ['hora_salida',          'text'],
    ['mapa_url',             'text'],
    ['instrucciones_llegada','text'],
    ['reglas',               'text'],
    ['que_incluye',          'text'],
    ['que_llevar',           'text'],
    ['requiere_4x4',         'boolean not null default false'],
    ['hay_senal',            'boolean'],
    ['acepta_mascotas',      'boolean'],
    ['notas_operativas',     'text'],
    ['estado_operativo',     'text not null default ''disponible''']];
  i int;
begin
  for i in 1 .. array_length(faltan, 1) loop
    if not exists (select 1 from information_schema.columns
                    where table_name = 'cabanas' and column_name = faltan[i][1]) then
      execute format('alter table cabanas add column %I %s', faltan[i][1], faltan[i][2]);
    end if;
  end loop;
end $cab$;

-- La zona sale de la ubicación que ya estaba capturada.
update cabanas set zona = case
  when ubicacion::text ilike '%gómez%' or ubicacion::text ilike '%gomez%' then 'baja'
  when ubicacion::text ilike '%san jos%' then 'alta'
  else 'sin definir' end
where zona is null;

do $estado_cab$
begin
  if not exists (select 1 from pg_constraint where conname = 'cabanas_estado_operativo_ck') then
    alter table cabanas add constraint cabanas_estado_operativo_ck
      check (estado_operativo in ('disponible','ocupada','por_limpiar','en_limpieza',
                                  'lista','bloqueada'));
  end if;
end $estado_cab$;

-- ---------------------------------------------------------------------------
-- 3. Reservaciones: folio, cliente y las seis dimensiones de estado
-- ---------------------------------------------------------------------------
-- La columna `estado` de siempre NO se toca. Las nuevas conviven con ella.
create sequence if not exists folio_reserva_seq start 1;

do $res$
declare
  faltan text[][] := array[
    ['folio',               'text'],
    ['cliente_id',          'uuid references clientes (id) on delete set null'],
    ['adultos',             'int'],
    ['menores',             'int not null default 0'],
    -- las seis dimensiones
    ['estado_comercial',    'text not null default ''solicitud'''],
    ['estado_hospedaje',    'text not null default ''proxima'''],
    ['estado_pago',         'text not null default ''sin_pago'''],
    ['estado_preparacion',  'text not null default ''sin_preparar'''],
    ['estado_liquidacion',  'text not null default ''no_aplica'''],
    -- dinero
    ['anticipo_requerido',  'numeric(10,2)'],
    ['limite_anticipo',     'date'],
    ['limite_liquidacion',  'date'],
    ['descuento',           'numeric(10,2) not null default 0'],
    ['politica_cancelacion','text'],
    -- operación real (no por fecha, por confirmación)
    ['entrada_real',        'timestamptz'],
    ['entrada_por',         'text'],
    ['salida_real',         'timestamptz'],
    ['salida_por',          'text'],
    ['huespedes_recibidos', 'int'],
    -- apartado temporal
    ['apartado_vence',      'timestamptz'],
    ['apartado_por',        'text'],
    -- varios
    ['cancelada_en',        'timestamptz'],
    ['cancelada_por',       'text'],
    ['motivo_cancelacion',  'text'],
    ['creada_por',          'text'],
    ['borrador',            'boolean not null default false']];
  i int;
begin
  for i in 1 .. array_length(faltan, 1) loop
    if not exists (select 1 from information_schema.columns
                    where table_name = 'reservaciones' and column_name = faltan[i][1]) then
      execute format('alter table reservaciones add column %I %s', faltan[i][1], faltan[i][2]);
    end if;
  end loop;
end $res$;

-- Reglas de qué valores son válidos. Sin esto, un error de programación mete
-- cualquier texto y después nadie sabe qué significa el estado de una reserva.
do $checks$
declare
  reglas text[][] := array[
    ['reservaciones_estado_comercial_ck',   'estado_comercial',
     '''solicitud'',''consultando'',''disponible'',''esperando_anticipo'',''confirmada'',''cancelada'',''expirada'''],
    ['reservaciones_estado_hospedaje_ck',   'estado_hospedaje',
     '''proxima'',''en_hospedaje'',''salida_pendiente'',''finalizada'',''no_llego'''],
    ['reservaciones_estado_pago_ck',        'estado_pago',
     '''sin_pago'',''parcial'',''pagada'',''vencida'',''reembolso_pendiente'',''reembolsada_parcial'',''reembolsada'''],
    ['reservaciones_estado_preparacion_ck', 'estado_preparacion',
     '''sin_preparar'',''en_preparacion'',''lista'',''urgente'''],
    ['reservaciones_estado_liquidacion_ck', 'estado_liquidacion',
     '''no_aplica'',''pendiente'',''parcial'',''liquidada'',''vencida''']];
  i int;
begin
  for i in 1 .. array_length(reglas, 1) loop
    if not exists (select 1 from pg_constraint where conname = reglas[i][1]) then
      execute format('alter table reservaciones add constraint %I check (%I in (%s))',
                     reglas[i][1], reglas[i][2], reglas[i][3]);
    end if;
  end loop;
end $checks$;

-- Folio legible, uno por reservación: EC-2026-0001
-- Ojo: cualquier UPDATE sobre reservaciones dispara la revisión de traslapes,
-- aunque no se toquen las fechas. Para una migración se desactiva a propósito:
-- no estamos cambiando fechas, solo rellenando columnas nuevas.
do $folios$
begin
  perform set_config('app.migracion', 'on', true);
  update reservaciones r
     set folio = 'EC-' || to_char(coalesce(r.creado_en, now()), 'YYYY') || '-' ||
                 lpad(nextval('folio_reserva_seq')::text, 4, '0')
   where r.folio is null;
end $folios$;
create unique index if not exists reservaciones_folio_idx on reservaciones (folio);

-- Rellenar las dimensiones nuevas desde el estado de siempre, para que las 58
-- reservaciones que ya existen queden coherentes desde el primer día.
do $dimensiones$
begin
  perform set_config('app.migracion', 'on', true);
  update reservaciones set
  estado_comercial = case estado::text
      when 'cancelada'  then 'cancelada'
      when 'apartada'   then 'confirmada'
      when 'liquidada'  then 'confirmada'
      when 'completada' then 'confirmada'
      else 'solicitud' end,
  estado_hospedaje = case
      when estado::text = 'cancelada' then 'proxima'
      when estado::text = 'completada' then 'finalizada'
      when fecha_salida  is not null and fecha_salida  <  current_date then 'finalizada'
      when fecha_llegada is not null and fecha_llegada <= current_date
       and (fecha_salida is null or fecha_salida > current_date)        then 'en_hospedaje'
      else 'proxima' end,
  estado_pago = case estado::text
      when 'liquidada'  then 'pagada'
      when 'completada' then 'pagada'
      when 'apartada'   then 'parcial'
      else 'sin_pago' end,
    adultos = coalesce(adultos, personas)
  where estado_comercial = 'solicitud' and folio is not null;
end $dimensiones$;

-- Enlazar cada reservación con un cliente, creándolo si hace falta.
-- Se agrupa por celular cuando existe; si no, por nombre.
do $clientes$
declare r record; cid uuid; n int := 0;
begin
  perform set_config('app.migracion', 'on', true);
  for r in select * from reservaciones where cliente_id is null order by creado_en loop
    select c.id into cid from clientes c
     where (r.celular is not null and c.celular = r.celular)
        or (r.celular is null and lower(c.nombre) = lower(r.nombre))
     limit 1;
    if cid is null then
      insert into clientes (nombre, lada_pais, celular, origen, primera_vez, creado_por, clave)
      values (r.nombre, coalesce(r.lada_pais, '52'), r.celular, r.origen,
              coalesce(r.fecha_llegada, r.creado_en::date), 'migracion',
              'cli-' || replace(r.id::text, '-', ''))
      returning id into cid;
      n := n + 1;
    end if;
    update reservaciones set cliente_id = cid where id = r.id;
    cid := null;
  end loop;
  raise notice 'Clientes creados a partir de las reservaciones: %', n;
end $clientes$;

create index if not exists reservaciones_cliente_idx on reservaciones (cliente_id);
create index if not exists reservaciones_llegada_idx on reservaciones (fecha_llegada);
create index if not exists reservaciones_estados_idx on reservaciones (estado_comercial, estado_pago);

-- ---------------------------------------------------------------------------
-- 4. Pagos: de "un número" a "un movimiento que alguien validó"
-- ---------------------------------------------------------------------------
-- Hoy un pago es una fila con un monto. No hay comprobante, ni estado, ni quién
-- lo validó. La especificación pide que una foto de transferencia NO cuente
-- como dinero recibido hasta que una persona autorizada lo confirme.
do $pagos$
declare
  faltan text[][] := array[
    ['estado',           'text not null default ''validado'''],
    ['referencia',       'text'],
    ['comprobante_ruta', 'text'],
    ['comprobante_tipo', 'text'],
    ['subido_por',       'text'],          -- 'huesped' o el correo de quien lo capturó
    ['registrado_por',   'text'],
    ['validado_por',     'text'],
    ['validado_en',      'timestamptz'],
    ['motivo_rechazo',   'text'],
    ['revertido_de',     'bigint'],        -- apunta al pago que esta fila corrige (pagos.id es bigint)
    ['moneda',           'text not null default ''MXN'''],
    ['creado_en',        'timestamptz not null default now()'],
    ['idem',             'text']];         -- evita duplicados por doble clic
  i int;
begin
  for i in 1 .. array_length(faltan, 1) loop
    if not exists (select 1 from information_schema.columns
                    where table_name = 'pagos' and column_name = faltan[i][1]) then
      execute format('alter table pagos add column %I %s', faltan[i][1], faltan[i][2]);
    end if;
  end loop;
end $pagos$;

-- Si una corrida anterior dejó revertido_de como uuid, se corrige. Está vacía,
-- así que el cambio no pierde nada.
do $arreglo_tipo$
begin
  if exists (select 1 from information_schema.columns
              where table_name = 'pagos' and column_name = 'revertido_de'
                and udt_name = 'uuid') then
    alter table pagos alter column revertido_de type bigint using null;
  end if;
end $arreglo_tipo$;

do $pagos_ck$
begin
  if not exists (select 1 from pg_constraint where conname = 'pagos_estado_ck') then
    alter table pagos add constraint pagos_estado_ck
      check (estado in ('pendiente','validado','rechazado','revertido'));
  end if;
  if not exists (select 1 from pg_constraint where conname = 'pagos_monto_ck') then
    alter table pagos add constraint pagos_monto_ck check (monto <> 0);
  end if;
end $pagos_ck$;

-- Los 91 pagos que ya existen los capturó el equipo a mano: cuentan como
-- validados. Lo que entre desde el portal del huésped nacerá 'pendiente'.
update pagos set estado = 'validado', validado_por = coalesce(validado_por, 'migracion')
 where estado is null or estado = 'validado' and validado_por is null;

create unique index if not exists pagos_idem_idx on pagos (idem) where idem is not null;
create index if not exists pagos_estado_idx on pagos (estado);
create index if not exists pagos_reserva_idx on pagos (reservacion_id);

-- ---------------------------------------------------------------------------
-- 5. Cuentas bancarias autorizadas
-- ---------------------------------------------------------------------------
-- Para que el portal del huésped muestre a dónde transferir sin que nadie
-- escriba una CLABE a mano en un mensaje.
create table if not exists cuentas_bancarias (
  id            serial primary key,
  banco         text not null,
  beneficiario  text not null,
  clabe         text,
  cuenta        text,
  moneda        text not null default 'MXN',
  instrucciones text,
  orden         int not null default 0,
  activa        boolean not null default true,
  creada_en     timestamptz not null default now(),
  creada_por    text,
  clave         text
);
create unique index if not exists cuentas_bancarias_clave_idx on cuentas_bancarias (clave);

-- ---------------------------------------------------------------------------
-- 6. Acceso privado por reservación (portal del huésped)
-- ---------------------------------------------------------------------------
-- El enlace que se le manda al cliente por WhatsApp. El token es aleatorio y
-- largo: NO es el folio, ni el teléfono, ni un número consecutivo, justo para
-- que nadie pueda adivinar el de otra persona cambiando un número en la URL.
create table if not exists reserva_acceso (
  token          text primary key,
  reservacion_id uuid not null references reservaciones (id) on delete cascade,
  tipo           text not null default 'huesped',
  creado_en      timestamptz not null default now(),
  creado_por     text,
  vence_en       timestamptz,
  revocado       boolean not null default false,
  revocado_en    timestamptz,
  revocado_por   text,
  ultimo_acceso  timestamptz,
  accesos        int not null default 0
);
create index if not exists reserva_acceso_reserva_idx on reserva_acceso (reservacion_id);

do $acceso_ck$
begin
  if not exists (select 1 from pg_constraint where conname = 'reserva_acceso_tipo_ck') then
    alter table reserva_acceso add constraint reserva_acceso_tipo_ck
      check (tipo in ('huesped','propietario','transporte','limpieza'));
  end if;
end $acceso_ck$;

-- Genera un token nuevo. 32 bytes de azar: adivinarlo no es posible en la
-- práctica. Se guarda en base64 sin los caracteres que estorban en una URL.
create or replace function nuevo_token_acceso(
  p_reserva uuid, p_tipo text default 'huesped', p_dias int default null)
-- Ojo con el search_path: en Supabase pgcrypto vive en el esquema `extensions`,
-- no en `public`. Sin nombrarlo, gen_random_bytes no se encuentra.
returns text language plpgsql security definer set search_path = public, extensions as $$
declare t text;
begin
  if not puedo('reservas') then
    raise exception 'No tienes permiso para generar enlaces de reservación';
  end if;
  t := replace(replace(replace(encode(extensions.gen_random_bytes(32), 'base64'), '+', '-'), '/', '_'), '=', '');
  insert into reserva_acceso (token, reservacion_id, tipo, creado_por, vence_en)
  values (t, p_reserva, p_tipo, mi_correo(),
          case when p_dias is null then null else now() + (p_dias || ' days')::interval end);
  return t;
end $$;

-- ---------------------------------------------------------------------------
-- 7. Cajón PRIVADO para los comprobantes de pago
-- ---------------------------------------------------------------------------
-- A diferencia del cajón de fotos de cabañas, este NO es público: un
-- comprobante de transferencia trae datos bancarios del cliente.
do $cajon$
begin
  if not exists (select 1 from information_schema.tables
                  where table_schema = 'storage' and table_name = 'buckets') then
    raise notice 'Sin Storage en este proyecto; se omite el cajón de comprobantes.';
    return;
  end if;
  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('comprobantes', 'comprobantes', false, 10485760,
          array['image/jpeg','image/png','image/webp','image/heic','application/pdf'])
  on conflict (id) do update
    set public = false,
        file_size_limit = 10485760,
        allowed_mime_types = array['image/jpeg','image/png','image/webp','image/heic','application/pdf'];
  raise notice 'Cajón privado de comprobantes listo (hasta 10 MB por archivo).';
end $cajon$;

-- ---------------------------------------------------------------------------
-- 8. Permisos
-- ---------------------------------------------------------------------------
do $permisos$
declare
  -- tabla, permiso para ver, permiso para cambiar
  mapa text[][] := array[
    ['clientes',          'leads',      'leads'],
    ['cuentas_bancarias', 'entrar',     'catalogos'],
    ['reserva_acceso',    'reservas',   'reservas']];
  i int;
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then return; end if;

  for i in 1 .. array_length(mapa, 1) loop
    execute format('alter table %I enable row level security', mapa[i][1]);
    execute format('revoke all on %I from anon', mapa[i][1]);
    execute format('grant select, insert, update, delete on %I to authenticated', mapa[i][1]);
    execute format('drop policy if exists ve on %I', mapa[i][1]);
    execute format('drop policy if exists agrega on %I', mapa[i][1]);
    execute format('drop policy if exists cambia on %I', mapa[i][1]);
    execute format('drop policy if exists quita on %I', mapa[i][1]);
    execute format('create policy ve on %I for select to authenticated using (puedo(%L))',
                   mapa[i][1], mapa[i][2]);
    execute format('create policy agrega on %I for insert to authenticated with check (puedo(%L))',
                   mapa[i][1], mapa[i][3]);
    execute format('create policy cambia on %I for update to authenticated using (puedo(%L)) with check (puedo(%L))',
                   mapa[i][1], mapa[i][3], mapa[i][3]);
    execute format('create policy quita on %I for delete to authenticated using (puedo(''borrar''))',
                   mapa[i][1]);
  end loop;

  -- las secuencias nuevas
  execute 'grant usage, select on sequence folio_reserva_seq to authenticated';
  execute 'grant usage, select on sequence cuentas_bancarias_id_seq to authenticated';

  -- Comprobantes: solo quien puede ver dinero. Nadie borra un comprobante.
  if exists (select 1 from information_schema.tables
              where table_schema = 'storage' and table_name = 'objects') then
    begin
      execute 'drop policy if exists "comprobantes ve"   on storage.objects';
      execute 'drop policy if exists "comprobantes sube" on storage.objects';
      execute 'create policy "comprobantes ve" on storage.objects for select to authenticated
                 using (bucket_id = ''comprobantes'' and puedo(''dinero''))';
      execute 'create policy "comprobantes sube" on storage.objects for insert to authenticated
                 with check (bucket_id = ''comprobantes'' and puedo(''dinero''))';
    exception when others then
      raise notice 'No se pudieron poner las reglas del cajón de comprobantes: %', sqlerrm;
    end;
  end if;
end $permisos$;

-- El historial también vigila lo nuevo.
do $historial$
declare t text;
begin
  if exists (select 1 from pg_proc where proname = 'registrar_cambio') then
    foreach t in array array['clientes','cuentas_bancarias','reserva_acceso'] loop
      execute format('drop trigger if exists zz_auditoria on public.%I', t);
      execute format('create trigger zz_auditoria after insert or update or delete on public.%I
                      for each row execute function registrar_cambio()', t);
    end loop;
  end if;
end $historial$;

-- ---------------------------------------------------------------------------
-- 9. Comprobación
-- ---------------------------------------------------------------------------
select
  (select count(*) from clientes)                                             as clientes,
  (select count(*) from reservaciones where folio is not null)                as con_folio,
  (select count(*) from reservaciones where cliente_id is not null)           as con_cliente,
  (select count(*) from reservaciones where estado_comercial = 'confirmada')  as confirmadas,
  (select count(*) from pagos where estado = 'validado')                      as pagos_validados,
  (select count(*) from information_schema.tables
    where table_schema = 'respaldos')                                         as respaldos;
