-- =============================================================================
-- Migración 013 · Folio automático en cada reservación nueva
-- -----------------------------------------------------------------------------
-- La migración 011 le puso folio a las 58 reservaciones que ya existían, pero
-- las nuevas nacían sin folio. Se vio feo en el portal del huésped: decía
-- "2 huéspedes · folio" y ahí se acababa.
--
-- Ahora lo pone la base sola, al insertar. El año sale de la fecha de llegada
-- cuando hay, y si no, del día en que se crea.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

create or replace function poner_folio()
returns trigger language plpgsql as $$
begin
  if new.folio is null or new.folio = '' then
    new.folio := 'EC-' ||
                 to_char(coalesce(new.fecha_llegada, current_date), 'YYYY') || '-' ||
                 lpad(nextval('folio_reserva_seq')::text, 4, '0');
  end if;
  return new;
end $$;

drop trigger if exists aa_folio on reservaciones;
create trigger aa_folio before insert on reservaciones
for each row execute function poner_folio();

-- Ponerle folio a lo que haya quedado sin él.
do $faltantes$
begin
  perform set_config('app.migracion', 'on', true);
  update reservaciones
     set folio = 'EC-' || to_char(coalesce(fecha_llegada, creado_en::date, current_date), 'YYYY') ||
                 '-' || lpad(nextval('folio_reserva_seq')::text, 4, '0')
   where folio is null or folio = '';
end $faltantes$;

notify pgrst, 'reload schema';

select count(*) as reservaciones,
       count(*) filter (where folio is not null and folio <> '') as con_folio
  from reservaciones;
