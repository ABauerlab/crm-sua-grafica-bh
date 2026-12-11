-- Lote 2 (11/12/2026): reação não engole texto, rajada, kit promocional, valor item a item, travas de saída
-- (a confirmar, prazo fora do pedido vigente, soma avulsa do kit, soft_only sem pergunta), arte só depois do
-- "de acordo", edição manual do pedido, nota fiscal no contexto, catálogo de despedida e lembrete humano.
-- Roda em produção sem deixar rastro (begin/rollback). Nenhum cenário usa o Gemini nem a Meta.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare c uuid; cv uuid; m1 uuid; m2 uuid; r jsonb; v text[]; q uuid; q2 uuid; ex uuid; v_num bigint; t0 timestamptz := now() - interval '2 hours';
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  insert into public.contacts (wa_id, name, is_teste) values ('55000099952', 'Teste Lote2', true) returning id into c;
  insert into public.conversations (contact_id, ai_handled, last_inbound_at) values (c, true, now()) returning id into cv;

  -- 1) reação depois do texto não agrupa o texto (debounce) nem conta como mensagem nova
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'text', 'Faz cartão de visita?', now() - interval '20 seconds') returning id into m1;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'reaction', '❤️', now() - interval '10 seconds') returning id into m2;
  r := public.agente_debounce(m1, false);
  perform pg_temp.chk((r ->> 'ultima')::boolean, 'reação: texto seguido de reação continua sendo a última mensagem');
  perform pg_temp.chk(not exists (select 1 from jsonb_array_elements(r -> 'mensagens') x where x ->> 'tipo' = 'reaction'), 'reação: não entra no lote de mensagens');
  r := public.agente_pode_enviar_rodada(cv, m1);
  perform pg_temp.chk(coalesce(r ->> 'motivo', '') <> 'mensagem_nova', 'reação: não vira mensagem_nova na hora de enviar');
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'text', 'Papel normal', now() - interval '5 seconds') returning id into m2;
  perform pg_temp.chk(not (public.agente_debounce(m1, false) ->> 'ultima')::boolean, 'debounce: texto novo continua agrupando');
  -- rajada: bolha com pergunta é pulada depois do primeiro envio
  insert into public.agente_execucoes (conversation_id, message_id, status, iniciado_em) values (cv, m1, 'rodando', now() - interval '30 seconds') returning id into ex;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'out', 'text', 'Oi! Tudo bem?', now() - interval '25 seconds');
  r := public.agente_pode_enviar_rodada(cv, m1, 'Qual material você precisa?');
  perform pg_temp.chk(r ->> 'motivo' = 'rajada_pergunta_pulada', 'rajada: pergunta repetida é pulada');
  r := public.agente_pode_enviar_rodada(cv, m1, 'Fazemos sim, em vários papéis.');
  perform pg_temp.chk((r ->> 'pode')::boolean, 'rajada: bolha sem pergunta segue');
  delete from public.agente_execucoes where id = ex;

  -- 2) kit promocional: buscar_produto devolve o kit e a trava aceita o preço do kit, barra a soma avulsa
  r := public.buscar_produto('5 crachás pvc com cordão', 5, '{}');
  perform pg_temp.chk(exists (select 1 from jsonb_array_elements(r -> 'kit_promocional') k where (k ->> 'preco')::numeric = 189.90), 'kit: buscar_produto devolve o kit a R$ 189,90');
  perform pg_temp.chk(189.90 = any (private.l2_valores_extra(cv)), 'kit: preço do kit entra nos valores permitidos');
  perform pg_temp.chk(cardinality(private.l2_trava_soma_kit('Os 5 kits saem por R$ 189,90.')) = 0, 'kit: preço do kit passa');
  perform pg_temp.chk(cardinality(private.l2_trava_soma_kit('Os 5 crachás com cordão saem por R$ '
      || replace(to_char((select soma_avulsa from private.l2_kits_promo() where slug = 'dez26-kit-5-crachas-cordoes'), 'FM999990.00'), '.', ',') || '.')) = 1,
    'kit: soma dos itens avulsos do kit é barrada');
  perform pg_temp.chk(exists (select 1 from public.anuncios_produtos where ad_id = '120248170692360160'), 'anúncio: órfão do crachá mapeado');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.anuncios_orfaos(integer)', 'execute'), 'anúncio: anon não lista órfãos');

  -- 3) a confirmar: barrado sem chamar_dono; equipe de arte passa
  perform pg_temp.chk('Já avisei o responsável da produção aqui pra verificar' ~* private.l2_regex_a_confirmar(), 'a confirmar: "já avisei o responsável" casa');
  perform pg_temp.chk('Vou ver com a produção e te falo' ~* private.l2_regex_a_confirmar(), 'a confirmar: "vou ver com a produção" casa');
  perform pg_temp.chk('O prazo fica a confirmar' ~* private.l2_regex_a_confirmar(), 'a confirmar: "prazo a confirmar" casa');
  perform pg_temp.chk(not ('Já passei para a nossa equipe de arte ajustar' ~* private.l2_regex_a_confirmar()), 'a confirmar: equipe de arte não casa');
  perform pg_temp.chk(not ('Fica pronto dia 17/12 e a retirada é grátis' ~* private.l2_regex_a_confirmar()), 'a confirmar: frase normal não casa');

  -- 4) prazo de SKU fora do pedido vigente (caso real 11/12): orçamento antigo 22/12, equipe trocou para cartão pronto 17/12
  insert into public.orcamentos (contact_id, conversation_id, status, total, data_prevista, criado_em, teste)
  values (c, cv, 'rascunho', 111.99, date '2026-12-22', now() - interval '40 minutes', true) returning id into q;
  insert into public.messages (conversation_id, direction, type, body, created_at)
  values (cv, 'out', 'text', 'As 150 tags saem por R$ 111,99 e ficam prontas dia 22/12.', now() - interval '35 minutes');
  -- acompanhamento curto da equipe não ativa a orientação
  insert into public.messages (conversation_id, direction, type, body, sent_by, created_at)
  values (cv, 'out', 'text', 'Oi! Vou ver aqui, um instante.', (select id from public.profiles limit 1), now() - interval '30 minutes');
  perform pg_temp.chk(not (private.l2_orientacao_humana(cv) ->> 'ativa')::boolean, 'orientação: mensagem curta da equipe não invalida o contexto');
  perform pg_temp.chk(cardinality(private.l2_trava_prazo_fora(cv, 'Fica pronto dia 22/12.')) = 0, 'prazo: sem orientação humana nada é barrado');
  insert into public.messages (conversation_id, direction, type, body, sent_by, created_at)
  values (cv, 'out', 'text', 'Podemos fazer em cartão de visita no lugar da tag, mesmo tamanho, sem furo. Fica pronto no máximo na quinta 17/12.',
          (select id from public.profiles limit 1), now() - interval '20 minutes');
  perform pg_temp.chk((private.l2_orientacao_humana(cv) ->> 'ativa')::boolean, 'orientação: troca de produto pela equipe ativa');
  perform pg_temp.chk(cardinality(private.l2_trava_prazo_fora(cv, 'Show! Fica pronto dia 22/12.')) = 1, 'prazo: data do SKU antigo é barrada');
  perform pg_temp.chk(cardinality(private.l2_trava_prazo_fora(cv, 'Show! Fica pronto dia 17/12.')) = 0, 'prazo: data combinada pela equipe passa');
  r := public.agente_contexto(cv);
  perform pg_temp.chk(coalesce((r #>> '{orientacao_humana,ativa}')::boolean, false), 'contexto: orientação humana entregue à Laura');
  perform pg_temp.chk(r #>> '{nota_fiscal,fase}' = 'antes_do_pagamento', 'contexto: NF antes do pagamento');

  -- 5) valor oferecido: equipe mudou depois da oferta -> o orçamento novo não é descartado
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'text', 'Pode fechar', now() - interval '10 minutes');
  insert into public.orcamentos (contact_id, conversation_id, status, total, subtotal, criado_em, teste)
  values (c, cv, 'rascunho', 92.99, 92.99, now() - interval '9 minutes', true) returning id into q2;
  perform pg_temp.chk((private.valor_oferecido_conferir(q2) ->> 'ok')::boolean, 'valor: orientação da equipe vale mais que a oferta antiga');

  -- 6) soft_only de pergunta depois do encerramento sai sem a pergunta
  perform pg_temp.chk(private.l2_sem_perguntas('Bom dia! Tudo bem com você?') = 'Bom dia!', 'soft: tira só a pergunta');
  perform pg_temp.chk(private.l2_sem_perguntas('Tudo bem?') is null, 'soft: só pergunta vira nulo (vai para a neutra)');
  perform pg_temp.chk(private.l2_frase_neutra('a') <> 'Deixa eu confirmar isso certinho aqui e já te respondo, tá?', 'neutra: frase nova que avança');

  -- 7) arte só depois do "de acordo"
  update public.orcamentos set pdf_enviado_em = now() - interval '5 minutes', data_prevista = date '2026-12-17' where id = q2;
  r := public.arte_sem_pagamento_abrir(cv, q2, null);
  perform pg_temp.chk(r ->> 'motivo' = 'confirmar_pedido_primeiro', 'arte: sem concordância pede confirmação');
  perform pg_temp.chk(r ->> 'orientacao' like '%17/12%' and r ->> 'orientacao' like '%92,99%', 'arte: pergunta cita prazo e valor');
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'text', 'Tá de acordo sim', now());
  r := public.arte_sem_pagamento_abrir(cv, q2, null);
  perform pg_temp.chk(coalesce(r ->> 'motivo', '') <> 'confirmar_pedido_primeiro', 'arte: depois do "de acordo" segue a regra anterior');
  perform pg_temp.chk(private.l2_msg_concorda('ok') and private.l2_msg_concorda('pode seguir') and not private.l2_msg_concorda('não concordo com o prazo'), 'arte: leitura da concordância');

  -- 8) edição manual do pedido pela equipe marca a conversa
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', (select id from public.profiles limit 1))::text, true);
  insert into public.orcamento_itens (orcamento_id, descricao, preco_unitario, quantidade, sku, custo_unitario) values (q2, 'Cartão de visita', 92.99, 1, null, 30);
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform pg_temp.chk((select collected_data ? 'dono_editou_pedido_em' from public.conversations where id = cv), 'edição: item mexido pela equipe marca a conversa');

  -- 9) catálogo de despedida agendado depois de preço da Laura
  insert into public.messages (conversation_id, direction, type, body, created_at) values (cv, 'in', 'text', 'Vou analisar com meu sócio e te retorno', now());
  perform pg_temp.chk(exists (select 1 from public.catalogo_despedida_fila where conversation_id = cv and status = 'pendente'), 'catálogo: despedida agendada');
  perform pg_temp.chk(private.l2_desistencia_ampliada('vou pensar') and not private.l2_desistencia_ampliada('vou pensar no tamanho, qual o maior?'), 'catálogo: leitura da desistência');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.catalogo_despedida_reservar(uuid)', 'execute'), 'catálogo: anon não reserva');

  -- 10) lembrete humano
  perform pg_temp.chk(position('coalesce(n, ''você'')' in pg_get_functiondef('private.followup_montar_rec(uuid,timestamptz)'::regprocedure)) = 0, 'lembrete: sem "Olá, você."');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.agente_saida_segura(uuid,text)', 'execute'), 'trava: anon não executa');
  perform pg_temp.chk(not has_function_privilege('authenticated', 'public.arte_sem_pagamento_abrir(uuid,uuid,text)', 'execute'), 'arte: authenticated não executa');
end $$;

select n, ok, nome from _t order by n;
select count(*) filter (where not ok) as falhas, count(*) as total from _t;
rollback;
