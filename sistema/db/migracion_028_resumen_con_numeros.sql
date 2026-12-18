-- ============================================================================
--  Migración 028 · El resumen de las 7:30 trae los números y viene ordenado
--  ---------------------------------------------------------------------------
--  La dueña pidió que el resumen del grupo diga cuántos leads llegaron,
--  cuántas cotizaciones se hicieron y cuántas ventas se cerraron, día por día
--  de lunes a domingo (como el "cotizaciones realizadas vs completadas" que
--  llevaban antes a mano), y que deje de ser un bloque de texto corrido.
--
--  Qué cambia:
--    1. numeros_dia(fecha): leads, cotizaciones, ventas y monto vendido de un
--       día, con las MISMAS reglas que el Tablero del panel:
--         · Lead       = lead registrado ese día.
--         · Cotización = lead al que ese día se le mandó el paso 5 o 6 del
--                        embudo de Cabañas, o al que se le guardó una
--                        cotización o un enlace de cotización. Un lead cuenta
--                        una sola vez por día.
--         · Venta      = reservación de verdad (no cotización, no cancelada)
--                        el día que entró su PRIMER pago validado.
--       Los días se cuentan con la hora de aquí (America/Monterrey), no UTC.
--    2. texto_avisos_equipo(): mismo contenido que la 022, pero ordenado en
--       secciones (números, urgente hoy, operación, dinero, seguimiento) y con
--       la tabla de la semana en letra de máquina, que WhatsApp muestra
--       alineada cuando va entre ```.
--
--  No toca tablas ni datos. Se puede correr más de una vez.
-- ============================================================================
set search_path = public;

create or replace function hoy_local() returns date
language sql stable as $$ select (now() at time zone 'America/Monterrey')::date $$;

create or replace function numeros_dia(p_fecha date)
returns table (leads integer, cotizaciones integer, ventas integer, vendido numeric)
language sql
stable
set search_path = public
as $$
  with
  cot as (
    select 'l' || g.lead_id::text as k
      from seguimientos g
      join leads l on l.id = g.lead_id
     where g.tipo = 'envio' and g.paso in ('5', '6')
       and coalesce(l.embudo, 'cabanas') = 'cabanas'
       and (g.fecha at time zone 'America/Monterrey')::date = p_fecha
    union
    select coalesce('l' || c.lead_id::text, 'c' || c.id::text)
      from cotizaciones c
     where (c.creada_en at time zone 'America/Monterrey')::date = p_fecha
    union
    select coalesce('l' || r.lead_id::text, 'r' || r.id::text)
      from reservaciones r
     where coalesce(r.borrador, false)
       and (r.creado_en at time zone 'America/Monterrey')::date = p_fecha
  ),
  primera as (
    select r.id, r.total, min(p.fecha) as dia
      from reservaciones r
      join pagos p on p.reservacion_id = r.id and coalesce(p.estado, 'validado') = 'validado'
     where r.estado <> 'cancelada' and coalesce(r.borrador, false) = false
     group by r.id, r.total
  )
  select
    (select count(*) from leads l
      where (l.creado_en at time zone 'America/Monterrey')::date = p_fecha)::integer,
    (select count(*) from cot)::integer,
    (select count(*) from primera where dia = p_fecha)::integer,
    (select coalesce(sum(total), 0) from primera where dia = p_fecha)
$$;

revoke execute on function numeros_dia(date) from public, anon;
grant  execute on function numeros_dia(date) to authenticated;

-- La tabla de lunes a domingo, lista para WhatsApp.
create or replace function tabla_semana(p_fecha date)
returns text
language plpgsql
stable
set search_path = public
as $$
declare
  lunes date := p_fecha - ((extract(isodow from p_fecha)::int) - 1);
  hoy   date := hoy_local();
  d     date;
  n     record;
  tl    integer := 0; tc integer := 0; tv integer := 0;
  dias  text[] := array['Lun', 'Mar', 'Mié', 'Jue', 'Vie', 'Sáb', 'Dom'];
  out   text[] := '{}';
  fila  text;
begin
  out := out || (rpad('Día', 6) || lpad('Leads', 6) || lpad('Cotiz', 6) || lpad('Ventas', 7));
  out := out || repeat('-', 25);
  for i in 0 .. 6 loop
    d := lunes + i;
    if d > hoy then
      fila := rpad(dias[i + 1], 6) || lpad('·', 6) || lpad('·', 6) || lpad('·', 7);
    else
      select * into n from numeros_dia(d);
      tl := tl + n.leads; tc := tc + n.cotizaciones; tv := tv + n.ventas;
      fila := rpad(dias[i + 1] || case when d = p_fecha then ' ◀' else '' end, 6) ||
              lpad(n.leads::text, 6) || lpad(n.cotizaciones::text, 6) || lpad(n.ventas::text, 7);
    end if;
    out := out || fila;
  end loop;
  out := out || repeat('-', 25);
  out := out || (rpad('Total', 6) || lpad(tl::text, 6) || lpad(tc::text, 6) || lpad(tv::text, 7));
  return E'```\n' || array_to_string(out, E'\n') || E'\n```' ||
         E'\nLead → cotización: ' || case when tl > 0 then round(100.0 * tc / tl) || ' %' else '—' end ||
         ' · Cotización → venta: ' || case when tc > 0 then round(100.0 * tv / tc) || ' %' else '—' end;
end $$;

create or replace function texto_avisos_equipo(p_fecha date default hoy_local())
returns table (texto text, renglones integer)
language plpgsql
stable
set search_path = public
as $$
declare
  urg  text[] := '{}';   -- urgente hoy
  ope  text[] := '{}';   -- operación de la semana
  din  text[] := '{}';   -- dinero
  seg  text[] := '{}';   -- seguimiento de leads
  n    integer := 0;
  r    record;
  pend integer;
  ayer record;
  ini  date := date_trunc('month', p_fecha)::date;
  fin  date := (date_trunc('month', p_fecha) + interval '1 month')::date;
  cobrado numeric; vendido numeric; nvent integer;
  dias text[] := array['lunes', 'martes', 'miércoles', 'jueves', 'viernes', 'sábado', 'domingo'];
  t    text;
begin
  -- ===== URGENTE HOY =====
  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña por definir') as cab, v.personas, v.hora_llegada
      from reservaciones v left join cabanas c on c.id = v.cabana_id
     where v.fecha_llegada = p_fecha and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.hora_llegada nulls last, v.nombre
  loop
    urg := urg || ('🛎️ Llega: ' || r.nombre || ' · ' || r.cab ||
                   coalesce(' · ' || r.personas || ' pers.', '') || coalesce(' · ' || r.hora_llegada, ''));
  end loop;

  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña') as cab
      from reservaciones v left join cabanas c on c.id = v.cabana_id
     where v.fecha_salida = p_fecha and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.nombre
  loop
    urg := urg || ('🧹 Sale: ' || r.nombre || ' · ' || r.cab || ' · hay que limpiar');
  end loop;

  for r in
    select s.nombre_servicio, s.personas, coalesce(cl.nombre, rv.nombre) as quien, rv.fecha_llegada
      from solicitudes_servicio s
      join reservaciones rv on rv.id = s.reservacion_id
      left join clientes cl on cl.id = rv.cliente_id
     where s.estado = 'pedida'
     order by s.creada
  loop
    urg := urg || ('🐴 ' || coalesce(r.quien, 'Un huésped') || ' pidió ' || r.nombre_servicio ||
                   coalesce(' (' || r.personas || ' pers.)', '') ||
                   coalesce(' · llega ' || to_char(r.fecha_llegada, 'DD/MM'), '') || ' · NADIE le ha contestado');
  end loop;

  for r in
    select c.nombre as cabana, p.nombre as dueno, d.estado, d.llegada
      from solicitudes_disponibilidad d
      join cabanas c on c.id = d.cabana_id
      left join proveedores p on p.id = d.propietario_id
     where d.estado in ('no_disponible', 'con_condiciones', 'contactar')
       and not d.revocado and d.respondida_en > now() - interval '7 days'
     order by d.respondida_en desc
  loop
    urg := urg || ('🏚️ ' || coalesce(r.dueno, 'El dueño') || ' · ' || r.cabana ||
                   ' (' || to_char(r.llegada, 'DD/MM') || '): ' ||
                   case r.estado when 'no_disponible'   then 'NO está libre'
                                 when 'con_condiciones' then 'sí, pero con cambios'
                                 else 'quiere que le hablen' end);
  end loop;

  -- ===== OPERACIÓN =====
  for r in
    select v.nombre, coalesce(c.nombre, 'cabaña') as cab, v.fecha_salida
      from reservaciones v left join cabanas c on c.id = v.cabana_id
     where v.fecha_salida < p_fecha and v.fecha_salida >= p_fecha - 14
       and coalesce(v.limpieza_hecha, false) = false
       and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.fecha_salida
  loop
    ope := ope || ('🧽 Sin limpiar: ' || r.cab || ' · salió ' || to_char(r.fecha_salida, 'DD/MM') || ' (' || r.nombre || ')');
  end loop;

  for r in
    select v.nombre, v.fecha_llegada
      from reservaciones v
     where v.fecha_llegada between p_fecha and p_fecha + 7
       and coalesce(v.ocupa_transporte, false)
       and upper(coalesce(v.estado_transporte, '')) not in ('CONFIRMADO', 'PAGADO', 'NO APLICA')
       and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.fecha_llegada
  loop
    ope := ope || ('🚙 Confirmar 4x4: ' || r.nombre || ' · llega ' || to_char(r.fecha_llegada, 'DD/MM'));
  end loop;

  for r in
    select c.nombre as cabana, p.nombre as dueno, d.llegada,
           round(extract(epoch from (now() - d.creada_en)) / 3600) as horas
      from solicitudes_disponibilidad d
      join cabanas c on c.id = d.cabana_id
      left join proveedores p on p.id = d.propietario_id
     where d.estado = 'enviada' and not d.revocado and (d.vence_en is null or d.vence_en > now())
     order by d.creada_en
  loop
    ope := ope || ('🏚️ Sin respuesta: ' || coalesce(r.dueno, 'el dueño') || ' · ' || r.cabana ||
                   ' el ' || to_char(r.llegada, 'DD/MM') || ' · ' || r.horas || ' h');
  end loop;

  select count(*) into pend from incidencias where coalesce(resuelta, false) = false;
  if pend > 0 then
    ope := ope || ('⚠️ ' || pend || ' incidencia' || case when pend = 1 then '' else 's' end || ' sin resolver');
  end if;

  -- ===== DINERO =====
  for r in
    select v.nombre, v.fecha_llegada, (dinero_reserva(v.id)->>'saldo')::numeric as saldo
      from reservaciones v
     where v.fecha_llegada between p_fecha and p_fecha + 7
       and v.estado <> 'cancelada' and coalesce(v.borrador, false) = false
     order by v.fecha_llegada
  loop
    if r.saldo > 0 then
      din := din || ('💰 ' || r.nombre || ' debe $' || to_char(r.saldo, 'FM999G999G990') ||
                     ' · llega ' || to_char(r.fecha_llegada, 'DD/MM'));
    end if;
  end loop;

  select count(*) into pend from pagos where estado = 'pendiente';
  if pend > 0 then
    din := din || ('📄 ' || pend || ' comprobante' || case when pend = 1 then '' else 's' end || ' por revisar en el panel');
  end if;

  -- ===== SEGUIMIENTO =====
  select count(*) into pend
    from leads where estado = 'activo' and proxima_fecha is not null and proxima_fecha < p_fecha;
  if pend > 0 then
    seg := seg || ('💬 ' || pend || ' lead' || case when pend = 1 then '' else 's' end || ' con el seguimiento vencido');
  end if;

  n := coalesce(array_length(urg, 1), 0) + coalesce(array_length(ope, 1), 0) +
       coalesce(array_length(din, 1), 0) + coalesce(array_length(seg, 1), 0);

  -- ===== ARMAR EL MENSAJE =====
  select * into ayer from numeros_dia(p_fecha - 1);

  -- (alias rv, no r: r es la variable de los ciclos de arriba)
  select coalesce(sum(p.monto), 0) into cobrado
    from pagos p left join reservaciones rv on rv.id = p.reservacion_id
   where coalesce(p.estado, 'validado') = 'validado' and p.fecha >= ini and p.fecha < fin
     and (rv.id is null or (rv.estado <> 'cancelada' and coalesce(rv.borrador, false) = false));

  select count(*), coalesce(sum(x.total), 0) into nvent, vendido
    from (select rv.total, min(p.fecha) as dia
            from reservaciones rv
            join pagos p on p.reservacion_id = rv.id and coalesce(p.estado, 'validado') = 'validado'
           where rv.estado <> 'cancelada' and coalesce(rv.borrador, false) = false
           group by rv.id, rv.total) x
   where x.dia >= ini and x.dia < fin;

  t := '🌲 *EL CIELO · ' || upper(dias[extract(isodow from p_fecha)::int]) || ' ' || to_char(p_fecha, 'DD/MM') || '*' ||
       E'\n\n📊 *NÚMEROS DE AYER* (' || dias[extract(isodow from p_fecha - 1)::int] || ')' ||
       E'\n🙋 Leads: *' || ayer.leads || '*   🧾 Cotizaciones: *' || ayer.cotizaciones ||
       '*   ✅ Ventas: *' || ayer.ventas || '*' ||
       case when ayer.vendido > 0 then ' ($' || to_char(ayer.vendido, 'FM999G999G990') || ')' else '' end ||
       E'\n\n*Semana de lunes a domingo*\n' || tabla_semana(p_fecha - 1) ||
       E'\n\n💵 *DINERO DEL MES*' ||
       E'\nVendido: *$' || to_char(vendido, 'FM999G999G990') || '* en ' || nvent || ' venta' || case when nvent = 1 then '' else 's' end ||
       E'\nCobrado: *$' || to_char(cobrado, 'FM999G999G990') || '*' ||
       E'\n(Las metas y las alertas del mes están en el Tablero del panel)';

  if coalesce(array_length(urg, 1), 0) > 0 then
    t := t || E'\n\n🚨 *URGENTE HOY*\n' || array_to_string(urg, E'\n');
  end if;
  if coalesce(array_length(ope, 1), 0) > 0 then
    t := t || E'\n\n🏕️ *OPERACIÓN*\n' || array_to_string(ope, E'\n');
  end if;
  if coalesce(array_length(din, 1), 0) > 0 then
    t := t || E'\n\n💰 *POR COBRAR*\n' || array_to_string(din, E'\n');
  end if;
  if coalesce(array_length(seg, 1), 0) > 0 then
    t := t || E'\n\n📲 *SEGUIMIENTO*\n' || array_to_string(seg, E'\n');
  end if;
  if n = 0 then
    t := t || E'\n\n✅ Todo tranquilo: nadie llega ni sale hoy, no hay nada sin limpiar y no falta cobrar nada urgente.';
  end if;

  return query select t, n;
end $$;

-- El generador de la 017 llama texto_avisos_equipo(p_fecha) con current_date;
-- a las 7:30 (13:30 UTC) es el mismo día aquí y allá, así que no cambia.

notify pgrst, 'reload schema';
