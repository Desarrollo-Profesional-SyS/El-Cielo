-- =============================================================================
-- Migración 004 · Lugar libre en eventos y tabla de ajustes
-- -----------------------------------------------------------------------------
-- Dos cosas que salieron al conectar el panel con la base:
--
-- 1. El lugar de un evento estaba limitado a la lista de destinos de hospedaje
--    (San José, Gómez Farías...). Pero los eventos se hacen también en Alta Cima
--    y donde haga falta. Ahora el lugar es texto libre.
--
-- 2. Hacían falta un par de datos sueltos que no son una tabla: el porcentaje de
--    anticipo, la plantilla del cotizador y los contadores del panel. Van en una
--    tabla de ajustes, una fila por dato.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- 1. Lugar del evento: texto libre ---------------------------------------------
do $lugar$
begin
  if exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'eventos'
       and column_name = 'lugar' and udt_name = 'destino_t'
  ) then
    -- Las vistas que leen la columna hay que rehacerlas después del cambio.
    drop view if exists v_calendario cascade;
    drop view if exists v_evento_resumen cascade;
    alter table eventos alter column lugar type text using lugar::text;
    raise notice 'El lugar de los eventos ya es texto libre.';
  end if;
end $lugar$;

-- 2. Ajustes -------------------------------------------------------------------
create table if not exists ajustes (
  clave       text primary key,
  valor       jsonb not null,
  descripcion text,
  cambiado_en timestamptz not null default now()
);

insert into ajustes (clave, valor, descripcion) values
  ('anticipo_pct', '30'::jsonb, 'Porcentaje de anticipo que se pide para apartar'),
  -- Se deja vacío a propósito: el panel lo llena con su texto por omisión
  -- (PLANTILLA_INICIAL en datos.js) la primera vez que alguien entra.
  ('plantilla_cotizacion', '""'::jsonb, 'Texto con el que se manda la cotización por WhatsApp'),
  ('contadores', '{}'::jsonb, 'Siguientes números que usa el panel para nombrar lo que crea')
on conflict (clave) do nothing;

do $permisos$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'alter table ajustes enable row level security';
    execute 'revoke all on ajustes from anon';
    execute 'grant select, insert, update, delete on ajustes to authenticated';
    if not exists (select 1 from pg_policies where tablename = 'ajustes' and policyname = 'equipo_lee') then
      execute 'create policy equipo_lee on ajustes for select to authenticated using (true)';
    end if;
    if not exists (select 1 from pg_policies where tablename = 'ajustes' and policyname = 'equipo_escribe') then
      execute 'create policy equipo_escribe on ajustes for all to authenticated using (true) with check (true)';
    end if;
  end if;
end $permisos$;

-- 3. Rehacer las dos vistas que leían el lugar del evento -----------------------
create or replace view v_evento_resumen as
select e.*,
       coalesce(i.inscritos, 0) as inscritos,
       coalesce(i.esperado, 0) as esperado,
       coalesce(pg.cobrado, 0) as cobrado,
       coalesce(g.gastos, 0) + coalesce(e.costo, 0) * coalesce(i.inscritos, 0) as gastos,
       coalesce(pg.cobrado, 0) - (coalesce(g.gastos, 0) + coalesce(e.costo, 0) * coalesce(i.inscritos, 0)) as ganancia,
       coalesce(t.pendientes, 0) as tareas_pendientes,
       coalesce(t.vencidas, 0) as tareas_vencidas
from eventos e
left join (select evento_id, count(*) as inscritos, sum(precio) as esperado from inscripciones group by 1) i on i.evento_id = e.id
left join (select ins.evento_id, sum(p.monto) as cobrado from pagos p join inscripciones ins on ins.id = p.inscripcion_id group by 1) pg
       on pg.evento_id = e.id
left join (select evento_id, sum(monto) as gastos from gastos_evento group by 1) g on g.evento_id = e.id
left join (select evento_id, count(*) filter (where not hecho) as pendientes,
                  count(*) filter (where not hecho and fecha_limite < current_date) as vencidas
           from evento_tareas group by 1) t on t.evento_id = e.id;

create or replace view v_calendario as
select r.fecha_llegada as desde, r.fecha_salida as hasta, 'reserva'::text as tipo, r.cabana_id,
       coalesce(r.nombre, '') || ' · ' || r.origen as titulo, r.id::text as ref
from reservaciones r where r.estado <> 'cancelada' and r.fecha_llegada is not null and r.fecha_salida is not null
union all
select b.desde, b.hasta, 'bloqueo', b.cabana_id, b.motivo, b.id::text from bloqueos b
union all
select e.fecha, e.fecha + 1, 'evento', null, e.nombre, e.id::text from eventos e where e.estado <> 'cancelado' and e.fecha is not null
union all
select a.fecha, a.fecha + 1, 'actividad', null, coalesce(to_char(a.hora, 'HH24:MI') || ' ', '') || a.nombre, a.id::text from agenda_actividades a
union all
select p.fecha, p.fecha + 1, 'publicacion', null, p.tipo || ': ' || p.tema, p.id::text from publicaciones p;
