// Conexión del portal del huésped con Supabase.
// Estos dos datos son públicos a propósito: viajan dentro del navegador del
// cliente. Lo que protege la información es el token del enlace y las reglas
// de la base: portal_datos() solo entrega la reservación de ese token.
// NUNCA poner aquí la llave service_role ni la contraseña de la base.
window.CONFIG = {
  url: 'https://nbnfqnrwwzjdgqocbzub.supabase.co',
  key: 'sb_publishable_VntWh3FLSftZwFEXakQQfw_IDeMYSZV'
};
