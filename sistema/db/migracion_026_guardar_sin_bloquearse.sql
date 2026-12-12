-- =============================================================================
-- Migración 026 · Que un renglón con problema no bloquee todo lo demás
-- -----------------------------------------------------------------------------
-- EL PROBLEMA, encontrado auditando:
--
--   En producción hay dos reservaciones encimadas en la misma cabaña
--   (EC-2026-0011 y EC-2026-0025, Cabaña Yussef, julio 2026). Entraron así
--   desde el Excel, que se migró con la revisión apagada a propósito.
--
--   El disparador que impide encimar reservaciones se ejecutaba en TODA
--   modificación, aunque no se tocaran ni la cabaña ni las fechas. O sea: a
--   esas dos reservaciones no se les podía ni corregir una nota.
--
--   Y lo peor: el panel guarda todo junto. Ese error cortaba el guardado
--   completo, así que un precio cambiado en Ajustes tampoco se guardaba.
--   Desde afuera se veía como "el sistema no guarda nada".
--
-- LA SOLUCIÓN AQUÍ: revisar el traslape sólo cuando de verdad cambió algo que
-- lo pueda causar (la cabaña, las fechas, el estado o si es cotización).
-- Cambiar una nota, un teléfono o el número de personas ya no lo dispara.
--
-- Lo que NO se toca: si alguien mueve fechas o cambia de cabaña, la revisión
-- sigue ahí igual de estricta. Encimar a propósito sigue sin poderse.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

create or replace function reservaciones_sin_traslape() returns trigger
language plpgsql
set search_path = public
as $$
begin
  if current_setting('app.migracion', true) = 'on' then return new; end if;
  if coalesce(new.borrador, false) then return new; end if;     -- cotización

  -- Nada que revisar si no cambió nada que pueda causar un traslape.
  if tg_op = 'UPDATE'
     and new.cabana_id     is not distinct from old.cabana_id
     and new.fecha_llegada is not distinct from old.fecha_llegada
     and new.fecha_salida  is not distinct from old.fecha_salida
     and new.estado        is not distinct from old.estado
     and coalesce(new.borrador, false) is not distinct from coalesce(old.borrador, false)
  then
    return new;
  end if;

  if new.cabana_id is null or new.fecha_llegada is null
     or new.fecha_salida is null or new.estado = 'cancelada' then
    return new;
  end if;

  if not cabana_disponible(new.cabana_id, new.fecha_llegada, new.fecha_salida, new.id) then
    raise exception 'La cabaña ya está reservada entre % y %', new.fecha_llegada, new.fecha_salida
      using errcode = 'exclusion_violation',
            hint = 'Cambia la cabaña o las fechas. Si de plano van encimadas, cancela una de las dos.';
  end if;
  return new;
end $$;

-- Una vista para ver de un vistazo si quedan reservaciones encimadas, en vez
-- de enterarse porque algo dejó de guardarse.
create or replace view v_reservaciones_encimadas as
select a.id as id_a, a.folio as folio_a, a.nombre as nombre_a,
       b.id as id_b, b.folio as folio_b, b.nombre as nombre_b,
       c.nombre as cabana,
       greatest(a.fecha_llegada, b.fecha_llegada) as encima_desde,
       least(a.fecha_salida, b.fecha_salida)      as encima_hasta
  from reservaciones a
  join reservaciones b
    on b.id > a.id
   and b.cabana_id = a.cabana_id
   and coalesce(b.borrador, false) = false
   and b.estado <> 'cancelada'
   and daterange(a.fecha_llegada, a.fecha_salida, '[)')
    && daterange(b.fecha_llegada, b.fecha_salida, '[)')
  left join cabanas c on c.id = a.cabana_id
 where coalesce(a.borrador, false) = false
   and a.estado <> 'cancelada'
   and a.fecha_llegada is not null and a.fecha_salida is not null;

alter view v_reservaciones_encimadas set (security_invoker = true);

comment on view v_reservaciones_encimadas is
  'Reservaciones que se encimaron antes de que existiera la revisión (migración del Excel). Mientras aparezcan aquí, hay que arreglarlas a mano: cambiar cabaña, mover fechas o cancelar una.';
