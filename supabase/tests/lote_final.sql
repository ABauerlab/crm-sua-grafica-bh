-- Lote Final (04/12/2026): nome limpo, saudação, abertura humana, rajada, painel 24 h e higiene.
-- Roda contra produção sem deixar rastro: tudo dentro de begin/rollback, contato marcado como teste.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;
create or replace function pg_temp.erro_ok(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return false; exception when others then return true; end $$;

do $$
declare
  v_ct uuid; v_cv uuid; v_m1 uuid; v_m2 uuid; v_ex uuid; r jsonb; t text;
begin
  -- 1) Nome humano: apelido, empresa e perfil não viram vocativo
  perform pg_temp.chk(private.nome_humano('Chama') is null, 'Chama não é nome');
  perform pg_temp.chk(private.nome_humano('Wr') is null, 'Wr não é nome');
  perform pg_temp.chk(private.nome_humano('thiagoaulo87') is null, 'perfil com número não é nome');
  perform pg_temp.chk(private.nome_humano('Salao Sandrinho') is null, 'salão não é nome');
  perform pg_temp.chk(private.nome_humano('do salao') is null, '"do salão" não é nome');
  perform pg_temp.chk(private.nome_humano('Studio Bela') is null, 'studio não é nome');
  perform pg_temp.chk(private.nome_humano('Poliana') = 'Poliana', 'Poliana é nome');
  perform pg_temp.chk(private.nome_humano('JOÃO victor') = 'João', 'primeiro nome com maiúscula');
  perform pg_temp.chk(private.nome_humano('Luciana 💐') = 'Luciana', 'emoji sai do nome');

  -- 2) Saudação corrigida
  perform pg_temp.chk(private.saudacao_corrigir('Oi, Chama! Tudo bem?', 'Chama') = 'Oi! Tudo bem?', 'Oi, Chama! vira Oi!');
  perform pg_temp.chk(private.saudacao_corrigir('Oi, ! Seu pedido', null) like 'Oi! Seu pedido%', 'Oi, ! vira Oi!');
  perform pg_temp.chk(private.saudacao_corrigir('Oi, Poliana! Tudo certo', 'Poliana') = 'Oi, Poliana! Tudo certo', 'nome real fica');

  -- 3) Conversa de teste
  insert into public.contacts (wa_id, name, tags, is_teste) values ('550000000' || floor(random() * 1e6)::text, 'Salao Sandrinho', array['teste'], true) returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled) values (v_ct, true) returning id into v_cv;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'quanto custa cartão de visita?', now() - interval '2 minutes') returning id into v_m1;

  -- contexto: nome não confiável sai da saudação e vira campo faltante
  r := public.agente_contexto(v_cv);
  perform pg_temp.chk((r -> 'contato' ->> 'nome_saudacao') is null, 'contexto sem nome de saudação para empresa');
  perform pg_temp.chk((r -> 'contato' -> 'campos_faltantes_crm') ? 'nome', 'nome vira campo faltante');

  -- 4) Abertura humana: o carimbo some, o envio nacional só se o cliente perguntou
  t := private.saida_abertura_limpar(v_cv, E'Oi, tudo bem? Cortesia de Fim de Ano da Sua Gráfica BH: a criação da arte está saindo grátis em pedidos fechados em dezembro. Enviamos para todo o Brasil e a entrega é grátis na região central de BH.\n\nO milheiro sai R$ 131,99. Qual quantidade?');
  perform pg_temp.chk(t not like '%Cortesia de Fim de Ano%', 'carimbo da campanha sai');
  perform pg_temp.chk(t like '%arte sai grátis%', 'campanha fica em meia frase');
  perform pg_temp.chk(t not like '%todo o Brasil%', 'envio nacional sai sem o cliente perguntar');
  perform pg_temp.chk(t like '%R$ 131,99%', 'o valor fica intacto');
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'vcs entregam em Contagem?', now() - interval '1 minute');
  t := private.saida_abertura_limpar(v_cv, 'Enviamos para todo o Brasil e a entrega é grátis na região central de BH.');
  perform pg_temp.chk(t is null, 'envio nacional fica quando o cliente perguntou de entrega (nada a limpar)');

  -- 5) Rajada: mensagem nova depois do primeiro envio da rodada não descarta a rodada
  insert into public.agente_execucoes (conversation_id, contact_id, message_id, status, iniciado_em, teste)
  values (v_cv, v_ct, v_m1, 'rodando', now() - interval '90 seconds', true) returning id into v_ex;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'out', 'image', '[foto]', now() - interval '60 seconds');
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'bom dia', now() - interval '30 seconds') returning id into v_m2;
  r := public.agente_pode_enviar_rodada(v_cv, v_m1);
  perform pg_temp.chk((r ->> 'pode')::boolean and (r ->> 'rajada')::boolean, 'rodada com envio já feito termina (rajada)');
  perform pg_temp.chk(exists (select 1 from public.agent_logs where conversation_id = v_cv and action = 'rodada_rajada_concluida'), 'rajada registrada no log');

  -- 6) Painel das últimas 24 h: dono ou servidor; formato com os campos do resumo diário
  -- usuário logado que não é da equipe (a sessão do teste é postgres, que conta como servidor sem JWT)
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', gen_random_uuid())::text, true);
  perform pg_temp.chk(pg_temp.erro_ok('select public.painel_ultimas_24h()'), 'painel_ultimas_24h recusa quem não é dono');
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  r := public.painel_ultimas_24h();
  perform pg_temp.chk(r ?& array['leads','links','pagos','conversao_pct','receita','lucro_bruto','pronto_rodar','pronto_retirada','pronto_envio'], 'painel_ultimas_24h com todos os campos');
  perform pg_temp.chk(private.resumo_diario_texto(r, null) like 'Resumo do dia%Pronto p/ Rodar%Pronto p/ Envio%', 'texto do resumo diário');

  -- 7) Higiene: cron e esquema
  perform pg_temp.chk(exists (select 1 from cron.job where jobname = 'resumo-diario' and schedule = '30 11 * * *'), 'resumo diário às 08h30 de Brasília');
  perform pg_temp.chk(not exists (select 1 from cron.job where jobname = 'meta-relatorio-diario'), 'relatório Meta separado saiu (entrou no resumo)');
  perform pg_temp.chk(exists (select 1 from cron.job where jobname = 'black-friday-encerrar'), 'black-friday-encerrar mantido (restaura o valor da arte em 01/01)');
  perform pg_temp.chk(to_regclass('public._backup_preco_20261124') is null, 'backup de preço fora do schema público');
  perform pg_temp.chk(not exists (select 1 from pg_class c join pg_namespace n on n.oid = c.relnamespace where n.nspname = 'public' and c.relname like '%\_scraping\_cache'), 'cache de raspagem removido');
  perform pg_temp.chk((select count(*) from pg_policies where schemaname = 'public' and tablename in ('checkout_combinacoes','kits_agregados','kits_agregados_componentes','numeros_teste','produto_acabamentos') and cmd in ('SELECT','ALL') and 'authenticated' = any(roles)) <= 5, 'uma política de leitura por tabela');
  perform pg_temp.chk(not exists (select 1 from pg_policies where schemaname = 'public' and tablename = 'produto_acabamentos' and qual = 'true'), 'produto_acabamentos sem política aberta');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ', ') filter (where not ok)
  end as resultado
from _t;
rollback;
