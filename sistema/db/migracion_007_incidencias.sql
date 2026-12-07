-- =============================================================================
-- Migración 007 · Bitácora de incidencias
-- -----------------------------------------------------------------------------
-- Para anotar lo que sale mal: una respuesta que tardó, una mal contestada, una
-- queja, una cabaña que no estaba lista, un 4x4 que no llegó.
--
-- La idea no es señalar culpables sino que quede escrito, porque lo que no se
-- anota se repite. Cada incidencia dice con qué cuenta pasó, qué tan grave fue
-- y si ya se resolvió.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

create table if not exists incidencias (
  id             serial primary key,
  fecha          date not null default current_date,
  hora           time,
  tipo           text not null default 'otro',
  -- respuesta_tarde | respuesta_mala | sin_responder | queja
  -- cabana | transporte | cobro | otro
  gravedad       text not null default 'media',   -- leve | media | grave
  cuenta         text,                            -- con qué cuenta o persona pasó
  minutos        int,                             -- cuánto tardó, si se sabe
  lead_id        uuid references leads (id) on delete set null,
  reservacion_id uuid references reservaciones (id) on delete set null,
  evento_id      int  references eventos (id) on delete set null,
  nota           text,
  resuelta       boolean not null default false,
  resuelta_en    date,
  resuelta_por   text,
  creada_por     text,
  creada_en      timestamptz not null default now(),
  clave          text
);
create unique index if not exists incidencias_clave_idx on incidencias (clave);
create index if not exists incidencias_fecha_idx on incidencias (fecha desc);

-- Resumen: qué falla más y quién lo trae pendiente.
create or replace view v_incidencias as
select i.*,
       l.nombre  as lead_nombre,
       l.celular as lead_celular,
       r.nombre  as reserva_nombre,
       e.nombre  as evento_nombre,
       current_date - i.fecha as dias_desde
from incidencias i
left join leads l on l.id = i.lead_id
left join reservaciones r on r.id = i.reservacion_id
left join eventos e on e.id = i.evento_id;

-- Permisos: cualquiera del equipo puede anotar una incidencia (es justo el
-- punto: que se registre en el momento). Borrarlas sí pide permiso de borrar.
do $permisos$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'alter table incidencias enable row level security';
    execute 'revoke all on incidencias from anon';
    execute 'grant select, insert, update, delete on incidencias to authenticated';
    execute 'drop policy if exists ve on incidencias';
    execute 'drop policy if exists agrega on incidencias';
    execute 'drop policy if exists cambia on incidencias';
    execute 'drop policy if exists quita on incidencias';
    execute 'create policy ve on incidencias for select to authenticated using (puedo(''entrar''))';
    execute 'create policy agrega on incidencias for insert to authenticated with check (puedo(''entrar''))';
    execute 'create policy cambia on incidencias for update to authenticated using (puedo(''entrar'')) with check (puedo(''entrar''))';
    execute 'create policy quita on incidencias for delete to authenticated using (puedo(''borrar''))';
  end if;
end $permisos$;

do $vistas$
declare v record;
begin
  for v in select viewname from pg_views where schemaname = 'public' loop
    execute format('alter view public.%I set (security_invoker = true)', v.viewname);
  end loop;
end $vistas$;

select 'incidencias registradas' as revision, count(*)::text as resultado from incidencias;
