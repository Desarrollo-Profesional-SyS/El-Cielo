-- =============================================================================
-- INSTALACIÓN COMPLETA · El Cielo Adventures
-- Pegar o subir TODO este archivo en el editor SQL de Supabase y darle Run.
-- Crea las tablas, el motor del embudo y los permisos, en una sola pasada.
-- Si ya habías corrido algo antes, lo limpia primero sin borrar nada tuyo:
-- cualquier tabla previa se renombra con el sufijo _respaldo en vez de perderse.
-- Después de esto falta cargar los datos del Excel, que va en su propio archivo.
-- =============================================================================

-- Paso 0: seguro contra correrlo dos veces -----------------------------------
-- Si el sistema ya está instalado y tiene leads cargados, este script se detiene
-- sin tocar nada. Reinstalar encima mandaría tus datos a una tabla de respaldo.
do $seguro$
declare n bigint;
begin
  if exists (select 1 from pg_tables where schemaname = 'public' and tablename = 'leads') then
    execute 'select count(*) from public.leads' into n;
    if n > 0 then
      raise exception 'YA ESTÁ INSTALADO: la base tiene % leads cargados. No hace falta volver a correr este script. Si de verdad quieres empezar de cero, pídele a Claude el script de reinstalación.', n;
    end if;
  end if;
end $seguro$;

-- Paso 1: dejar la casa limpia -------------------------------------------------
do $limpieza$
declare
  t text;
  -- Las tablas que este sistema crea. Si existe alguna de un intento anterior,
  -- se guarda con otro nombre para no perder nada por accidente.
  tablas text[] := array[
    'plan_dia','rutina_tareas','publicaciones','agenda_actividades','bloqueos',
    'cotizacion_servicios','cotizaciones','servicios','temporadas',
    'gastos_evento','evento_tareas','evento_tareas_catalogo',
    'pagos','inscripciones','eventos','metas',
    'checklist_reserva','gastos_reserva','reservaciones',
    'seguimientos','leads','checklist_catalogo','pasos_embudo','cabanas'];
  sufijo text := to_char(now(), 'YYYYMMDDHH24MI');
  movidas int := 0;
  vaciadas int := 0;
  r record;
  n bigint;
begin
  foreach t in array tablas loop
    if exists (select 1 from pg_tables where schemaname = 'public' and tablename = t) then
      execute format('select count(*) from public.%I', t) into n;

      if n = 0 then
        -- Tabla vacía de un intento anterior: no hay nada que guardar, se quita
        -- para que el nombre quede libre.
        execute format('drop table public.%I cascade', t);
        vaciadas := vaciadas + 1;
      else
        -- Tabla con información: se guarda con otro nombre. Hay que mover además
        -- sus índices y sus secuencias, porque PostgreSQL NO los renombra junto
        -- con la tabla y chocarían al crear la tabla nueva.
        for r in
          select i.relname as nombre
            from pg_class i
            join pg_index x on x.indexrelid = i.oid
            join pg_class c on c.oid = x.indrelid
            join pg_namespace ns on ns.oid = c.relnamespace
           where ns.nspname = 'public' and c.relname = t
        loop
          execute format('alter index public.%I rename to %I',
                         r.nombre, left(r.nombre, 40) || '_respaldo_' || sufijo);
        end loop;

        for r in
          select distinct s.relname as nombre
            from pg_class s
            join pg_depend d on d.objid = s.oid and d.deptype in ('a', 'i')
            join pg_class c on c.oid = d.refobjid
            join pg_namespace ns on ns.oid = s.relnamespace
           where s.relkind = 'S' and ns.nspname = 'public' and c.relname = t
        loop
          execute format('alter sequence public.%I rename to %I',
                         r.nombre, left(r.nombre, 40) || '_respaldo_' || sufijo);
        end loop;

        execute format('alter table public.%I rename to %I', t, t || '_respaldo_' || sufijo);
        movidas := movidas + 1;
      end if;
    end if;
  end loop;

  if movidas > 0 then
    raise notice 'Se guardaron % tablas con información de un intento anterior, con el sufijo _respaldo_%. Puedes borrarlas después si no las necesitas.', movidas, sufijo;
  end if;
  if vaciadas > 0 then
    raise notice 'Se quitaron % tablas vacías que había dejado un intento anterior.', vaciadas;
  end if;
end $limpieza$;

-- Las vistas y funciones sí se reemplazan, no guardan información.
drop view if exists v_metas_trimestre, v_metas, v_plan_cumplimiento, v_calendario, v_ocupacion,
  v_mes, v_semana, v_inscripcion_resumen, v_evento_resumen, v_reserva_resumen, v_historial,
  v_embudo, v_lista_hoy cascade;
drop type if exists periodo_t, fase_evento_t, tipo_servicio_t, cobro_t, momento_t, tipo_pago_t,
  estado_reserva_t, tipo_seguimiento_t, canal_t, origen_t, estado_lead_t, destino_t cascade;

-- =============================================================================
-- El Cielo Adventures · Sistema de leads, embudo, reservaciones y eventos
-- Esquema para PostgreSQL 14+ (probado en 16; pensado para Supabase).
-- Ejecutar una sola vez en una base vacía:  psql "$DATABASE_URL" -f schema.sql
-- Después: cargar los pasos del embudo (migracion/salida/seed_pasos_embudo.sql)
-- y, si aplica, los datos del Excel con cargar_csv.sql.
-- =============================================================================

create extension if not exists pgcrypto;   -- gen_random_uuid()

-- -----------------------------------------------------------------------------
-- Tipos
-- -----------------------------------------------------------------------------
create type destino_t as enum ('San José', 'Gómez Farías', 'Camping', 'Tours', 'Evento', 'Sin definir');
create type estado_lead_t as enum ('activo', 'reservo', 'cancelado', 'archivado');
create type origen_t as enum ('Anuncio Meta', 'Facebook / Instagram', 'Sitio web', 'Google', 'Recomendación', 'Airbnb', 'Otro');
create type canal_t as enum ('whatsapp', 'llamada', 'messenger', 'presencial', 'otro');
create type tipo_seguimiento_t as enum ('envio', 'respuesta', 'nota', 'cambio', 'migracion');
create type estado_reserva_t as enum ('apartada', 'liquidada', 'completada', 'cancelada');
create type tipo_pago_t as enum ('anticipo', 'liquidacion', 'transporte', 'evento', 'otro');
create type momento_t as enum ('antes', 'durante', 'despues');

-- -----------------------------------------------------------------------------
-- Catálogos
-- -----------------------------------------------------------------------------
create table cabanas (
  id            serial primary key,
  nombre        text not null unique,
  ubicacion     destino_t not null,
  capacidad     int,
  precio_base   numeric(10,2),
  activa        boolean not null default true
);

-- El embudo vuelto datos: cada paso sabe qué mensaje lleva, cuánto esperar y a
-- dónde mover al lead según conteste o no. "A|B" = A si va a Gómez Farías, B si
-- va a San José. Se edita desde la aplicación sin tocar código.
create table pasos_embudo (
  codigo                    text primary key,
  nombre                    text not null,
  plantilla                 text,
  dias_espera               int not null default 1 check (dias_espera >= 0),
  dias_habiles              boolean not null default false,
  siguiente_si_contesta     text,
  siguiente_si_no_contesta  text,
  es_final                  boolean not null default false,
  cierra_como               estado_lead_t,
  orden                     int not null default 0,
  activo                    boolean not null default true,
  check (not es_final or cierra_como is not null)
);

create table checklist_catalogo (
  id      serial primary key,
  momento momento_t not null,
  tarea   text not null,
  orden   int not null default 0,
  activo  boolean not null default true
);

-- -----------------------------------------------------------------------------
-- Leads y seguimiento
-- -----------------------------------------------------------------------------
create table leads (
  id               uuid primary key default gen_random_uuid(),
  lada_pais        text not null default '52',
  celular          text not null check (celular ~ '^[0-9]{10}$'),
  nombre           text,
  destino          destino_t not null default 'Sin definir',
  interes_tours    boolean not null default false,
  mes_viaje        text,
  personas         int,
  noches           int,
  monto_cotizado   numeric(10,2),
  origen           origen_t not null default 'Otro',
  paso_actual      text references pasos_embudo (codigo),
  paso_original    text,                       -- código que traía en el Excel
  fecha_paso       date,                       -- último cambio de paso
  proxima_fecha    date,                       -- cuándo toca la siguiente acción
  enviado          boolean not null default false,  -- ¿ya se mandó el mensaje del paso actual?
  estado           estado_lead_t not null default 'activo',
  comentarios      text,
  atiende          text,                       -- quién lo lleva
  referencia_excel text,
  creado_en        timestamptz not null default now(),
  actualizado_en   timestamptz not null default now(),
  unique (lada_pais, celular),
  check (estado <> 'activo' or paso_actual is not null)
);
create index leads_pendientes_idx on leads (proxima_fecha) where estado = 'activo';
create index leads_destino_idx on leads (destino, estado);

create table seguimientos (
  id        bigserial primary key,
  lead_id   uuid not null references leads (id) on delete cascade,
  fecha     timestamptz not null default now(),
  tipo      tipo_seguimiento_t not null default 'nota',
  paso      text references pasos_embudo (codigo),
  contesto  boolean,
  canal     canal_t not null default 'whatsapp',
  nota      text,
  usuario   text
);
create index seguimientos_lead_idx on seguimientos (lead_id, fecha desc);
create index seguimientos_fecha_idx on seguimientos (fecha);

-- -----------------------------------------------------------------------------
-- Reservaciones
-- -----------------------------------------------------------------------------
create table reservaciones (
  id                uuid primary key default gen_random_uuid(),
  lead_id           uuid references leads (id) on delete set null,
  cabana_id         int references cabanas (id),
  nombre            text not null,
  lada_pais         text not null default '52',
  celular           text check (celular ~ '^[0-9]{10}$'),
  personas          int,
  fecha_llegada     date,
  fecha_salida      date,
  fechas_texto      text,        -- solo para lo migrado sin fecha exacta ("19 y 20")
  hora_llegada      text,
  total             numeric(10,2),
  ocupa_transporte  boolean,
  estado_transporte text,
  limpieza_rapida   boolean,
  dias_limpiar      int,
  estado            estado_reserva_t not null default 'apartada',
  comentarios       text,
  referencia_excel  text,
  creado_en         timestamptz not null default now(),
  check (fecha_salida is null or fecha_llegada is null or fecha_salida >= fecha_llegada)
);
create index reservaciones_fechas_idx on reservaciones (cabana_id, fecha_llegada, fecha_salida);

create table gastos_reserva (
  id              bigserial primary key,
  reservacion_id  uuid not null references reservaciones (id) on delete cascade,
  concepto        text not null,
  monto           numeric(10,2) not null check (monto >= 0),
  fecha           date not null default current_date
);

create table checklist_reserva (
  reservacion_id  uuid not null references reservaciones (id) on delete cascade,
  catalogo_id     int not null references checklist_catalogo (id),
  hecho           boolean not null default false,
  hecho_en        timestamptz,
  hecho_por       text,
  primary key (reservacion_id, catalogo_id)
);

-- -----------------------------------------------------------------------------
-- Eventos
-- -----------------------------------------------------------------------------
create table eventos (
  id                        serial primary key,
  nombre                    text not null unique,
  fecha                     date,
  mes                       text,
  lugar                     destino_t not null default 'San José',
  fecha_publicacion         date,
  incluye                   text,
  costo                     numeric(10,2),
  precio_publico            numeric(10,2),
  cupo                      int,
  respuesta_predeterminada  text,
  notas                     text,
  estado                    text not null default 'planeado'
                            check (estado in ('idea', 'planeado', 'publicado', 'realizado', 'cancelado'))
);

create table inscripciones (
  id                bigserial primary key,
  evento_id         int not null references eventos (id) on delete cascade,
  lead_id           uuid references leads (id) on delete set null,
  nombre            text not null,
  lada_pais         text not null default '52',
  celular           text check (celular ~ '^[0-9]{10}$'),
  precio            numeric(10,2) not null default 0,   -- lo que debe pagar en total
  fecha_inscripcion date not null default current_date,
  alojamiento       text,
  paga_alojamiento  boolean,
  monto_alojamiento numeric(10,2),
  cuenta            text,                               -- a qué cuenta pagó
  comentarios       text,
  referencia_excel  text
);

-- -----------------------------------------------------------------------------
-- Pagos (de reservaciones o de inscripciones a eventos)
-- -----------------------------------------------------------------------------
create table pagos (
  id              bigserial primary key,
  reservacion_id  uuid references reservaciones (id) on delete cascade,
  inscripcion_id  bigint references inscripciones (id) on delete cascade,
  fecha           date not null default current_date,
  monto           numeric(10,2) not null check (monto > 0),
  tipo            tipo_pago_t not null default 'anticipo',
  metodo          text,
  cuenta          text,
  nota            text,
  check ((reservacion_id is null) <> (inscripcion_id is null))
);
create index pagos_reserva_idx on pagos (reservacion_id);
create index pagos_inscripcion_idx on pagos (inscripcion_id);

-- -----------------------------------------------------------------------------
-- Metas SMART (hoja "Hoja 7")
-- -----------------------------------------------------------------------------
create type periodo_t as enum ('mes', 'trimestre');

-- Una meta cubre un mes o un trimestre completo. 'desde' es el primer día del
-- periodo (para un trimestre: enero, abril, julio u octubre).
create table metas (
  id          serial primary key,
  objetivo    text not null,
  indicador   text not null check (indicador in ('reservas', 'resenas', 'eventos', 'leads', 'ingresos')),
  periodo     periodo_t not null default 'mes',
  desde       date not null,
  valor_meta  numeric not null check (valor_meta > 0),
  avance_manual numeric not null default 0,   -- solo para indicadores que no se calculan (reseñas)
  unique (indicador, periodo, desde),
  check (extract(day from desde) = 1),
  check (periodo = 'mes' or extract(month from desde) in (1, 4, 7, 10))
);

-- =============================================================================
-- Funciones: el motor del embudo
-- =============================================================================

-- Suma días naturales o hábiles (lunes a viernes).
create or replace function sumar_dias(p_desde date, p_dias int, p_habiles boolean)
returns date language plpgsql immutable as $$
declare d date := p_desde; n int := 0;
begin
  if not p_habiles then
    return p_desde + p_dias;
  end if;
  while n < p_dias loop
    d := d + 1;
    if extract(isodow from d) < 6 then n := n + 1; end if;
  end loop;
  return d;
end $$;

-- Deja un celular en 10 dígitos y devuelve (lada, número). Acepta +52, 521, espacios, guiones.
create or replace function normalizar_celular(p_texto text, out lada_pais text, out celular text)
language plpgsql immutable as $$
declare d text := regexp_replace(coalesce(p_texto, ''), '\D', '', 'g');
begin
  if length(d) = 13 and left(d, 3) = '521' then lada_pais := '52'; celular := substr(d, 4);
  elsif length(d) = 12 and left(d, 2) = '52' then lada_pais := '52'; celular := substr(d, 3);
  elsif length(d) = 11 and left(d, 1) = '1' then lada_pais := '1'; celular := substr(d, 2);
  elsif length(d) = 10 then lada_pais := '52'; celular := d;
  else raise exception 'Celular no válido: %', p_texto using errcode = 'check_violation';
  end if;
end $$;

-- Resuelve la regla "A|B" según el destino del lead.
create or replace function resolver_paso(p_codigo text, p_destino destino_t)
returns text language sql immutable as $$
  select case
    when p_codigo is null then null
    when position('|' in p_codigo) = 0 then p_codigo
    when p_destino = 'San José' then split_part(p_codigo, '|', 2)
    else split_part(p_codigo, '|', 1)
  end
$$;

create or replace function siguiente_paso(p_actual text, p_contesto boolean, p_destino destino_t)
returns text language sql stable as $$
  select resolver_paso(case when p_contesto then siguiente_si_contesta else siguiente_si_no_contesta end, p_destino)
  from pasos_embudo where codigo = p_actual
$$;

-- Registra un lead nuevo en el paso 1 para atenderse hoy. Si el celular ya
-- existe: lo reactiva si estaba archivado o cancelado; si está activo o ya
-- reservó, solo anota que volvió a escribir.
create or replace function registrar_lead(
  p_celular text, p_destino destino_t default 'Sin definir', p_nombre text default null,
  p_origen origen_t default 'Otro', p_personas int default null, p_noches int default null,
  p_mes text default null, p_comentarios text default null, p_usuario text default null)
returns leads language plpgsql as $$
declare tel record; l leads;
begin
  tel := normalizar_celular(p_celular);
  select * into l from leads where lada_pais = tel.lada_pais and celular = tel.celular for update;
  if not found then
    insert into leads (lada_pais, celular, nombre, destino, origen, personas, noches, mes_viaje, comentarios,
                       paso_actual, fecha_paso, proxima_fecha, enviado, estado, atiende)
    values (tel.lada_pais, tel.celular, p_nombre, p_destino, p_origen, p_personas, p_noches, p_mes, p_comentarios,
            '1', current_date, current_date, false, 'activo', p_usuario)
    returning * into l;
    insert into seguimientos (lead_id, tipo, paso, nota, usuario) values (l.id, 'cambio', '1', 'Lead registrado', p_usuario);
    return l;
  end if;
  if l.estado in ('archivado', 'cancelado') then
    update leads set estado = 'activo', paso_actual = '1', fecha_paso = current_date, proxima_fecha = current_date,
      enviado = false, destino = case when p_destino = 'Sin definir' then destino else p_destino end,
      nombre = coalesce(p_nombre, nombre), personas = coalesce(p_personas, personas),
      noches = coalesce(p_noches, noches), mes_viaje = coalesce(p_mes, mes_viaje),
      comentarios = concat_ws(' / ', comentarios, p_comentarios), actualizado_en = now()
    where id = l.id returning * into l;
    insert into seguimientos (lead_id, tipo, paso, nota, usuario) values (l.id, 'cambio', '1', 'Lead reactivado', p_usuario);
  else
    insert into seguimientos (lead_id, tipo, nota, usuario) values (l.id, 'nota', coalesce(p_comentarios, 'Volvió a escribir'), p_usuario);
  end if;
  return l;
end $$;

-- Acción principal del día a día.
--   avanzar_lead(id)          -> "ya mandé el mensaje del paso actual": programa la siguiente revisión.
--   avanzar_lead(id, true)    -> contestó: pasa al siguiente paso y se le envía ese mensaje ahora.
--   avanzar_lead(id, false)   -> no contestó: pasa al paso de recuperación y se envía ahora.
create or replace function avanzar_lead(p_lead uuid, p_contesto boolean default null,
                                        p_nota text default null, p_usuario text default null)
returns leads language plpgsql as $$
declare l leads; p pasos_embudo; sig text; sp pasos_embudo;
begin
  select * into l from leads where id = p_lead for update;
  if not found then raise exception 'El lead % no existe', p_lead; end if;
  if l.estado <> 'activo' then raise exception 'El lead no está activo (estado: %)', l.estado; end if;
  select * into p from pasos_embudo where codigo = l.paso_actual;

  if p_contesto is null then
    insert into seguimientos (lead_id, tipo, paso, nota, usuario) values (l.id, 'envio', l.paso_actual, p_nota, p_usuario);
    update leads set enviado = true, fecha_paso = current_date,
      proxima_fecha = sumar_dias(current_date, p.dias_espera, p.dias_habiles), actualizado_en = now()
    where id = l.id returning * into l;
    return l;
  end if;

  insert into seguimientos (lead_id, tipo, paso, contesto, nota, usuario)
  values (l.id, 'respuesta', l.paso_actual, p_contesto, p_nota, p_usuario);
  sig := siguiente_paso(l.paso_actual, p_contesto, l.destino);
  if sig is null then
    raise exception 'El paso % no define a dónde ir cuando contesto=%', l.paso_actual, p_contesto;
  end if;
  select * into sp from pasos_embudo where codigo = sig;
  if not found then raise exception 'El paso siguiente % no existe', sig; end if;

  if sp.es_final then
    update leads set paso_actual = sig, fecha_paso = current_date, proxima_fecha = null, enviado = true,
      estado = sp.cierra_como, actualizado_en = now()
    where id = l.id returning * into l;
    insert into seguimientos (lead_id, tipo, paso, nota, usuario)
    values (l.id, 'cambio', sig, 'Cerrado como ' || sp.cierra_como, p_usuario);
  else
    update leads set paso_actual = sig, fecha_paso = current_date, enviado = true,
      proxima_fecha = sumar_dias(current_date, sp.dias_espera, sp.dias_habiles), actualizado_en = now()
    where id = l.id returning * into l;
    insert into seguimientos (lead_id, tipo, paso, usuario) values (l.id, 'envio', sig, p_usuario);
  end if;
  return l;
end $$;

-- Mover a mano a cualquier paso (reactivar, saltar, corregir).
create or replace function mover_lead(p_lead uuid, p_codigo text, p_nota text default null, p_usuario text default null)
returns leads language plpgsql as $$
declare l leads; sp pasos_embudo;
begin
  select * into sp from pasos_embudo where codigo = p_codigo;
  if not found then raise exception 'El paso % no existe', p_codigo; end if;
  update leads set paso_actual = p_codigo, fecha_paso = current_date, enviado = false,
    proxima_fecha = case when sp.es_final then null else current_date end,
    estado = case when sp.es_final then sp.cierra_como else 'activo' end, actualizado_en = now()
  where id = p_lead returning * into l;
  if not found then raise exception 'El lead % no existe', p_lead; end if;
  insert into seguimientos (lead_id, tipo, paso, nota, usuario)
  values (l.id, 'cambio', p_codigo, coalesce(p_nota, 'Movido a mano al paso ' || p_codigo), p_usuario);
  return l;
end $$;

-- Cerrar un lead sin pasar por el embudo (cancelado o archivado).
create or replace function cerrar_lead(p_lead uuid, p_estado estado_lead_t, p_nota text default null, p_usuario text default null)
returns leads language plpgsql as $$
declare l leads;
begin
  if p_estado = 'activo' then raise exception 'Para reactivar usa mover_lead'; end if;
  update leads set estado = p_estado, proxima_fecha = null, actualizado_en = now()
  where id = p_lead returning * into l;
  if not found then raise exception 'El lead % no existe', p_lead; end if;
  insert into seguimientos (lead_id, tipo, paso, nota, usuario)
  values (l.id, 'cambio', l.paso_actual, coalesce(p_nota, 'Cerrado como ' || p_estado), p_usuario);
  return l;
end $$;

-- ¿Está libre la cabaña en ese rango? La salida de uno y la llegada de otro
-- pueden ser el mismo día (limpieza rápida).
create or replace function cabana_disponible(p_cabana int, p_llegada date, p_salida date, p_excluir uuid default null)
returns boolean language sql stable as $$
  select not exists (
    select 1 from reservaciones r
    where r.cabana_id = p_cabana and r.estado <> 'cancelada'
      and r.fecha_llegada is not null and r.fecha_salida is not null
      and (p_excluir is null or r.id <> p_excluir)
      and daterange(r.fecha_llegada, r.fecha_salida, '[)') && daterange(p_llegada, p_salida, '[)')
  )
$$;

create or replace function reservaciones_sin_traslape() returns trigger language plpgsql as $$
begin
  if current_setting('app.migracion', true) = 'on' then return new; end if;
  if new.cabana_id is null or new.fecha_llegada is null or new.fecha_salida is null or new.estado = 'cancelada' then
    return new;
  end if;
  if not cabana_disponible(new.cabana_id, new.fecha_llegada, new.fecha_salida, new.id) then
    raise exception 'La cabaña ya está reservada entre % y %', new.fecha_llegada, new.fecha_salida
      using errcode = 'exclusion_violation';
  end if;
  return new;
end $$;
create trigger reservaciones_sin_traslape before insert or update on reservaciones
  for each row execute function reservaciones_sin_traslape();

-- Al crear una reservación se le cuelga el checklist de estancia completo.
create or replace function reservaciones_checklist() returns trigger language plpgsql as $$
begin
  insert into checklist_reserva (reservacion_id, catalogo_id)
  select new.id, c.id from checklist_catalogo c where c.activo;
  return new;
end $$;
create trigger reservaciones_checklist after insert on reservaciones
  for each row execute function reservaciones_checklist();

-- Convierte un lead en reservación: crea la reserva, registra el anticipo y
-- cierra el lead como "reservó" (queda en el paso de instrucciones).
create or replace function convertir_lead_en_reserva(
  p_lead uuid, p_cabana int, p_llegada date, p_salida date, p_total numeric,
  p_anticipo numeric default null, p_personas int default null, p_usuario text default null)
returns reservaciones language plpgsql as $$
declare l leads; r reservaciones;
begin
  select * into l from leads where id = p_lead for update;
  if not found then raise exception 'El lead % no existe', p_lead; end if;
  insert into reservaciones (lead_id, cabana_id, nombre, lada_pais, celular, personas, fecha_llegada, fecha_salida, total, estado)
  values (l.id, p_cabana, coalesce(l.nombre, l.celular), l.lada_pais, l.celular, coalesce(p_personas, l.personas),
          p_llegada, p_salida, p_total,
          (case when p_anticipo >= p_total then 'liquidada' else 'apartada' end)::estado_reserva_t)
  returning * into r;
  if p_anticipo > 0 then
    insert into pagos (reservacion_id, monto, tipo, nota) values (r.id, p_anticipo, 'anticipo', 'Registrado al reservar');
  end if;
  update leads set estado = 'reservo', paso_actual = '9', fecha_paso = current_date, proxima_fecha = null,
    enviado = false, monto_cotizado = coalesce(monto_cotizado, p_total), actualizado_en = now()
  where id = l.id;
  insert into seguimientos (lead_id, tipo, paso, nota, usuario)
  values (l.id, 'cambio', '9', 'Reservó: ' || p_llegada || ' al ' || p_salida, p_usuario);
  return r;
end $$;

-- Registra un pago y actualiza el estado de la reservación si quedó liquidada.
create or replace function registrar_pago_reserva(p_reserva uuid, p_monto numeric, p_tipo tipo_pago_t default 'liquidacion',
                                                  p_metodo text default null, p_cuenta text default null, p_nota text default null)
returns pagos language plpgsql as $$
declare pg pagos; pagado numeric; total numeric;
begin
  insert into pagos (reservacion_id, monto, tipo, metodo, cuenta, nota)
  values (p_reserva, p_monto, p_tipo, p_metodo, p_cuenta, p_nota) returning * into pg;
  select coalesce(sum(monto), 0) into pagado from pagos where reservacion_id = p_reserva and tipo in ('anticipo', 'liquidacion');
  select r.total into total from reservaciones r where r.id = p_reserva;
  if total is not null and pagado >= total then
    update reservaciones set estado = 'liquidada' where id = p_reserva and estado = 'apartada';
  end if;
  return pg;
end $$;

-- =============================================================================
-- Vistas: lo que ven las pantallas
-- =============================================================================

-- Lista de hoy: a quién le toca mensaje, con qué plantilla y a dónde iría.
create view v_lista_hoy as
select l.id, l.nombre, l.lada_pais, l.celular, l.destino, l.interes_tours, l.personas, l.noches, l.mes_viaje,
       l.monto_cotizado, l.origen, l.paso_actual, p.nombre as paso_nombre, p.plantilla, l.enviado,
       l.fecha_paso, l.proxima_fecha, current_date - l.proxima_fecha as dias_retraso,
       resolver_paso(p.siguiente_si_contesta, l.destino) as si_contesta,
       resolver_paso(p.siguiente_si_no_contesta, l.destino) as si_no_contesta,
       l.comentarios, l.atiende
from leads l
join pasos_embudo p on p.codigo = l.paso_actual
where l.estado = 'activo' and l.proxima_fecha <= current_date
order by l.proxima_fecha, p.orden;

-- Cuántos leads hay en cada paso.
create view v_embudo as
select p.codigo, p.nombre, p.orden,
       count(l.id) filter (where l.estado = 'activo') as activos,
       count(l.id) as historico
from pasos_embudo p
left join leads l on l.paso_actual = p.codigo
where p.activo
group by p.codigo, p.nombre, p.orden
order by p.orden;

-- Historial completo de un lead.
create view v_historial as
select s.lead_id, s.fecha, s.tipo, s.paso, p.nombre as paso_nombre, s.contesto, s.canal, s.nota, s.usuario
from seguimientos s left join pasos_embudo p on p.codigo = s.paso
order by s.fecha desc;

-- Reservación con pagos, gastos, ganancia y checklist pendiente.
create view v_reserva_resumen as
select r.*, c.nombre as cabana, c.ubicacion,
       coalesce(pg.pagado, 0) as pagado,
       coalesce(r.total, 0) - coalesce(pg.pagado, 0) as saldo,
       coalesce(g.gastos, 0) as gastos,
       coalesce(r.total, 0) - coalesce(g.gastos, 0) as ganancia,
       coalesce(ch.pendientes, 0) as checklist_pendiente
from reservaciones r
left join cabanas c on c.id = r.cabana_id
left join (select reservacion_id, sum(monto) as pagado from pagos where tipo in ('anticipo', 'liquidacion') group by 1) pg
       on pg.reservacion_id = r.id
left join (select reservacion_id, sum(monto) as gastos from gastos_reserva group by 1) g on g.reservacion_id = r.id
left join (select reservacion_id, count(*) filter (where not hecho) as pendientes from checklist_reserva group by 1) ch
       on ch.reservacion_id = r.id;

-- Inscripción a evento con lo pagado y el saldo.
create view v_inscripcion_resumen as
select i.*, e.nombre as evento, e.fecha as fecha_evento,
       coalesce(pg.pagado, 0) as pagado, i.precio - coalesce(pg.pagado, 0) as saldo,
       case when coalesce(pg.pagado, 0) >= i.precio then 'pagado'
            when coalesce(pg.pagado, 0) > 0 then 'anticipo' else 'pendiente' end as estado_pago
from inscripciones i
join eventos e on e.id = i.evento_id
left join (select inscripcion_id, sum(monto) as pagado from pagos group by 1) pg on pg.inscripcion_id = i.id;

-- Métricas por semana: reemplaza la hoja "Feedback Diario de Leads".
create view v_semana as
with semanas as (
  select distinct date_trunc('week', x)::date as semana from (
    select creado_en as x from leads
    union all select fecha from seguimientos
    union all select creado_en from reservaciones
  ) t
)
select s.semana,
  (select count(*) from leads l where date_trunc('week', l.creado_en)::date = s.semana) as leads_nuevos,
  (select count(*) from seguimientos g where g.tipo = 'envio' and date_trunc('week', g.fecha)::date = s.semana) as mensajes_enviados,
  (select count(distinct g.lead_id) from seguimientos g
     where g.tipo = 'envio' and g.paso in ('5', '6') and date_trunc('week', g.fecha)::date = s.semana) as cotizaciones_enviadas,
  (select count(*) from seguimientos g where g.tipo = 'respuesta' and g.contesto and date_trunc('week', g.fecha)::date = s.semana) as respuestas,
  (select count(*) from reservaciones r where r.estado <> 'cancelada' and date_trunc('week', r.creado_en)::date = s.semana) as reservas,
  (select coalesce(sum(r.total), 0) from reservaciones r where r.estado <> 'cancelada' and date_trunc('week', r.creado_en)::date = s.semana) as monto_reservado
from semanas s
order by s.semana desc;

-- Ingresos y ganancia por mes de llegada, contra la meta de reservas.
create view v_mes as
select date_trunc('month', r.fecha_llegada)::date as mes,
       count(*) as reservas,
       sum(r.total) as ingresos,
       sum(r.gastos) as gastos,
       sum(r.ganancia) as ganancia,
       max(m.valor_meta) as meta_reservas
from v_reserva_resumen r
left join metas m on m.indicador = 'reservas' and m.periodo = 'mes' and m.desde = date_trunc('month', r.fecha_llegada)::date
where r.estado <> 'cancelada' and r.fecha_llegada is not null
group by 1
order by 1 desc;

-- Ocupación: para pintar el calendario.
create view v_ocupacion as
select r.id, r.cabana_id, c.nombre as cabana, r.nombre as huesped, r.fecha_llegada, r.fecha_salida, r.estado, r.personas
from reservaciones r join cabanas c on c.id = r.cabana_id
where r.estado <> 'cancelada' and r.fecha_llegada is not null
order by r.fecha_llegada;

-- =============================================================================
-- Datos fijos
-- =============================================================================
insert into cabanas (nombre, ubicacion, capacidad, precio_base) values
  ('Cabaña San José', 'San José', 6, 8299),
  ('Cabaña Alpina Gómez Farías', 'Gómez Farías', 4, 2500)
on conflict (nombre) do nothing;

insert into checklist_catalogo (momento, tarea, orden) values
  ('antes',   'Enviar mensaje de bienvenida: agradecer, detalles de check-in, políticas, servicios y actividades', 1),
  ('antes',   'Preparar la cabaña: limpieza profunda, mobiliario, electrodomésticos, sábanas, toallas y productos de higiene', 2),
  ('antes',   'Confirmar servicios adicionales: transporte, tours y actividades que pidió el huésped', 3),
  ('antes',   'Enviar recordatorio de llegada: hora de check-in, políticas y servicios', 4),
  ('durante', 'Verificar check-in: identificación, datos y pago completo', 5),
  ('durante', 'Recibir al huésped: bienvenida, normas y servicios disponibles', 6),
  ('durante', 'Mensaje de cortesía el primer día para verificar que todo esté bien', 7),
  ('durante', 'Atender necesidades y solicitudes del huésped durante la estancia', 8),
  ('despues', 'Mensaje de agradecimiento y solicitud de reseña en Google', 9),
  ('despues', 'Revisar la cabaña después del check-out: faltantes, daños, reabastecer', 10),
  ('despues', 'Registrar el feedback recibido para mejorar el servicio', 11),
  ('despues', 'Limpiar la cabaña para la próxima renta', 12);

-- =============================================================================
-- Proceso de un evento: tareas por fase con fecha límite y responsable,
-- gastos y resumen financiero. Cada evento nace con el proceso completo.
-- =============================================================================
create type fase_evento_t as enum ('planeacion', 'difusion', 'inscripciones', 'logistica', 'evento', 'cierre');

create table evento_tareas_catalogo (
  id          serial primary key,
  fase        fase_evento_t not null,
  tarea       text not null,
  dias_antes  int not null default 0,     -- negativo = días después del evento
  responsable text,
  orden       int not null default 0,
  activo      boolean not null default true
);

create table evento_tareas (
  id            bigserial primary key,
  evento_id     int not null references eventos (id) on delete cascade,
  fase          fase_evento_t not null,
  tarea         text not null,
  dias_antes    int not null default 0,
  fecha_limite  date,
  responsable   text,
  hecho         boolean not null default false,
  hecho_en      timestamptz,
  hecho_por     text,
  orden         int not null default 0
);
create index evento_tareas_evento_idx on evento_tareas (evento_id, hecho, fecha_limite);

create table gastos_evento (
  id         bigserial primary key,
  evento_id  int not null references eventos (id) on delete cascade,
  concepto   text not null,
  monto      numeric(10,2) not null check (monto >= 0),
  fecha      date not null default current_date
);

-- Al crear un evento se le cuelga el proceso completo con fechas límite.
create or replace function eventos_proceso() returns trigger language plpgsql as $$
begin
  insert into evento_tareas (evento_id, fase, tarea, dias_antes, fecha_limite, responsable, orden)
  select new.id, c.fase, c.tarea, c.dias_antes, new.fecha - c.dias_antes, c.responsable, c.orden
  from evento_tareas_catalogo c where c.activo;
  return new;
end $$;
create trigger eventos_proceso after insert on eventos for each row execute function eventos_proceso();

-- Si cambia la fecha del evento, se recorren las fechas límite de lo pendiente.
create or replace function eventos_recalcular_limites() returns trigger language plpgsql as $$
begin
  if new.fecha is distinct from old.fecha then
    update evento_tareas set fecha_limite = new.fecha - dias_antes where evento_id = new.id and not hecho;
  end if;
  return new;
end $$;
create trigger eventos_recalcular_limites after update of fecha on eventos
  for each row execute function eventos_recalcular_limites();

create or replace function registrar_pago_inscripcion(p_inscripcion bigint, p_monto numeric, p_metodo text default null,
                                                      p_cuenta text default null, p_nota text default null)
returns pagos language sql as $$
  insert into pagos (inscripcion_id, monto, tipo, metodo, cuenta, nota)
  values (p_inscripcion, p_monto, 'evento', p_metodo, p_cuenta, p_nota) returning *;
$$;

-- Evento con inscritos, cobrado, gastos, ganancia y tareas pendientes o vencidas.
create view v_evento_resumen as
select e.*,
       coalesce(i.inscritos, 0) as inscritos,
       coalesce(i.esperado, 0) as esperado,
       coalesce(pg.cobrado, 0) as cobrado,
       coalesce(g.gastos, 0) + coalesce(e.costo, 0) * coalesce(i.inscritos, 0) as gastos,
       coalesce(pg.cobrado, 0) - (coalesce(g.gastos, 0) + coalesce(e.costo, 0) * coalesce(i.inscritos, 0)) as ganancia,
       coalesce(t.pendientes, 0) as tareas_pendientes,
       coalesce(t.vencidas, 0) as tareas_vencidas
from eventos e
left join (select evento_id, count(*) as inscritos, sum(precio) as esperado from inscripciones group by 1) i on i.evento_id = e.id
left join (select ins.evento_id, sum(p.monto) as cobrado from pagos p join inscripciones ins on ins.id = p.inscripcion_id group by 1) pg
       on pg.evento_id = e.id
left join (select evento_id, sum(monto) as gastos from gastos_evento group by 1) g on g.evento_id = e.id
left join (select evento_id, count(*) filter (where not hecho) as pendientes,
                  count(*) filter (where not hecho and fecha_limite < current_date) as vencidas
           from evento_tareas group by 1) t on t.evento_id = e.id;

insert into evento_tareas_catalogo (fase, tarea, dias_antes, responsable, orden) values
  ('planeacion',    'Definir fecha, lugar y cupo', 30, 'Dirección', 1),
  ('planeacion',    'Definir precio, costo por persona y punto de equilibrio', 30, 'Dirección', 2),
  ('planeacion',    'Confirmar guía o instructor', 28, 'Dirección', 3),
  ('planeacion',    'Confirmar transporte 4x4', 25, 'Transporte', 4),
  ('planeacion',    'Tramitar permisos (acampar, acceso a la reserva)', 25, 'Operación', 5),
  ('planeacion',    'Armar itinerario, plan de pagos y política de no reembolso', 24, 'Ventas', 6),
  ('difusion',      'Diseñar imagen y texto del evento', 21, 'Marketing', 7),
  ('difusion',      'Preparar la respuesta predeterminada de WhatsApp', 21, 'Ventas', 8),
  ('difusion',      'Publicar en Facebook e Instagram', 20, 'Marketing', 9),
  ('difusion',      'Compartir en la comunidad de WhatsApp', 20, 'Ventas', 10),
  ('difusion',      'Lanzar anuncio en Meta', 18, 'Marketing', 11),
  ('inscripciones', 'Registrar inscritos y cobrar anticipo', 14, 'Ventas', 12),
  ('inscripciones', 'Cobrar liquidación a todos (dos semanas antes)', 14, 'Ventas', 13),
  ('inscripciones', 'Confirmar alojamiento de cada inscrito', 10, 'Ventas', 14),
  ('inscripciones', 'Cerrar la lista final de asistentes', 7, 'Ventas', 15),
  ('logistica',     'Comprar comida, snacks y utensilios', 3, 'Operación', 16),
  ('logistica',     'Preparar el material del taller', 3, 'Operación', 17),
  ('logistica',     'Resolver baños, fogata y bolsas de basura', 2, 'Operación', 18),
  ('logistica',     'Enviar instrucciones a los inscritos: hora, punto de salida, qué llevar', 2, 'Ventas', 19),
  ('evento',        'Pasar lista y cobrar pendientes', 0, 'Ventas', 20),
  ('evento',        'Tomar fotos y video', 0, 'Marketing', 21),
  ('cierre',        'Limpiar el lugar', -1, 'Operación', 22),
  ('cierre',        'Pedir reseñas a los asistentes', -1, 'Ventas', 23),
  ('cierre',        'Publicar fotos y agradecer', -2, 'Marketing', 24),
  ('cierre',        'Cerrar cuentas: ingresos, gastos y ganancia', -3, 'Dirección', 25),
  ('cierre',        'Anotar aprendizajes para el próximo evento', -3, 'Dirección', 26);

-- =============================================================================
-- Cotizador: catálogo de tarifas, temporadas y servicios
-- =============================================================================
alter table cabanas add column if not exists personas_incluidas int not null default 2;
alter table cabanas add column if not exists extra_persona numeric(10,2) not null default 0;
alter table cabanas add column if not exists capacidad int;

create table temporadas (
  id     serial primary key,
  nombre text not null,
  desde  text not null check (desde ~ '^\d{2}-\d{2}$'),   -- MM-DD
  hasta  text not null check (hasta ~ '^\d{2}-\d{2}$'),   -- puede cruzar el año (12-15 a 01-06)
  factor numeric(4,2) not null default 1 check (factor > 0),
  activa boolean not null default true
);

create type tipo_servicio_t as enum ('transporte', 'actividad');
create type cobro_t as enum ('viaje', 'persona', 'grupo');

create table servicios (
  id     serial primary key,
  tipo   tipo_servicio_t not null,
  nombre text not null,
  precio numeric(10,2) not null default 0 check (precio >= 0),
  cobro  cobro_t not null default 'persona',
  activo boolean not null default true
);

create table cotizaciones (
  id         bigserial primary key,
  lead_id    uuid references leads (id) on delete set null,
  cabana_id  int references cabanas (id),
  llegada    date not null,
  salida     date not null check (salida > llegada),
  personas   int not null check (personas > 0),
  descuento  numeric(5,2) not null default 0,
  total      numeric(10,2) not null,
  anticipo   numeric(10,2) not null,
  mensaje    text,
  creada_en  timestamptz not null default now(),
  creada_por text
);

create table cotizacion_servicios (
  cotizacion_id bigint not null references cotizaciones (id) on delete cascade,
  servicio_id   int not null references servicios (id),
  monto         numeric(10,2) not null,
  primary key (cotizacion_id, servicio_id)
);

-- Factor de temporada para una fecha (1 si no cae en ninguna).
create or replace function factor_temporada(p_fecha date)
returns numeric language sql stable as $$
  select coalesce(max(t.factor), 1) from temporadas t
  where t.activa and (
    case when t.desde <= t.hasta
      then to_char(p_fecha, 'MM-DD') between t.desde and t.hasta
      else to_char(p_fecha, 'MM-DD') >= t.desde or to_char(p_fecha, 'MM-DD') <= t.hasta
    end)
$$;

-- Hospedaje de una estancia: noches, personas extra y temporada de la llegada.
create or replace function cotizar_hospedaje(p_cabana int, p_llegada date, p_salida date, p_personas int)
returns numeric language sql stable as $$
  select round((c.precio_base * (p_salida - p_llegada)
    + greatest(0, p_personas - c.personas_incluidas) * c.extra_persona * (p_salida - p_llegada))
    * factor_temporada(p_llegada))
  from cabanas c where c.id = p_cabana
$$;

-- =============================================================================
-- Calendario: bloqueos, actividades agendadas y publicaciones
-- =============================================================================
create table bloqueos (
  id        bigserial primary key,
  cabana_id int not null references cabanas (id) on delete cascade,
  desde     date not null,
  hasta     date not null check (hasta > desde),
  motivo    text not null default 'Mantenimiento',
  nota      text,
  creado_en timestamptz not null default now()
);
create index bloqueos_idx on bloqueos (cabana_id, desde, hasta);

alter table reservaciones add column if not exists origen text not null default 'Embudo';

create table agenda_actividades (
  id          bigserial primary key,
  fecha       date not null,
  hora        time,
  servicio_id int references servicios (id),
  nombre      text not null,
  personas    int not null default 1 check (personas > 0),
  para        text,
  lead_id     uuid references leads (id) on delete set null,
  nota        text
);
create index agenda_fecha_idx on agenda_actividades (fecha);

create table publicaciones (
  id        bigserial primary key,
  fecha     date not null,
  tipo      text not null default 'Post' check (tipo in ('Post', 'Reel', 'Historia', 'Mensaje')),
  tema      text not null,
  canal     text not null default 'Facebook / Instagram',
  evento_id int references eventos (id) on delete set null,
  estado    text not null default 'pendiente' check (estado in ('pendiente', 'publicada')),
  liga      text,
  unique (fecha, tema)
);
create index publicaciones_fecha_idx on publicaciones (fecha, estado);

-- Disponibilidad: ahora también respeta los bloqueos de mantenimiento.
create or replace function cabana_disponible(p_cabana int, p_llegada date, p_salida date, p_excluir uuid default null)
returns boolean language sql stable as $$
  select not exists (
    select 1 from reservaciones r
    where r.cabana_id = p_cabana and r.estado <> 'cancelada'
      and r.fecha_llegada is not null and r.fecha_salida is not null
      and (p_excluir is null or r.id <> p_excluir)
      and daterange(r.fecha_llegada, r.fecha_salida, '[)') && daterange(p_llegada, p_salida, '[)')
  ) and not exists (
    select 1 from bloqueos b
    where b.cabana_id = p_cabana
      and daterange(b.desde, b.hasta, '[)') && daterange(p_llegada, p_salida, '[)')
  )
$$;

-- Qué hay cada día: alimenta el calendario del equipo y el del sitio.
create view v_calendario as
select r.fecha_llegada as desde, r.fecha_salida as hasta, 'reserva'::text as tipo, r.cabana_id,
       coalesce(r.nombre, '') || ' · ' || r.origen as titulo, r.id::text as ref
from reservaciones r where r.estado <> 'cancelada' and r.fecha_llegada is not null and r.fecha_salida is not null
union all
select b.desde, b.hasta, 'bloqueo', b.cabana_id, b.motivo, b.id::text from bloqueos b
union all
select e.fecha, e.fecha + 1, 'evento', null, e.nombre, e.id::text from eventos e where e.estado <> 'cancelado' and e.fecha is not null
union all
select a.fecha, a.fecha + 1, 'actividad', null, coalesce(to_char(a.hora, 'HH24:MI') || ' ', '') || a.nombre, a.id::text from agenda_actividades a
union all
select p.fecha, p.fecha + 1, 'publicacion', null, p.tipo || ': ' || p.tema, p.id::text from publicaciones p;

-- Disponibilidad por cabaña y día, para publicar en el sitio (sin nombres ni montos).
create or replace function disponibilidad(p_desde date, p_hasta date)
returns table (dia date, cabana_id int, cabana text, libre boolean) language sql stable as $$
  select d::date, c.id, c.nombre, cabana_disponible(c.id, d::date, d::date + 1)
  from generate_series(p_desde, p_hasta, interval '1 day') d
  cross join cabanas c where c.activa
$$;

-- =============================================================================
-- Plan de trabajo diario: rutina, bitácora y evidencia
-- =============================================================================
create table rutina_tareas (
  id      serial primary key,
  tarea   text not null,
  dia     int check (dia between 0 and 6),   -- null = todos los días; 0 domingo … 6 sábado
  orden   int not null default 0,
  activa  boolean not null default true
);

create table plan_dia (
  fecha            date not null,
  clave            text not null,            -- r-<rutina_id> | p-<publicacion_id> | e-<evento_tarea_id>
  hecho            boolean not null default false,
  hecho_en         timestamptz,
  hecho_por        text,
  evidencia_texto  text,
  evidencia_url    text,
  primary key (fecha, clave)
);

-- Lo que toca hoy: rutina del día, publicaciones programadas y tareas de eventos
-- que vencen o vienen vencidas, con su marca y evidencia si ya se hizo.
create or replace function plan_del_dia(p_fecha date)
returns table (clave text, grupo text, tarea text, responsable text, limite date,
               hecho boolean, hecho_en timestamptz, hecho_por text, evidencia_texto text, evidencia_url text)
language sql stable as $$
  with items as (
    select 'r-' || r.id as clave,
           case when r.dia is null then 'Rutina diaria' else 'Cada ' || lower(to_char(p_fecha, 'TMday')) end as grupo,
           r.tarea, null::text as responsable, p_fecha as limite, r.orden
    from rutina_tareas r
    where r.activa and (r.dia is null or r.dia = extract(dow from p_fecha))
    union all
    select 'p-' || p.id, 'Publicaciones del día', p.tipo || ': ' || p.tema || ' · ' || p.canal, null, p.fecha, 100
    from publicaciones p where p.fecha = p_fecha
    union all
    select 'e-' || t.id, 'Tareas de eventos', t.tarea || ' · ' || e.nombre, t.responsable, t.fecha_limite, 200
    from evento_tareas t join eventos e on e.id = t.evento_id
    where e.estado not in ('realizado', 'cancelado')
      and (case when p_fecha = current_date then (not t.hecho and t.fecha_limite <= p_fecha) else t.fecha_limite = p_fecha end)
  )
  select i.clave, i.grupo, i.tarea, i.responsable, i.limite,
         coalesce(d.hecho, false), d.hecho_en, d.hecho_por, d.evidencia_texto, d.evidencia_url
  from items i left join plan_dia d on d.fecha = p_fecha and d.clave = i.clave
  order by i.orden, i.tarea
$$;

-- Marca una tarea del plan y propaga el estado a su origen (publicación o tarea de evento).
create or replace function marcar_plan(p_fecha date, p_clave text, p_hecho boolean,
                                       p_usuario text default null, p_evidencia text default null, p_url text default null)
returns plan_dia language plpgsql as $$
declare d plan_dia;
begin
  insert into plan_dia (fecha, clave, hecho, hecho_en, hecho_por, evidencia_texto, evidencia_url)
  values (p_fecha, p_clave, p_hecho, case when p_hecho then now() end, case when p_hecho then p_usuario end, p_evidencia, p_url)
  on conflict (fecha, clave) do update set hecho = excluded.hecho, hecho_en = excluded.hecho_en, hecho_por = excluded.hecho_por,
    evidencia_texto = coalesce(excluded.evidencia_texto, plan_dia.evidencia_texto),
    evidencia_url = coalesce(excluded.evidencia_url, plan_dia.evidencia_url)
  returning * into d;
  if p_clave like 'p-%' then
    update publicaciones set estado = case when p_hecho then 'publicada' else 'pendiente' end
    where id = substring(p_clave from 3)::bigint;
  elsif p_clave like 'e-%' then
    update evento_tareas set hecho = p_hecho, hecho_en = case when p_hecho then now() end, hecho_por = case when p_hecho then p_usuario end
    where id = substring(p_clave from 3)::bigint;
  end if;
  return d;
end $$;

-- Cumplimiento del plan por día, para el tablero.
create view v_plan_cumplimiento as
select d.fecha, count(*) as marcadas, count(*) filter (where d.hecho) as hechas,
       count(*) filter (where d.evidencia_texto is not null or d.evidencia_url is not null) as con_evidencia
from plan_dia d group by d.fecha order by d.fecha desc;

-- -----------------------------------------------------------------------------
-- Datos fijos de las tres pantallas nuevas
-- -----------------------------------------------------------------------------
insert into temporadas (nombre, desde, hasta, factor) values
  ('Semana Santa', '03-28', '04-12', 1.2), ('Verano', '07-01', '08-20', 1.1), ('Navidad y Año Nuevo', '12-15', '01-06', 1.2);

insert into servicios (tipo, nombre, precio, cobro) values
  ('transporte', 'Llegan en su propio 4x4', 0, 'viaje'),
  ('transporte', '4x4 desde Gómez Farías, ida y vuelta', 1500, 'viaje'),
  ('transporte', '4x4 desde Ciudad Mante, ida y vuelta', 2500, 'viaje'),
  ('actividad', 'Paseo a caballo', 350, 'persona'),
  ('actividad', 'Tour a la Cueva del Agua', 250, 'persona'),
  ('actividad', 'Senderismo guiado a Alta Cima', 300, 'persona'),
  ('actividad', 'Avistamiento de aves al amanecer', 400, 'persona'),
  ('actividad', 'Fogata con leña', 200, 'grupo'),
  ('actividad', 'Bicicletas de montaña', 150, 'persona');

insert into rutina_tareas (tarea, dia, orden) values
  ('Mandar los buenos días al grupo', null, 1),
  ('Contestar mensajes de WhatsApp', null, 2),
  ('Registrar los leads nuevos que llegaron', null, 3),
  ('Seguimiento del embudo (lista de hoy)', null, 4),
  ('Contestar mensajes y comentarios de Facebook e Instagram', null, 5),
  ('Barrer y limpieza rápida', null, 6),
  ('Enviar el registro diario de leads al grupo', null, 7),
  ('Limpieza profunda de baños y áreas comunes', 1, 10),
  ('Compartir en la comunidad de WhatsApp', 1, 11),
  ('Revisar anticipos por liquidar de la semana', 4, 12),
  ('Confirmar llegadas del fin de semana', 5, 13),
  ('Compartir fotos de las cabañas en grupos', 6, 14),
  ('Limpiar senderos y zona de entrada', 6, 15),
  ('Junta con Dirección', 6, 16),
  ('Revisar la semana: leads, reservas y pendientes', 0, 17);

update cabanas set personas_incluidas = 6, extra_persona = 600, capacidad = 8 where nombre = 'Cabaña San José';
update cabanas set personas_incluidas = 2, extra_persona = 400, capacidad = 4 where nombre = 'Cabaña Alpina Gómez Farías';


-- =============================================================================
-- Avance de metas: el mismo cálculo sirve para un mes y para un trimestre.
-- =============================================================================
create or replace function fin_periodo(p_desde date, p_periodo periodo_t)
returns date language sql immutable as $$
  select p_desde + (case when p_periodo = 'trimestre' then interval '3 months' else interval '1 month' end)
$$;

-- Cuánto se lleva de un indicador entre dos fechas [desde, hasta).
create or replace function avance_indicador(p_indicador text, p_desde date, p_hasta date)
returns numeric language sql stable as $$
  select case p_indicador
    when 'reservas' then (select count(*) from reservaciones r
                          where r.estado <> 'cancelada' and r.fecha_llegada >= p_desde and r.fecha_llegada < p_hasta)
    when 'ingresos' then (select coalesce(sum(r.total), 0) from reservaciones r
                          where r.estado <> 'cancelada' and r.fecha_llegada >= p_desde and r.fecha_llegada < p_hasta)
                       + (select coalesce(sum(p.monto), 0) from pagos p
                          join inscripciones i on i.id = p.inscripcion_id
                          join eventos e on e.id = i.evento_id
                          where e.fecha >= p_desde and e.fecha < p_hasta and e.estado <> 'cancelado')
    when 'leads'    then (select count(*) from leads l where l.creado_en >= p_desde and l.creado_en < p_hasta)
    when 'eventos'  then (select count(*) from eventos e
                          where e.estado = 'realizado' and e.fecha >= p_desde and e.fecha < p_hasta)
    else 0
  end
$$;

-- Metas con su avance y, para las trimestrales, cuánto suman las mensuales del
-- mismo trimestre: si no cuadran, el plan mensual no alcanza el compromiso.
create view v_metas as
select m.*,
       fin_periodo(m.desde, m.periodo) as hasta,
       case when m.indicador = 'resenas' then m.avance_manual
            else avance_indicador(m.indicador, m.desde, fin_periodo(m.desde, m.periodo)::date) end as avance,
       round(100 * (case when m.indicador = 'resenas' then m.avance_manual
                         else avance_indicador(m.indicador, m.desde, fin_periodo(m.desde, m.periodo)::date) end)
             / nullif(m.valor_meta, 0)) as porcentaje,
       case when m.periodo = 'trimestre' then (
         select coalesce(sum(x.valor_meta), 0) from metas x
         where x.periodo = 'mes' and x.indicador = m.indicador
           and x.desde >= m.desde and x.desde < fin_periodo(m.desde, 'trimestre')
       ) end as suma_mensuales,
       to_char(m.desde, 'YYYY') || '-T' || extract(quarter from m.desde)::text as trimestre
from metas m;

-- Resumen por trimestre para el tablero de Dirección.
create view v_metas_trimestre as
select trimestre, indicador, max(valor_meta) filter (where periodo = 'trimestre') as meta_trimestral,
       max(suma_mensuales) filter (where periodo = 'trimestre') as suma_mensuales,
       max(avance) filter (where periodo = 'trimestre') as avance_trimestral,
       count(*) filter (where periodo = 'mes') as meses_con_meta
from v_metas group by trimestre, indicador order by trimestre, indicador;


-- =============================================================================
-- Permisos: solo el equipo con sesión iniciada
-- Seguridad para Supabase: solo el equipo (usuarios con sesión iniciada) puede
-- leer y escribir; la clave pública "anon" no ve nada.
-- Correr después de schema.sql, SOLO en Supabase (usa el rol "authenticated").
-- Para invitar a alguien del equipo: Authentication -> Users -> Invite user.
-- =============================================================================
do $$
declare t text;
begin
  if not exists (select 1 from pg_roles where rolname = 'authenticated') then
    raise exception 'Este script es solo para Supabase: falta el rol "authenticated". En una base local, sáltalo.';
  end if;
  for t in select tablename from pg_tables where schemaname = 'public' loop
    execute format('alter table public.%I enable row level security', t);
    execute format('drop policy if exists equipo_lee on public.%I', t);
    execute format('drop policy if exists equipo_escribe on public.%I', t);
    execute format('create policy equipo_lee on public.%I for select to authenticated using (true)', t);
    execute format('create policy equipo_escribe on public.%I for all to authenticated using (true) with check (true)', t);
  end loop;
end $$;

revoke all on all tables in schema public from anon;
revoke all on all functions in schema public from anon;
grant usage on schema public to authenticated;
grant all on all tables in schema public to authenticated;
grant all on all sequences in schema public to authenticated;
grant execute on all functions in schema public to authenticated;

-- Comprobación: cuántas tablas quedaron protegidas
select count(*) filter (where rowsecurity) as tablas_protegidas, count(*) as tablas_totales
from pg_tables t join pg_class c on c.relname = t.tablename
where t.schemaname = 'public';


-- =============================================================================
-- El embudo de cabañas tal como lo trae el Excel: 14 pasos con sus mensajes.
-- Deja el sistema listo para trabajar aunque todavía no se carguen los leads.
-- =============================================================================
insert into pasos_embudo (codigo, nombre, plantilla, dias_espera, dias_habiles,
  siguiente_si_contesta, siguiente_si_no_contesta, es_final, cierra_como, orden, activo) values
  ('1', 'Mensaje Inicial', 'Te gustaría dormir entre árboles, con el sonido del bosque y el agua bajando desde la montaña? 🌲💧
¡Bienvenido a El Cielo, Tamaulipas!

✨ Tenemos dos opciones mágicas para ti:

1️⃣ Cabaña en la parte baja, Gómez Farías – Para un máximo de 2 personas, ideal para una escapada romántica o una desconexión íntima.

2️⃣ Cabañas en San José – Para más de 50 personas, perfectas para grupos, familias o amigos que buscan una experiencia única en la naturaleza.

¿Cuál te interesa más? 🙌', 1, false, '2|3', '2.1', false, null, 1, true),
  ('2', 'Gómez Farías', '💚 ¡Te va a encantar! Aquí te cuento más:

👉Gómez Farías
✔ Agua que baja directo de la montaña
✔ Energía solar (cero ruido, 100% naturaleza)
✔ Pet friendly 🐾
✔ Área de Asadores
✔ Área de fogata
✔ Cabañas privadas, cómodas y seguras
✔ Estás rodeado de bosque, neblina y paz total 🌫️

¡Para cotizar te agradecería si me dices cuantas personas son y cuantos días nos visitan!
¿Te gustaría ver fotos y saber el precio por noche?', 1, false, '5', '2.1', false, null, 2, true),
  ('3', 'San José', '💚 ¡Te va a encantar! Aquí te cuento más:

👉Ej. San José (Corazón de El Cielo)🫀
✔ Agua directa de la montaña
✔ Energía solar (cero ruido, 100% naturaleza)
✔ Pet friendly 🐾
✔ Área de Asadores
✔ Área de fogatas
✔ Cabañas privadas, cómodas y seguras
✔ Estás rodeado de bosque, neblina y paz total 🌫️

Para cotizar te agradecería si me dices cuantas personas son y cuantos días nos visitan!
¿Te gustaría ver fotos y saber el precio por noche?', 1, false, '6', '2.1', false, null, 3, true),
  ('4', 'Preguntar', 'Dime, ¿Cuántas personas son y cuando nos estaría visitando? 😊🏕️', 1, false, '5|6', '2.1', false, null, 4, true),
  ('5', 'Cotización Gómez Farías', '¡Claro! Aquí van fotos reales tomadas por nuestros huéspedes 📸👇


📍**Cabaña Alpina en Gómez Farías**
💵 Precio: $2500 pesos
🚶‍♂ Personas: 2 a 4 personas
🌞 Noches: 1 noche, 2 días

🔶*¡El viaje incluye!* 🔶
Alojamiento en nuestra cabaña alpina y nuestro tepee, agua natural, área de asador, zona de fogata con bombones, acceso a áreas verdes, guía básica de la zona y hielera. Además contamos con un Vívero para que pueda llevarte un poco de El Cielo a tu casa!


*Actividades que puedes hacer sin costo*
Senderismo 🏃📸
Observación de aves🦅 
Comprar Artesanías🌲
y más...

🎁* BONO: Si reservas hoy, te incluimos las bicicletas🚴🏻 para que conozcas Gómez Farías*

¿Te gustaría apartarla ya o tienes alguna duda para ayudarte? 😊', 1, false, '7', '3.1', false, null, 5, true),
  ('6', 'Cotización San José', '¡Claro! Aquí van fotos reales tomadas por ¡Claro! Aquí van fotos reales tomadas por nuestros huéspedes 📸👇

📍**Cabaña en San José**
💵 Precio: $8,299 pesos
🚶‍♂ Personas: 6 personas

🔶*¡El viaje incluye!* 🔶
Transporte, alojamiento, área de asador, zona de fogata con bombones, acceso a áreas verdes y guía básica de la zona.

*Paradas en camino a San José:*
-Mirador del Cielo 🌅
-Ejido Alta Cima: Artesanías, licores, mermeladas y souvenirs 🛍
-Bosque de Niebla 🌫 (opcional)
-Valle del Ovni 👽 (opcional)
-Ejido San José

*Actividades adicionales en Ejido San José:*
Senderismo 🏃📸
Paseos en caballo🐴
Observación de aves🦅 
Comprar Artesanías🌲
y más...

🎁* BONO: Si reservas hoy, te incluimos la leña para tu fogata*

¿Te gustaría apartarla ya?', 1, false, '7', '3.1', false, null, 6, true),
  ('7', 'Recomendación', 'Por la temporada te recomiendo tengas precaución por que  las fechas se van rápido 🚨
Puedes apartar tu fecha con solo la mitad del monto total vía transferencia o depósito.

El resto lo pagas 3 días antes del viaje, sin complicaciones.
¿Te paso los datos para reservar ahora?', 1, false, '8', '4.1', false, null, 7, true),
  ('8', 'Métodos de pago + Imágen', '¡Perfecto! 😄
Te voy a acompañar en todo el proceso, desde la reserva hasta tu llegada.
📅 Cuando confirmes, tu cabaña queda bloqueada y lista para ti.

Enseguida te envío los métodos de pago🙌🏽', 1, false, '9', '4.1', false, null, 8, true),
  ('9', 'Instrucciones', '¡Hola! 😄
Gracias por elegir nuestras cabañas en El Cielo para tu próxima escapada. Nos da mucho gusto poder recibirte y queremos contarte algunos detalles importantes para que disfrutes al máximo tu estancia 🌿✨
Sabemos que los pequeños gestos hacen la diferencia, así que además de darte la bienvenida, queremos asegurarnos de que todo esté claro y cómodo para ti:

🔸 Encontrarás un Lockbox con combinación: Tiene un código numérico manual: *1951*

🔸 Agua caliente temporalmente fuera de servicio: Por mantenimiento preventivo, el calentador no estará disponible durante tu visita. Pero no te preocupes, para compensarlo te vamos a dejar algunos extras que sabemos que te van a gustar: una hielera con agua purificada, bolsas extras, una bolsa de carbón para el asador y un repelente ecológico para que puedas relajarte sin molestias.

🔸 Somos Pet Friendly 🐾: Si vienes con tu perrito o mascota, ¡aquí será bienvenido! Solo te pedimos que esté supervisado y que entre todos ayudemos a mantener el entorno limpio y en armonía.

🔸 Comprometidos con el medio ambiente 🌎: Fumigamos la cabaña de manera regular con productos orgánicos, cuidando tu bienestar y el del entorno natural que nos rodea (Sé consciente que estamos rodeados de naturaleza y es posible ver algún tipo de insecto o animal alrededor).

🔸 Cuidado con la energía 💡: Por la ubicación y para evitar sobrecargas eléctricas, te recomendamos desconectar las luces pequeñas por la noche. Así cuidamos el equipo y contribuimos con el planeta 💚.

🔸 Extras incluidos para que disfrutes al máximo:
Agua purificada para el día
Bolsa de carbón para el asador
Hielera disponible
Bolsas extra de basura
Repelente ecológico
Kit básico de primeros auxilios
Papel higiénico 

Cafetera y café para despertar con aroma a bosque ☕🌲

Además, si planeas hacer carne asada o una noche de fogata, te sugerimos traer tus bebidas favoritas, carne y algo para botear. ¡El cielo estrellado de la zona hace que todo sepa mejor!
Si necesitas algo antes o durante tu estancia, no dudes en escribirnos. Queremos que esta experiencia sea especial, relajante y llena de buenos recuerdos.
¡Nos vemos pronto en El Cielo! 🌌', 0, false, null, null, true, 'reservo', 9, true),
  ('2.1', 'San José ó Gómez Farías', '¡Hola! ¿Cómo estás?😊

Oye, ¿todavía te interesa saber más sobre nuestras cabañas? Es un lugar donde realmente puedes desconectar, está rodeado de naturaleza, con agua de la montaña y energía solar. 

Es súper tranquilo, ideal para relajarte y disfrutar del paisaje. Ah, y también es pet friendly, por si viajas con tu mascota. 🐾

Si te gustaría ver fotos o saber más detalles, solo dime. 
¡Aquí estoy para lo que necesites!', 1, false, '5|6', '3.1', false, null, 10, true),
  ('3.1', 'Contenido de Valor', '¡Hola! 😊

Solo quería recordarte un poquito sobre El Cielo y lo que lo hace especial:

🌲 Naturaleza pura: Aire fresco de montaña, rodeado de bosque y neblina. Es el lugar perfecto para desconectar.
🔥 Fogata bajo las estrellas: Imagina una noche tranquila, con tus seres queridos, haciendo malvaviscos o simplemente disfrutando del momento.
🚴‍♂️ Actividades al aire libre: Senderismo, observación de aves y bicicletas… ¡Hay mucho para explorar!

Si te interesa, dime cuántas personas vendrán y te paso los métodos de pago. ¡Te va a encantar la experiencia! 😊', 2, false, '8', '4.1', false, null, 11, true),
  ('4.1', 'Leña + Biciletas', '/', 3, false, '8', '5.1', false, null, 12, true),
  ('5.1', 'Oferta', 'Te cuento que si reservas el día de hoy, te damos un 10% de descuento en tu estancia. Lo único es que necesitas reservar con el mínimo hoy mismo para asegurar tu lugar. 

Las cabañas se están llenando rápido por la temporada, así que si te interesa dime para reservar tu lugar!

¿Te gustaría apartar tu lugar ahora? 🏞️', 3, false, '8', '6.1', false, null, 13, true),
  ('6.1', 'Cancelado', '¡Hola! 😊

Entendemos que tal vez no es el momento perfecto para tu escapada, así que no te molestaremos más. Si alguna vez te interesa conocer más sobre El Cielo, nuestra comunidad de WhatsApp es el lugar donde compartimos información de valor, eventos, promociones exclusivas y todo lo que necesitas saber para disfrutar de esta hermosa zona. 🌿✨

https://chat.whatsapp.com/GFr4d2hqC4v4gfBtCqdxcV

Si en algún momento te gustaría unirte y mantenerte al tanto, serás siempre bienvenido. ¡Te deseamos lo mejor y que tengas un excelente día! 😊', 0, false, null, null, true, 'cancelado', 14, true)
on conflict (codigo) do update set nombre = excluded.nombre, plantilla = excluded.plantilla,
  dias_espera = excluded.dias_espera, dias_habiles = excluded.dias_habiles,
  siguiente_si_contesta = excluded.siguiente_si_contesta,
  siguiente_si_no_contesta = excluded.siguiente_si_no_contesta, es_final = excluded.es_final,
  cierra_como = excluded.cierra_como, orden = excluded.orden, activo = excluded.activo;

-- =============================================================================
-- Migración 002 · Varios embudos
-- -----------------------------------------------------------------------------
-- El sistema nació con un solo embudo (el de cabañas). El panel necesita poder
-- tener varios (cabañas, eventos, los que hagan falta) y editarlos. Esta
-- migración agrega esa capacidad sin perder nada de lo que ya existe.
--
-- Se puede correr varias veces sin problema: cada paso revisa antes si ya está
-- hecho. Después de correrla, los pasos que ya existían quedan en el embudo
-- 'cabanas' y los leads también.
-- =============================================================================

-- 1. Catálogo de embudos --------------------------------------------------------
create table if not exists embudos (
  id          text primary key,
  nombre      text not null,
  descripcion text,
  activo      boolean not null default true,
  orden       int not null default 0
);

insert into embudos (id, nombre, descripcion, orden) values
  ('cabanas', 'Cabañas', 'Quien pregunta por hospedaje en San José o Gómez Farías', 1),
  ('eventos', 'Eventos', 'Quien pregunta por un evento con cupo limitado', 2)
on conflict (id) do nothing;

-- 2. Cada paso pertenece a un embudo -------------------------------------------
alter table pasos_embudo add column if not exists embudo text;
update pasos_embudo set embudo = 'cabanas' where embudo is null;
alter table pasos_embudo alter column embudo set not null;
alter table pasos_embudo alter column embudo set default 'cabanas';

-- 3. Cada lead y cada seguimiento también --------------------------------------
alter table leads       add column if not exists embudo text;
alter table seguimientos add column if not exists embudo text;
update leads        set embudo = 'cabanas' where embudo is null;
update seguimientos  set embudo = 'cabanas' where embudo is null;
alter table leads alter column embudo set not null;
alter table leads alter column embudo set default 'cabanas';

-- 4. Rehacer las llaves: el código de paso ya solo es único dentro de su embudo.
do $llaves$
declare r record;
begin
  -- Quitar las llaves foráneas que apuntan a pasos_embudo (hay que soltarlas
  -- antes de poder cambiar su llave primaria).
  for r in
    select c.conname, t.relname
      from pg_constraint c
      join pg_class t on t.oid = c.conrelid
      join pg_class f on f.oid = c.confrelid
     where c.contype = 'f' and f.relname = 'pasos_embudo'
  loop
    execute format('alter table public.%I drop constraint %I', r.relname, r.conname);
  end loop;

  -- Llave primaria compuesta (embudo, codigo).
  if exists (
    select 1 from pg_constraint c join pg_class t on t.oid = c.conrelid
     where t.relname = 'pasos_embudo' and c.contype = 'p'
       and (select count(*) from unnest(c.conkey)) = 1
  ) then
    execute 'alter table pasos_embudo drop constraint pasos_embudo_pkey';
    execute 'alter table pasos_embudo add primary key (embudo, codigo)';
  end if;

  -- Un embudo sin pasos no tiene sentido: si se borra el embudo, se van sus pasos.
  if not exists (select 1 from pg_constraint where conname = 'pasos_embudo_embudo_fkey') then
    execute 'alter table pasos_embudo add constraint pasos_embudo_embudo_fkey
             foreign key (embudo) references embudos (id) on update cascade on delete cascade';
  end if;

  -- El paso de un lead tiene que existir dentro de su propio embudo.
  if not exists (select 1 from pg_constraint where conname = 'leads_embudo_fkey') then
    execute 'alter table leads add constraint leads_embudo_fkey
             foreign key (embudo) references embudos (id) on update cascade';
  end if;
  if not exists (select 1 from pg_constraint where conname = 'leads_paso_fkey') then
    execute 'alter table leads add constraint leads_paso_fkey
             foreign key (embudo, paso_actual) references pasos_embudo (embudo, codigo)
             on update cascade';
  end if;
  -- A propósito: seguimientos NO lleva llave foránea al paso. Es un historial, y
  -- si mañana borras un paso del embudo el historial de lo que ya pasó se queda.
end $llaves$;

create index if not exists pasos_embudo_orden_idx on pasos_embudo (embudo, orden);
create index if not exists leads_embudo_idx on leads (embudo, estado);

-- 5. Funciones: ahora todas trabajan dentro de un embudo -----------------------

drop function if exists siguiente_paso(text, boolean, destino_t);
create or replace function siguiente_paso(p_embudo text, p_actual text, p_contesto boolean, p_destino destino_t)
returns text language sql stable as $$
  select resolver_paso(case when p_contesto then siguiente_si_contesta else siguiente_si_no_contesta end, p_destino)
  from pasos_embudo where embudo = p_embudo and codigo = p_actual
$$;

-- El primer paso de un embudo: el de menor orden que no sea final.
create or replace function primer_paso(p_embudo text)
returns text language sql stable as $$
  select codigo from pasos_embudo
  where embudo = p_embudo and activo and not es_final
  order by orden, codigo limit 1
$$;

drop function if exists registrar_lead(text, destino_t, text, origen_t, int, int, text, text, text);
create or replace function registrar_lead(
  p_celular text, p_destino destino_t default 'Sin definir', p_nombre text default null,
  p_origen origen_t default 'Otro', p_personas int default null, p_noches int default null,
  p_mes text default null, p_comentarios text default null, p_usuario text default null,
  p_embudo text default 'cabanas')
returns leads language plpgsql as $$
declare tel record; l leads; primero text;
begin
  if not exists (select 1 from embudos where id = p_embudo) then
    raise exception 'El embudo % no existe', p_embudo;
  end if;
  primero := primer_paso(p_embudo);
  if primero is null then raise exception 'El embudo % no tiene pasos', p_embudo; end if;

  tel := normalizar_celular(p_celular);
  select * into l from leads where lada_pais = tel.lada_pais and celular = tel.celular for update;

  if not found then
    insert into leads (lada_pais, celular, nombre, destino, origen, personas, noches, mes_viaje, comentarios,
                       embudo, paso_actual, fecha_paso, proxima_fecha, enviado, estado, atiende)
    values (tel.lada_pais, tel.celular, p_nombre, p_destino, p_origen, p_personas, p_noches, p_mes, p_comentarios,
            p_embudo, primero, current_date, current_date, false, 'activo', p_usuario)
    returning * into l;
    insert into seguimientos (lead_id, tipo, embudo, paso, nota, usuario)
    values (l.id, 'cambio', p_embudo, primero, 'Lead registrado', p_usuario);
    return l;
  end if;

  if l.estado in ('archivado', 'cancelado') then
    update leads set estado = 'activo', embudo = p_embudo, paso_actual = primero,
      fecha_paso = current_date, proxima_fecha = current_date, enviado = false,
      destino = case when p_destino = 'Sin definir' then destino else p_destino end,
      nombre = coalesce(p_nombre, nombre), personas = coalesce(p_personas, personas),
      noches = coalesce(p_noches, noches), mes_viaje = coalesce(p_mes, mes_viaje),
      actualizado_en = now()
    where id = l.id returning * into l;
    insert into seguimientos (lead_id, tipo, embudo, paso, nota, usuario)
    values (l.id, 'cambio', p_embudo, primero, 'Volvió a escribir: se reactivó', p_usuario);
  else
    insert into seguimientos (lead_id, tipo, embudo, paso, nota, usuario)
    values (l.id, 'nota', l.embudo, l.paso_actual, coalesce(p_comentarios, 'Volvió a escribir'), p_usuario);
  end if;
  return l;
end $$;

create or replace function avanzar_lead(p_lead uuid, p_contesto boolean default null,
                                        p_nota text default null, p_usuario text default null)
returns leads language plpgsql as $$
declare l leads; p pasos_embudo; sig text; sp pasos_embudo;
begin
  select * into l from leads where id = p_lead for update;
  if not found then raise exception 'El lead % no existe', p_lead; end if;
  if l.estado <> 'activo' then raise exception 'El lead no está activo (estado: %)', l.estado; end if;
  select * into p from pasos_embudo where embudo = l.embudo and codigo = l.paso_actual;
  if not found then raise exception 'El paso % no existe en el embudo %', l.paso_actual, l.embudo; end if;

  if p_contesto is null then
    insert into seguimientos (lead_id, tipo, embudo, paso, nota, usuario)
    values (l.id, 'envio', l.embudo, l.paso_actual, p_nota, p_usuario);
    update leads set enviado = true, fecha_paso = current_date,
      proxima_fecha = sumar_dias(current_date, p.dias_espera, p.dias_habiles), actualizado_en = now()
    where id = l.id returning * into l;
    return l;
  end if;

  insert into seguimientos (lead_id, tipo, embudo, paso, contesto, nota, usuario)
  values (l.id, 'respuesta', l.embudo, l.paso_actual, p_contesto, p_nota, p_usuario);
  sig := siguiente_paso(l.embudo, l.paso_actual, p_contesto, l.destino);
  if sig is null then
    raise exception 'El paso % no define a dónde ir cuando contesto=%', l.paso_actual, p_contesto;
  end if;
  select * into sp from pasos_embudo where embudo = l.embudo and codigo = sig;
  if not found then raise exception 'El paso siguiente % no existe en el embudo %', sig, l.embudo; end if;

  if sp.es_final then
    update leads set paso_actual = sig, fecha_paso = current_date, proxima_fecha = null, enviado = true,
      estado = sp.cierra_como, actualizado_en = now()
    where id = l.id returning * into l;
    insert into seguimientos (lead_id, tipo, embudo, paso, nota, usuario)
    values (l.id, 'cambio', l.embudo, sig, 'Cerrado como ' || sp.cierra_como, p_usuario);
  else
    update leads set paso_actual = sig, fecha_paso = current_date, enviado = true,
      proxima_fecha = sumar_dias(current_date, sp.dias_espera, sp.dias_habiles), actualizado_en = now()
    where id = l.id returning * into l;
    insert into seguimientos (lead_id, tipo, embudo, paso, usuario)
    values (l.id, 'envio', l.embudo, sig, p_usuario);
  end if;
  return l;
end $$;

-- Mover a mano a cualquier paso, incluso de otro embudo (p_embudo null = el mismo).
-- Hay que soltar la versión anterior: si solo se agrega el parámetro quedan dos
-- funciones con el mismo nombre y PostgreSQL ya no sabe cuál usar.
drop function if exists mover_lead(uuid, text, text, text);
create or replace function mover_lead(p_lead uuid, p_codigo text, p_nota text default null,
                                      p_usuario text default null, p_embudo text default null)
returns leads language plpgsql as $$
declare l leads; sp pasos_embudo; destino_embudo text;
begin
  select * into l from leads where id = p_lead for update;
  if not found then raise exception 'El lead % no existe', p_lead; end if;
  destino_embudo := coalesce(p_embudo, l.embudo);
  select * into sp from pasos_embudo where embudo = destino_embudo and codigo = p_codigo;
  if not found then raise exception 'El paso % no existe en el embudo %', p_codigo, destino_embudo; end if;

  update leads set embudo = destino_embudo, paso_actual = p_codigo, fecha_paso = current_date, enviado = false,
    proxima_fecha = case when sp.es_final then null else current_date end,
    estado = case when sp.es_final then sp.cierra_como else 'activo' end, actualizado_en = now()
  where id = p_lead returning * into l;
  insert into seguimientos (lead_id, tipo, embudo, paso, nota, usuario)
  values (l.id, 'cambio', destino_embudo, p_codigo,
          coalesce(p_nota, 'Movido a mano al paso ' || p_codigo), p_usuario);
  return l;
end $$;

-- 6. Vistas --------------------------------------------------------------------
drop view if exists v_lista_hoy;
create view v_lista_hoy as
select l.id, l.nombre, l.lada_pais, l.celular, l.destino, l.interes_tours, l.personas, l.noches, l.mes_viaje,
       l.monto_cotizado, l.origen, l.embudo, e.nombre as embudo_nombre,
       l.paso_actual, p.nombre as paso_nombre, p.plantilla, l.enviado,
       l.fecha_paso, l.proxima_fecha, current_date - l.proxima_fecha as dias_retraso,
       resolver_paso(p.siguiente_si_contesta, l.destino) as si_contesta,
       resolver_paso(p.siguiente_si_no_contesta, l.destino) as si_no_contesta,
       l.comentarios, l.atiende
from leads l
join pasos_embudo p on p.embudo = l.embudo and p.codigo = l.paso_actual
join embudos e on e.id = l.embudo
where l.estado = 'activo' and l.proxima_fecha <= current_date
order by l.proxima_fecha, p.orden;

drop view if exists v_embudo;
create view v_embudo as
select p.embudo, e.nombre as embudo_nombre, p.codigo, p.nombre, p.orden,
       count(l.id) filter (where l.estado = 'activo') as activos,
       count(l.id) as historico
from pasos_embudo p
join embudos e on e.id = p.embudo
left join leads l on l.embudo = p.embudo and l.paso_actual = p.codigo
where p.activo
group by p.embudo, e.nombre, e.orden, p.codigo, p.nombre, p.orden
order by e.orden, p.orden;

drop view if exists v_historial;
create view v_historial as
select s.lead_id, s.fecha, s.tipo, s.embudo, s.paso, p.nombre as paso_nombre,
       s.contesto, s.canal, s.nota, s.usuario
from seguimientos s
left join pasos_embudo p on p.embudo = s.embudo and p.codigo = s.paso
order by s.fecha desc;

-- 7. Pasos del embudo de Eventos -----------------------------------------------
-- Los de Cabañas ya estaban (los 14 que salieron del Excel). Estos son los del
-- embudo de eventos con cupo limitado. Se pueden editar desde el panel.
insert into pasos_embudo (embudo, codigo, nombre, plantilla, dias_espera, dias_habiles,
                          siguiente_si_contesta, siguiente_si_no_contesta, es_final, cierra_como,
                          orden, activo) values
  ('eventos', $t$1$t$, $t$Mensaje inicial$t$, $t$¡Hola! 😊 Qué gusto que te interese nuestro evento en El Cielo.

Te cuento de qué se trata y qué incluye 👇$t$, 1, false, $t$2$t$, $t$2.1$t$, false, null, 1, true),
  ('eventos', $t$2$t$, $t$Detalle del evento$t$, $t${respuesta del evento: fecha, lugar, qué incluye y precio}

¿Te aparto lugar? Los cupos son limitados.$t$, 1, false, $t$3$t$, $t$2.1$t$, false, null, 2, true),
  ('eventos', $t$3$t$, $t$Apartar lugar$t$, $t$Tu lugar se aparta con el anticipo y el resto lo liquidas dos semanas antes.

Enseguida te paso los datos de pago 🙌🏽$t$, 1, false, $t$4$t$, $t$3.1$t$, false, null, 3, true),
  ('eventos', $t$4$t$, $t$Confirmación e instrucciones$t$, $t$¡Listo, ya quedaste! 🎉

Unos días antes te mando la hora, el punto de salida y qué llevar.$t$, 0, false, null, null, true, $t$reservo$t$, 4, true),
  ('eventos', $t$2.1$t$, $t$Recordatorio de cupo$t$, $t$¡Hola! 😊 Te aviso que quedan pocos lugares para el evento. ¿Te apunto?$t$, 2, false, $t$3$t$, $t$3.1$t$, false, null, 5, true),
  ('eventos', $t$3.1$t$, $t$Última llamada$t$, $t$Hoy cerramos la lista de asistentes. Si te animas, avísame y te aparto 🙂$t$, 3, false, $t$3$t$, $t$4.1$t$, false, null, 6, true),
  ('eventos', $t$4.1$t$, $t$Cancelado$t$, $t$Sin problema. Te aviso cuando abramos el siguiente evento 🌲$t$, 0, false, null, null, true, $t$cancelado$t$, 7, true)
on conflict (embudo, codigo) do nothing;

-- 8. Permisos de la tabla nueva ------------------------------------------------
-- Igual que el resto: solo quien inició sesión puede leer y escribir.
do $permisos$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'alter table embudos enable row level security';
    execute 'revoke all on embudos from anon';
    execute 'grant select, insert, update, delete on embudos to authenticated';
    if not exists (select 1 from pg_policies where tablename = 'embudos' and policyname = 'equipo_lee') then
      execute 'create policy equipo_lee on embudos for select to authenticated using (true)';
    end if;
    if not exists (select 1 from pg_policies where tablename = 'embudos' and policyname = 'equipo_escribe') then
      execute 'create policy equipo_escribe on embudos for all to authenticated using (true) with check (true)';
    end if;
  end if;
end $permisos$;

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

-- =============================================================================
-- Migración 004 · Lugar libre en eventos y tabla de ajustes
-- -----------------------------------------------------------------------------
-- Dos cosas que salieron al conectar el panel con la base:
--
-- 1. El lugar de un evento estaba limitado a la lista de destinos de hospedaje
--    (San José, Gómez Farías...). Pero los eventos se hacen también en Alta Cima
--    y donde haga falta. Ahora el lugar es texto libre.
--
-- 2. Hacían falta un par de datos sueltos que no son una tabla: el porcentaje de
--    anticipo, la plantilla del cotizador y los contadores del panel. Van en una
--    tabla de ajustes, una fila por dato.
--
-- Se puede correr varias veces sin problema.
-- =============================================================================

-- 1. Lugar del evento: texto libre ---------------------------------------------
do $lugar$
begin
  if exists (
    select 1 from information_schema.columns
     where table_schema = 'public' and table_name = 'eventos'
       and column_name = 'lugar' and udt_name = 'destino_t'
  ) then
    -- Las vistas que leen la columna hay que rehacerlas después del cambio.
    drop view if exists v_calendario cascade;
    drop view if exists v_evento_resumen cascade;
    alter table eventos alter column lugar type text using lugar::text;
    raise notice 'El lugar de los eventos ya es texto libre.';
  end if;
end $lugar$;

-- 2. Ajustes -------------------------------------------------------------------
create table if not exists ajustes (
  clave       text primary key,
  valor       jsonb not null,
  descripcion text,
  cambiado_en timestamptz not null default now()
);

insert into ajustes (clave, valor, descripcion) values
  ('anticipo_pct', '30'::jsonb, 'Porcentaje de anticipo que se pide para apartar'),
  -- Se deja vacío a propósito: el panel lo llena con su texto por omisión
  -- (PLANTILLA_INICIAL en datos.js) la primera vez que alguien entra.
  ('plantilla_cotizacion', '""'::jsonb, 'Texto con el que se manda la cotización por WhatsApp'),
  ('contadores', '{}'::jsonb, 'Siguientes números que usa el panel para nombrar lo que crea')
on conflict (clave) do nothing;

do $permisos$
begin
  if exists (select 1 from pg_roles where rolname = 'authenticated') then
    execute 'alter table ajustes enable row level security';
    execute 'revoke all on ajustes from anon';
    execute 'grant select, insert, update, delete on ajustes to authenticated';
    if not exists (select 1 from pg_policies where tablename = 'ajustes' and policyname = 'equipo_lee') then
      execute 'create policy equipo_lee on ajustes for select to authenticated using (true)';
    end if;
    if not exists (select 1 from pg_policies where tablename = 'ajustes' and policyname = 'equipo_escribe') then
      execute 'create policy equipo_escribe on ajustes for all to authenticated using (true) with check (true)';
    end if;
  end if;
end $permisos$;

-- 3. Rehacer las dos vistas que leían el lugar del evento -----------------------
create or replace view v_evento_resumen as
select e.*,
       coalesce(i.inscritos, 0) as inscritos,
       coalesce(i.esperado, 0) as esperado,
       coalesce(pg.cobrado, 0) as cobrado,
       coalesce(g.gastos, 0) + coalesce(e.costo, 0) * coalesce(i.inscritos, 0) as gastos,
       coalesce(pg.cobrado, 0) - (coalesce(g.gastos, 0) + coalesce(e.costo, 0) * coalesce(i.inscritos, 0)) as ganancia,
       coalesce(t.pendientes, 0) as tareas_pendientes,
       coalesce(t.vencidas, 0) as tareas_vencidas
from eventos e
left join (select evento_id, count(*) as inscritos, sum(precio) as esperado from inscripciones group by 1) i on i.evento_id = e.id
left join (select ins.evento_id, sum(p.monto) as cobrado from pagos p join inscripciones ins on ins.id = p.inscripcion_id group by 1) pg
       on pg.evento_id = e.id
left join (select evento_id, sum(monto) as gastos from gastos_evento group by 1) g on g.evento_id = e.id
left join (select evento_id, count(*) filter (where not hecho) as pendientes,
                  count(*) filter (where not hecho and fecha_limite < current_date) as vencidas
           from evento_tareas group by 1) t on t.evento_id = e.id;

create or replace view v_calendario as
select r.fecha_llegada as desde, r.fecha_salida as hasta, 'reserva'::text as tipo, r.cabana_id,
       coalesce(r.nombre, '') || ' · ' || r.origen as titulo, r.id::text as ref
from reservaciones r where r.estado <> 'cancelada' and r.fecha_llegada is not null and r.fecha_salida is not null
union all
select b.desde, b.hasta, 'bloqueo', b.cabana_id, b.motivo, b.id::text from bloqueos b
union all
select e.fecha, e.fecha + 1, 'evento', null, e.nombre, e.id::text from eventos e where e.estado <> 'cancelado' and e.fecha is not null
union all
select a.fecha, a.fecha + 1, 'actividad', null, coalesce(to_char(a.hora, 'HH24:MI') || ' ', '') || a.nombre, a.id::text from agenda_actividades a
union all
select p.fecha, p.fecha + 1, 'publicacion', null, p.tipo || ': ' || p.tema, p.id::text from publicaciones p;

-- =============================================================================
-- Paso final: comprobación. Esto es lo que debe verse al terminar.
-- =============================================================================
select 'tablas creadas' as revision, count(*)::text as resultado from pg_tables where schemaname = 'public' and tablename not like '%_respaldo_%'
union all
select 'tablas protegidas', count(*)::text from pg_tables t join pg_class c on c.relname = t.tablename
  where t.schemaname = 'public' and c.relrowsecurity
union all
select 'embudos', count(*)::text from embudos
union all
select 'pasos del embudo', count(*)::text from pasos_embudo
union all
select 'cabañas', count(*)::text from cabanas
union all
select 'servicios (transporte y actividades)', count(*)::text from servicios
union all
select 'tareas del proceso de eventos', count(*)::text from evento_tareas_catalogo
union all
select 'tareas de la rutina diaria', count(*)::text from rutina_tareas;
