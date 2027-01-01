// Conexión del portal del huésped con Supabase.
// Estos dos datos son públicos a propósito: viajan dentro del navegador del
// cliente. Lo que protege la información es el token del enlace y las reglas
// de la base: portal_datos() solo entrega la reservación de ese token.
// NUNCA poner aquí la llave service_role ni la contraseña de la base.
window.CONFIG = {
  url: 'https://nbnfqnrwwzjdgqocbzub.supabase.co',
  key: 'sb_publishable_VntWh3FLSftZwFEXakQQfw_IDeMYSZV'
};

// ---------------------------------------------------------------------------
// La dirección del sitio. ES EL ÚNICO LUGAR DONDE SE CAMBIA.
// Vacía = la misma desde donde se abre esta página, así que al cambiar de
// dominio no hay que tocar nada. Solo se llena si esto se abre en un dominio
// distinto al del sitio. Ejemplo: 'https://midominio.com' (sin barra al final).
// ---------------------------------------------------------------------------
window.CONFIG.sitio = '';
(function (C) {
  // Direcciones que tuvo antes. En la base hay enlaces y fotos guardados con
  // ellas; aqui() los cambia a la actual al mostrarlos o mandarlos.
  // Va en pedazos para que un "buscar y reemplazar" del dominio no la toque.
  var ANTES = [['elcielotamaulipas', 'org'].join('.')];
  C.sitio = String(C.sitio || (/^https?:/.test(location.protocol) ? location.origin : 'https://' + ANTES[0]))
    .replace(/\/+$/, '');
  C.aqui = function (texto) {
    return ANTES.reduce(function (t, d) {
      return t.replace(new RegExp('https?://(www\\.)?' + d.replace(/\./g, '\\.') + '(?![\\w.-]*\\w)', 'gi'), C.sitio);
    }, String(texto == null ? '' : texto));
  };
})(window.CONFIG);

// Lo que se enseña de la marca en la cotización y en la página del huésped.
// Para quitar un botón, deja su dirección vacía: ''.
window.CONFIG.marca = {
  // Solo se usa si Ajustes no tiene el WhatsApp de atención. 10 dígitos.
  whatsapp:  '8311550702',
  web:       window.CONFIG.sitio + '/',
  blog:      window.CONFIG.sitio + '/blog/',
  instagram: 'https://www.instagram.com/glampingelcieloadventures/',
  facebook:  'https://www.facebook.com/Elcieloadventures/',

  // Reseñas públicas de la ficha de Google, copiadas TAL CUAL las escribió
  // cada persona. No se corrigen ni se inventan. La calificación y el total no
  // se actualizan solos: al cambiarlos, cambia también "consultado".
  google: {
    calificacion: '5.0',
    total: 27,
    consultado: 'diciembre de 2026',
    enlace: 'https://www.google.com/maps/search/?api=1&query=Glamping%20El%20Cielo%20Adventures&query_place_id=ChIJUbYEy3fVeIYRk6mL0HoIKhM',
    resenas: [
      { nombre: 'Yulibella', cuando: 'Julio de 2026',
        texto: '¡Simplemente encantada con la experiencia!  Es un lugar verdaderamente hermoso, un paraíso natural. Pero lo que hizo el viaje aún más especial fue la excelente atención de los guías; se preocuparon en todo momento por nosotros y se aseguraron de que pasáramos un día excelente. ¡Súper recomendado! Sin duda volveré.' },
      { nombre: 'laura patricia ibarra jimenez', cuando: 'Mayo de 2026',
        texto: 'La verdad, el lugar está increíble, súper bien merecidas las 5 estrellas. La ubicación está hermosa, rodeada de naturaleza, todo súper tranquilo, ideal para desconectarte tantito del estrés.\n\nEl servicio muy bien, todos súper amables y atentos, te hacen sentir cómodo desde que llegas.\n\nY las habitaciones me gustaron mucho, limpias, cómodas y con ese estilo rústico que va perfecto con el ambiente.\n\nDefinitivamente sí regreso 🙌' },
      { nombre: 'Mónica Lucía Zamarripa Schulte', cuando: 'Julio de 2026',
        texto: 'Un recorrido y experiencia increíble, faltó tiempo para seguir conociendo más de lo que está reserva tiene.\n\nÍbamos en grupo de puras mujeres y la verdad el acompañamiento estuvo increíble, en todo momento nos sentimos seguras.\n\nGran atención de Glamping además de guiarnos hizo muy divertida la experiencia. Lo súper recomiendo!' },
      { nombre: 'Alejandro Oliveros', cuando: 'Diciembre de 2025',
        texto: 'Cielo Adventures es una experiencia inolvidable.\nDesde la llegada, el equipo fue atento, organizado y transmitió mucha seguridad. Las actividades están perfectamente guiadas, el lugar es hermoso y se siente un ambiente natural, tranquilo y bien cuidado.\n\nEl glamping es cómodo, limpio y con detalles que hacen la estancia especial. Ver el cielo estrellado por la noche, despertar con la naturaleza y disfrutar de los paisajes fue simplemente mágico.\n\nRecomiendo totalmente Cielo Adventures si buscan desconectarse, vivir una aventura auténtica y estar rodeados de naturaleza sin perder comodidad ni calidad en el servicio. ¡Volvería sin dudarlo!' },
      { nombre: 'Yamilette Bravo', cuando: 'Julio de 2026',
        texto: 'Tuve la oportunidad de vivir una experiencia increíble un fin de semana con Glamping Cielo Adventures, en la Reserva de la Biosfera El Cielo, y superó por mucho mis expectativas.\nDesde el momento en que llegamos, la atención fue cálida y amable. El lugar está rodeado de naturaleza, con paisajes espectaculares, aire puro y una tranquilidad que hace olvidar por completo el estrés de la ciudad.\n\nGracias a todo el equipo de Cielo Adventures ( Adri, Yussef, Don Ángel) por hacer que cada detalle contara. Nos hicieron sentir como en casa, la comida deliciosa, las dinámicas de interacción super bonitas.  Me llevo recuerdos hermosos y la certeza de que volveré muy pronto.\n\nSi están buscando una experiencia diferente, llena de paz, aventura y paisajes inolvidables, este lugar merece estar en su lista. "Glamping Cielo Adventures"' }
    ]
  }
};
