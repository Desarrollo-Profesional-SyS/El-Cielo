-- ============================================================================
--  Migración 016 · Adjuntos en los mensajes del embudo
--  ---------------------------------------------------------------------------
--  Cada paso del embudo puede llevar fotos o PDFs de los que ya están subidos
--  en Ajustes › Fotos y PDFs. Se guardan sólo los identificadores; el archivo
--  en sí sigue viviendo en el cajón "cabanas" de Supabase.
--
--  WhatsApp no deja adjuntar archivos desde un enlace, así que lo que hace el
--  panel es pegar las ligas de esos archivos al final del mensaje: el cliente
--  las abre con un toque y ve la foto o el PDF.
-- ============================================================================
set search_path = public;

alter table pasos_embudo
  add column if not exists archivos jsonb not null default '[]'::jsonb;

comment on column pasos_embudo.archivos is
  'Ids de la tabla archivos que acompañan a este mensaje. Las ligas se pegan al final del texto.';

notify pgrst, 'reload schema';
