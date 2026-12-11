# Automatizar los mensajes del embudo

*Escrito el 11 de diciembre de 2026. Esto responde a: "si puedes me encantaría
que los mensajes se automatizaran, dime qué hacer".*

---

## Primero, la verdad de por qué hoy no se puede

El panel es un archivo que vive en tu hosting y **se ejecuta en el celular o
la computadora de quien lo abre**. No hay una máquina de El Cielo prendida
las 24 horas. O sea:

- Si nadie abre el panel, no hay nada corriendo que pueda mandar un mensaje.
- El botón de WhatsApp del panel abre WhatsApp con el texto ya escrito, pero
  **alguien tiene que picarle a enviar**. Así funcionan las ligas `wa.me`:
  nunca mandan solas. No es un límite del panel, es de WhatsApp.

Entonces, para que los mensajes salgan solos hacen falta **dos cosas que hoy
no existen**, y las dos se pueden conseguir.

---

## Lo que hace falta

### 1. Algo que despierte solo todos los días

Tu base de datos (Supabase) puede hacerlo ella misma. Trae dos herramientas
que **están disponibles pero apagadas**:

| Herramienta | Para qué sirve | Estado hoy |
|---|---|---|
| `pg_cron` | Despertar a una hora fija, como un despertador | Disponible, sin instalar |
| `pg_net`  | Llamar por internet a otro servicio desde la base | Disponible, sin instalar |

Encenderlas es gratis y toma un minuto. Yo lo hago cuando me digas.

Con eso, todos los días a la hora que quieras (digamos 9:00 a.m.) la base
revisa sola: *¿a qué leads les toca mensaje hoy?* y arma la lista. Eso ya
podría quedar listo esta misma semana.

### 2. Un WhatsApp que pueda mandar sin que nadie le pique

Aquí está el detalle importante. El WhatsApp normal del celular **no** se
puede automatizar legalmente. Hay que usar la **Plataforma de WhatsApp
Business de Meta** (la oficial).

**Y aquí viene la buena noticia: ya tienes medio camino andado.**

Tienes una conexión de **Enlazá para WhatsApp Business** autorizada en tu
cuenta, pero **todavía no tiene un número vinculado**. Lo comprobé hoy. Para
terminarla:

1. Abre en tu navegador: **https://enlaza.chat/?onboard=1**
2. Entra con la misma cuenta de Enlazá (si te la pide).
3. Elige si quieres importar el historial de conversaciones.
4. Toca **Conectar WhatsApp** y completa el paso de Facebook (Meta) con tu
   teléfono a la mano.
5. Avísame y yo compruebo que quedó conectado.

No hay que reinstalar nada ni crear otra cuenta.

---

## Lo que Meta sí te va a exigir (para que no te agarre de sorpresa)

Esto aplica para cualquier proveedor, no es cosa de Enlazá:

- **La regla de las 24 horas.** Si el cliente te escribió hace menos de 24
  horas, le puedes mandar lo que quieras. Pasadas las 24 horas, **sólo puedes
  mandar "plantillas" aprobadas por Meta**. Casi todo tu embudo (paso 2.1,
  3.1, 4.1, 5.1, 6.1…) cae fuera de las 24 horas, así que esos mensajes
  tienen que ser plantillas.
- **Cada plantilla la revisa Meta.** Mandas el texto, lo aprueban (suele
  tardar de minutos a un día) y ya se puede usar. Tus mensajes de ahora
  sirven casi tal cual; hay que convertir los datos variables (nombre,
  fecha, monto) en huecos tipo `{{1}}`.
- **Se cobra por conversación**, no por mensaje. Las que inicias tú (que es
  tu caso) tienen costo; es de centavos de dólar cada una, pero existe.
  Enlazá además tiene su propio plan: enviar requiere el plan Pro, el
  gratuito y la prueba no lo incluyen.
- **Si la gente te reporta como spam, Meta te baja la calidad del número** y
  te limita cuántos mensajes diarios puedes mandar. Por eso conviene empezar
  despacio.

---

## Lo que yo haría, en este orden

### Paso 1 — Automatizar lo de adentro primero (sin riesgo, sin costo)

Antes de tocar a los clientes, que el sistema se encargue del equipo:

- Un resumen diario al grupo de WhatsApp del equipo: quién llega hoy, qué
  falta limpiar, qué 4x4 falta confirmar, quién debe dinero.
- Un aviso cuando llega un comprobante por validar.
- Un aviso cuando una cotización lleva 3 días sin respuesta.

Esto se puede hacer **en cuanto conectes el número**, no necesita plantillas
aprobadas si lo mandas a tu propio equipo dentro de la ventana de 24 horas, y
si algo sale mal no afecta a ningún cliente.

### Paso 2 — Semiautomático para clientes

El sistema arma la lista del día y deja los mensajes listos; una persona
revisa y manda con un toque. **Esto ya lo tienes hoy** en Hoy y en Plan del
día. Mi consejo es quedarte aquí hasta que el número de WhatsApp lleve un
par de semanas con buena calificación en Meta.

### Paso 3 — Automático de verdad

Ya con el número sano y las plantillas aprobadas, se prenden poco a poco:

1. Primero **un solo paso** del embudo, el más inofensivo (por ejemplo el
   recordatorio de "¿todavía te interesa?").
2. Se mira una semana: cuántos contestan, cuántos bloquean.
3. Si va bien, se prende el siguiente.

Nunca todos de golpe.

---

## Lo que ya quedó listo para cuando llegue ese momento

- Cada paso del embudo ya puede llevar **sus fotos y PDFs** enganchados
  (Embudo › abre un paso › "Fotos y archivos que van con este mensaje").
  Cuando haya envío automático, esos mismos archivos se mandan solos.
- Cada paso ya tiene sus **días de espera** y a dónde va si contesta o no.
  Esa es justo la lógica que va a seguir el automático.
- La base ya guarda **cuándo se mandó cada paso** a cada lead, así que el
  automático sabe a quién le toca sin repetir.

---

## Lo único que necesito de ti para arrancar

1. Que termines la conexión de Enlazá (los 5 pasos de arriba).
2. Que me digas **sí** para encender `pg_cron` y `pg_net` en la base.

Con eso armo el Paso 1 (los avisos internos) y lo probamos con tu propio
número antes de que ningún cliente vea nada.
