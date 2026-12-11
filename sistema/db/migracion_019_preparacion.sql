-- ============================================================================
--  Migración 019 · Checklist que se adapta y porcentaje de preparación
--  ---------------------------------------------------------------------------
--  Hasta hoy, cada reservación nacía con las mismas 12 tareas, sin importar
--  si la cabaña era propia o de un tercero, ni si el huésped ocupaba 4x4.
--  Eso genera pendientes que nadie va a hacer y ensucia el día.
--
--  Esta migración agrega tres cosas:
--
--  1. CONDICIONES. Cada tarea del catálogo puede aplicar siempre, o sólo
--     cuando la cabaña es de un tercero, o sólo cuando hay transporte, etc.
--     Las que no aplican, ni se crean.
--
--  2. TAREAS CRÍTICAS. No todas valen lo mismo. "Preparar la cabaña" bloquea
--     la llegada; "pedir la reseña" no. Una reservación no se marca Lista
--     para recibir si le falta una crítica, por alto que sea su porcentaje.
--
--  3. PORCENTAJE DE PREPARACIÓN, calculado como manda la regla: sólo sobre
--     lo que hay que hacer ANTES de que llegue el huésped. Lo de después de
--     la salida no puede bajar el porcentaje de preparación, y lo marcado
--     como "no aplica" no cuenta.
-- ============================================================================
set search_path = public;

-- ---------------------------------------------------------------------------
-- 1. Columnas nuevas
-- ---------------------------------------------------------------------------
alter table checklist_catalogo
  add column if not exists critica   boolean not null default false,
  add column if not exists condicion text;

comment on column checklist_catalogo.critica is
  'Si está pendiente, la reservación NO puede marcarse lista para recibir.';
comment on column checklist_catalogo.condicion is
  'Cuándo aplica esta tarea: null = siempre; transporte; terceros; propia; servicios.';

alter table checklist_catalogo
  drop constraint if exists checklist_catalogo_condicion_ck;
alter table checklist_catalogo
  add constraint checklist_catalogo_condicion_ck
  check (condicion is null or condicion in ('transporte', 'terceros', 'propia', 'servicios'));

alter table checklist_reserva
  add column if not exists no_aplica boolean not null default false;

comment on column checklist_reserva.no_aplica is
  'Marcada como que no corresponde a esta reservación. No cuenta en el porcentaje.';

-- ---------------------------------------------------------------------------
-- 2. ¿Esta tarea aplica a esta reservación?
-- ---------------------------------------------------------------------------
create or replace function aplica_tarea(p_reserva uuid, p_condicion text)
returns boolean
language plpgsql
stable
set search_path = public
as $$
declare r reservaciones; c cabanas;
begin
  if p_condicion is null then return true; end if;
  select * into r from reservaciones where id = p_reserva;
  if not found then return false; end if;
  select * into c from cabanas where id = r.cabana_id;

  if p_condicion = 'transporte' then
    return coalesce(r.ocupa_transporte, false);
  elsif p_condicion = 'terceros' then
    -- de un tercero: la cabaña dice que no es propia
    return coalesce(c.es_propia, true) = false;
  elsif p_condicion = 'propia' then
    return coalesce(c.es_propia, true) = true;
  elsif p_condicion = 'servicios' then
    return exists (select 1 from solicitudes_servicio s
                    where s.reservacion_id = r.id and s.estado <> 'cancelada');
  end if;
  return true;
end $$;

-- ---------------------------------------------------------------------------
-- 3. Crear sólo las tareas que aplican
-- ---------------------------------------------------------------------------
create or replace function reservaciones_checklist() returns trigger
language plpgsql
set search_path = public
as $$
begin
  insert into checklist_reserva (reservacion_id, catalogo_id, clave)
  select new.id, c.id, coalesce(new.clave, new.id::text) || '#' || c.id::text
    from checklist_catalogo c
   where c.activo
     and aplica_tarea(new.id, c.condicion)
  on conflict (reservacion_id, catalogo_id) do nothing;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- 4. Volver a evaluar cuando la reservación cambia
--    Si le prenden el 4x4, aparecen sus tareas. Si se lo quitan, las tareas
--    que ya no corresponden se marcan "no aplica" en lugar de borrarse, para
--    no perder lo que alguien ya haya palomeado.
-- ---------------------------------------------------------------------------
create or replace function recalcular_checklist(p_reserva uuid)
returns integer
language plpgsql
security definer
set search_path = public
as $$
declare n integer := 0; r reservaciones;
begin
  select * into r from reservaciones where id = p_reserva;
  if not found then return 0; end if;

  -- faltantes que ahora sí aplican
  insert into checklist_reserva (reservacion_id, catalogo_id, clave)
  select r.id, c.id, coalesce(r.clave, r.id::text) || '#' || c.id::text
    from checklist_catalogo c
   where c.activo and aplica_tarea(r.id, c.condicion)
  on conflict (reservacion_id, catalogo_id) do nothing;
  get diagnostics n = row_count;

  -- las que dejaron de aplicar, sin borrar nada
  update checklist_reserva ch
     set no_aplica = true
    from checklist_catalogo c
   where ch.catalogo_id = c.id
     and ch.reservacion_id = r.id
     and ch.no_aplica = false
     and (c.activo = false or not aplica_tarea(r.id, c.condicion));

  -- y las que volvieron a aplicar
  update checklist_reserva ch
     set no_aplica = false
    from checklist_catalogo c
   where ch.catalogo_id = c.id
     and ch.reservacion_id = r.id
     and ch.no_aplica = true
     and c.activo
     and aplica_tarea(r.id, c.condicion);

  return n;
end $$;

create or replace function zz_recalcular_checklist() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_setting('app.migracion', true) = 'on' then return new; end if;
  perform recalcular_checklist(new.id);
  return new;
end $$;

drop trigger if exists zz_checklist_al_cambiar on reservaciones;
create trigger zz_checklist_al_cambiar
  after update of ocupa_transporte, cabana_id on reservaciones
  for each row execute function zz_recalcular_checklist();

-- ---------------------------------------------------------------------------
-- 5. El porcentaje de preparación
--    Sólo cuenta lo de ANTES de la llegada. Lo de después de la salida no
--    puede bajar la preparación, y lo marcado "no aplica" no cuenta.
-- ---------------------------------------------------------------------------
create or replace function preparacion_reserva(p_reserva uuid)
returns jsonb
language sql
stable
set search_path = public
as $$
  with previas as (
    select ch.hecho, c.tarea, c.critica
      from checklist_reserva ch
      join checklist_catalogo c on c.id = ch.catalogo_id
     where ch.reservacion_id = p_reserva
       and ch.no_aplica = false
       and c.activo
       and c.momento = 'antes'
  )
  select jsonb_build_object(
    'total',      (select count(*) from previas),
    'hechas',     (select count(*) from previas where hecho),
    'porcentaje', case when (select count(*) from previas) = 0 then 100
                       else round(100.0 * (select count(*) from previas where hecho)
                                        / (select count(*) from previas)) end,
    'criticas_pendientes',
      coalesce((select jsonb_agg(tarea order by tarea) from previas where critica and not hecho), '[]'::jsonb),
    'lista',      not exists (select 1 from previas where critica and not hecho)
                  and not exists (select 1 from previas where not hecho)
  )
$$;

revoke execute on function preparacion_reserva(uuid) from public, anon;
grant  execute on function preparacion_reserva(uuid) to authenticated;
revoke execute on function recalcular_checklist(uuid) from public, anon;
grant  execute on function recalcular_checklist(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- 6. Marcar cuáles de las tareas que ya existen son críticas
--    Sólo "preparar la cabaña": sin eso no se puede recibir a nadie.
--    Las demás son importantes, pero no impiden la llegada.
-- ---------------------------------------------------------------------------
update checklist_catalogo set critica = true
 where momento = 'antes' and tarea ilike 'Preparar la caba%';

-- ---------------------------------------------------------------------------
-- 7. Tareas nuevas, cada una con su condición
-- ---------------------------------------------------------------------------
insert into checklist_catalogo (tarea, momento, orden, activo, critica, condicion, clave)
select v.tarea, v.momento, v.orden, true, v.critica, v.condicion, v.clave
  from (values
    ('Confirmar la disponibilidad con el propietario de la cabaña', 'antes'::momento_t, 0, true,  'terceros',   'chk-propietario'),
    ('Confirmar el transporte 4x4 con el proveedor',                'antes'::momento_t, 5, true,  'transporte', 'chk-transporte'),
    ('Confirmar con el huésped a qué hora llega',                   'antes'::momento_t, 6, false, null,         'chk-hora'),
    ('Revisar el saldo y cobrar lo que falte',                      'antes'::momento_t, 7, false, null,         'chk-saldo'),
    ('Confirmar los servicios y tours que pidió',                   'antes'::momento_t, 8, false, 'servicios',  'chk-servicios')
  ) as v(tarea, momento, orden, critica, condicion, clave)
 where not exists (select 1 from checklist_catalogo c where c.clave = v.clave);

-- ---------------------------------------------------------------------------
-- 8. Poner al día lo que ya existe
-- ---------------------------------------------------------------------------
do $aldia$
declare r record;
begin
  perform set_config('app.migracion', 'on', true);
  for r in select id from reservaciones loop
    perform recalcular_checklist(r.id);
  end loop;
end $aldia$;

notify pgrst, 'reload schema';
