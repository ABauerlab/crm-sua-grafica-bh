-- Lote D (16/12/2026): o dono confirmou o link oficial de avaliação no Google. Aditiva e idempotente.
-- O disparo continua só com o template avaliacao_google_pos_entrega APPROVED (avaliacao_google_proximo confere).
set lock_timeout = '5s';

update public.app_settings
   set value = value || jsonb_build_object('link', 'https://g.page/r/CZ6eNNGjdgO4EBM/review', 'link_confirmado', true, 'ligado', true)
 where key = 'avaliacao_google';

-- cupom VOLTEI5 (a Laura manda este link a quem ainda não avaliou)
update public.app_settings
   set value = jsonb_set(value, '{VOLTEI5,link_avaliacao}', to_jsonb('https://g.page/r/CZ6eNNGjdgO4EBM/review'::text))
 where key = 'cupons_codigo' and value #>> '{VOLTEI5,link_avaliacao}' like '%O4EAE%';
