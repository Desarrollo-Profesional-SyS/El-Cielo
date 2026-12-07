-- =============================================================================
-- Migración 009 · Fotos y archivos de cada cabaña
-- -----------------------------------------------------------------------------
-- Para tener a la mano las fotos de cada cabaña y los PDFs (tarifario, mapa,
-- reglamento, lo que sea) y poder mandarlos por WhatsApp con un solo link,
-- sin buscarlos en el teléfono.
--
-- Dos piezas:
--   1) Un "cajón" de archivos dentro de tu propio Supabase (bucket "cabanas").
--   2) Una tabla "archivos" que dice qué archivo es de qué cabaña y quién lo subió.
--
-- OJO, esto es importante y hay que decirlo claro: el cajón es PÚBLICO. Eso es
-- lo que permite pegar el link en WhatsApp y que el cliente lo abra sin cuenta
-- ni contraseña. Pero también significa que cualquiera que tenga ese link puede
-- abrir el archivo. Sube aquí fotos de las cabañas y documentos para clientes.
-- NO subas identificaciones, contratos firmados, comprobantes de pago ni nada
-- con datos personales de los clientes.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. El cajón donde viven los archivos
-- ---------------------------------------------------------------------------
do $cajon$
begin
  if not exists (select 1 from information_schema.tables
                  where table_schema = 'storage' and table_name = 'buckets') then
    raise notice 'Este proyecto no tiene Storage. Se omite el cajón de archivos.';
    return;
  end if;

  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('cabanas', 'cabanas', true, 26214400,
          array['image/jpeg','image/png','image/webp','image/heic','image/gif','application/pdf'])
  on conflict (id) do update
    set public = true,
        file_size_limit = 26214400,
        allowed_mime_types = array['image/jpeg','image/png','image/webp','image/heic',
                                   'image/gif','application/pdf'];
  raise notice 'Cajón de archivos listo (bucket "cabanas", hasta 25 MB por archivo).';
end $cajon$;

-- ---------------------------------------------------------------------------
-- 2. La libreta: qué archivo es de qué cabaña
-- ---------------------------------------------------------------------------
create table if not exists archivos (
  id          serial primary key,
  cabana_id   int references cabanas (id) on delete cascade,
  evento_id   int references eventos (id) on delete cascade,
  nombre      text not null,              -- como lo ve la gente: "Terraza.jpg"
  ruta        text not null,              -- dónde quedó guardado dentro del cajón
  tipo        text not null default 'foto',   -- foto | pdf | otro
  tamano      bigint,                     -- en bytes, para avisar si pesa mucho
  descripcion text,
  orden       int not null default 0,     -- para acomodar las fotos a gusto
  subido_por  text,
  subido_en   timestamptz not null default now(),
  clave       text
);

create unique index if not exists archivos_clave_idx on archivos (clave);
create unique index if not exists archivos_ruta_idx  on archivos (ruta);
create index if not exists archivos_cabana_idx on archivos (cabana_id);
create index if not exists archivos_evento_idx on archivos (evento_id);

-- Por si la tabla ya existía de una corrida anterior sin alguna columna.
do $columnas$
declare c text;
  faltan text[][] := array[
    ['evento_id',   'int references eventos (id) on delete cascade'],
    ['descripcion', 'text'],
    ['orden',       'int not null default 0'],
    ['tamano',      'bigint']];
  i int;
begin
  for i in 1 .. array_length(faltan, 1) loop
    if not exists (select 1 from information_schema.columns
                    where table_schema = 'public' and table_name = 'archivos'
                      and column_name = faltan[i][1]) then
      execute format('alter table archivos add column %I %s', faltan[i][1], faltan[i][2]);
    end if;
  end loop;
end $columnas$;

-- ---------------------------------------------------------------------------
-- 3. Quién puede qué
-- ---------------------------------------------------------------------------
-- Ver los archivos: cualquiera del equipo (son las fotos de trabajo).
-- Subir y editar: quien tenga permiso de "Editar precios" (el mismo que maneja
-- el catálogo de cabañas), porque es parte de la ficha de la cabaña.
-- Borrar: solo quien tenga permiso de "Borrar".
do $permisos$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'alter table archivos enable row level security';
    execute 'revoke all on archivos from anon';
    execute 'grant select, insert, update, delete on archivos to authenticated';
    execute 'grant usage, select on sequence archivos_id_seq to authenticated';

    execute 'drop policy if exists ve on archivos';
    execute 'drop policy if exists agrega on archivos';
    execute 'drop policy if exists cambia on archivos';
    execute 'drop policy if exists quita on archivos';

    execute 'create policy ve     on archivos for select to authenticated using (puedo(''entrar''))';
    execute 'create policy agrega on archivos for insert to authenticated with check (puedo(''catalogos''))';
    execute 'create policy cambia on archivos for update to authenticated using (puedo(''catalogos'')) with check (puedo(''catalogos''))';
    execute 'create policy quita  on archivos for delete to authenticated using (puedo(''borrar''))';
  end if;
end $permisos$;

-- Las mismas reglas, pero sobre el archivo en sí dentro del cajón. Sin esto,
-- la libreta diría que hay una foto y el cajón no dejaría subirla.
-- Si el proyecto no deja tocar las reglas de Storage desde aquí, no se rompe
-- nada: se avisa y se pueden poner a mano desde el panel de Supabase.
do $storage$
begin
  if not exists (select 1 from information_schema.tables
                  where table_schema = 'storage' and table_name = 'objects') then
    return;
  end if;

  execute 'drop policy if exists "cabanas ve"     on storage.objects';
  execute 'drop policy if exists "cabanas sube"   on storage.objects';
  execute 'drop policy if exists "cabanas cambia" on storage.objects';
  execute 'drop policy if exists "cabanas borra"  on storage.objects';

  -- Ver: público, para que el link que mandas por WhatsApp abra sin cuenta.
  execute 'create policy "cabanas ve" on storage.objects for select
             using (bucket_id = ''cabanas'')';
  execute 'create policy "cabanas sube" on storage.objects for insert to authenticated
             with check (bucket_id = ''cabanas'' and puedo(''catalogos''))';
  execute 'create policy "cabanas cambia" on storage.objects for update to authenticated
             using (bucket_id = ''cabanas'' and puedo(''catalogos''))';
  execute 'create policy "cabanas borra" on storage.objects for delete to authenticated
             using (bucket_id = ''cabanas'' and puedo(''borrar''))';
  raise notice 'Reglas del cajón de archivos puestas.';
exception when insufficient_privilege or others then
  raise notice 'No se pudieron poner las reglas de Storage desde aquí (%). '
               'Hay que ponerlas a mano en Supabase → Storage → Policies.', sqlerrm;
end $storage$;

-- ---------------------------------------------------------------------------
-- 4. Que el historial también registre los archivos
-- ---------------------------------------------------------------------------
do $historial$
begin
  if exists (select 1 from pg_proc where proname = 'registrar_cambio') then
    execute 'drop trigger if exists zz_auditoria on public.archivos';
    execute 'create trigger zz_auditoria after insert or update or delete on public.archivos
             for each row execute function registrar_cambio()';
    raise notice 'Los archivos también quedan anotados en el historial.';
  end if;
end $historial$;

-- ---------------------------------------------------------------------------
-- 5. Vista cómoda: el archivo con el nombre de su cabaña
-- ---------------------------------------------------------------------------
create or replace view v_archivos as
select a.*,
       c.nombre as cabana_nombre,
       e.nombre as evento_nombre
from archivos a
left join cabanas c on c.id = a.cabana_id
left join eventos e on e.id = a.evento_id
order by a.cabana_id, a.orden, a.subido_en;

do $vistas$
begin
  execute 'alter view v_archivos set (security_invoker = true)';
end $vistas$;

select 'Migración 009 lista: ya se pueden subir fotos y PDFs por cabaña.' as resultado;
