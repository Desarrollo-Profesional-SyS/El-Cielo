-- ============================================================================
--  Migración 022 · El resumen de las 7:30 avisa de TODO
--  ---------------------------------------------------------------------------
--  El dueño preguntó: "cuando las personas pidan caballos, ¿a dónde me llega
--  la información?". Fui a ver y tenía razón en preocuparse: no llegaba a
--  ningún lado. Un tour pedido desde el portal, o un propietario que no
--  contesta, sólo se veían entrando a una bandeja dentro de Reservas. Si
--  nadie entraba, nadie se enteraba.
--
--  Ahora el resumen diario incluye las dos cosas, y además cualquier
--  incidencia que el equipo haya dejado sin resolver.
-- ============================================================================
set search_path = public;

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
     where v.fecha_llegada = p_fecha and v.estado <> 'cancelada'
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
     where v.fecha_salida = p_fecha and v.estado <> 'cancelada'
       and coalesce(v.borrador, false) = false
     order by v.nombre
  loop
    l := l || ('🧹 Sale hoy: ' || r.nombre || ' de ' || r.cab || ' · hay que limpiar');
    n := n + 1;
  end loop;

  -- Cabañas sin limpiar
  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña') as cab, v.fecha_salida
      from reservaciones v
      left join cabanas c on c.id = v.cabana_id
     where v.fecha_salida < p_fecha and v.fecha_salida >= p_fecha - 14
       and coalesce(v.limpieza_hecha, false) = false
       and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.fecha_salida
  loop
    l := l || ('🧽 Sin limpiar: ' || r.cab || ', salió ' ||
               to_char(r.fecha_salida, 'DD/MM') || ' (' || r.nombre || ')');
    n := n + 1;
  end loop;

  -- 4x4 sin confirmar
  for r in
    select v.nombre, v.fecha_llegada
      from reservaciones v
     where v.fecha_llegada between p_fecha and p_fecha + 7
       and coalesce(v.ocupa_transporte, false)
       and upper(coalesce(v.estado_transporte, '')) not in ('CONFIRMADO', 'PAGADO', 'NO APLICA')
       and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.fecha_llegada
  loop
    l := l || ('🚙 Falta confirmar el 4x4 de ' || r.nombre ||
               ' (llega ' || to_char(r.fecha_llegada, 'DD/MM') || ')');
    n := n + 1;
  end loop;

  -- ===== NUEVO: tours y experiencias que pidieron los huéspedes =====
  for r in
    select s.nombre_servicio, s.personas, s.creada,
           coalesce(cl.nombre, rv.nombre) as quien, rv.fecha_llegada
      from solicitudes_servicio s
      join reservaciones rv on rv.id = s.reservacion_id
      left join clientes cl on cl.id = rv.cliente_id
     where s.estado = 'pedida'
     order by s.creada
  loop
    l := l || ('🐴 ' || coalesce(r.quien, 'un huésped') || ' pidió ' || r.nombre_servicio ||
               coalesce(' para ' || r.personas || ' personas', '') ||
               coalesce(' · llega ' || to_char(r.fecha_llegada, 'DD/MM'), '') ||
               ' · NADIE le ha contestado');
    n := n + 1;
  end loop;

  -- ===== NUEVO: propietarios que no han contestado =====
  for r in
    select c.nombre as cabana, p.nombre as dueno, d.llegada,
           round(extract(epoch from (now() - d.creada_en)) / 3600) as horas
      from solicitudes_disponibilidad d
      join cabanas c on c.id = d.cabana_id
      left join proveedores p on p.id = d.propietario_id
     where d.estado = 'enviada' and not d.revocado
       and (d.vence_en is null or d.vence_en > now())
     order by d.creada_en
  loop
    l := l || ('🏚️ ' || coalesce(r.dueno, 'El dueño') || ' no ha contestado si ' || r.cabana ||
               ' está libre el ' || to_char(r.llegada, 'DD/MM') ||
               ' · lleva ' || r.horas || ' horas');
    n := n + 1;
  end loop;

  -- ===== NUEVO: propietarios que dijeron que NO o que hay que hablarles =====
  for r in
    select c.nombre as cabana, p.nombre as dueno, d.estado, d.llegada
      from solicitudes_disponibilidad d
      join cabanas c on c.id = d.cabana_id
      left join proveedores p on p.id = d.propietario_id
     where d.estado in ('no_disponible', 'con_condiciones', 'contactar')
       and not d.revocado
       and d.respondida_en > now() - interval '7 days'
     order by d.respondida_en desc
  loop
    l := l || ('🏚️ ' || coalesce(r.dueno, 'El dueño') || ' contestó por ' || r.cabana ||
               ' (' || to_char(r.llegada, 'DD/MM') || '): ' ||
               case r.estado when 'no_disponible'   then 'NO está libre'
                             when 'con_condiciones' then 'sí, pero con cambios'
                             else 'quiere que le hablen' end);
    n := n + 1;
  end loop;

  -- Saldos de quien llega pronto
  for r in
    select v.nombre, v.fecha_llegada, (dinero_reserva(v.id)->>'saldo')::numeric as saldo
      from reservaciones v
     where v.fecha_llegada between p_fecha and p_fecha + 7
       and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.fecha_llegada
  loop
    if r.saldo > 0 then
      l := l || ('💰 ' || r.nombre || ' debe $' || to_char(r.saldo, 'FM999G999G990') ||
                 ' y llega ' || to_char(r.fecha_llegada, 'DD/MM'));
      n := n + 1;
    end if;
  end loop;

  -- Comprobantes por revisar
  select count(*) into pend from pagos where estado = 'pendiente';
  if pend > 0 then
    l := l || ('📄 Hay ' || pend || ' comprobante' || case when pend = 1 then '' else 's' end ||
               ' esperando que lo revisen en el panel');
    n := n + 1;
  end if;

  -- ===== NUEVO: incidencias sin resolver =====
  select count(*) into pend from incidencias where coalesce(resuelta, false) = false;
  if pend > 0 then
    l := l || ('⚠️ ' || pend || ' incidencia' || case when pend = 1 then '' else 's' end ||
               ' sin resolver');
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
       'nadie llega ni sale hoy, no hay nada sin limpiar, nadie pidió nada y ' ||
       'no falta cobrar nada urgente.')::text, 0;
    return;
  end if;

  return query select
    ('El Cielo · pendientes del ' || to_char(p_fecha, 'DD/MM') || E'\n\n' ||
     array_to_string(l, E'\n'))::text, n;
end $$;

notify pgrst, 'reload schema';
