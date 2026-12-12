-- =============================================================================
-- Migración 027 · Dos cosas que impedían editar y nadie entendía
-- -----------------------------------------------------------------------------
-- 1) UNA RESERVACIÓN CHOCABA CONSIGO MISMA
--
--    El panel guarda con "upsert por clave": manda la fila y la base decide si
--    la inserta o la actualiza. PostgreSQL, en ese caso, dispara primero el
--    disparador de INSERT, con un id recién generado. El disparador excluía la
--    fila "actual" por su id... que en ese momento no es el id que ya está
--    guardado. Resultado: encontraba la reservación de verdad, la tomaba por
--    otra reservación, y gritaba "la cabaña ya está reservada".
--
--    O sea: CUALQUIER cambio a una reservación con cabaña y fechas fallaba.
--    Cambiarle el nombre, el teléfono, una nota. Siempre. Y como el guardado
--    se cortaba ahí, tampoco se guardaba nada de lo demás.
--
--    Ahora se excluye también por CLAVE, que es lo que el panel usa para decir
--    "esta fila es la misma de antes".
--
-- 2) NO SE PODÍAN TENER DOS CABAÑAS CON EL MISMO NOMBRE
--
--    cabanas.nombre tenía un índice único. Si un propietario tiene tres
--    cabañas y les dices igual, la segunda y la tercera no se guardaban, sin
--    decir por qué. Por eso en el panel acabaron nombres como "Cris2" y
--    "Cri3s": era la única forma de que entraran.
--
--    Lo que identifica a una cabaña es su id, no su nombre. Se quita el único.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

create or replace function reservaciones_sin_traslape() returns trigger
language plpgsql
set search_path = public
as $$
declare
  choca boolean;
begin
  if current_setting('app.migracion', true) = 'on' then return new; end if;
  if coalesce(new.borrador, false) then return new; end if;     -- cotización

  -- Si es una modificación y no cambió nada que pueda causar traslape, ni se
  -- revisa: cambiar una nota no tiene por qué pelearse con el calendario.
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

  -- La misma fila no cuenta como estorbo. Se reconoce por id O por clave,
  -- porque en un upsert el id todavía no es el definitivo.
  select exists (
    select 1 from reservaciones r
     where r.cabana_id = new.cabana_id
       and r.estado <> 'cancelada'
       and coalesce(r.borrador, false) = false
       and r.id <> new.id
       and (new.clave is null or r.clave is null or r.clave <> new.clave)
       and r.fecha_llegada is not null and r.fecha_salida is not null
       and daterange(r.fecha_llegada, r.fecha_salida, '[)')
        && daterange(new.fecha_llegada, new.fecha_salida, '[)')
  ) or exists (
    select 1 from bloqueos b
     where b.cabana_id = new.cabana_id
       and daterange(b.desde, b.hasta, '[)')
        && daterange(new.fecha_llegada, new.fecha_salida, '[)')
  ) into choca;

  if choca then
    raise exception 'La cabaña ya está apartada entre el % y el %', new.fecha_llegada, new.fecha_salida
      using errcode = 'exclusion_violation',
            hint = 'Cambia la cabaña o las fechas. Si de plano van encimadas, cancela una de las dos.';
  end if;
  return new;
end $$;

-- ---------------------------------------------------------------------------
-- Dos cabañas se pueden llamar igual
-- ---------------------------------------------------------------------------
do $nombres$
begin
  if exists (select 1 from pg_class where relname = 'cabanas_nombre_key'
               and relnamespace = 'public'::regnamespace) then
    execute 'alter table cabanas drop constraint if exists cabanas_nombre_key';
    execute 'drop index if exists cabanas_nombre_key';
  end if;
end $nombres$;

comment on column cabanas.nombre is
  'Puede repetirse: lo que identifica a una cabaña es su id, no cómo se llame. Un propietario puede tener tres y decirles igual.';
