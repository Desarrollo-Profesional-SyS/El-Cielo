-- =============================================================================
-- Migración 003 · Columna "clave" para que el panel guarde sin duplicar
-- -----------------------------------------------------------------------------
-- El panel trabaja en el navegador con sus propios identificadores (1, 2, 3,
-- 'b1', 'p-2026-12-07-reel'...). La base usa los suyos (números automáticos y
-- uuid). Si el panel guardara sin más, cada vez que guardas crearía filas
-- nuevas en lugar de actualizar las que ya están.
--
-- La columna "clave" resuelve eso: guarda el identificador del panel y es
-- única, así que al guardar se puede decir "inserta esta fila, y si ya existe
-- una con esta clave, actualízala". Nunca se duplica nada.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

do $clave$
declare
  t text;
  tablas text[] := array[
    'leads', 'seguimientos',
    'reservaciones', 'gastos_reserva', 'checklist_reserva',
    'eventos', 'evento_tareas', 'gastos_evento', 'inscripciones', 'pagos',
    'metas', 'bloqueos', 'agenda_actividades', 'publicaciones',
    'cotizaciones', 'cotizacion_servicios',
    'cabanas', 'temporadas', 'servicios', 'rutina_tareas',
    'checklist_catalogo', 'evento_tareas_catalogo'];
  agregadas int := 0;
  llave text;
begin
  foreach t in array tablas loop
    if not exists (select 1 from pg_tables where schemaname = 'public' and tablename = t) then
      raise exception 'Falta la tabla %. Corre primero INSTALAR-TODO.sql', t;
    end if;

    if not exists (
      select 1 from information_schema.columns
       where table_schema = 'public' and table_name = t and column_name = 'clave'
    ) then
      execute format('alter table public.%I add column clave text', t);
      agregadas := agregadas + 1;
    end if;

    -- Las filas que ya existen (los catálogos y lo que se haya cargado del
    -- Excel) reciben una clave a partir de su propia llave primaria, para que el
    -- panel pueda reconocerlas. No todas las tablas tienen una columna "id":
    -- algunas usan llave compuesta, así que se arma con las columnas que tengan.
    select string_agg(format('coalesce(%I::text, %L)', a.attname, ''), ' || ''|'' || '
                      order by k.ord)
      into llave
      from pg_constraint c
      join pg_class rel on rel.oid = c.conrelid
      join pg_namespace ns on ns.oid = rel.relnamespace
      cross join lateral unnest(c.conkey) with ordinality as k(att, ord)
      join pg_attribute a on a.attrelid = c.conrelid and a.attnum = k.att
     where ns.nspname = 'public' and rel.relname = t and c.contype = 'p';

    if llave is null then
      raise exception 'La tabla % no tiene llave primaria', t;
    end if;
    execute format('update public.%I set clave = %s where clave is null', t, llave);

    -- Única, pero permitiendo nulos: una fila sin clave es una fila que el panel
    -- todavía no ha tocado y no estorba.
    if not exists (
      select 1 from pg_indexes
       where schemaname = 'public' and tablename = t and indexname = t || '_clave_idx'
    ) then
      execute format('create unique index %I on public.%I (clave)', t || '_clave_idx', t);
    end if;
  end loop;

  raise notice 'Columna clave: % tablas nuevas, % tablas en total.', agregadas, array_length(tablas, 1);
end $clave$;

-- plan_dia no se toca: ya usa (fecha, clave) como llave natural.
