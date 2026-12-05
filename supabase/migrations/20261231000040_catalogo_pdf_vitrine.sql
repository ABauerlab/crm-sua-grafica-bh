-- Catálogo oficial em PDF, versão 2 (05/12/2026): vitrine fotográfica com 144 produtos e foto real em 28 páginas.
-- Só troca o arquivo aprovado (hash, tamanho e páginas). A URL pública e a legenda continuam as mesmas.
-- O arquivo novo sobe por `catalogo-enviar?modo=publicar`, que só aceita bytes com este SHA-256.
-- Aditiva e idempotente.
set lock_timeout = '5s';

update public.app_settings
   set value = value || jsonb_build_object(
         'sha256', '79f0c37011b987acfae52355b89c305900826d04d1b912fda73afbee776443f8',
         'tamanho_bytes', 4656267,
         'paginas', 28,
         'produtos_com_foto', 144,
         'versao', 2)
 where key = 'catalogo';
