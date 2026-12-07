-- =============================================================================
-- Migración 006 · Proveedores, transporte y limpieza
-- -----------------------------------------------------------------------------
-- Tres cosas que faltaban para operar una cabaña de verdad:
--
--   1. Saber a quién le debes y cuánto. Los gastos tenían concepto y monto,
--      pero no a quién se le paga ni si ya se le pagó.
--   2. El transporte 4x4: quién lo lleva, cuánto cobra y cómo va.
--   3. La limpieza: si ya se hizo, quién la hizo y cuándo.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- 1. Proveedores ---------------------------------------------------------------
create table if not exists proveedores (
  id         serial primary key,
  nombre     text not null,
  tipo       text not null default 'otro',   -- transporte | guia | insumos | publicidad | otro
  lada_pais  text default '52',
  celular    text,
  notas      text,
  activo     boolean not null default true,
  creado_en  timestamptz not null default now(),
  clave      text
);
create unique index if not exists proveedores_clave_idx on proveedores (clave);
create unique index if not exists proveedores_nombre_idx on proveedores (lower(nombre));

-- Los que ya aparecen en tu propia información. Puedes editarlos o quitarlos.
insert into proveedores (nombre, tipo, notas) values
  ('Oliver',            'transporte', 'Traslados 4x4'),
  ('Daniel 4x4',        'transporte', 'Traslados 4x4'),
  ('Wicho',             'guia',       'Guía y hospedaje'),
  ('Carnicería local',  'insumos',    'Comida para eventos'),
  ('Meta Ads',          'publicidad', 'Pauta en Facebook e Instagram')
on conflict do nothing;

update proveedores set clave = id::text where clave is null;

-- 2. Los gastos ahora saben a quién se le paga y si ya se pagó -----------------
do $gastos$
declare t text;
begin
  foreach t in array array['gastos_reserva', 'gastos_evento'] loop
    execute format('alter table public.%I add column if not exists proveedor_id int references proveedores (id) on delete set null', t);
    execute format('alter table public.%I add column if not exists pagado boolean not null default false', t);
    execute format('alter table public.%I add column if not exists pagado_en date', t);
    execute format('create index if not exists %I on public.%I (proveedor_id) where proveedor_id is not null', t || '_prov_idx', t);
  end loop;
end $gastos$;

-- 3. Transporte y limpieza de cada reservación ---------------------------------
alter table reservaciones add column if not exists proveedor_transporte_id int references proveedores (id) on delete set null;
alter table reservaciones add column if not exists monto_transporte numeric(10,2);
alter table reservaciones add column if not exists limpieza_hecha boolean not null default false;
alter table reservaciones add column if not exists limpieza_por text;
alter table reservaciones add column if not exists limpieza_en timestamptz;

-- Las estancias viejas que vinieron del Excel ya se limpiaron en su momento:
-- marcarlas evita que aparezcan como pendientes para siempre.
-- Ojo: en el Excel hay reservaciones que se enciman (varias cabañas anotadas
-- con el mismo nombre). El sistema normalmente lo impide, así que hay que
-- avisarle que esto es un arreglo de datos viejos, no una reserva nueva.
do $limpieza_historica$
begin
  perform set_config('app.migracion', 'on', true);
  update reservaciones
     set limpieza_hecha = true,
         limpieza_por = 'Histórico del Excel'
   where referencia_excel is not null
     and fecha_salida is not null
     and fecha_salida < current_date - 15
     and not limpieza_hecha;
  perform set_config('app.migracion', 'off', true);
end $limpieza_historica$;

-- 4. Cuánto le debo a cada quien ------------------------------------------------
create or replace view v_proveedores as
with movimientos as (
  select g.proveedor_id, g.monto, g.pagado, 'reserva'::text as de
    from gastos_reserva g where g.proveedor_id is not null
  union all
  select g.proveedor_id, g.monto, g.pagado, 'evento'
    from gastos_evento g where g.proveedor_id is not null
  union all
  -- el transporte de una reservación también es dinero que se le debe a alguien
  select r.proveedor_transporte_id, coalesce(r.monto_transporte, 0),
         (r.estado_transporte = 'PAGADO'), 'transporte'
    from reservaciones r
   where r.proveedor_transporte_id is not null and coalesce(r.monto_transporte, 0) > 0
)
select p.id, p.nombre, p.tipo, p.lada_pais, p.celular, p.notas, p.activo, p.clave,
       count(m.*) as trabajos,
       coalesce(sum(m.monto), 0) as total,
       coalesce(sum(m.monto) filter (where m.pagado), 0) as pagado,
       coalesce(sum(m.monto) filter (where not m.pagado), 0) as se_le_debe
from proveedores p
left join movimientos m on m.proveedor_id = p.id
group by p.id, p.nombre, p.tipo, p.lada_pais, p.celular, p.notas, p.activo, p.clave
order by se_le_debe desc, p.nombre;

-- 5. Qué está pendiente hoy ------------------------------------------------------
-- Una fila por reservación, con todo lo que le falta. Alimenta el tablero de
-- operación y la campanita de avisos.
create or replace view v_operacion as
select r.id, r.clave, r.nombre, r.lada_pais, r.celular, r.personas,
       r.cabana_id, c.nombre as cabana, r.fecha_llegada, r.fecha_salida,
       r.hora_llegada, r.estado, r.total,
       coalesce(pg.pagado, 0) as pagado,
       coalesce(r.total, 0) - coalesce(pg.pagado, 0) as saldo,
       r.ocupa_transporte, r.estado_transporte, r.proveedor_transporte_id,
       pt.nombre as transporte_con, r.monto_transporte,
       r.limpieza_hecha, r.limpieza_por, r.dias_limpiar, r.limpieza_rapida,
       coalesce(ch.pendientes, 0) as checklist_pendiente,
       -- lo que hay que atender
       (r.fecha_llegada = current_date)                                    as llega_hoy,
       (r.fecha_llegada = current_date + 1)                                as llega_manana,
       (r.fecha_salida  = current_date)                                    as sale_hoy,
       (r.fecha_llegada <= current_date and r.fecha_salida > current_date) as esta_dentro,
       -- Los avisos solo miran lo que sigue vivo. Una estancia de hace meses
       -- no es un pendiente: es historia, y llenaría la campanita de ruido.
       (coalesce(r.total, 0) - coalesce(pg.pagado, 0) > 0
          and r.estado <> 'cancelada'
          and r.fecha_salida >= current_date - 30)                         as debe_dinero,
       (r.ocupa_transporte
          and coalesce(r.estado_transporte, 'PENDIENTE') not in ('PAGADO', 'CONFIRMADO', 'NO APLICA')
          and r.estado <> 'cancelada'
          and r.fecha_salida >= current_date)                              as transporte_sin_confirmar,
       (r.fecha_salida <= current_date and not r.limpieza_hecha
          and r.estado <> 'cancelada'
          and r.fecha_salida >= current_date - 15)                         as falta_limpiar
from reservaciones r
left join cabanas c on c.id = r.cabana_id
left join proveedores pt on pt.id = r.proveedor_transporte_id
left join (select reservacion_id, sum(monto) as pagado from pagos
            where reservacion_id is not null group by 1) pg on pg.reservacion_id = r.id
left join (select reservacion_id, count(*) filter (where not hecho) as pendientes
             from checklist_reserva group by 1) ch on ch.reservacion_id = r.id;

-- 6. Permisos --------------------------------------------------------------------
-- Los proveedores los ve todo el equipo (hay que llamarles); cambiarlos pide el
-- permiso de catálogos. Lo que se les debe es dinero: eso pide 'dinero'.
do $permisos$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'alter table proveedores enable row level security';
    execute 'revoke all on proveedores from anon';
    execute 'grant select, insert, update, delete on proveedores to authenticated';
    execute 'drop policy if exists ve on proveedores';
    execute 'drop policy if exists agrega on proveedores';
    execute 'drop policy if exists cambia on proveedores';
    execute 'drop policy if exists quita on proveedores';
    execute 'create policy ve on proveedores for select to authenticated using (puedo(''entrar''))';
    execute 'create policy agrega on proveedores for insert to authenticated with check (puedo(''catalogos''))';
    execute 'create policy cambia on proveedores for update to authenticated using (puedo(''catalogos'')) with check (puedo(''catalogos''))';
    execute 'create policy quita on proveedores for delete to authenticated using (puedo(''catalogos'') and puedo(''borrar''))';
  end if;
end $permisos$;

-- Las vistas nuevas también tienen que respetar los permisos de quien consulta.
do $vistas$
declare v record;
begin
  for v in select viewname from pg_views where schemaname = 'public' loop
    execute format('alter view public.%I set (security_invoker = true)', v.viewname);
  end loop;
end $vistas$;

-- 7. Comprobación -----------------------------------------------------------------
select 'proveedores' as revision, count(*)::text as resultado from proveedores
union all
select 'reservaciones que llegan hoy', count(*)::text from v_operacion where llega_hoy
union all
select 'cabañas por limpiar', count(*)::text from v_operacion where falta_limpiar
union all
select 'transportes sin confirmar', count(*)::text from v_operacion where transporte_sin_confirmar
union all
select 'reservaciones que deben dinero', count(*)::text from v_operacion where debe_dinero;
