-- =============================================================================
-- Migración 014 · Políticas, aceptación del huésped y experiencias
-- -----------------------------------------------------------------------------
-- Tres cosas, todas administrables desde el panel sin tocar código:
--
--   1. POLÍTICAS. Lo que el huésped tiene que saber antes de llegar: que no hay
--      devoluciones, que la luz es solar, que el agua viene del manantial, que
--      se aceptan mascotas pero no en las camas, y que lo que se rompe se paga.
--
--   2. ACEPTACIÓN. El huésped escribe su nombre y acepta. Se guarda CUÁNDO
--      aceptó y EL TEXTO EXACTO que tenía enfrente en ese momento. Si mañana
--      cambias una política, lo que esa persona aceptó no cambia.
--
--      Que quede claro: esto NO es un contrato firmado ante notario. Es una
--      constancia con fecha, hora y el texto que leyó. Sirve para recordarle a
--      alguien lo que aceptó y para tener con qué sostener una conversación.
--      Para un daño grande, lo que vale es un contrato de verdad.
--
--   3. EXPERIENCIAS. Los tours y servicios que se le ofrecen en su portal. Si
--      le interesa uno, le da clic y a ustedes les llega a una bandeja. No es
--      una compra ni un cargo: es "este cliente quiere que le llamen por esto".
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. Políticas de la casa
-- ---------------------------------------------------------------------------
create table if not exists politicas (
  id            serial primary key,
  clave         text,
  titulo        text not null,
  texto         text not null,
  icono         text,                              -- una palabra: sol, agua, perro...
  orden         int not null default 0,
  activa        boolean not null default true,
  -- Si es true, el huésped no puede "aceptar" sin que esta política esté a la
  -- vista. Se usa para las que tienen consecuencia económica.
  obligatoria   boolean not null default false,
  actualizada   timestamptz not null default now(),
  actualizada_por text
);
create unique index if not exists politicas_clave_idx on politicas (clave);

-- Las políticas que nos dieron, escritas para que las entienda un huésped.
-- Son editables desde Ajustes: esto es solo el punto de partida.
insert into politicas (clave, titulo, texto, icono, orden, obligatoria) values
 ('anticipo',
  'El anticipo aparta tu fecha y no se devuelve',
  'Cuando apartas, bloqueamos la cabaña para ti y dejamos de ofrecerla a otras '
  'personas. Además apartamos camionetas y guías, que se pagan tengamos huéspedes '
  'o no.' || chr(10) || chr(10) ||
  'Por eso el anticipo no es reembolsable. Si no puedes venir, avísanos cuanto '
  'antes y vemos juntos si se puede mover tu fecha.',
  'calendario', 1, true),

 ('danos',
  'Si algo se rompe, se repone',
  'La cabaña está equipada para que la disfrutes. Si durante tu estancia se '
  'rompe, se pierde o se daña algo, te pedimos que lo cubras.' || chr(10) || chr(10) ||
  'No es para asustarte: la gran mayoría de nuestros huéspedes se va sin un solo '
  'problema. Es para que sepamos todos a qué atenernos si pasa.',
  'alerta', 2, true),

 ('luz',
  'La luz es solar: ayúdanos a cuidarla',
  'Toda la energía viene del sol. No hay poste ni cable: lo que se gasta de día, '
  'se acabó de noche.' || chr(10) || chr(10) ||
  'Apaga lo que no estés usando, sobre todo antes de dormir. No conectes '
  'parrillas, secadoras ni calentadores eléctricos: tumban el sistema y se '
  'quedan sin luz tú y los demás.',
  'sol', 3, false),

 ('agua',
  'El agua viene del manantial',
  'El agua baja directo de la montaña. Es limpia y fresca, pero no es ilimitada '
  'ni tiene bomba de presión.' || chr(10) || chr(10) ||
  'Cierra bien las llaves y no dejes correr el agua. En temporada seca puede '
  'bajar el caudal.',
  'agua', 4, false),

 ('mascotas',
  'Tu perro es bienvenido, pero no a las camas',
  'Somos pet friendly y nos encanta que traigas a tu perro.' || chr(10) || chr(10) ||
  'Solo te pedimos tres cosas: que no se suba a las camas ni a los muebles, que '
  'no lo dejes solo en la cabaña, y que recojas lo que haga. Si deja pelo o '
  'suciedad de más, se cobra la limpieza extra.',
  'perro', 5, false)
on conflict (clave) do nothing;

-- ---------------------------------------------------------------------------
-- 2. Lo que el huésped aceptó, y cuándo
-- ---------------------------------------------------------------------------
-- Se guarda el TEXTO COMPLETO que tenía enfrente, no una referencia. Si mañana
-- cambias una política, lo que esta persona aceptó sigue siendo lo que leyó.
create table if not exists aceptaciones (
  id             bigserial primary key,
  reservacion_id uuid not null references reservaciones (id) on delete cascade,
  token          text,                     -- con qué enlace lo hizo
  nombre_escrito text not null,            -- lo que tecleó el huésped
  texto          jsonb not null,           -- las políticas tal cual, en ese momento
  huella         text not null,            -- resumen del texto, para comparar rápido
  cuando         timestamptz not null default now(),
  agente         text                      -- qué navegador usó
);
create index if not exists aceptaciones_reserva_idx on aceptaciones (reservacion_id);

-- ---------------------------------------------------------------------------
-- 3. Experiencias que se ofrecen en el portal
-- ---------------------------------------------------------------------------
do $serv$
declare
  faltan text[][] := array[
    ['descripcion',    'text'],
    ['duracion',       'text'],
    ['foto_ruta',      'text'],
    ['zona',           'text'],
    ['capacidad_min',  'int'],
    ['capacidad_max',  'int'],
    ['mostrar_portal', 'boolean not null default false'],
    ['costo',          'numeric(10,2)'],
    ['proveedor_id',   'int references proveedores (id) on delete set null']];
  i int;
begin
  for i in 1 .. array_length(faltan, 1) loop
    if not exists (select 1 from information_schema.columns
                    where table_name = 'servicios' and column_name = faltan[i][1]) then
      execute format('alter table servicios add column %I %s', faltan[i][1], faltan[i][2]);
    end if;
  end loop;
end $serv$;

-- Un punto de partida para las actividades que ya existen. Nada se muestra en
-- el portal hasta que alguien lo prenda a mano desde Ajustes: así no sale al
-- aire algo sin descripción ni precio revisado.
update servicios set descripcion = coalesce(descripcion, ''), duracion = coalesce(duracion, '')
 where tipo = 'actividad';

-- ---------------------------------------------------------------------------
-- 4. "Me interesa este tour" → la bandeja
-- ---------------------------------------------------------------------------
create table if not exists solicitudes_servicio (
  id             bigserial primary key,
  reservacion_id uuid not null references reservaciones (id) on delete cascade,
  servicio_id    int references servicios (id) on delete set null,
  nombre_servicio text not null,            -- por si el servicio cambia o se borra
  personas       int,
  nota           text,
  estado         text not null default 'pedida',
  -- pedida | contactado | confirmada | rechazada | cancelada
  creada         timestamptz not null default now(),
  atendida_por   text,
  atendida_en    timestamptz,
  respuesta      text
);
create index if not exists solicitudes_reserva_idx on solicitudes_servicio (reservacion_id);
create index if not exists solicitudes_estado_idx on solicitudes_servicio (estado);

do $sol_ck$
begin
  if not exists (select 1 from pg_constraint where conname = 'solicitudes_estado_ck') then
    alter table solicitudes_servicio add constraint solicitudes_estado_ck
      check (estado in ('pedida','contactado','confirmada','rechazada','cancelada'));
  end if;
end $sol_ck$;

-- ---------------------------------------------------------------------------
-- 5. Funciones del portal
-- ---------------------------------------------------------------------------
-- El huésped acepta las políticas. Se guarda qué leyó exactamente.
create or replace function portal_aceptar(
  p_token text, p_nombre text, p_agente text default null)
returns jsonb language plpgsql security definer set search_path = public, extensions as $$
declare
  a    reserva_acceso;
  pol  jsonb;
  hue  text;
begin
  select * into a from reserva_acceso where token = p_token;
  if not found or a.revocado or (a.vence_en is not null and a.vence_en < now()) then
    return jsonb_build_object('error', 'sin_acceso');
  end if;
  if coalesce(trim(p_nombre), '') = '' then
    return jsonb_build_object('error', 'falta_nombre');
  end if;

  select coalesce(jsonb_agg(jsonb_build_object(
           'titulo', p.titulo, 'texto', p.texto) order by p.orden, p.id), '[]'::jsonb)
    into pol from politicas p where p.activa;

  hue := encode(extensions.digest(pol::text, 'sha256'), 'hex');

  -- Si ya aceptó exactamente lo mismo, no se duplica el registro.
  if exists (select 1 from aceptaciones ac
              where ac.reservacion_id = a.reservacion_id and ac.huella = hue) then
    return jsonb_build_object('ok', true, 'repetido', true);
  end if;

  insert into aceptaciones (reservacion_id, token, nombre_escrito, texto, huella, agente)
  values (a.reservacion_id, p_token, trim(p_nombre), pol, hue, left(coalesce(p_agente, ''), 300));

  return jsonb_build_object('ok', true);
end $$;

-- "Me interesa este tour". NO es una compra: es un aviso para que le llamen.
create or replace function portal_solicitar(
  p_token text, p_servicio int, p_personas int default null, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a   reserva_acceso;
  s   servicios;
  nid bigint;
begin
  select * into a from reserva_acceso where token = p_token;
  if not found or a.revocado or (a.vence_en is not null and a.vence_en < now()) then
    return jsonb_build_object('error', 'sin_acceso');
  end if;

  select * into s from servicios where id = p_servicio and activo and mostrar_portal;
  if not found then return jsonb_build_object('error', 'no_disponible'); end if;

  -- Pedir dos veces lo mismo no crea dos solicitudes mientras la primera siga
  -- sin atender. Si ya se atendió, sí se puede volver a pedir.
  select sol.id into nid from solicitudes_servicio sol
   where sol.reservacion_id = a.reservacion_id and sol.servicio_id = s.id
     and sol.estado = 'pedida' limit 1;
  if nid is not null then
    return jsonb_build_object('ok', true, 'repetido', true, 'id', nid);
  end if;

  insert into solicitudes_servicio (reservacion_id, servicio_id, nombre_servicio,
                                    personas, nota)
  values (a.reservacion_id, s.id, s.nombre, p_personas, nullif(trim(coalesce(p_nota, '')), ''))
  returning id into nid;

  return jsonb_build_object('ok', true, 'id', nid,
    'mensaje', 'Listo, ya nos llegó. Te contactamos para ver fechas y detalles.');
end $$;

-- ---------------------------------------------------------------------------
-- 6. El portal entrega también políticas y experiencias
-- ---------------------------------------------------------------------------
create or replace function portal_extra(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a    reserva_acceso;
  r    reservaciones;
  pol  jsonb;
  exp  jsonb;
  acep jsonb;
  pedidas jsonb;
begin
  select * into a from reserva_acceso where token = p_token;
  if not found or a.revocado or (a.vence_en is not null and a.vence_en < now()) then
    return jsonb_build_object('error', 'sin_acceso');
  end if;
  select * into r from reservaciones where id = a.reservacion_id;

  select coalesce(jsonb_agg(jsonb_build_object(
           'titulo', p.titulo, 'texto', p.texto, 'icono', p.icono,
           'obligatoria', p.obligatoria) order by p.orden, p.id), '[]'::jsonb)
    into pol from politicas p where p.activa;

  -- Solo lo que tenga sentido para esta estancia: por zona y por número de
  -- personas. Ofrecerle a una pareja una actividad de grupo es ruido.
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'nombre', s.nombre, 'descripcion', s.descripcion,
           'duracion', s.duracion, 'precio', s.precio, 'cobro', s.cobro,
           'foto', s.foto_ruta) order by s.orden_portal, s.id), '[]'::jsonb)
    into exp
    from (select sv.*, coalesce(sv.capacidad_min, 0) as cmin, sv.id as orden_portal
            from servicios sv
           where sv.activo and sv.mostrar_portal
             and (sv.zona is null or sv.zona = '' or sv.zona = (select c.zona from cabanas c where c.id = r.cabana_id))
             and (sv.capacidad_min is null or coalesce(r.personas, 1) >= sv.capacidad_min)
             and (sv.capacidad_max is null or coalesce(r.personas, 1) <= sv.capacidad_max)
         ) s;

  select coalesce(jsonb_agg(jsonb_build_object(
           'nombre', ac.nombre_escrito, 'cuando', ac.cuando) order by ac.cuando desc), '[]'::jsonb)
    into acep from aceptaciones ac where ac.reservacion_id = a.reservacion_id;

  select coalesce(jsonb_agg(jsonb_build_object(
           'servicio', sol.servicio_id, 'nombre', sol.nombre_servicio,
           'estado', sol.estado) order by sol.creada), '[]'::jsonb)
    into pedidas from solicitudes_servicio sol
   where sol.reservacion_id = a.reservacion_id and sol.estado <> 'cancelada';

  return jsonb_build_object('ok', true, 'politicas', pol, 'experiencias', exp,
                            'aceptaciones', acep, 'pedidas', pedidas);
end $$;

-- ---------------------------------------------------------------------------
-- 7. La bandeja del equipo
-- ---------------------------------------------------------------------------
create or replace view v_solicitudes as
select sol.id, sol.reservacion_id, r.folio,
       coalesce(cl.nombre, r.nombre) as cliente, cl.celular, r.celular as celular_reserva,
       cb.nombre as cabana, r.fecha_llegada,
       sol.nombre_servicio, sol.personas, sol.nota, sol.estado, sol.creada,
       round(extract(epoch from (now() - sol.creada)) / 3600)::int as horas_esperando,
       sv.precio, sv.cobro
from solicitudes_servicio sol
join reservaciones r on r.id = sol.reservacion_id
left join clientes  cl on cl.id = r.cliente_id
left join cabanas   cb on cb.id = r.cabana_id
left join servicios sv on sv.id = sol.servicio_id
where sol.estado = 'pedida'
order by sol.creada;

alter view v_solicitudes set (security_invoker = true);

create or replace function atender_solicitud(
  p_id bigint, p_estado text, p_respuesta text default null)
returns jsonb language plpgsql security definer set search_path = public as $$
begin
  if not puedo('reservas') then
    raise exception 'No tienes permiso para atender solicitudes';
  end if;
  if p_estado not in ('contactado','confirmada','rechazada','cancelada') then
    raise exception 'Estado no válido';
  end if;
  update solicitudes_servicio
     set estado = p_estado, atendida_por = mi_correo(), atendida_en = now(),
         respuesta = nullif(trim(coalesce(p_respuesta, '')), '')
   where id = p_id;
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------
-- 8. Permisos
-- ---------------------------------------------------------------------------
do $permisos$
declare
  mapa text[][] := array[
    ['politicas',            'entrar',   'catalogos'],
    ['aceptaciones',         'reservas', 'reservas'],
    ['solicitudes_servicio', 'reservas', 'reservas']];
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

  -- Una aceptación NO se edita ni se borra: es una constancia. Si se pudiera
  -- cambiar, no serviría de nada.
  execute 'drop policy if exists cambia on aceptaciones';
  execute 'drop policy if exists quita on aceptaciones';
  execute 'revoke update, delete on aceptaciones from authenticated';

  execute 'grant usage, select on sequence politicas_id_seq to authenticated';
  execute 'grant usage, select on sequence aceptaciones_id_seq to authenticated';
  execute 'grant usage, select on sequence solicitudes_servicio_id_seq to authenticated';

  -- Las tres del portal: lo único que puede llamar alguien sin cuenta.
  revoke execute on function portal_extra(text) from public;
  revoke execute on function portal_aceptar(text, text, text) from public;
  revoke execute on function portal_solicitar(text, int, int, text) from public;
  grant  execute on function portal_extra(text) to anon, authenticated;
  grant  execute on function portal_aceptar(text, text, text) to anon, authenticated;
  grant  execute on function portal_solicitar(text, int, int, text) to anon, authenticated;

  revoke execute on function atender_solicitud(bigint, text, text) from public, anon;
  grant  execute on function atender_solicitud(bigint, text, text) to authenticated;
end $permisos$;

-- El historial vigila políticas y solicitudes (las aceptaciones no cambian).
do $historial$
declare t text;
begin
  if exists (select 1 from pg_proc where proname = 'registrar_cambio') then
    foreach t in array array['politicas','solicitudes_servicio','aceptaciones'] loop
      execute format('drop trigger if exists zz_auditoria on public.%I', t);
      execute format('create trigger zz_auditoria after insert or update or delete on public.%I
                      for each row execute function registrar_cambio()', t);
    end loop;
  end if;
end $historial$;

notify pgrst, 'reload schema';

select (select count(*) from politicas where activa)                    as politicas,
       (select count(*) from servicios where mostrar_portal)            as experiencias_en_portal,
       (select count(*) from solicitudes_servicio where estado='pedida')as solicitudes;
