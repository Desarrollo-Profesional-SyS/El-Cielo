-- =============================================================================
-- Migración 024 · Que las experiencias sí le aparezcan al huésped
-- -----------------------------------------------------------------------------
-- EL PROBLEMA, tal cual se encontró:
--
--   Las cabañas guardan su zona como 'alta' o 'baja'.
--   Dos experiencias la tenían escrita como 'Zona Alta (San José)'.
--
--   portal_extra() compara las dos con un '=' exacto. 'alta' nunca va a ser
--   igual a 'Zona Alta (San José)', así que "Paseo a caballo" y "Tour a la
--   Cueva del Agua" estaban encendidas para el portal y NO se le mostraban a
--   nadie. El panel decía que sí y el huésped no las veía.
--
-- LA SOLUCIÓN. Dos partes:
--   1. Aquí: emparejar lo que ya está escrito.
--   2. En el panel: la zona deja de ser un campo libre y pasa a ser una lista
--      de tres opciones, para que no se pueda volver a escribir distinto.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

update servicios set zona =
  case
    when zona is null or btrim(zona) = ''                      then null
    when zona ~* '(^|[^a-z])alta([^a-z]|$)|san\s*jos'          then 'alta'
    when zona ~* '(^|[^a-z])baja([^a-z]|$)|g(o|ó)mez|far(i|í)as' then 'baja'
    else null                 -- cualquier otra cosa: que la vean todos
  end
where zona is distinct from (
  case
    when zona is null or btrim(zona) = ''                      then null
    when zona ~* '(^|[^a-z])alta([^a-z]|$)|san\s*jos'          then 'alta'
    when zona ~* '(^|[^a-z])baja([^a-z]|$)|g(o|ó)mez|far(i|í)as' then 'baja'
    else null
  end);

-- Las cabañas con zona rara tampoco servirían para comparar. 'sin definir'
-- se deja en null, que quiere decir "cualquier experiencia le aplica".
update cabanas set zona =
  case
    when zona is null or btrim(zona) = '' or zona ~* 'sin\s*definir' then null
    when zona ~* '(^|[^a-z])alta([^a-z]|$)|san\s*jos'                then 'alta'
    when zona ~* '(^|[^a-z])baja([^a-z]|$)|g(o|ó)mez|far(i|í)as'     then 'baja'
    else null
  end
where zona is null or zona not in ('alta', 'baja');

-- Para que quede dicho en la propia base qué se espera aquí.
comment on column servicios.zona is
  'Dónde aplica: alta (San José), baja (Gómez Farías), o vacío para las dos. Tiene que coincidir con cabanas.zona';
comment on column cabanas.zona is
  'alta (San José) o baja (Gómez Farías). Vacío = le aplica cualquier experiencia';

-- Una experiencia se puede borrar, pero no si está metida en una cotización
-- o en la agenda: ahí la base lo impide a propósito. El panel lo explica.
