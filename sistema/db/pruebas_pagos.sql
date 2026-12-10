-- Pruebas del motor de pagos. Solo para la base de PRUEBAS.
-- Devuelve una tabla: qué se probó y si pasó.

create or replace function _pruebas_pagos()
returns table(n int, prueba text, resultado text)
language plpgsql as $prueba$
declare
  cab   int;
  res   uuid;
  tok   text;
  tok2  text;
  res2  uuid;
  d     jsonb;
  j     jsonb;
  pid   bigint;
  pid2  bigint;
  paso  int := 0;
  msg   text;
begin
  -- ---------- preparar ----------
  -- Hacerse pasar por el dueño, como si hubiera iniciado sesión en el panel.
  -- Así se prueban las funciones con los permisos que de verdad usan.
  select correo into msg from equipo where es_dueno limit 1;
  perform set_config('request.jwt.claims', json_build_object('email', msg)::text, true);
  perform set_config('app.migracion', 'on', true);
  delete from pagos where reservacion_id in (select id from reservaciones where nombre like 'PRUEBA%');
  delete from reserva_acceso where reservacion_id in (select id from reservaciones where nombre like 'PRUEBA%');
  delete from reservaciones where nombre like 'PRUEBA%';
  delete from cuentas_bancarias where banco = 'BANCO DE PRUEBA';
  delete from cabanas where nombre = 'PRUEBA Cabaña';

  insert into cabanas (nombre, ubicacion, capacidad, precio_base, personas_incluidas, extra_persona, zona, clave)
  values ('PRUEBA Cabaña', 'San José', 6, 5000, 4, 500, 'alta', 'cab-prueba')
  returning id into cab;

  insert into cuentas_bancarias (banco, beneficiario, clabe, activa, clave)
  values ('BANCO DE PRUEBA', 'El Cielo Adventures SA', '012345678901234567', true, 'cta-prueba');

  insert into reservaciones (nombre, lada_pais, celular, cabana_id, personas,
                             fecha_llegada, fecha_salida, total, estado, origen,
                             anticipo_requerido, limite_anticipo, estado_comercial, estado_pago)
  values ('PRUEBA Juan Pérez', '52', '8311234567', cab, 4,
          current_date + 20, current_date + 22, 10000, 'apartada', 'Directa',
          3000, current_date + 5, 'esperando_anticipo', 'sin_pago')
  returning id into res;

  insert into reservaciones (nombre, lada_pais, cabana_id, personas,
                             fecha_llegada, fecha_salida, total, estado, origen)
  values ('PRUEBA Otra Persona', '52', cab, 2,
          current_date + 60, current_date + 61, 4000, 'apartada', 'Directa')
  returning id into res2;

  tok  := nuevo_token_acceso(res,  'huesped', 90);
  tok2 := nuevo_token_acceso(res2, 'huesped', 90);

  -- ---------- 1. saldo inicial ----------
  paso := paso + 1; d := dinero_reserva(res);
  return query select paso, 'Saldo inicial: debe 10,000 y nada pagado',
    case when (d->>'total')::numeric = 10000 and (d->>'saldo')::numeric = 10000
          and (d->>'neto')::numeric = 0 and d->>'estado' = 'sin_pago'
         then 'BIEN' else 'MAL: ' || d::text end;

  -- ---------- 2. el huésped sube un comprobante ----------
  paso := paso + 1;
  j := portal_comprobante(tok, 3000, current_date, 'transferencia', 'REF-001',
                          'comprobantes/prueba.jpg', 'image/jpeg', null, null);
  pid := (j->>'id')::bigint;
  d := dinero_reserva(res);
  return query select paso, 'Comprobante subido: NO debe mover el saldo',
    case when (j->>'ok')::boolean and (d->>'saldo')::numeric = 10000
          and (d->>'reportado')::numeric = 3000 and d->>'estado' = 'por_validar'
         then 'BIEN' else 'MAL: saldo=' || (d->>'saldo') || ' reportado=' || (d->>'reportado') end;

  -- ---------- 3. mandarlo dos veces no crea dos pagos ----------
  paso := paso + 1;
  j := portal_comprobante(tok, 3000, current_date, 'transferencia', 'REF-001',
                          'comprobantes/prueba.jpg', 'image/jpeg', null, null);
  return query select paso, 'Doble clic: no debe crear un segundo pago',
    case when coalesce((j->>'repetido')::boolean, false)
          and (select count(*) from pagos where reservacion_id = res) = 1
         then 'BIEN' else 'MAL: se crearon ' ||
              (select count(*) from pagos where reservacion_id = res)::text || ' pagos' end;

  -- ---------- 4. el equipo lo valida ----------
  paso := paso + 1;
  j := validar_pago(pid, null);
  d := dinero_reserva(res);
  return query select paso, 'Validado: ahora sí baja el saldo a 7,000',
    case when (d->>'saldo')::numeric = 7000 and (d->>'neto')::numeric = 3000
          and (d->>'anticipo_cubierto')::boolean and (d->>'avance')::int = 30
         then 'BIEN' else 'MAL: ' || d::text end;

  -- ---------- 5. la reserva avanza sola a confirmada ----------
  paso := paso + 1;
  return query select paso, 'Con el anticipo cubierto, la reserva se confirma sola',
    case when (select estado_comercial from reservaciones where id = res) = 'confirmada'
         then 'BIEN' else 'MAL: quedó en ' ||
              (select estado_comercial from reservaciones where id = res) end;

  -- ---------- 6. abono parcial ----------
  paso := paso + 1;
  j := portal_comprobante(tok, 2000, current_date, 'transferencia', 'REF-002', null, null, null, null);
  pid2 := (j->>'id')::bigint;
  perform validar_pago(pid2, null);
  d := dinero_reserva(res);
  return query select paso, 'Abono parcial: 5,000 pagados, 5,000 de saldo',
    case when (d->>'neto')::numeric = 5000 and (d->>'saldo')::numeric = 5000
          and d->>'estado' = 'parcial'
         then 'BIEN' else 'MAL: ' || d::text end;

  -- ---------- 7. rechazar exige motivo ----------
  paso := paso + 1;
  j := portal_comprobante(tok, 1000, current_date, 'transferencia', 'REF-003', null, null, null, null);
  begin
    perform rechazar_pago((j->>'id')::bigint, '   ');
    return query select paso, 'Rechazar sin motivo: debe impedirse', 'MAL: lo dejó pasar';
  exception when others then
    return query select paso, 'Rechazar sin motivo: debe impedirse', 'BIEN';
  end;

  -- ---------- 8. rechazar con motivo ----------
  paso := paso + 1;
  perform rechazar_pago((j->>'id')::bigint, 'La transferencia no llegó al banco');
  d := dinero_reserva(res);
  return query select paso, 'Rechazado: no cuenta como dinero',
    case when (d->>'neto')::numeric = 5000 and (d->>'rechazado')::numeric = 1000
         then 'BIEN' else 'MAL: neto=' || (d->>'neto') end;

  -- ---------- 9. pagar de más ----------
  paso := paso + 1;
  j := registrar_pago_manual(res, 6000, current_date, 'efectivo', 'liquidacion', 'REF-004', null, null);
  d := dinero_reserva(res);
  return query select paso, 'Pagó de más: saldo en cero y 1,000 a favor',
    case when (d->>'saldo')::numeric = 0 and (d->>'a_favor')::numeric = 1000
          and d->>'estado' = 'pagada'
         then 'BIEN' else 'MAL: saldo=' || (d->>'saldo') || ' a_favor=' || (d->>'a_favor') end;

  -- ---------- 10. el estado de la reserva se actualiza solo ----------
  paso := paso + 1;
  return query select paso, 'La reservación queda marcada como pagada',
    case when (select estado_pago from reservaciones where id = res) = 'pagada'
         then 'BIEN' else 'MAL: ' || (select estado_pago from reservaciones where id = res) end;

  -- ---------- 11. revertir un pago validado ----------
  paso := paso + 1;
  begin
    perform revertir_pago(pid, 'prueba');
    return query select paso, 'Revertir sin ser dueño: debe impedirse', 'MAL: lo dejó pasar';
  exception when others then
    return query select paso, 'Revertir sin ser dueño: debe impedirse', 'BIEN';
  end;

  -- ---------- 12. el portal entrega SOLO su reservación ----------
  paso := paso + 1;
  j := portal_datos(tok);
  return query select paso, 'El portal entrega la reservación del enlace',
    case when (j->>'ok')::boolean and j->>'nombre' = 'PRUEBA Juan Pérez'
         then 'BIEN' else 'MAL: ' || coalesce(j->>'nombre', j::text) end;

  paso := paso + 1;
  j := portal_datos(tok2);
  return query select paso, 'Otro enlace entrega OTRA reservación, no la primera',
    case when j->>'nombre' = 'PRUEBA Otra Persona'
         then 'BIEN' else 'MAL: ' || coalesce(j->>'nombre', j::text) end;

  -- ---------- 13. el portal no filtra información interna ----------
  paso := paso + 1;
  j := portal_datos(tok);
  return query select paso, 'El portal no entrega costos, utilidad ni notas internas',
    case when not (j::text ilike '%utilidad%' or j::text ilike '%costo%'
                   or j::text ilike '%comision%' or j::text ilike '%propietario%')
         then 'BIEN' else 'MAL: se filtró algo interno' end;

  -- ---------- 14. token inventado ----------
  paso := paso + 1;
  j := portal_datos('inventado-no-existe-123');
  return query select paso, 'Token inventado: no entrega nada',
    case when j->>'error' = 'no_existe' then 'BIEN' else 'MAL: ' || j::text end;

  -- ---------- 15. token revocado ----------
  paso := paso + 1;
  update reserva_acceso set revocado = true where token = tok2;
  j := portal_datos(tok2);
  return query select paso, 'Enlace revocado: deja de abrir',
    case when j->>'error' = 'revocado' then 'BIEN' else 'MAL: ' || j::text end;

  -- ---------- 16. token vencido ----------
  paso := paso + 1;
  update reserva_acceso set vence_en = now() - interval '1 day' where token = tok;
  j := portal_datos(tok);
  return query select paso, 'Enlace vencido: deja de abrir',
    case when j->>'error' = 'vencido' then 'BIEN' else 'MAL: ' || j::text end;
  update reserva_acceso set vence_en = now() + interval '90 days' where token = tok;

  -- ---------- 17. con enlace vencido tampoco se puede subir comprobante ----------
  paso := paso + 1;
  update reserva_acceso set vence_en = now() - interval '1 day' where token = tok;
  j := portal_comprobante(tok, 500, current_date, 'transferencia', 'X', null, null, null, null);
  return query select paso, 'Enlace vencido: tampoco deja subir comprobantes',
    case when j->>'error' = 'sin_acceso' then 'BIEN' else 'MAL: ' || j::text end;
  update reserva_acceso set vence_en = now() + interval '90 days' where token = tok;

  -- ---------- 18. importes absurdos ----------
  paso := paso + 1;
  j := portal_comprobante(tok, -500, current_date, 'transferencia', 'Y', null, null, null, null);
  return query select paso, 'Importe negativo: se rechaza',
    case when j->>'error' = 'monto_invalido' then 'BIEN' else 'MAL: ' || j::text end;

  -- ---------- 19. reserva cancelada ----------
  paso := paso + 1;
  update reservaciones set estado_comercial = 'cancelada' where id = res;
  j := portal_comprobante(tok, 500, current_date, 'transferencia', 'Z', null, null, null, null);
  return query select paso, 'Reservación cancelada: no pide más pagos',
    case when j->>'error' = 'cancelada' then 'BIEN' else 'MAL: ' || j::text end;
  update reservaciones set estado_comercial = 'confirmada' where id = res;

  -- ---------- 20. la bandeja del equipo ve lo pendiente ----------
  paso := paso + 1;
  j := portal_comprobante(tok, 777, current_date, 'transferencia', 'REF-BANDEJA', null, null, null, null);
  return query select paso, 'La bandeja muestra el comprobante por validar',
    case when exists (select 1 from v_comprobantes_pendientes
                       where reservacion_id = res and monto = 777)
         then 'BIEN' else 'MAL: no apareció en la bandeja' end;

  -- ---------- 21. sin haber iniciado sesión, nada ----------
  paso := paso + 1;
  perform set_config('request.jwt.claims', '', true);
  begin
    perform validar_pago(pid, null);
    return query select paso, 'Sin sesión: no se puede validar un pago', 'MAL: lo dejó pasar';
  exception when others then
    return query select paso, 'Sin sesión: no se puede validar un pago', 'BIEN';
  end;

  paso := paso + 1;
  begin
    perform nuevo_token_acceso(res, 'huesped', 30);
    return query select paso, 'Sin sesión: no se pueden generar enlaces', 'MAL: lo dejó pasar';
  exception when others then
    return query select paso, 'Sin sesión: no se pueden generar enlaces', 'BIEN';
  end;

  -- ...pero el huésped sí puede ver su portal, que es el punto
  paso := paso + 1;
  j := portal_datos(tok);
  return query select paso, 'Sin sesión, el huésped SÍ ve su portal con su enlace',
    case when (j->>'ok')::boolean then 'BIEN' else 'MAL: ' || j::text end;

  -- volver a ser el dueño para limpiar
  select correo into msg from equipo where es_dueno limit 1;
  perform set_config('request.jwt.claims', json_build_object('email', msg)::text, true);

  -- ---------- limpiar ----------
  perform set_config('app.migracion', 'on', true);
  delete from pagos where reservacion_id in (res, res2);
  delete from reserva_acceso where reservacion_id in (res, res2);
  delete from reservaciones where id in (res, res2);
  delete from cuentas_bancarias where banco = 'BANCO DE PRUEBA';
  delete from cabanas where id = cab;
end $prueba$;

select n, prueba, resultado from _pruebas_pagos() order by n;
