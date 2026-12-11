-- Lote 3 / item C (11/12/2026, caso photobook): nome comercial na busca, medida final, categoria pelas palavras do
-- cliente, case só se pedido, e as travas de saída especificacao:nao_verificada e promessa:oferta_consulta.
-- Roda em produção sem deixar rastro (begin/rollback). Nenhum cenário usa o Gemini nem a Meta.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare c uuid; cv uuid; ex uuid; r jsonb; v text[];
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);

  -- 1) catálogo: nome comercial e medida final do photobook
  perform pg_temp.chk((select nome_comercial ilike '%capa dura%12 p%' and tamanho_comercial = '200 x 250' from public.catalogo where sku = 'PB251'), 'catálogo: PB251 tem nome comercial e medida final 200 x 250');
  perform pg_temp.chk((select especificacao_normalizada like '%photobook%' from public.catalogo where sku = 'PB251'), 'catálogo: nome comercial entra na busca');
  perform pg_temp.chk(private.l3_tamanho_mm('20x25cm') = '200 x 250' and private.l3_tamanho_mm('45x51mm') = '45 x 51', 'catálogo: medida da vitrine vira mm');
  perform pg_temp.chk(exists (select 1 from cron.job where jobname = 'catalogo-nome-comercial'), 'catálogo: sincronismo diário agendado');

  -- 2) busca: o caso real (20x25 capa dura) traz as 4 variantes de páginas, sem case nem capa de almofada
  r := public.buscar_produto('photobook 20x25 capa dura', 1, '{}');
  perform pg_temp.chk((select array_agg(o ->> 'sku' order by o ->> 'sku') from jsonb_array_elements(r -> 'opcoes') o) = array['PB251', 'PB252', 'PB253', 'PB254'], 'busca: photobook 20x25 capa dura = PB251..PB254');
  perform pg_temp.chk(exists (select 1 from jsonb_array_elements(r -> 'opcoes') o where o ->> 'descricao_curta' like '%(tamanho final 200x250 mm)%'), 'busca: opção mostra o tamanho final');
  r := public.buscar_produto('photobook capa dura', 1, '{}');
  perform pg_temp.chk(not exists (select 1 from jsonb_array_elements(r -> 'opcoes') o where o ->> 'sku' like 'CAPALMOF%' or o ->> 'sku' like 'CASE%'), 'busca: capa dura não cai em capa de almofada nem em case');
  perform pg_temp.chk(jsonb_array_length(r -> 'opcoes') > 0, 'busca: capa dura traz photobook');
  r := public.buscar_produto('case photobook', 1, '{}');
  perform pg_temp.chk(exists (select 1 from jsonb_array_elements(r -> 'opcoes') o where o ->> 'sku' like 'CASE%'), 'busca: case aparece quando o cliente pede case');
  r := public.buscar_produto('capa de almofada', 1, '{}');
  perform pg_temp.chk(exists (select 1 from jsonb_array_elements(r -> 'opcoes') o where o ->> 'sku' like 'CAPALMOF%'), 'busca: capa de almofada continua achando a capa');

  -- 3) leitura de medidas e páginas
  perform pg_temp.chk(private.l3_medidas('temos 15x21 cm ou 20x20') @> array['150x210', '200x200'], 'medida: lê 15x21 e 20x20');
  perform pg_temp.chk(cardinality(private.l3_medidas('impressão 4x4 em 2x de R$ 82,49')) = 0, 'medida: cor 4x4 e parcela não contam');
  perform pg_temp.chk(private.l3_medidas('90cm altura x 60cm largura') = array['900x600'], 'medida: altura x largura');
  perform pg_temp.chk(private.l3_paginas('com 08 Páginas') = array['8'], 'páginas: zero à esquerda');
  perform pg_temp.chk(cardinality(private.l3_paginas('bloco com 50 folhas')) = 0, 'páginas: folhas não contam');

  -- 4) trava de especificação e de oferta de consulta
  insert into public.contacts (wa_id, name, is_teste) values ('55000099953', 'Teste Lote3', true) returning id into c;
  insert into public.conversations (contact_id, ai_handled, last_inbound_at) values (c, true, now()) returning id into cv;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'text', 'Vcs fazem photobook 20x25?', now() - interval '5 minutes');
  insert into public.agente_execucoes (conversation_id, status, iniciado_em, skus_vistos) values (cv, 'rodando', now() - interval '1 minute', array['PB251', 'PB252']) returning id into ex;
  v := private.l3_trava_especificacao(cv, 'Temos o 20x25 cm capa dura com 12 ou 24 páginas.');
  perform pg_temp.chk(cardinality(v) = 0, 'trava: medida do cliente e páginas da ferramenta passam');
  v := private.l3_trava_especificacao(cv, 'Também temos 18x18 cm e 20x20 cm, com 36 páginas.');
  perform pg_temp.chk(v @> array['medida 180x180', 'medida 200x200'], 'trava: medida inventada é barrada (15x21 = A5 fica liberada de propósito)');
  perform pg_temp.chk(not (v @> array['36 páginas']) or not exists (select 1 from public.catalogo where sku in ('PB251', 'PB252') and nome_comercial ilike '%36%'), 'trava: páginas vistas não são barradas');
  v := private.l3_trava_especificacao(cv, 'Em A4 ou no cartão 9x5 fica ótimo.');
  perform pg_temp.chk(cardinality(v) = 0, 'trava: A4 e cartão padrão liberados');
  perform pg_temp.chk('posso confirmar com a nossa produção se conseguimos' ~* private.l3_regex_oferta_consulta(), 'oferta: "posso confirmar com a nossa produção" barra');
  perform pg_temp.chk('prefere que eu veja a possibilidade do 20x25?' ~* private.l3_regex_oferta_consulta(), 'oferta: "prefere que eu veja a possibilidade" barra');
  perform pg_temp.chk('confirmo a viabilidade direto com a produção' ~* private.l3_regex_oferta_consulta(), 'oferta: "confirmo a viabilidade" barra');
  perform pg_temp.chk(not ('Vou confirmar com a produção e já te retorno' ~* private.l3_regex_oferta_consulta()), 'oferta: "vou confirmar" fica com a trava do Lote 2');
  perform pg_temp.chk(not ('A produção confirma o prazo assim que a arte for aprovada' ~* private.l3_regex_oferta_consulta()), 'oferta: frase informativa passa');
  r := public.agente_saida_segura(ex, 'Posso confirmar com a produção se conseguimos o 18x18 cm pra você?');
  perform pg_temp.chk(not (r ->> 'ok')::boolean and r -> 'motivos' ? 'promessa:oferta_consulta' and r -> 'motivos' ? 'especificacao:nao_verificada', 'saída: as duas travas entram nos motivos');
  perform pg_temp.chk(exists (select 1 from public.agent_logs where conversation_id = cv and action = 'saida_trava_l3'), 'saída: bloqueio registrado em agent_logs');

  -- 5) permissões
  perform pg_temp.chk(not has_function_privilege('anon', 'public.agente_saida_segura(uuid,text)', 'execute'), 'permissão: anon não executa a trava');
  perform pg_temp.chk(not has_function_privilege('authenticated', 'private.l3_catalogo_nome_sincronizar(integer)', 'execute'), 'permissão: sincronismo só no servidor');
end $$;

select n, ok, nome from _t order by n;
select count(*) filter (where not ok) as falhas, count(*) as total from _t;
rollback;
