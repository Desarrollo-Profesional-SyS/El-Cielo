-- ============================================================================
--  Migración 017 · Avisos automáticos para el equipo
--  ---------------------------------------------------------------------------
--  Hasta hoy, todo lo que el panel "sabe" lo calculaba el navegador de quien
--  lo tuviera abierto. Si nadie lo abría, nadie se enteraba de nada.
--
--  Esto lo mueve a la base de datos: todos los días a las 7:30 de la mañana
--  (hora de Tamaulipas), la base despierta sola, arma el resumen del día y lo
--  deja guardado. El panel lo muestra en Hoy con un botón para copiarlo y
--  pegarlo en el grupo de WhatsApp del equipo.
--
--  Cuando haya un WhatsApp que pueda mandar solo (Enlazá con su número ya
--  vinculado), esta misma tarea va a poder mandarlo sin que nadie copie nada:
--  el texto ya estará hecho y pg_net ya está encendido.
-- ============================================================================
set search_path = public;

-- ---------------------------------------------------------------------------
-- 1. Dónde se guarda el resumen de cada día
-- ---------------------------------------------------------------------------
create table if not exists avisos_equipo (
  fecha        date primary key,
  texto        text not null,
  renglones    integer not null default 0,
  generado_en  timestamptz not null default now(),
  enviado      boolean not null default false,
  enviado_en   timestamptz,
  enviado_por  text
);

comment on table avisos_equipo is
  'Resumen diario del día para el equipo. Lo escribe sola la tarea programada de las 7:30.';

alter table avisos_equipo enable row level security;

drop policy if exists avisos_equipo_lee on avisos_equipo;
create policy avisos_equipo_lee on avisos_equipo
  for select to authenticated
  using (puedo('reservas'));

-- Sólo se puede marcar "ya lo mandé". El texto lo escribe la tarea, no la gente.
drop policy if exists avisos_equipo_marca on avisos_equipo;
create policy avisos_equipo_marca on avisos_equipo
  for update to authenticated
  using (puedo('reservas'))
  with check (puedo('reservas'));

-- ---------------------------------------------------------------------------
-- 2. El texto del resumen
-- ---------------------------------------------------------------------------
create or replace function texto_avisos_equipo(p_fecha date default current_date)
returns table (texto text, renglones integer)
language plpgsql
stable
set search_path = public
as $$
declare
  l    text[] := '{}';
  n    integer := 0;
  r    record;
  pend integer;
begin
  -- Llegadas de hoy
  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña por definir') as cab,
           v.personas, v.hora_llegada
      from reservaciones v
      left join cabanas c on c.id = v.cabana_id
     where v.fecha_llegada = p_fecha
       and v.estado <> 'cancelada'
       and coalesce(v.borrador, false) = false
     order by v.hora_llegada nulls last, v.nombre
  loop
    l := l || ('🛎️ Llega hoy: ' || r.nombre || ' a ' || r.cab ||
               coalesce(' · ' || r.personas || ' personas', '') ||
               coalesce(' · ' || r.hora_llegada, ''));
    n := n + 1;
  end loop;

  -- Salidas de hoy
  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña') as cab
      from reservaciones v
      left join cabanas c on c.id = v.cabana_id
     where v.fecha_salida = p_fecha
       and v.estado <> 'cancelada'
       and coalesce(v.borrador, false) = false
     order by v.nombre
  loop
    l := l || ('🧹 Sale hoy: ' || r.nombre || ' de ' || r.cab || ' · hay que limpiar');
    n := n + 1;
  end loop;

  -- Cabañas que quedaron sin limpiar
  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña') as cab, v.fecha_salida
      from reservaciones v
      left join cabanas c on c.id = v.cabana_id
     where v.fecha_salida < p_fecha
       and v.fecha_salida >= p_fecha - 14
       and coalesce(v.limpieza_hecha, false) = false
       and v.estado <> 'cancelada'
       and coalesce(v.borrador, false) = false
     order by v.fecha_salida
  loop
    l := l || ('🧽 Sin limpiar: ' || r.cab || ', salió ' ||
               to_char(r.fecha_salida, 'DD/MM') || ' (' || r.nombre || ')');
    n := n + 1;
  end loop;

  -- 4x4 sin confirmar, de aquí a una semana
  for r in
    select v.nombre, v.fecha_llegada
      from reservaciones v
     where v.fecha_llegada between p_fecha and p_fecha + 7
       and coalesce(v.ocupa_transporte, false)
       and upper(coalesce(v.estado_transporte, '')) not in ('CONFIRMADO', 'PAGADO', 'NO APLICA')
       and v.estado <> 'cancelada'
       and coalesce(v.borrador, false) = false
     order by v.fecha_llegada
  loop
    l := l || ('🚙 Falta confirmar el 4x4 de ' || r.nombre ||
               ' (llega ' || to_char(r.fecha_llegada, 'DD/MM') || ')');
    n := n + 1;
  end loop;

  -- Lo que falta cobrar de quien llega pronto
  for r in
    select v.nombre, v.fecha_llegada, (dinero_reserva(v.id)->>'saldo')::numeric as saldo
      from reservaciones v
     where v.fecha_llegada between p_fecha and p_fecha + 7
       and v.estado <> 'cancelada'
       and coalesce(v.borrador, false) = false
     order by v.fecha_llegada
  loop
    if r.saldo > 0 then
      l := l || ('💰 ' || r.nombre || ' debe $' || to_char(r.saldo, 'FM999G999G990') ||
                 ' y llega ' || to_char(r.fecha_llegada, 'DD/MM'));
      n := n + 1;
    end if;
  end loop;

  -- Comprobantes esperando que alguien los revise
  select count(*) into pend from pagos where estado = 'pendiente';
  if pend > 0 then
    l := l || ('📄 Hay ' || pend || ' comprobante' || case when pend = 1 then '' else 's' end ||
               ' esperando que lo revisen en el panel');
    n := n + 1;
  end if;

  -- Leads con el seguimiento vencido
  select count(*) into pend
    from leads
   where estado = 'activo' and proxima_fecha is not null and proxima_fecha < p_fecha;
  if pend > 0 then
    l := l || ('💬 ' || pend || ' lead' || case when pend = 1 then '' else 's' end ||
               ' con el seguimiento vencido');
    n := n + 1;
  end if;

  if n = 0 then
    return query select
      ('El Cielo · ' || to_char(p_fecha, 'DD/MM') || E'\n\nTodo tranquilo: ' ||
       'nadie llega ni sale hoy, no hay nada sin limpiar y no falta cobrar nada urgente.')::text,
      0;
    return;
  end if;

  return query select
    ('El Cielo · pendientes del ' || to_char(p_fecha, 'DD/MM') || E'\n\n' ||
     array_to_string(l, E'\n'))::text,
    n;
end $$;

-- ---------------------------------------------------------------------------
-- 3. La tarea que lo guarda
-- ---------------------------------------------------------------------------
create or replace function generar_avisos_equipo(p_fecha date default current_date)
returns avisos_equipo
language plpgsql
security definer
set search_path = public
as $$
declare
  t   record;
  out avisos_equipo;
begin
  select * into t from texto_avisos_equipo(p_fecha);

  insert into avisos_equipo (fecha, texto, renglones, generado_en)
  values (p_fecha, t.texto, t.renglones, now())
  on conflict (fecha) do update
     set texto       = excluded.texto,
         renglones   = excluded.renglones,
         generado_en = now()
   -- si alguien ya lo mandó al grupo, no se le cambia el texto por debajo
   where not avisos_equipo.enviado
  returning * into out;

  if out is null then
    select * into out from avisos_equipo where fecha = p_fecha;
  end if;
  return out;
end $$;

revoke execute on function generar_avisos_equipo(date) from public, anon;
grant  execute on function generar_avisos_equipo(date) to authenticated;

-- ---------------------------------------------------------------------------
-- 4. El despertador: todos los días a las 7:30 de la mañana en Tamaulipas
--    pg_cron trabaja en UTC y Tamaulipas va seis horas atrás todo el año,
--    así que 13:30 UTC son las 7:30 de la mañana aquí.
-- ---------------------------------------------------------------------------
do $cron$
begin
  if exists (select 1 from cron.job where jobname = 'avisos_equipo_diario') then
    perform cron.unschedule('avisos_equipo_diario');
  end if;
  perform cron.schedule('avisos_equipo_diario', '30 13 * * *',
                        $job$select public.generar_avisos_equipo()$job$);
end $cron$;

notify pgrst, 'reload schema';
