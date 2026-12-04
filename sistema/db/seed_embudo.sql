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
