-- ============================================================================
--  Migración 020 · Preguntarle la disponibilidad al propietario
--  ---------------------------------------------------------------------------
--  El Cielo también comercializa cabañas que NO son suyas. Cuando alguien pide
--  una de esas, primero hay que preguntarle al dueño si está libre. Hoy eso se
--  hace por WhatsApp, a mano, y la respuesta se queda en la conversación: no
--  queda registro, se repregunta y se corre el riesgo de vender dos veces la
--  misma cabaña.
--
--  Esto lo convierte en algo con registro: se le manda al dueño un enlace
--  privado, él toca un botón, y la respuesta entra sola al sistema.
--
--  El dueño NO ve: cuánto le cobramos al huésped, el teléfono del huésped,
--  otras reservaciones, ni nada del negocio. Sólo lo suyo: qué cabaña, qué
--  fechas, cuántas personas y, si se acordó, cuánto se le va a pagar.
-- ============================================================================
set search_path = public;

-- ---------------------------------------------------------------------------
-- 1. La solicitud
-- ---------------------------------------------------------------------------
create table if not exists solicitudes_disponibilidad (
  id             bigserial primary key,
  token          text not null unique,
  reservacion_id uuid references reservaciones(id) on delete cascade,
  cabana_id      integer not null references cabanas(id),
  propietario_id integer references proveedores(id),
  llegada        date not null,
  salida         date not null,
  personas       integer,
  precio_proveedor numeric(12,2),
  nota_equipo    text,
  estado         text not null default 'enviada',
  respuesta_nota text,
  creada_por     text,
  creada_en      timestamptz not null default now(),
  respondida_en  timestamptz,
  vence_en       timestamptz,
  revocado       boolean not null default false,
  constraint solicitudes_disp_estado_ck check (estado in
    ('enviada', 'disponible', 'no_disponible', 'con_condiciones', 'contactar', 'cancelada')),
  constraint solicitudes_disp_fechas_ck check (salida > llegada)
);

create index if not exists solicitudes_disp_reserva_idx on solicitudes_disponibilidad (reservacion_id);
create index if not exists solicitudes_disp_abiertas_idx on solicitudes_disponibilidad (estado)
  where estado = 'enviada';

comment on table solicitudes_disponibilidad is
  'Lo que se le pregunta al dueño de una cabaña de terceros. Él responde por un enlace privado.';

alter table solicitudes_disponibilidad enable row level security;

drop policy if exists solic_disp_lee on solicitudes_disponibilidad;
create policy solic_disp_lee on solicitudes_disponibilidad
  for select to authenticated using (puedo('reservas'));

drop policy if exists solic_disp_crea on solicitudes_disponibilidad;
create policy solic_disp_crea on solicitudes_disponibilidad
  for insert to authenticated with check (puedo('reservas'));

drop policy if exists solic_disp_edita on solicitudes_disponibilidad;
create policy solic_disp_edita on solicitudes_disponibilidad
  for update to authenticated using (puedo('reservas')) with check (puedo('reservas'));

drop trigger if exists zz_auditoria on solicitudes_disponibilidad;
create trigger zz_auditoria after insert or update or delete on solicitudes_disponibilidad
  for each row execute function registrar_cambio();

-- ---------------------------------------------------------------------------
-- 2. Crear la solicitud y devolver su enlace
-- ---------------------------------------------------------------------------
create or replace function pedir_disponibilidad(
  p_reserva uuid,
  p_dias    integer default 7,
  p_nota    text default null
) returns text
language plpgsql
security definer
set search_path = public, extensions
as $$
declare
  r   reservaciones;
  c   cabanas;
  tk  text;
begin
  if not puedo('reservas') then
    raise exception 'No tienes permiso para pedir disponibilidad.' using errcode = '42501';
  end if;

  select * into r from reservaciones where id = p_reserva;
  if not found then raise exception 'Esa reservación no existe.'; end if;
  if r.fecha_llegada is null or r.fecha_salida is null then
    raise exception 'Primero ponle fechas a la reservación.';
  end if;

  select * into c from cabanas where id = r.cabana_id;
  if not found then raise exception 'Esa reservación no tiene cabaña.'; end if;
  if coalesce(c.es_propia, true) then
    raise exception 'La cabaña % es propia: no hay a quién preguntarle.', c.nombre;
  end if;

  -- Si ya hay una pregunta abierta para las mismas fechas, se reusa su enlace
  -- en lugar de mandarle dos al dueño.
  select token into tk from solicitudes_disponibilidad
   where reservacion_id = p_reserva and estado = 'enviada' and not revocado
     and llegada = r.fecha_llegada and salida = r.fecha_salida
     and (vence_en is null or vence_en > now())
   order by creada_en desc limit 1;
  if tk is not null then return tk; end if;

  tk := encode(extensions.gen_random_bytes(32), 'base64');
  tk := replace(replace(replace(tk, '+', '-'), '/', '_'), '=', '');

  insert into solicitudes_disponibilidad
    (token, reservacion_id, cabana_id, propietario_id, llegada, salida, personas,
     nota_equipo, creada_por, vence_en)
  values
    (tk, r.id, c.id, c.propietario_id, r.fecha_llegada, r.fecha_salida, r.personas,
     p_nota, mi_correo(), now() + make_interval(days => greatest(1, coalesce(p_dias, 7))));

  return tk;
end $$;

revoke execute on function pedir_disponibilidad(uuid, integer, text) from public, anon;
grant  execute on function pedir_disponibilidad(uuid, integer, text) to authenticated;

-- ---------------------------------------------------------------------------
-- 3. Lo que ve el propietario. Esta es la ÚNICA puerta para quien no entró
--    con usuario, así que devuelve lo mínimo indispensable.
-- ---------------------------------------------------------------------------
create or replace function solicitud_datos(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare s solicitudes_disponibilidad; c cabanas; p proveedores;
begin
  select * into s from solicitudes_disponibilidad where token = p_token;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  if s.revocado then return jsonb_build_object('error', 'revocado'); end if;
  if s.vence_en is not null and s.vence_en < now() then
    return jsonb_build_object('error', 'vencido');
  end if;

  select * into c from cabanas    where id = s.cabana_id;
  select * into p from proveedores where id = s.propietario_id;

  return jsonb_build_object(
    'ok',        true,
    'cabana',    coalesce(c.nombre, 'tu cabaña'),
    'zona',      c.zona,
    'propietario', coalesce(p.nombre, ''),
    'llegada',   s.llegada,
    'salida',    s.salida,
    'noches',    (s.salida - s.llegada),
    'personas',  s.personas,
    'pago',      s.precio_proveedor,
    'nota',      s.nota_equipo,
    'estado',    s.estado,
    'respuesta_nota', s.respuesta_nota,
    'respondida_en',  s.respondida_en);
end $$;

-- ---------------------------------------------------------------------------
-- 4. La respuesta del propietario
--    Si ya respondió, una segunda respuesta NO cambia nada: se le avisa que
--    ya está registrada y que si se equivocó hable con el equipo. Así un
--    doble toque en el celular no deshace una confirmación.
-- ---------------------------------------------------------------------------
create or replace function solicitud_responder(
  p_token     text,
  p_respuesta text,
  p_nota      text default null
) returns jsonb
language plpgsql
security definer
set search_path = public
as $$
declare s solicitudes_disponibilidad;
begin
  if p_respuesta not in ('disponible', 'no_disponible', 'con_condiciones', 'contactar') then
    return jsonb_build_object('error', 'respuesta_invalida');
  end if;

  select * into s from solicitudes_disponibilidad where token = p_token for update;
  if not found then return jsonb_build_object('error', 'no_existe'); end if;
  if s.revocado then return jsonb_build_object('error', 'revocado'); end if;
  if s.vence_en is not null and s.vence_en < now() then
    return jsonb_build_object('error', 'vencido');
  end if;
  if s.estado <> 'enviada' then
    return jsonb_build_object('error', 'ya_respondida', 'estado', s.estado);
  end if;

  update solicitudes_disponibilidad
     set estado = p_respuesta,
         respuesta_nota = nullif(btrim(coalesce(p_nota, '')), ''),
         respondida_en = now()
   where id = s.id;

  -- Si dijo que sí, la tarea de "confirmar con el propietario" se palomea
  -- sola: el equipo no tiene que volver a registrar lo mismo.
  if p_respuesta = 'disponible' and s.reservacion_id is not null then
    update checklist_reserva ch
       set hecho = true, hecho_en = now(), hecho_por = 'el propietario'
      from checklist_catalogo c
     where c.id = ch.catalogo_id
       and ch.reservacion_id = s.reservacion_id
       and c.clave = 'chk-propietario'
       and ch.hecho = false;

    update reservaciones
       set estado_comercial = case when estado_comercial in ('solicitud', 'consultando')
                                   then 'disponible' else estado_comercial end
     where id = s.reservacion_id;
  end if;

  return jsonb_build_object('ok', true, 'estado', p_respuesta);
end $$;

revoke execute on function solicitud_datos(text)                from public;
revoke execute on function solicitud_responder(text, text, text) from public;
grant  execute on function solicitud_datos(text)                to anon, authenticated;
grant  execute on function solicitud_responder(text, text, text) to anon, authenticated;

-- ---------------------------------------------------------------------------
-- 5. Lo que ve el equipo
-- ---------------------------------------------------------------------------
create or replace view v_solicitudes_disponibilidad as
select s.id, s.token, s.reservacion_id, s.estado, s.llegada, s.salida, s.personas,
       s.precio_proveedor, s.nota_equipo, s.respuesta_nota,
       s.creada_en, s.respondida_en, s.vence_en, s.revocado,
       c.nombre as cabana, c.zona,
       p.nombre as propietario, p.lada_pais, p.celular,
       r.folio, r.nombre as huesped,
       round(extract(epoch from (now() - s.creada_en)) / 3600) as horas_esperando
  from solicitudes_disponibilidad s
  join cabanas c on c.id = s.cabana_id
  left join proveedores p on p.id = s.propietario_id
  left join reservaciones r on r.id = s.reservacion_id
 where not s.revocado
 order by (s.estado = 'enviada') desc, s.creada_en desc;

grant select on v_solicitudes_disponibilidad to authenticated;

notify pgrst, 'reload schema';
