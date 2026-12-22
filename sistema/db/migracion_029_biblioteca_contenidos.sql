-- =============================================================================
-- Migración 029 · Biblioteca de contenidos para recuperar clientes
-- -----------------------------------------------------------------------------
-- No a todos los prospectos se les manda lo mismo. Aquí vive la biblioteca:
-- seis temas, y en cada tema los contenidos (mensaje + enlace + videos y fotos
-- propios) que se le mandan a cada prospecto según lo que le interesa.
--
--   1. Tabla "contenidos": el mensaje y el enlace de cada contenido.
--   2. Los videos y las fotos se anotan en la misma libreta de siempre
--      ("archivos"), así también se pueden palomear en los pasos del embudo.
--   3. Un cajón nuevo, "contenidos", que sí acepta videos (hasta 50 MB).
--
-- OJO: igual que el de las cabañas, este cajón es PÚBLICO, para que el cliente
-- abra el video desde WhatsApp sin cuenta. Aquí solo va material de promoción.
--
-- Se puede correr varias veces sin problema: no pisa lo que ya editaron.
-- =============================================================================
set search_path = public;

-- ---------------------------------------------------------------------------
-- 1. Los contenidos
-- ---------------------------------------------------------------------------
create table if not exists contenidos (
  id          serial primary key,
  clave       text not null default gen_random_uuid()::text,
  tema        text not null check (tema in ('biodiversidad', 'aventura4x4', 'romantica',
                                            'familia', 'secretos', 'petfriendly')),
  titulo      text not null,
  mensaje     text not null default '',
  enlace      text,
  orden       int not null default 0,
  creado_por  text,
  creado_en   timestamptz not null default now()
);
create unique index if not exists contenidos_clave_idx on contenidos (clave);

-- ---------------------------------------------------------------------------
-- 2. Los videos y las fotos de cada contenido
-- ---------------------------------------------------------------------------
alter table archivos add column if not exists contenido_id int references contenidos (id) on delete cascade;
alter table archivos add column if not exists cajon text not null default 'cabanas';
create index if not exists archivos_contenido_idx on archivos (contenido_id);

comment on column archivos.cajon is 'En qué cajón de Storage está el archivo: cabanas o contenidos.';

-- ---------------------------------------------------------------------------
-- 3. Quién puede qué
-- ---------------------------------------------------------------------------
-- Ver: todo el equipo. Escribir contenidos y subir videos: quien trabaja leads
-- (es quien los manda). Borrar: solo quien tenga permiso de "Borrar".
do $permisos$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then return; end if;

  execute 'alter table contenidos enable row level security';
  execute 'revoke all on contenidos from anon';
  execute 'grant select, insert, update, delete on contenidos to authenticated';
  execute 'grant usage, select on sequence contenidos_id_seq to authenticated';

  execute 'drop policy if exists ve on contenidos';
  execute 'drop policy if exists agrega on contenidos';
  execute 'drop policy if exists cambia on contenidos';
  execute 'drop policy if exists quita on contenidos';
  execute 'create policy ve on contenidos for select to authenticated using (puedo(''entrar''))';
  execute 'create policy agrega on contenidos for insert to authenticated with check (puedo(''leads''))';
  execute 'create policy cambia on contenidos for update to authenticated using (puedo(''leads'')) with check (puedo(''leads''))';
  execute 'create policy quita on contenidos for delete to authenticated using (puedo(''borrar''))';

  -- Las reglas de las fotos de cabañas no cambian. Esta se suma y solo abre
  -- la puerta a los archivos que son de un contenido.
  execute 'drop policy if exists agrega_contenido on archivos';
  execute 'create policy agrega_contenido on archivos for insert to authenticated
             with check (contenido_id is not null and cajon = ''contenidos'' and puedo(''leads''))';
end $permisos$;

-- ---------------------------------------------------------------------------
-- 4. El cajón de videos
-- ---------------------------------------------------------------------------
do $cajon$
begin
  if not exists (select 1 from information_schema.tables
                  where table_schema = 'storage' and table_name = 'buckets') then
    raise notice 'Este proyecto no tiene Storage. Se omite el cajón de contenidos.';
    return;
  end if;

  insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
  values ('contenidos', 'contenidos', true, 52428800,
          array['video/mp4','video/quicktime','video/webm','video/3gpp',
                'image/jpeg','image/png','image/webp','image/gif'])
  on conflict (id) do update
    set public = true,
        file_size_limit = excluded.file_size_limit,
        allowed_mime_types = excluded.allowed_mime_types;

  execute 'drop policy if exists "contenidos ve"    on storage.objects';
  execute 'drop policy if exists "contenidos sube"  on storage.objects';
  execute 'drop policy if exists "contenidos borra" on storage.objects';
  execute 'create policy "contenidos ve" on storage.objects for select to authenticated
             using (bucket_id = ''contenidos'' and puedo(''entrar''))';
  execute 'create policy "contenidos sube" on storage.objects for insert to authenticated
             with check (bucket_id = ''contenidos'' and puedo(''leads''))';
  execute 'create policy "contenidos borra" on storage.objects for delete to authenticated
             using (bucket_id = ''contenidos'' and puedo(''borrar''))';
end $cajon$;

-- ---------------------------------------------------------------------------
-- 5. Que el historial también registre los contenidos
-- ---------------------------------------------------------------------------
do $historial$
begin
  if to_regprocedure('registrar_cambio()') is not null then
    execute 'drop trigger if exists zz_auditoria on contenidos';
    execute 'create trigger zz_auditoria after insert or update or delete on contenidos
               for each row execute function registrar_cambio()';
  end if;
end $historial$;

-- ---------------------------------------------------------------------------
-- 6. Un mensaje de arranque por tema
-- ---------------------------------------------------------------------------
-- Solo se siembran si la biblioteca está vacía: si ya borraron o cambiaron
-- alguno, volver a correr esto no lo toca.
insert into contenidos (clave, tema, titulo, mensaje, enlace, orden)
select * from (values
 ('base-biodiversidad', 'biodiversidad', 'Qué animales puedes encontrar en El Cielo',
$t$¡Hola {nombre}! 😊 Me acordé de ti con esto 🦜

En El Cielo el bosque cambia conforme subes la sierra, y con él los animales. Colibríes, chachalacas y pájaros carpinteros se ven seguido; el venado sale más al amanecer. El jaguar también vive aquí, aunque es rarísimo verlo 🐆

Te dejo nuestra guía de flora y fauna 👇$t$,
  'https://elcielotamaulipas.org/blog/flora-y-fauna-el-cielo-tamaulipas/', 1),

 ('base-aventura4x4', 'aventura4x4', 'El recorrido de Gómez Farías a San José',
$t$¡Hola {nombre}! 😊 Subir a San José ya es parte de la aventura 🚙🌲

El camino es de terracería, en 4x4, y en la ruta vas pasando por:
🌅 El Mirador del Cielo
🛍 Alta Cima, con sus artesanías, licores y mermeladas
🌫 El Bosque de Niebla (opcional)
👽 El Valle del Ovni (opcional)

¿No tienes 4x4? Nosotros te subimos. ¿Para qué fecha lo estás pensando?$t$,
  null, 2),

 ('base-romantica', 'romantica', 'Una escapada para dos',
$t$¡Hola {nombre}! 😊 Si lo que buscas es desconectarte con tu pareja, mira este plan 💚

🏡 Cabaña privada rodeada de bosque
🔥 Fogata con bombones en la noche
🥾 Un sendero tranquilo por la mañana
☕ Café con el sonido de la montaña

Lo ideal son 2 noches, para disfrutarlo sin prisas. ¿Qué fin de semana les gustaría venir?$t$,
  null, 3),

 ('base-familia', 'familia', 'Qué hacer en El Cielo con la familia',
$t$¡Hola {nombre}! 😊 ¿Todavía tienes ganas de llevar a la familia a El Cielo? 👨‍👩‍👧‍👦

Esto es lo que más disfrutan los grupos con niños:
🐴 Paseo a caballo
🥾 Caminatas cortas
🦅 Observación de aves
🔥 Fogata con bombones

Dime cuántos adultos y cuántos niños serían, y te digo qué cabaña les queda mejor.$t$,
  null, 4),

 ('base-secretos', 'secretos', 'Los rincones que casi nadie conoce',
$t$¡Hola {nombre}! 😊 Hay lugares de El Cielo que no salen en todas las fotos 🤫

🌅 Miradores con vista a todo el valle
🌫 Senderos dentro del bosque de niebla
💧 La Cueva del Agua, a la que se llega con guía

¿Te gustaría conocerlos? Dime cuántos días tienes y te armo el recorrido.$t$,
  null, 5),

 ('base-petfriendly', 'petfriendly', 'Trae a tu mascota a El Cielo',
$t$¡Hola {nombre}! 😊 ¡Tu perro también está invitado! 🐾

Para que la pasen increíble, te recomiendo traer:
🦮 Correa para los senderos
🥣 Su plato, comida y agua para el camino
🛏 Su camita o cobija, porque en la noche refresca

Solo te pedimos que no se suba a las camas ni a los muebles, que no se quede solo en la cabaña y que recojas lo que haga 💚

¿Cuántos vendrían, contando a tu mascota?$t$,
  null, 6)
) as v(clave, tema, titulo, mensaje, enlace, orden)
where not exists (select 1 from contenidos);

notify pgrst, 'reload schema';

select 'Migración 029 lista: ' || count(*) || ' contenidos en la biblioteca.' as resultado from contenidos;
