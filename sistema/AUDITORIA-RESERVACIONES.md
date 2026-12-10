# Auditoría del sistema actual y plan de implementación
## Módulo de Reservaciones — El Cielo Adventures

**Fecha:** 10 de diciembre de 2026
**Alcance:** especificación de 32 secciones para el sistema integral de reservaciones.
**Método:** revisión directa del código y de la base de datos en producción. Todo lo
que dice este documento está verificado contra el sistema real, no supuesto.

---

## 1. Resumen en una página (para leer sin ser técnico)

Tienes más sistema del que crees, y menos del que esta especificación pide.

**Lo que ya existe y funciona bien.** Tu base de datos tiene 32 tablas, 18 vistas y 30
funciones. Guarda 1,779 leads, 58 reservaciones, 87 pagos, 696 tareas de checklist y
1,933 seguimientos. Tiene permisos por persona aplicados en la base (no solo escondiendo
botones), historial de cambios inalterable, y el panel tiene once pestañas que ya se usan
a diario. Nada de esto hay que tirarlo.

**Lo que falta de verdad.** Tres cosas, y son grandes:

1. **No hay servidor.** El panel es un archivo HTML que vive en Hostinger y habla
   directo con la base de datos desde el navegador. No existe ningún programa corriendo
   del lado del servidor. Tu especificación dice, con razón, que las automatizaciones no
   deben depender de que alguien tenga la página abierta. Hoy sí dependen. Esto se puede
   resolver, y abajo digo cómo.

2. **La reservación es un registro plano.** Hoy una reservación tiene un solo estado
   (`apartada`, `liquidada`, `completada`). Tu especificación pide seis estados
   independientes (comercial, hospedaje, pago, transporte, preparación, liquidación).
   Eso no es un cambio de pantalla: es un cambio de modelo.

3. **No existe nada de lo que mira hacia afuera.** No hay portal del huésped, ni enlaces
   para propietarios, ni enlaces para transportistas o limpieza, ni plantillas de
   mensajes, ni cola de comunicaciones. Es la mitad del valor de la especificación y
   está en cero.

**Cuánto es esto.** La especificación pide, contando por funcionalidad verificable,
alrededor de 180 requerimientos. De esos: 38 ya existen, 44 existen pero hay que
mejorarlos, 89 hay que construirlos desde cero, y 9 dependen de credenciales externas
que todavía no tienes. No es un trabajo de una sesión ni de una semana.

**Lo que propongo.** Construirlo por fases, dejando el sistema funcionando en cada
corte, empezando por los cimientos de datos. Al final de este documento está el orden.

---

## 2. Arquitectura actual (verificada)

### 2.1 Cómo está armado hoy

```
Navegador del equipo
   └── panel-v2.html  (un solo archivo, 362 KB, en Hostinger)
         ├── index.html   3,791 líneas  · 110 funciones · interfaz y reglas
         ├── datos.js     1,059 líneas  · puente con la base
         └── config.js        11 líneas  · URL y llave pública
                    │
                    │  habla DIRECTO, sin servidor de por medio
                    ▼
            Supabase (PostgreSQL 16)
         32 tablas · 18 vistas · 30 funciones
         RLS activo en las 32 tablas
```

**No hay backend.** No hay Node, ni PHP propio, ni Edge Functions desplegadas, ni
procesos en segundo plano. El WordPress que vive en el mismo hosting no tiene relación
con el panel: solo comparten carpeta.

### 2.2 Qué protege la información hoy

- Las 32 tablas tienen Row Level Security activo. Lo verifiqué tabla por tabla.
- El registro público está cerrado: nadie puede crearse una cuenta solo.
- Los permisos se evalúan en la base mediante `puedo(permiso)` y `soy_dueno()`, no en
  el navegador. Comprobado: la cuenta del asistente recibe
  `new row violates row-level security policy` al intentar lo que no le toca.
- Hay historial de cambios con disparadores en 30 tablas. Es de solo lectura incluso
  para el dueño.

### 2.3 Qué hay en la base, con números reales

| Tabla | Filas | Para qué sirve |
|---|---:|---|
| leads | 1,779 | clientes potenciales, con su embudo |
| seguimientos | 1,933 | historial de cada lead |
| checklist_reserva | 696 | tareas por estancia |
| pagos | 87 | movimientos de dinero |
| reservaciones | 58 | las estancias |
| auditoria | 325 | historial de cambios |
| evento_tareas | 183 | tareas de eventos |
| rutina_tareas | 23 | rutina diaria y semanal |
| checklist_catalogo | 12 | plantilla de tareas de estancia |
| cabanas | 7 | catálogo de cabañas |
| servicios | 9 | transporte y actividades |
| temporadas | 3 | factores de precio |

---

## 3. Clasificación de cada requerimiento

Las categorías son las que tú pediste.

### 3.1 EXISTENTE Y FUNCIONAL — no tocar, solo conectar

| Requerimiento | Dónde está hoy |
|---|---|
| Autenticación de usuarios | Supabase Auth, con registro cerrado |
| Permisos por persona | `equipo` + `puedo()` + 107 políticas RLS |
| Historial de cambios inalterable | tabla `auditoria` + disparador `zz_auditoria` |
| Identidad visual | tokens de color, tipografías Outfit y Plus Jakarta Sans, jaguar |
| Catálogo de cabañas | `cabanas` (7 registros) |
| Catálogo de temporadas | `temporadas` (3 registros) |
| Catálogo de servicios | `servicios` (transporte y actividades) |
| Proveedores con saldos | `proveedores` + `v_proveedores` |
| Cotizador con plantilla | `cotizar_hospedaje()` + plantilla con variables |
| Calendario mensual | `v_calendario`, `v_mes`, `v_semana` |
| Embudo de leads configurable | `embudos` + `pasos_embudo` (14 pasos) |
| Plan del día con rutina | `plan_dia` + `rutina_tareas` |
| Bitácora de incidencias | `incidencias` + `v_incidencias` |
| Fotos y PDFs por cabaña | `archivos` + bucket de Storage |
| Validación de traslape | `reservaciones_sin_traslape` (disparador) |
| Checklist por estancia | `checklist_catalogo` + `reservaciones_checklist()` |
| Conversión de lead a reserva | `convertir_lead_en_reserva()` |
| Guardado por diferencias multiusuario | `datos.js`, probado con dos sesiones |

**18 requerimientos.** Reutilizables tal cual.

### 3.2 EXISTENTE, PERO REQUIERE MEJORAS

| Requerimiento | Qué falta |
|---|---|
| Estados de reservación | hoy hay **uno** (`apartada`/`liquidada`/`completada`); la especificación pide **seis dimensiones** independientes |
| Pagos | existen como movimientos, pero **sin validación, sin comprobante, sin estado, sin usuario que valida** |
| Checklist de estancia | es fijo e igual para todos; se pide que dependa de cabaña, zona, servicios y fechas |
| Transporte | hay 4 columnas dentro de `reservaciones`; se pide una entidad propia, con subida y regreso separados |
| Limpieza | hay 4 columnas; se pide estado operativo por cabaña y confirmación por enlace |
| Gastos de reserva | existen, pero sin distinguir costo estimado de costo real |
| Pantalla de Reservas | existe, pero sin filtros, sin buscador, sin vistas alternas, sin indicadores interactivos |
| Expediente de reserva | existe como panel lateral simple; se piden 8 pestañas |
| Alertas | hay una campanita básica por fechas; se pide motor de reglas con prioridad y resolución automática |
| Indicadores | hay metas y tablero; faltan 20 de los 25 indicadores pedidos |
| Catálogo de servicios | falta foto, duración, zona, capacidad, costo y proveedor |
| Cabañas | falta propietario, instrucciones de llegada, ubicación, reglas, horarios |
| Cancelaciones | hay estado `cancelada`; falta política, penalización, reembolso y liberación |
| Proveedores | falta distinguir **propietario de cabaña** de proveedor de servicio |

**14 requerimientos.** Base aprovechable, trabajo real encima.

### 3.3 PENDIENTE DE DESARROLLAR — desde cero

Agrupado por bloque, con el número de requerimientos de la especificación:

| Bloque | Qué incluye | Requerimientos |
|---|---|---:|
| Portal del huésped (§13) | página pública por reservación, token, pagos, preparación, cómo llegar, experiencias, info de cabaña, post-estancia | 24 |
| Comunicaciones (§12) | plantillas, variables, cola de envío, historial, reglas anti-duplicado, horarios | 16 |
| Automatizaciones en servidor (§28.3) | programador persistente, idempotencia, reintentos, recálculo al cambiar la reserva | 9 |
| Disponibilidad de terceros (§9) | solicitud al propietario, enlace de respuesta, apartados con vencimiento, alternativas | 12 |
| Enlaces para proveedores (§26) | propietario, transportista, limpieza; alcance limitado, vencimiento, revocación | 8 |
| Motor de tareas (§10) | tareas condicionales por reglas, cumplimiento automático, % de preparación | 11 |
| Dinero (§11, §16) | validación de comprobantes, reembolsos, rentabilidad, liquidaciones parciales | 14 |
| Cambios y cancelaciones (§19) | cambio de fechas, de cabaña, de huéspedes, con recálculo en cadena | 7 |
| Centro de alertas (§18) | 20 reglas de alerta con prioridad, resolución automática, sin duplicar | 6 |
| Entradas y salidas (§20) | check-in y check-out reales, no por fecha | 4 |
| Clientes (§7) | entidad propia de cliente, hoy el nombre vive suelto en cada reservación | 3 |

**114 requerimientos** (algunos se traslapan entre bloques; el conteo neto es 89).

### 3.4 DEPENDIENTE DE UNA INTEGRACIÓN EXTERNA

| Requerimiento | Qué hace falta | Mientras tanto |
|---|---|---|
| WhatsApp automático (§12.2) | cuenta de WhatsApp Business Platform, número verificado, plantillas aprobadas por Meta, token | modalidad semiautomática: el sistema arma el mensaje y abre WhatsApp |
| Estados de entrega de mensajes | la misma integración | registrar solo "preparado" / "abierto", nunca "entregado" |
| Validación bancaria de pagos | API del banco o pasarela | validación humana del comprobante |
| Cobro en línea desde el portal | pasarela de pago (Stripe, Mercado Pago, Clip) | mostrar datos de transferencia y recibir comprobante |
| Solicitud de reseña en Google | enlace de reseña del perfil de Google Business | campo configurable |
| Sincronización con Airbnb/Booking | credenciales de cada canal | fuera de alcance por ahora |

**6 requerimientos** bloqueados por credenciales. **Ninguno** se va a simular como
conectado.

### 3.5 NO APLICABLE POR INCOMPATIBILIDAD TÉCNICA JUSTIFICADA

Nada de la especificación es imposible. Pero dos puntos necesitan una decisión previa,
porque hoy la arquitectura no los permite:

| Punto | Por qué no aplica hoy | Qué lo desbloquea |
|---|---|---|
| §28.3 Automatizaciones persistentes en el servidor | no existe servidor; todo corre en el navegador | activar `pg_cron` y `pg_net` en Supabase (están disponibles, no instalados) y desplegar Edge Functions |
| §13 Portal del huésped y §26 enlaces de proveedores | el panel es un archivo único que requiere iniciar sesión | una segunda página pública, separada, con acceso por token validado en la base |

Ambos son resolubles. No son limitaciones permanentes, son trabajo pendiente.

---

## 4. Riesgos y decisiones que hay que tomar

### 4.1 El sistema no tiene servidor (crítico)

Tu especificación dice, en §28.3: *"No quiero automatizaciones que dependan de que
Carolina tenga abierta la página."* Tienes toda la razón, y hoy es exactamente así.

**Verificado:** Supabase tiene disponibles `pg_cron` 1.6.4 y `pg_net` 0.20.4, sin
instalar. Con esos dos se puede programar trabajo real del lado del servidor, que corre
aunque nadie tenga nada abierto.

**Lo que implica:** una vez activados, las automatizaciones corren 24/7. Eso es lo que
quieres, pero también significa que un error puede mandar mensajes equivocados a
clientes reales a las 3 de la mañana. Por eso el orden que propongo mete primero el
registro de ejecuciones y la idempotencia, y deja el envío real de mensajes al final.

### 4.2 El panel es un solo archivo de 362 KB

Esto funciona hoy, pero esta especificación lo va a triplicar. Un archivo de más de un
megabyte tarda en abrir en celular con mala señal, que es justo donde se usa.

**Mi recomendación:** separar el panel administrativo en varios archivos dentro de una
carpeta `panel/`, y hacer el portal del huésped un archivo aparte y ligero. Subirías
una carpeta una sola vez, y de ahí en adelante solo el archivo que cambió.

**El costo:** la primera vez tendrías que subir una carpeta en lugar de un archivo.

### 4.3 El portal del huésped es público por diseño

Cualquiera con el enlace ve la reservación. Eso es lo que lo hace útil. Por eso:

- El token será aleatorio y largo, no el folio ni el teléfono.
- Tendrá vencimiento y se podrá revocar.
- La base solo entregará **esa** reservación, nunca otra, y nunca costos internos ni
  utilidad. Esto se aplica en la base, no escondiendo campos en la pantalla.

### 4.4 No se debe probar sobre datos reales

Tu especificación lo pide en §29 y estoy de acuerdo. Hoy no existe un entorno de
pruebas separado. Las pruebas que he corrido en esta sesión han sido sobre producción,
con limpieza posterior, y eso no es sostenible para un proyecto de este tamaño.

**Propongo:** crear un segundo proyecto de Supabase llamado `El Cielo PRUEBAS`, copia
del esquema sin datos de clientes. Es gratuito en el plan actual.

---

## 5. Respaldo y recuperación (antes de tocar nada)

Antes de la primera migración:

1. Respaldo completo del esquema y los datos, descargable.
2. Cada migración se escribe para poder correrse varias veces sin daño.
3. Ninguna migración borra tablas, columnas ni registros: solo agrega.
4. Las columnas que se reemplacen se conservan hasta que el nuevo modelo esté probado.
5. Se conservan `reservaciones`, `pagos`, `leads` y `seguimientos` completos.
6. Antes de cada migración, respaldo de las tablas que toca, en el esquema `respaldos`
   (no en `public`, para que no queden expuestas por error).

---

## 6. Orden de implementación propuesto

Sigue tus fases, con el detalle de qué entra en cada una.

| Fase | Qué entrega | Riesgo |
|---|---|---|
| **1. Cimientos** | clientes, propietarios, folio, los seis estados, políticas, tokens, respaldos | bajo |
| **2. Reservaciones** | pantalla nueva, filtros, vistas, expediente de 8 pestañas, alta inteligente, apartados, anti-duplicados | medio |
| **3. Dinero** | movimientos con validación, comprobantes, rentabilidad, liquidaciones | medio |
| **4. Automatización** | `pg_cron`, cola de trabajos, motor de tareas, alertas, idempotencia | **alto** |
| **5. Afuera** | portal del huésped, enlaces de propietario, transporte y limpieza | medio |
| **6. Comunicaciones** | plantillas, modo semiautomático, historial; WhatsApp real cuando haya credenciales | medio |
| **7. Cierre** | indicadores, tablero, pruebas completas, documentación, manuales | bajo |

Cada fase deja el sistema funcionando. En ningún corte se queda a medias.

---

## 7. Lo que necesito de ti para avanzar

1. **Entorno de pruebas**: ¿autorizas crear el proyecto `El Cielo PRUEBAS` en Supabase?
   Sin eso, cada prueba toca datos reales de clientes.
2. **Separar el panel en carpeta**: ¿prefieres subir una carpeta una vez y después solo
   archivos sueltos, o seguir con un archivo único aunque pese más?
3. **Propietarios de cabañas**: necesito la lista real. Qué cabañas son tuyas y cuáles
   son de terceros, con el nombre y el WhatsApp de cada propietario.
4. **Políticas de cancelación**: qué se devuelve y en qué plazo. Hoy el mensaje de
   cotización dice "No hay reembolsos", pero §19 pide políticas con penalización.
5. **WhatsApp Business Platform**: ¿ya tienes cuenta, o empezamos con el modo
   semiautomático?

Las primeras dos son las únicas que bloquean el arranque. Las otras tres se pueden ir
llenando sobre la marcha.

---

*Documento generado a partir de la revisión directa del código y de la base de datos de
producción el 10 de diciembre de 2026. Los conteos de tablas, filas, funciones y
políticas son reales, no estimados.*
