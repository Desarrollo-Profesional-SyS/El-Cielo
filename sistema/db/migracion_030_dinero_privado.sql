-- =============================================================================
-- Migración 030 · Que los costos y los salarios solo los vea quien ve dinero
-- -----------------------------------------------------------------------------
-- La pestaña Dinero guarda comisiones, costos y gastos fijos en la tabla
-- "ajustes", en la fila 'finanzas'. El panel ya no se la enseña a quien no tiene
-- el permiso de "Ver dinero", pero esconder algo en pantalla no es seguridad:
-- aquí la base también se niega a entregarla. Lo mismo para el rastro que esos
-- cambios dejan en el historial.
--
-- No crea tablas ni toca datos. El panel funciona igual antes y después.
-- Se puede correr varias veces sin problema.
-- =============================================================================
set search_path = public;

do $permisos$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then return; end if;

  -- "restrictive" se SUMA a las reglas que ya existen: no le da permiso a nadie
  -- nuevo, solo pide una condición más para esta fila.
  execute 'drop policy if exists finanzas_solo_dinero on ajustes';
  execute 'create policy finanzas_solo_dinero on ajustes as restrictive for all to authenticated
             using (clave <> ''finanzas'' or puedo(''dinero''))
             with check (clave <> ''finanzas'' or puedo(''dinero''))';

  if to_regclass('public.auditoria') is not null then
    execute 'drop policy if exists finanzas_solo_dinero on auditoria';
    execute 'create policy finanzas_solo_dinero on auditoria as restrictive for select to authenticated
               using (not (tabla = ''ajustes'' and coalesce(registro, '''') = ''finanzas'') or puedo(''dinero''))';
  end if;
end $permisos$;

select 'Migración 030 lista: los costos y salarios solo los ve quien tiene "Ver dinero".' as resultado;
