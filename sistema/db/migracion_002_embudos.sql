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
