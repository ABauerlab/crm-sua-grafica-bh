-- Catálogo em PDF, versão 2.1 (05/12/2026): 3 ajustes pontuais pedidos pelo dono
-- (linha do Verniz Localizado sem corte, fotos novas no Soft Touch, PVC Cristal,
-- Papel para Hambúrguer e nos 3 cardápios). Mesma URL; só o SHA-256 muda.
set lock_timeout = '5s';

update public.app_settings
   set value = value || jsonb_build_object(
         'sha256', '9a388fcada387f512cc06d0dd012609d6f4646cbcd756844263b1b043ee08736',
         'tamanho_bytes', 4631067,
         'paginas', 28,
         'produtos_com_foto', 144,
         'versao', 3)
 where key = 'catalogo';
