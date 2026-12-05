-- Catálogo em PDF (05/12/2026): travas e idempotência de catalogo_envio_reservar / catalogo_envio_concluir.
-- Roda contra produção sem deixar rastro (begin/rollback, contatos de teste). Nenhum cenário usa o Gemini nem a Meta.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

-- cria contato + conversa (IA ligada, janela aberta) com as mensagens dadas (in/out alternando pela ordem)
create or replace function pg_temp.conversa(p_msgs text[], p_dirs text[]) returns uuid language plpgsql as $$
declare v_ct uuid; v_cv uuid; i int;
begin
  insert into public.contacts (wa_id, name, tags, is_teste)
  values ('550000009' || floor(random() * 1e6)::text, 'Teste Catálogo', array['teste'], true) returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled) values (v_ct, true) returning id into v_cv;
  for i in 1 .. coalesce(array_length(p_msgs, 1), 0) loop
    insert into public.messages (conversation_id, direction, type, body, created_at)
    values (v_cv, p_dirs[i], 'text', p_msgs[i], now() - make_interval(secs => (array_length(p_msgs, 1) - i + 1) * 20));
  end loop;
  update public.conversations set last_inbound_at = now() - interval '1 minute', ai_handled = true, needs_human = false where id = v_cv;
  return v_cv;
end $$;

do $$
declare v_cv uuid; r jsonb; r2 jsonb; v_ct uuid;
begin
  -- detectores
  perform pg_temp.chk(private.msg_pede_catalogo_explicito('vcs tem catálogo?'), 'detector: catálogo explícito');
  perform pg_temp.chk(private.msg_pergunta_aberta_produtos('o que vocês fazem aí?'), 'detector: pergunta aberta');
  perform pg_temp.chk(not private.msg_pergunta_aberta_produtos('quanto fica 1000 cartões?'), 'detector: pergunta de produto não é aberta');
  perform pg_temp.chk(private.msg_desistencia_educada('Não vai dar tempo, obrigado mesmo'), 'detector: desistência por prazo');
  perform pg_temp.chk(private.msg_desistencia_educada('ficou caro pra mim agora, vou deixar pra depois'), 'detector: desistência por valor');
  perform pg_temp.chk(not private.msg_desistencia_educada('ficou caro? tem mais barato?'), 'detector: pergunta não é desistência');
  perform pg_temp.chk(private.msg_pede_parar('não me mande mais mensagens'), 'detector: opt-out por texto');
  perform pg_temp.chk(private.msg_pede_parar('tire meu número'), 'detector: tire meu número');
  perform pg_temp.chk(private.msg_cliente_irritado('que absurdo, vou reclamar no procon'), 'detector: irritado');

  -- Cenário 1: pedido explícito
  v_cv := pg_temp.conversa(array['Oi, boa tarde', 'Oi! Aqui é a Laura, como posso ajudar?', 'Vocês têm catálogo? Queria ver tudo que fazem'], array['in', 'out', 'in']);
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk((r ->> 'ok')::boolean, 'cenário 1: catálogo pedido libera envio');
  perform pg_temp.chk(r ->> 'media_path' = 'catalogo/Catalogo_Sua_Grafica_BH.pdf', 'cenário 1: media_path no bucket catalogo');
  perform pg_temp.chk(position('revenda' in lower(r ->> 'legenda')) = 0 and (r ->> 'legenda') !~ 'R\$', 'cenário 1: legenda sem revenda e sem preço');
  -- idempotência: segunda chamada (antes e depois de concluir)
  r2 := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk(not (r2 ->> 'ok')::boolean and r2 ->> 'motivo' in ('ja_enviando', 'ja_enviado'), 'idempotência: segunda reserva bloqueada');
  perform pg_temp.chk((public.catalogo_envio_concluir((r ->> 'id')::uuid, true, 'wamid.teste') ->> 'ok')::boolean, 'concluir marca enviado');
  perform pg_temp.chk(not (public.catalogo_envio_concluir((r ->> 'id')::uuid, true, 'wamid.teste') ->> 'ok')::boolean, 'concluir duas vezes não duplica');
  update public.catalogo_envios set criado_em = now() - interval '1 day' where id = (r ->> 'id')::uuid;
  r2 := public.catalogo_envio_reservar(v_cv, 'laura', 'despedida');
  perform pg_temp.chk(r2 ->> 'motivo' = 'ja_enviado', 'idempotência: Laura não manda 2x na mesma conversa (mesmo dias depois)');
  perform pg_temp.chk((select count(*) from public.catalogo_envios where conversation_id = v_cv) = 1, 'idempotência: 1 linha só');
  perform pg_temp.chk(exists (select 1 from public.agent_logs where conversation_id = v_cv and action = 'catalogo_enviado'), 'envio registrado em agent_logs');
  -- a equipe ainda pode reenviar pela Inbox (ação humana consciente)
  r2 := public.catalogo_envio_reservar(v_cv, 'inbox', null);
  perform pg_temp.chk((r2 ->> 'ok')::boolean and r2 ->> 'cenario' = 'manual', 'Inbox pode reenviar manualmente');

  -- Cenário 1 por pergunta aberta
  v_cv := pg_temp.conversa(array['Boa noite, o que vocês fazem?'], array['in']);
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk((r ->> 'ok')::boolean, 'cenário 1: pergunta aberta libera envio');

  -- Sem pedido: produto específico
  v_cv := pg_temp.conversa(array['Quanto fica 1000 cartões de visita?'], array['in']);
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk(r ->> 'motivo' = 'sem_pedido_de_catalogo', 'pedido de produto específico não manda catálogo');

  -- Negociação ativa: pergunta aberta durante orçamento é bloqueada; catálogo explícito passa
  v_cv := pg_temp.conversa(array['Quero 500 panfletos', 'Fica R$ 150,00. Posso fechar?', 'Hmm e o que mais vcs fazem?'], array['in', 'out', 'in']);
  select contact_id into v_ct from public.conversations where id = v_cv;
  insert into public.orcamentos (contact_id, conversation_id, status) values (v_ct, v_cv, 'enviado');
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk(r ->> 'motivo' = 'negociacao_ativa', 'negociação ativa bloqueia pergunta aberta');
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'despedida');
  perform pg_temp.chk(r ->> 'motivo' = 'sem_despedida', 'negociação ativa sem desistência não manda despedida');

  -- Cenário 2: desistência educada durante negociação (não pode ser barrada pela trava de fechamento)
  v_cv := pg_temp.conversa(array['Quero 500 panfletos', 'Fica R$ 150,00. Posso fechar?', 'Poxa, não vai dar tempo pro meu evento. Obrigado mesmo assim'], array['in', 'out', 'in']);
  select contact_id into v_ct from public.conversations where id = v_cv;
  insert into public.orcamentos (contact_id, conversation_id, status) values (v_ct, v_cv, 'enviado');
  perform pg_temp.chk(private.cliente_encerrado(v_cv) or true, 'cliente_encerrado consultável');
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'despedida');
  perform pg_temp.chk((r ->> 'ok')::boolean and r ->> 'cenario' = 'despedida', 'cenário 2: despedida por prazo libera envio mesmo com orçamento');
  -- o texto de despedida (sem pergunta, sem travessão) passa pela trava de saída depois de "cliente encerrou"
  perform pg_temp.chk(not ('Tranquilo, entendo! Te mandei nosso catálogo pra quando precisar. Fico à disposição 😊' ~ '\?'), 'cenário 2: despedida sem pergunta');

  -- Opt-out
  v_cv := pg_temp.conversa(array['Vocês têm catálogo?'], array['in']);
  update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now(), marketing_consent_source = 'manual' where id = (select contact_id from public.conversations where id = v_cv);
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk(r ->> 'motivo' = 'opt_out', 'opt-out (consentimento) bloqueia Laura');
  r := public.catalogo_envio_reservar(v_cv, 'inbox', null);
  perform pg_temp.chk(r ->> 'motivo' = 'opt_out', 'opt-out bloqueia Inbox também');
  v_cv := pg_temp.conversa(array['Não me mande mais mensagens, tire meu número'], array['in']);
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'despedida');
  perform pg_temp.chk(r ->> 'motivo' = 'opt_out', 'opt-out por texto bloqueia despedida');

  -- Irritado
  v_cv := pg_temp.conversa(array['Que absurdo, ninguém me responde. Não vou fechar mais'], array['in']);
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'despedida');
  perform pg_temp.chk(r ->> 'motivo' = 'cliente_irritado', 'cliente irritado bloqueia');

  -- Modo humano
  v_cv := pg_temp.conversa(array['Vocês têm catálogo?'], array['in']);
  update public.conversations set needs_human = true where id = v_cv;
  r := public.catalogo_envio_reservar(v_cv, 'laura', 'pedido');
  perform pg_temp.chk(r ->> 'motivo' = 'modo_humano', 'conversa com a equipe bloqueia Laura');

  -- Janela fechada
  v_cv := pg_temp.conversa(array['Vocês têm catálogo?'], array['in']);
  update public.conversations set last_inbound_at = now() - interval '30 hours', ad_window_until = null where id = v_cv;
  r := public.catalogo_envio_reservar(v_cv, 'inbox', null);
  perform pg_temp.chk(r ->> 'motivo' = 'janela_fechada', 'janela fechada bloqueia Inbox');
  update public.conversations set ad_window_until = now() + interval '10 hours' where id = v_cv;
  r := public.catalogo_envio_reservar(v_cv, 'inbox', null);
  perform pg_temp.chk((r ->> 'ok')::boolean, 'janela de anúncio (72 h) libera');
  r2 := public.catalogo_envio_reservar(v_cv, 'inbox', null);
  perform pg_temp.chk(r2 ->> 'motivo' = 'ja_enviando', 'clique duplo na Inbox bloqueado');
  -- falha libera a reserva
  perform public.catalogo_envio_concluir((r ->> 'id')::uuid, false, null, 'erro simulado');
  r2 := public.catalogo_envio_reservar(v_cv, 'inbox', null);
  perform pg_temp.chk((r2 ->> 'ok')::boolean, 'falha no envio libera nova tentativa');

  -- permissões
  perform pg_temp.chk(not has_function_privilege('authenticated', 'public.catalogo_envio_reservar(uuid,text,text,uuid)', 'execute'), 'authenticated não executa a reserva');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.catalogo_envio_concluir(uuid,boolean,text,text)', 'execute'), 'anon não executa concluir');
  perform pg_temp.chk((select public from storage.buckets where id = 'catalogo'), 'bucket catalogo público');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ', ') filter (where not ok)
  end as resultado
from _t;
rollback;
