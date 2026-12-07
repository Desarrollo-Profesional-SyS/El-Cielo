-- =============================================================================
-- Migración 005 · Equipo y permisos
-- -----------------------------------------------------------------------------
-- Hasta ahora, cualquiera que iniciara sesión podía ver y cambiar todo. Esta
-- migración cambia eso: hay una tabla de equipo donde el dueño decide, persona
-- por persona, qué puede hacer cada quien.
--
-- Lo importante: los permisos se aplican EN LA BASE DE DATOS, no en la pantalla.
-- Esconder un botón no protege nada; si alguien supiera manipular la página,
-- seguiría sin poder tocar lo que no le toca.
--
-- Reglas:
--   · Quien no esté en la tabla "equipo" no ve nada, aunque tenga cuenta.
--   · Quien esté con activo = false, tampoco.
--   · El dueño (es_dueno = true) puede todo, siempre.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- 1. La tabla del equipo --------------------------------------------------------
create table if not exists equipo (
  correo      text primary key,
  nombre      text,
  es_dueno    boolean not null default false,
  activo      boolean not null default true,

  -- Qué puede hacer cada quien. Son las casillas que se ven en el panel.
  leads       boolean not null default true,   -- ver y trabajar los leads
  reservas    boolean not null default true,   -- reservaciones y cotizaciones
  dinero      boolean not null default false,  -- ver montos, pagos y gastos
  eventos     boolean not null default true,   -- eventos e inscritos
  metas       boolean not null default false,  -- metas del trimestre y del mes
  embudos     boolean not null default false,  -- editar los pasos y mensajes
  catalogos   boolean not null default false,  -- precios, cabañas, servicios
  borrar      boolean not null default false,  -- borrar registros

  creado_en   timestamptz not null default now(),
  clave       text
);
create unique index if not exists equipo_clave_idx on equipo (clave);

-- 2. Quién soy ------------------------------------------------------------------
-- Devuelve el correo de quien está pidiendo, tomado de su sesión.
create or replace function mi_correo()
returns text language sql stable as $$
  select lower(nullif(
    coalesce(
      current_setting('request.jwt.claims', true)::jsonb ->> 'email',
      current_setting('request.jwt.claim.email', true)
    ), ''))
$$;

-- 3. ¿Puedo? --------------------------------------------------------------------
-- La única pregunta que hacen todas las reglas de abajo.
-- Es "security definer" para que pueda consultar la tabla equipo aunque quien
-- pregunta no tenga permiso de leerla.
create or replace function puedo(p_permiso text)
returns boolean language plpgsql stable security definer set search_path = public as $$
declare e equipo;
begin
  select * into e from equipo where correo = mi_correo();
  if not found or not e.activo then return false; end if;
  if e.es_dueno then return true; end if;
  return case p_permiso
    when 'leads'     then e.leads
    when 'reservas'  then e.reservas
    when 'dinero'    then e.dinero
    when 'eventos'   then e.eventos
    when 'metas'     then e.metas
    when 'embudos'   then e.embudos
    when 'catalogos' then e.catalogos
    when 'borrar'    then e.borrar
    when 'equipo'    then false        -- solo el dueño administra el equipo
    when 'entrar'    then true         -- está en el equipo y activo
    else false
  end;
end $$;

create or replace function soy_dueno()
returns boolean language sql stable security definer set search_path = public as $$
  select coalesce((select es_dueno and activo from equipo where correo = mi_correo()), false)
$$;

-- 4. El dueño y quien ya tenía cuenta ------------------------------------------
-- Esto va ANTES de activar las reglas: si no, nadie podría entrar, ni el dueño.
insert into equipo (correo, nombre, es_dueno, activo, leads, reservas, dinero, eventos, metas, embudos, catalogos, borrar)
values ('glampingelcieloadventures@gmail.com', 'Dueño', true, true, true, true, true, true, true, true, true, true)
on conflict (correo) do update set es_dueno = true, activo = true;

insert into equipo (correo, nombre, es_dueno, activo, leads, reservas, dinero, eventos, metas, embudos, catalogos, borrar)
values ('asistente01sys@gmail.com', 'Asistente', false, true, true, true, false, true, false, false, false, false)
on conflict (correo) do nothing;

update equipo set clave = correo where clave is null;

-- 5. Las reglas de acceso, tabla por tabla --------------------------------------
-- Cada tabla queda ligada a un permiso. Leer necesita ese permiso; borrar
-- necesita además el permiso de borrar.
do $reglas$
declare
  r record;
  t text; ver text; cambiar text;
  -- tabla -> [permiso para VER, permiso para CAMBIAR]
  --
  -- Ver y cambiar no son lo mismo. Todo el equipo necesita VER los pasos del
  -- embudo, los precios y las cabañas, porque si no el panel no sirve para
  -- trabajar; pero CAMBIARLOS es otra cosa. Por eso van separados.
  --
  -- 'entrar' significa: basta con estar en el equipo y activo.
  mapa text[][] := array[
    -- tabla,                  ver,         cambiar
    ['leads',                  'leads',     'leads'],
    ['seguimientos',           'leads',     'leads'],

    ['reservaciones',          'reservas',  'reservas'],
    ['checklist_reserva',      'reservas',  'reservas'],
    ['cotizaciones',           'reservas',  'reservas'],
    ['cotizacion_servicios',   'reservas',  'reservas'],
    ['bloqueos',               'entrar',    'reservas'],
    ['agenda_actividades',     'entrar',    'reservas'],

    -- lo único que de verdad se oculta: cuánto se cobró y cuánto se gastó
    ['pagos',                  'dinero',    'dinero'],
    ['gastos_reserva',         'dinero',    'dinero'],
    ['gastos_evento',          'dinero',    'dinero'],

    ['eventos',                'eventos',   'eventos'],
    ['evento_tareas',          'eventos',   'eventos'],
    ['inscripciones',          'eventos',   'eventos'],

    ['metas',                  'entrar',    'metas'],
    ['embudos',                'entrar',    'embudos'],
    ['pasos_embudo',           'entrar',    'embudos'],

    ['cabanas',                'entrar',    'catalogos'],
    ['temporadas',             'entrar',    'catalogos'],
    ['servicios',              'entrar',    'catalogos'],
    ['checklist_catalogo',     'entrar',    'catalogos'],
    ['evento_tareas_catalogo', 'entrar',    'catalogos'],
    ['ajustes',                'entrar',    'catalogos'],

    -- trabajo del día a día: lo hace cualquiera del equipo
    ['publicaciones',          'entrar',    'entrar'],
    ['plan_dia',               'entrar',    'entrar'],
    ['rutina_tareas',          'entrar',    'entrar']
  ];
begin
  -- Fuera las reglas viejas, que daban todo a cualquiera con sesión.
  for r in select tablename, policyname from pg_policies where schemaname = 'public' loop
    execute format('drop policy if exists %I on public.%I', r.policyname, r.tablename);
  end loop;

  for i in 1 .. array_length(mapa, 1) loop
    t := mapa[i][1]; ver := mapa[i][2]; cambiar := mapa[i][3];
    if not exists (select 1 from pg_tables where schemaname = 'public' and tablename = t) then
      continue;
    end if;
    execute format('alter table public.%I enable row level security', t);
    execute format('revoke all on public.%I from anon', t);
    execute format('grant select, insert, update, delete on public.%I to authenticated', t);

    execute format('create policy ve on public.%I for select to authenticated using (puedo(%L))', t, ver);
    execute format('create policy agrega on public.%I for insert to authenticated with check (puedo(%L))', t, cambiar);
    execute format('create policy cambia on public.%I for update to authenticated using (puedo(%L)) with check (puedo(%L))', t, cambiar, cambiar);
    execute format('create policy quita on public.%I for delete to authenticated using (puedo(%L) and puedo(''borrar''))', t, cambiar);
  end loop;

  -- La tabla del equipo: cada quien ve lo suyo, solo el dueño cambia.
  execute 'alter table public.equipo enable row level security';
  execute 'revoke all on public.equipo from anon';
  execute 'grant select, insert, update, delete on public.equipo to authenticated';
  execute 'create policy ve on public.equipo for select to authenticated using (soy_dueno() or correo = mi_correo())';
  execute 'create policy administra on public.equipo for all to authenticated using (soy_dueno()) with check (soy_dueno())';

  -- Tabla suelta del sistema anterior: solo el dueño.
  if exists (select 1 from pg_tables where schemaname = 'public' and tablename = 'registros') then
    execute 'alter table public.registros enable row level security';
    execute 'revoke all on public.registros from anon';
    execute 'grant select, insert, update, delete on public.registros to authenticated';
    execute 'create policy solo_dueno on public.registros for all to authenticated using (soy_dueno()) with check (soy_dueno())';
  end if;
end $reglas$;

-- 6. Las vistas también tienen que respetar los permisos ------------------------
-- Por omisión una vista se ejecuta con los permisos de quien la creó, no de
-- quien la consulta. Eso dejaría ver por la vista lo que la tabla prohíbe.
do $vistas$
declare v record;
begin
  for v in select viewname from pg_views where schemaname = 'public' loop
    execute format('alter view public.%I set (security_invoker = true)', v.viewname);
  end loop;
end $vistas$;

-- 7. Comprobación ---------------------------------------------------------------
select 'personas en el equipo' as revision, count(*)::text as resultado from equipo
union all
select 'tablas con reglas', count(distinct tablename)::text from pg_policies where schemaname = 'public'
union all
select 'reglas en total', count(*)::text from pg_policies where schemaname = 'public'
union all
select 'vistas que respetan permisos', count(*)::text from pg_views v
  where schemaname = 'public'
    and exists (select 1 from pg_class c where c.relname = v.viewname and c.reloptions::text like '%security_invoker=true%');
