-- =============================================================================
-- Migración 023 · El blog y las fotos de El Cielo
-- -----------------------------------------------------------------------------
-- Dos cosas:
--
--   1. BLOG. Una tabla donde viven las entradas que se escriben desde el panel.
--      Mientras están en "borrador" solo las ve el equipo. Cuando se publican,
--      cualquiera las puede leer desde elcielotamaulipas.org/blog, sin cuenta
--      y sin contraseña. La página del blog lee de aquí: no hay que volver a
--      subir nada a Hostinger cada vez que se escribe algo.
--
--   2. FOTOS. La lista de fotos de El Cielo que se le enseñan al huésped en su
--      portal, en un carrusel. La lista vive en ajustes para que se pueda
--      cambiar el orden, el pie de foto, quitar una o agregar otra desde el
--      panel, sin tocar código.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- ---------------------------------------------------------------------------
-- 1. Las entradas del blog
-- ---------------------------------------------------------------------------
create table if not exists blog_entradas (
  id            serial primary key,
  clave         text,
  -- La liga es lo que va en la dirección: elcielotamaulipas.org/blog/?e=esta-liga
  -- Una vez publicada NO se cambia, o se rompen los enlaces que ya se mandaron.
  liga          text not null,
  titulo        text not null,
  resumen       text,
  cuerpo        text not null default '',
  -- Nombre del archivo dentro de la carpeta /fotos/, o una dirección completa.
  foto          text,
  etiquetas     jsonb not null default '[]'::jsonb,
  estado        text not null default 'borrador'
                check (estado in ('borrador', 'publicada')),
  publicada_en  timestamptz,
  autor         text,
  vistas        int not null default 0,
  creada        timestamptz not null default now(),
  actualizada   timestamptz not null default now(),
  actualizada_por text
);

create unique index if not exists blog_entradas_clave_idx on blog_entradas (clave);
create unique index if not exists blog_entradas_liga_idx  on blog_entradas (liga);
create index if not exists blog_entradas_publicadas_idx
  on blog_entradas (publicada_en desc) where estado = 'publicada';

-- Al publicar se sella la fecha una sola vez. Si se vuelve a borrador y se
-- publica de nuevo, conserva la fecha original: la entrada es la misma.
create or replace function blog_sella_fecha()
returns trigger language plpgsql set search_path = public as $$
begin
  if new.estado = 'publicada' and new.publicada_en is null then
    new.publicada_en := now();
  end if;
  new.actualizada := now();
  return new;
end $$;

drop trigger if exists zz_blog_fecha on blog_entradas;
create trigger zz_blog_fecha before insert or update on blog_entradas
  for each row execute function blog_sella_fecha();

-- ---------------------------------------------------------------------------
-- 2. Lo que puede leer alguien sin cuenta
-- ---------------------------------------------------------------------------
-- Cuenta una visita. No guarda quién fue: solo suma uno.
create or replace function blog_vista(p_liga text)
returns void language sql security definer set search_path = public as $$
  update blog_entradas set vistas = vistas + 1
   where liga = p_liga and estado = 'publicada';
$$;

-- ---------------------------------------------------------------------------
-- 3. Las fotos del carrusel
-- ---------------------------------------------------------------------------
insert into ajustes (clave, valor, descripcion) values
  ('fotos_base', '"https://elcielotamaulipas.org/fotos/"'::jsonb,
   'Carpeta donde están las fotos de El Cielo'),
  ('fotos_carrusel', '[]'::jsonb,
   'Fotos que se le enseñan al huésped en su portal, en orden')
on conflict (clave) do nothing;

-- Las 19 fotos que nos pasaron, en el orden en que cuentan mejor el lugar:
-- primero dónde estás, luego el agua, luego los caballos, luego el bosque.
-- Solo se siembran si la lista está vacía, para no pisar lo que ya acomodaron.
update ajustes set valor = $fotos$[
 {"archivo":"el-valle.jpg","pie":"El valle de El Cielo visto desde el mirador"},
 {"archivo":"desde-el-aire.jpg","pie":"El Cielo desde el aire"},
 {"archivo":"las-cabanas.jpg","pie":"Las cabañas, vistas desde el prado"},
 {"archivo":"el-prado-de-pinos.jpg","pie":"El prado entre los pinos"},
 {"archivo":"la-poza.jpg","pie":"La poza de agua turquesa"},
 {"archivo":"el-rio.jpg","pie":"El río que baja del manantial"},
 {"archivo":"la-cueva.jpg","pie":"La cueva, con la luz entrando"},
 {"archivo":"paseo-a-caballo.jpg","pie":"Paseo a caballo entre los árboles"},
 {"archivo":"cabalgata-en-grupo.jpg","pie":"Cabalgata en grupo por el prado"},
 {"archivo":"listos-para-cabalgar.jpg","pie":"Listos para salir a cabalgar"},
 {"archivo":"los-caballos.jpg","pie":"Nuestros caballos"},
 {"archivo":"manana-en-el-prado.jpg","pie":"Mañana tranquila en el prado"},
 {"archivo":"arboles-de-siglos.jpg","pie":"Árboles de siglos en el bosque de niebla"},
 {"archivo":"el-sendero.jpg","pie":"Las escaleras del sendero"},
 {"archivo":"caminata-en-el-bosque.jpg","pie":"Caminata entre los árboles"},
 {"archivo":"detalles-del-camino.jpg","pie":"Los detalles del camino"},
 {"archivo":"el-traslado.jpg","pie":"El traslado en camioneta hasta la sierra"},
 {"archivo":"cafe-con-vista.jpg","pie":"Un café con la vista de la biosfera"},
 {"archivo":"gomez-farias.jpg","pie":"Gómez Farías, la entrada a la Reserva de la Biosfera El Cielo"}
]$fotos$::jsonb
 where clave = 'fotos_carrusel'
   and (valor is null or jsonb_array_length(valor) = 0);

-- ---------------------------------------------------------------------------
-- 4. El portal del huésped también recibe las fotos
-- ---------------------------------------------------------------------------
create or replace function portal_extra(p_token text)
returns jsonb language plpgsql security definer set search_path = public as $$
declare
  a    reserva_acceso;
  r    reservaciones;
  pol  jsonb;
  exp  jsonb;
  acep jsonb;
  pedidas jsonb;
  fotos jsonb;
  base  text;
begin
  select * into a from reserva_acceso where token = p_token;
  if not found or a.revocado or (a.vence_en is not null and a.vence_en < now()) then
    return jsonb_build_object('error', 'sin_acceso');
  end if;
  select * into r from reservaciones where id = a.reservacion_id;

  select coalesce(jsonb_agg(jsonb_build_object(
           'titulo', p.titulo, 'texto', p.texto, 'icono', p.icono,
           'obligatoria', p.obligatoria) order by p.orden, p.id), '[]'::jsonb)
    into pol from politicas p where p.activa;

  -- Solo lo que tenga sentido para esta estancia: por zona y por número de
  -- personas. Ofrecerle a una pareja una actividad de grupo es ruido.
  select coalesce(jsonb_agg(jsonb_build_object(
           'id', s.id, 'nombre', s.nombre, 'descripcion', s.descripcion,
           'duracion', s.duracion, 'precio', s.precio, 'cobro', s.cobro,
           'foto', s.foto_ruta) order by s.orden_portal, s.id), '[]'::jsonb)
    into exp
    from (select sv.*, coalesce(sv.capacidad_min, 0) as cmin, sv.id as orden_portal
            from servicios sv
           where sv.activo and sv.mostrar_portal
             and (sv.zona is null or sv.zona = '' or sv.zona = (select c.zona from cabanas c where c.id = r.cabana_id))
             and (sv.capacidad_min is null or coalesce(r.personas, 1) >= sv.capacidad_min)
             and (sv.capacidad_max is null or coalesce(r.personas, 1) <= sv.capacidad_max)
         ) s;

  select coalesce(jsonb_agg(jsonb_build_object(
           'nombre', ac.nombre_escrito, 'cuando', ac.cuando) order by ac.cuando desc), '[]'::jsonb)
    into acep from aceptaciones ac where ac.reservacion_id = a.reservacion_id;

  select coalesce(jsonb_agg(jsonb_build_object(
           'servicio', sol.servicio_id, 'nombre', sol.nombre_servicio,
           'estado', sol.estado) order by sol.creada), '[]'::jsonb)
    into pedidas from solicitudes_servicio sol
   where sol.reservacion_id = a.reservacion_id and sol.estado <> 'cancelada';

  select coalesce(valor, '[]'::jsonb) into fotos from ajustes where clave = 'fotos_carrusel';
  select coalesce(valor #>> '{}', 'https://elcielotamaulipas.org/fotos/')
    into base from ajustes where clave = 'fotos_base';

  return jsonb_build_object('ok', true, 'politicas', pol, 'experiencias', exp,
                            'aceptaciones', acep, 'pedidas', pedidas,
                            'fotos', coalesce(fotos, '[]'::jsonb),
                            'fotos_base', coalesce(base, 'https://elcielotamaulipas.org/fotos/'));
end $$;

-- ---------------------------------------------------------------------------
-- 5. Permisos
-- ---------------------------------------------------------------------------
do $permisos$
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then return; end if;

  execute 'alter table blog_entradas enable row level security';
  execute 'grant select, insert, update, delete on blog_entradas to authenticated';
  execute 'grant usage, select on sequence blog_entradas_id_seq to authenticated';

  execute 'drop policy if exists ve on blog_entradas';
  execute 'drop policy if exists agrega on blog_entradas';
  execute 'drop policy if exists cambia on blog_entradas';
  execute 'drop policy if exists quita on blog_entradas';
  execute 'drop policy if exists publicas on blog_entradas';

  execute 'create policy ve on blog_entradas for select to authenticated using (puedo(''entrar''))';
  execute 'create policy agrega on blog_entradas for insert to authenticated with check (puedo(''catalogos''))';
  execute 'create policy cambia on blog_entradas for update to authenticated using (puedo(''catalogos'')) with check (puedo(''catalogos''))';
  execute 'create policy quita on blog_entradas for delete to authenticated using (puedo(''borrar''))';

  -- Quien entra a elcielotamaulipas.org/blog no tiene cuenta. Solo puede LEER,
  -- y solo lo que ya está publicado. Los borradores no salen de aquí.
  execute 'grant select on blog_entradas to anon';
  execute 'create policy publicas on blog_entradas for select to anon using (estado = ''publicada'')';

  revoke execute on function blog_vista(text) from public;
  grant  execute on function blog_vista(text) to anon, authenticated;

  revoke execute on function portal_extra(text) from public;
  grant  execute on function portal_extra(text) to anon, authenticated;
end $permisos$;

-- ---------------------------------------------------------------------------
-- 6. El historial vigila el blog
-- ---------------------------------------------------------------------------
do $historial$
begin
  if to_regprocedure('registrar_cambio()') is not null then
    execute 'drop trigger if exists zz_auditoria on blog_entradas';
    execute 'create trigger zz_auditoria after insert or update or delete on blog_entradas
               for each row execute function registrar_cambio()';
  end if;
end $historial$;

comment on table blog_entradas is
  'Las entradas del blog. En borrador solo las ve el equipo; publicadas las lee cualquiera desde elcielotamaulipas.org/blog';
