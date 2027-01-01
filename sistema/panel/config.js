// Configuración de la conexión con Supabase.
// Estos dos datos son públicos a propósito: viajan dentro del navegador de cada
// usuario. Lo que protege la información son las políticas de acceso de
// db/supabase_rls.sql, que solo dejan leer y escribir a quien inició sesión.
// NUNCA poner aquí la llave service_role, una que empiece con sb_secret_, ni la
// contraseña de la base de datos.
window.CONFIG = {
  url: 'https://nbnfqnrwwzjdgqocbzub.supabase.co',
  key: 'sb_publishable_VntWh3FLSftZwFEXakQQfw_IDeMYSZV',
  proyecto: 'El Cielo CRM'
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
// Dónde vive el portal del huésped. Se usa para armar el enlace que se le
// manda por WhatsApp. Sin barra al final.
window.CONFIG.portal = window.CONFIG.sitio + '/portal';
// Dónde vive el blog público. Se usa para el botón "Ver el blog publicado"
// y para el enlace que se copia al publicar una entrada. Sin barra al final.
// Dónde se LEEN las entradas (la página que arma el texto). Sin barra al final.
window.CONFIG.blog = window.CONFIG.sitio + '/blog';
// Y dónde las ve la gente dentro del sitio, con el diseño de la página.
// Es a donde lleva el botón "Ver el blog publicado".
window.CONFIG.blogPublico = window.CONFIG.sitio + '/glamping/blog.html';
