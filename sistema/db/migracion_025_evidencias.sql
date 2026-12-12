-- =============================================================================
-- Migración 025 · Evidencias de verdad en el Plan del día
-- -----------------------------------------------------------------------------
-- EL PROBLEMA, tal cual se encontró:
--
--   El botón de evidencia sólo abría la cámara (accept="image/*" y
--   capture="environment"), así que en el celular ni siquiera daba a elegir un
--   archivo que ya tuvieras. Y lo peor: la foto que tomabas se guardaba como
--   texto dentro del navegador y NUNCA llegaba a la base. Al recargar, se
--   perdía. Se podía tomar la foto y no servía de nada.
--
-- LA SOLUCIÓN:
--   1. Un cajón propio para las evidencias. PRIVADO, porque una evidencia
--      puede ser la foto de una identificación: eso no puede quedar en una
--      dirección que cualquiera adivine. Se abre con enlaces que caducan.
--   2. Una columna donde quepan VARIOS archivos por tarea, no uno.
--   3. Acepta fotos, PDF, Word, Excel y texto, no sólo fotos.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

alter table plan_dia
  add column if not exists evidencia_archivos jsonb not null default '[]'::jsonb;

comment on column plan_dia.evidencia_archivos is
  'Lista de archivos subidos como evidencia: [{nombre, ruta, tipo, tamano}]. La ruta vive en el cajón privado "evidencias"';

-- ---------------------------------------------------------------------------
-- El cajón de evidencias
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('evidencias', 'evidencias', false, 26214400, array[
  'image/jpeg','image/png','image/webp','image/heic','image/heif','image/gif',
  'application/pdf',
  'application/msword',
  'application/vnd.openxmlformats-officedocument.wordprocessingml.document',
  'application/vnd.ms-excel',
  'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
  'text/plain','text/csv'
])
on conflict (id) do update set
  public = false,
  file_size_limit = excluded.file_size_limit,
  allowed_mime_types = excluded.allowed_mime_types;

do $permisos$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then return; end if;

  execute 'drop policy if exists evidencias_ve     on storage.objects';
  execute 'drop policy if exists evidencias_sube   on storage.objects';
  execute 'drop policy if exists evidencias_quita  on storage.objects';

  -- Cualquiera del equipo que pueda entrar ve y sube evidencias: son de su
  -- trabajo del día. Borrar sigue siendo del permiso de borrar.
  execute 'create policy evidencias_ve on storage.objects for select to authenticated
             using (bucket_id = ''evidencias'' and puedo(''entrar''))';
  execute 'create policy evidencias_sube on storage.objects for insert to authenticated
             with check (bucket_id = ''evidencias'' and puedo(''entrar''))';
  execute 'create policy evidencias_quita on storage.objects for delete to authenticated
             using (bucket_id = ''evidencias'' and puedo(''borrar''))';
end $permisos$;
