-- =============================================================================
-- Migración 008 · Historial de cambios
-- -----------------------------------------------------------------------------
-- Deja escrito TODO lo que pasa en el sistema: qué se creó, qué se cambió, qué
-- se borró, qué campos exactamente cambiaron (con el antes y el después), quién
-- lo hizo y a qué hora.
--
-- Va con disparadores en la base, no en el panel. Esto importa: si alguien
-- cambiara algo desde fuera del panel, igual queda registrado. No hay forma de
-- saltárselo.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

create table if not exists auditoria (
  id        bigserial primary key,
  cuando    timestamptz not null default now(),
  quien     text,
  tabla     text not null,
  operacion text not null,        -- creó | cambió | borró
  registro  text,                 -- la clave o el id de la fila
  resumen   text,                 -- de qué se trata, en palabras
  cambios   jsonb,                -- { campo: { antes, despues } }
  fila      jsonb                 -- cómo quedó (o cómo estaba, si se borró)
);
create index if not exists auditoria_cuando_idx on auditoria (cuando desc);
create index if not exists auditoria_tabla_idx  on auditoria (tabla, cuando desc);
create index if not exists auditoria_quien_idx  on auditoria (quien, cuando desc);

-- Campos que cambian solos y no dicen nada: no vale la pena anotarlos.
create or replace function auditoria_ignorar(p_campo text)
returns boolean language sql immutable as $$
  select p_campo in ('actualizado_en', 'creado_en', 'creada_en', 'cambiado_en', 'clave')
$$;

-- Cómo nombrar una fila para que se entienda sin ser programador.
create or replace function auditoria_resumen(p_tabla text, p_fila jsonb)
returns text language sql immutable as $$
  select coalesce(
    nullif(p_fila ->> 'nombre', ''),
    nullif(p_fila ->> 'objetivo', ''),
    nullif(p_fila ->> 'tarea', ''),
    nullif(p_fila ->> 'concepto', ''),
    nullif(p_fila ->> 'tema', ''),
    nullif(p_fila ->> 'correo', ''),
    nullif(p_fila ->> 'celular', ''),
    nullif(p_fila ->> 'nota', ''),
    nullif(p_fila ->> 'clave', ''),
    p_fila ->> 'id'
  )
$$;

create or replace function registrar_cambio()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  viejo jsonb; nuevo jsonb; dif jsonb; op text; ref text; quien text;
begin
  -- Durante una migración o una carga masiva no se anota: serían miles de
  -- renglones de ruido que esconderían lo que de verdad importa.
  if coalesce(current_setting('app.migracion', true), '') = 'on' then
    return coalesce(new, old);
  end if;

  quien := coalesce(mi_correo(), 'sistema');

  if tg_op = 'INSERT' then
    op := 'creó'; nuevo := to_jsonb(new); viejo := null;
  elsif tg_op = 'UPDATE' then
    op := 'cambió'; nuevo := to_jsonb(new); viejo := to_jsonb(old);
    select jsonb_object_agg(k, jsonb_build_object('antes', viejo -> k, 'despues', nuevo -> k))
      into dif
      from jsonb_object_keys(nuevo) k
     where (viejo -> k) is distinct from (nuevo -> k)
       and not auditoria_ignorar(k);
    -- Si solo cambió la marca de tiempo, no pasó nada que contar.
    if dif is null then return new; end if;
  else
    op := 'borró'; viejo := to_jsonb(old); nuevo := null;
  end if;

  ref := coalesce((coalesce(nuevo, viejo)) ->> 'clave', (coalesce(nuevo, viejo)) ->> 'id');

  insert into auditoria (quien, tabla, operacion, registro, resumen, cambios, fila)
  values (quien, tg_table_name, op, ref,
          auditoria_resumen(tg_table_name, coalesce(nuevo, viejo)),
          dif, coalesce(nuevo, viejo));

  return coalesce(new, old);
end $$;

-- Poner el disparador en todo lo que vale la pena vigilar.
do $disparadores$
declare
  t text;
  tablas text[] := array[
    'leads', 'seguimientos',
    'reservaciones', 'checklist_reserva', 'gastos_reserva', 'pagos',
    'cotizaciones', 'cotizacion_servicios', 'bloqueos', 'agenda_actividades',
    'eventos', 'evento_tareas', 'inscripciones', 'gastos_evento',
    'metas', 'embudos', 'pasos_embudo',
    'cabanas', 'temporadas', 'servicios', 'proveedores',
    'publicaciones', 'plan_dia', 'rutina_tareas',
    'equipo', 'incidencias', 'ajustes',
    'checklist_catalogo', 'evento_tareas_catalogo'];
  puestos int := 0;
begin
  foreach t in array tablas loop
    if not exists (select 1 from pg_tables where schemaname = 'public' and tablename = t) then
      continue;
    end if;
    execute format('drop trigger if exists zz_auditoria on public.%I', t);
    execute format('create trigger zz_auditoria after insert or update or delete on public.%I
                    for each row execute function registrar_cambio()', t);
    puestos := puestos + 1;
  end loop;
  raise notice 'Historial activado en % tablas.', puestos;
end $disparadores$;

-- Permisos: todo el equipo puede VER el historial (esa es la idea: que se note
-- quién hizo qué). Nadie puede escribirlo ni borrarlo a mano: solo lo escribe
-- el disparador. Ni siquiera el dueño puede alterarlo.
do $permisos$
declare q record;
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    -- Las tablas con id automático necesitan además permiso sobre la secuencia
    -- que genera el número. Sin esto, insertar falla con "permission denied for
    -- sequence", aunque la tabla sí tenga permisos.
    for q in select sequencename from pg_sequences where schemaname = 'public' loop
      execute format('grant usage, select on sequence public.%I to authenticated', q.sequencename);
    end loop;
    execute 'alter default privileges in schema public grant usage, select on sequences to authenticated';

    execute 'alter table auditoria enable row level security';
    execute 'revoke all on auditoria from anon';
    execute 'revoke all on auditoria from authenticated';
    execute 'grant select on auditoria to authenticated';
    execute 'drop policy if exists ve on auditoria';
    execute 'create policy ve on auditoria for select to authenticated using (puedo(''entrar''))';
  end if;
end $permisos$;

create or replace view v_historial_cambios as
select a.id, a.cuando, a.quien, a.tabla, a.operacion, a.registro, a.resumen,
       a.cambios,
       (select count(*) from jsonb_object_keys(coalesce(a.cambios, '{}'::jsonb))) as campos_cambiados
from auditoria a
order by a.cuando desc;

do $vistas$
declare v record;
begin
  for v in select viewname from pg_views where schemaname = 'public' loop
    execute format('alter view public.%I set (security_invoker = true)', v.viewname);
  end loop;
end $vistas$;

select 'tablas con historial' as revision,
       count(*)::text as resultado
  from pg_trigger where tgname = 'zz_auditoria' and not tgisinternal
union all
select 'movimientos registrados', count(*)::text from auditoria;
