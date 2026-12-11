-- ============================================================================
--  Migración 018 · No hay cambios ni reembolsos
--  ---------------------------------------------------------------------------
--  Regla del negocio, dicha por el dueño: El Cielo Adventures NO hace cambios
--  de fecha ni de cabaña, y NO devuelve dinero. Cuando alguien aparta, se
--  pagan camionetas y se deja de ofrecer esa cabaña a otras personas.
--
--  Por eso el sistema no debe tener estados, pantallas ni textos que ofrezcan
--  una devolución, ni siquiera como posibilidad. Si el sistema lo insinúa, el
--  cliente lo va a pedir.
--
--  Lo que SÍ se conserva:
--    · Cancelar una reservación. Cancelar existe; devolver el dinero, no.
--    · Corregir un pago mal capturado (revertir_pago). Eso es arreglar un
--      error de dedo del equipo, no devolverle dinero a nadie, y por eso
--      ahora se llama "corrección" en todos lados.
--    · El cálculo de cuánto quedó a favor si alguien pagó de más. Es un hecho
--      aritmético que hay que ver para resolverlo con el cliente (abonarlo a
--      otra cosa), no una promesa de devolución.
--
--  Comprobado antes de aplicar: ninguna reservación está en un estado de
--  reembolso, no hay pagos negativos y no hay reversiones. Nada que migrar.
-- ============================================================================
set search_path = public;

-- ---------------------------------------------------------------------------
-- 1. Los estados de reembolso dejan de existir
-- ---------------------------------------------------------------------------
do $$
declare n integer;
begin
  select count(*) into n from reservaciones
   where estado_pago in ('reembolso_pendiente', 'reembolsada_parcial', 'reembolsada');
  if n > 0 then
    raise exception 'Hay % reservaciones en estado de reembolso. Revisarlas a mano antes de quitar el estado.', n;
  end if;
end $$;

alter table reservaciones drop constraint if exists reservaciones_estado_pago_ck;
alter table reservaciones add constraint reservaciones_estado_pago_ck
  check (estado_pago in ('sin_pago', 'parcial', 'pagada', 'vencida'));

comment on column reservaciones.estado_pago is
  'Cómo va el cobro. No hay estados de reembolso: El Cielo no devuelve dinero.';

-- ---------------------------------------------------------------------------
-- 2. La reversión de un pago es una CORRECCIÓN, no una devolución
--    Misma mecánica de siempre (nunca se borra un pago, se crea el contrario),
--    pero con el nombre correcto para que nadie la confunda.
-- ---------------------------------------------------------------------------
comment on column pagos.revertido_de is
  'Si esta fila corrige un pago mal capturado, el id del pago que corrige. No es una devolución al cliente.';

notify pgrst, 'reload schema';
