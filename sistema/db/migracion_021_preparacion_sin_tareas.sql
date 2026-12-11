-- ============================================================================
--  Migración 021 · Sin tareas no es "lista para recibir"
--  ---------------------------------------------------------------------------
--  preparacion_reserva() daba por lista una reservación que no tenía ninguna
--  tarea previa. Eso no es estar preparada: es no saber. Y decirle al equipo
--  "lista para recibir" cuando nadie revisó nada es peor que no decir nada.
-- ============================================================================
set search_path = public;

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
    'porcentaje', case when (select count(*) from previas) = 0 then 0
                       else round(100.0 * (select count(*) from previas where hecho)
                                        / (select count(*) from previas)) end,
    'criticas_pendientes',
      coalesce((select jsonb_agg(tarea order by tarea) from previas where critica and not hecho), '[]'::jsonb),
    -- Sin tareas, no está lista: no hay con qué decirlo.
    'lista',      (select count(*) from previas) > 0
                  and not exists (select 1 from previas where not hecho)
  )
$$;

notify pgrst, 'reload schema';
