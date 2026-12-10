-- =============================================================================
-- Migración 010 · Que cada tarea de la rutina tenga nombre propio
-- -----------------------------------------------------------------------------
-- El problema que arregla:
--
-- Hasta ahora, cada tarea de la rutina se guardaba con una clave que era su
-- POSICIÓN en la lista: 'd-0' era la primera tarea diaria, 'd-1' la segunda, y
-- así. Y los palomeos del Plan del día se guardaban igual: 'r-d-0' quería decir
-- "la primera tarea diaria, hecha".
--
-- Eso funciona mientras la lista no cambie nunca. Pero en cuanto se agrega o se
-- quita una tarea, todas las de abajo se recorren un lugar. Entonces:
--   · los palomeos se iban a la tarea de junto;
--   · al guardar, una tarea se escribía encima de otra;
--   · aparecían tareas repetidas; y
--   · parecía que el Plan del día "se borraba solo" al recargar.
--
-- A partir de aquí cada tarea tiene su propia clave, que no cambia aunque la
-- tarea suba, baje o se quiten otras.
--
-- Esta migración:
--   1. Le pone a cada tarea de la rutina una clave propia y estable.
--   2. Deja el orden limpio (1, 2, 3...) dentro de cada día.
--   3. Traduce los palomeos ya guardados a las claves nuevas, para que lo que
--      el equipo ya marcó NO se pierda.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

do $arreglo$
declare
  traducidos int := 0;
  renombradas int := 0;
  chocaron int := 0;
begin
  -- No queremos que esto llene el historial de cambios: es una reparación, no
  -- trabajo de nadie del equipo.
  perform set_config('app.migracion', 'on', true);

  -- -------------------------------------------------------------------------
  -- 1. Tabla puente: qué posición ocupaba cada tarea y qué clave le toca ahora.
  --    El orden es exactamente el que el panel mostraba: por 'orden', y entre
  --    empates, por id.
  -- -------------------------------------------------------------------------
  create temporary table _puente on commit drop as
  select r.id,
         r.dia,
         r.clave as clave_vieja,
         r.id::text as clave_nueva,
         (row_number() over (partition by r.dia order by r.orden, r.id) - 1)::int as posicion,
         case when r.dia is null then 'r-d-' else 'r-' || r.dia::text || '-' end as prefijo
  from rutina_tareas r
  where r.activa;

  -- -------------------------------------------------------------------------
  -- 2. Traducir los palomeos del Plan del día ANTES de tocar las claves.
  --    'r-d-3' pasa a ser 'r-<clave de esa tarea>'.
  -- -------------------------------------------------------------------------
  -- Si por alguna razón la clave nueva ya existiera para ese día, se queda la
  -- que ya estaba marcada como hecha y se descarta la otra, para no chocar.
  with objetivo as (
    select p.fecha,
           p.clave as clave_vieja,
           'r-' || b.clave_nueva as clave_nueva
    from plan_dia p
    join _puente b on p.clave = b.prefijo || b.posicion::text
  ),
  limpios as (
    delete from plan_dia p
    using objetivo o
    where p.fecha = o.fecha
      and p.clave = o.clave_nueva
      and exists (select 1 from plan_dia q where q.fecha = o.fecha and q.clave = o.clave_vieja)
    returning 1
  )
  select count(*) into chocaron from limpios;

  with objetivo as (
    select p.fecha,
           p.clave as clave_vieja,
           'r-' || b.clave_nueva as clave_nueva
    from plan_dia p
    join _puente b on p.clave = b.prefijo || b.posicion::text
  ),
  movidos as (
    update plan_dia p
       set clave = o.clave_nueva
      from objetivo o
     where p.fecha = o.fecha and p.clave = o.clave_vieja
    returning 1
  )
  select count(*) into traducidos from movidos;

  -- -------------------------------------------------------------------------
  -- 3. Ahora sí, cada tarea con su clave propia y el orden limpio.
  -- -------------------------------------------------------------------------
  update rutina_tareas r
     set clave = b.clave_nueva,
         orden = b.posicion + 1
    from _puente b
   where r.id = b.id
     and (r.clave is distinct from b.clave_nueva or r.orden is distinct from b.posicion + 1);
  get diagnostics renombradas = row_count;

  raise notice 'Tareas de la rutina con clave propia: %', renombradas;
  raise notice 'Palomeos del Plan del día traducidos: %', traducidos;
  if chocaron > 0 then
    raise notice 'Se descartaron % palomeos que chocaban.', chocaron;
  end if;
end $arreglo$;

-- Comprobación: ya no debe quedar ninguna clave con forma de posición.
select
  (select count(*) from rutina_tareas where activa and clave ~ '^(d|[0-6])-[0-9]+$') as rutinas_por_posicion,
  (select count(*) from plan_dia where clave ~ '^r-(d|[0-6])-[0-9]+$')               as palomeos_por_posicion,
  (select count(*) from plan_dia where hecho)                                        as palomeos_vivos;
