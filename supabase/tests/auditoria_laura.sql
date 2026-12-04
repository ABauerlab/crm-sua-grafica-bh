-- Auditoria da Laura (04/12/2026): memória em rajada, re-saudação, falso "cliente encerrou" e prazo urgente.
-- Reproduz o caso Mayara (6 mensagens seguidas depois da resposta da Laura). Roda contra produção sem deixar rastro:
-- tudo dentro de begin/rollback, contatos marcados como teste. Nenhum cenário usa o Gemini.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare
  v_ct uuid; v_cv uuid; v_m uuid; v_ex uuid; r jsonb; h jsonb; i int; v_ult_out int; v_seis int;
  v_ct2 uuid; v_cv2 uuid; v_m2 uuid; v_ex2 uuid;
  v_ct3 uuid; v_cv3 uuid; v_m3 uuid; v_ex3 uuid;
  t_resp text := E'Oi, Mayara, tudo bem?\n\nA folha A4 tem 21 x 30 cm, quase o tamanho da tampa de um notebook. Colocar 2 por folha fica perfeito pro computador. Quer que eu monte assim?';
begin
  perform pg_temp.chk((select historico_mensagens from public.agente_config limit 1) >= 20, 'janela do histórico com 20 mensagens');

  -- ===== Caso Mayara =====
  insert into public.contacts (wa_id, name, tags, is_teste) values ('550000001' || floor(random() * 1e6)::text, 'Mayara Nascimento', array['teste'], true) returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled) values (v_ct, true) returning id into v_cv;
  insert into public.messages (conversation_id, direction, type, body, created_at) values
    (v_cv, 'in',  'text', 'Bom dia!!! Tudo bem?', now() - interval '10 minutes'),
    (v_cv, 'out', 'text', 'Oi, Mayara, tudo bem? Aqui é a Laura!', now() - interval '9 minutes 30 seconds'),
    (v_cv, 'in',  'text', 'A4 mesmo, quanto sai a folha da impressão no 250 e no 300?', now() - interval '6 minutes'),
    (v_cv, 'out', 'text', 'No couchê 250g fica R$ 116,90 com 8 unidades.', now() - interval '5 minutes'),
    (v_cv, 'in',  'text', 'Só na frente! Na verdade queria sua ajuda', now() - interval '4 minutes'),
    (v_cv, 'out', 'text', 'Me conta: qual vai ser o uso dessas folhas?', now() - interval '3 minutes');
  insert into public.messages (conversation_id, direction, type, body, created_at) values
    (v_cv, 'in', 'text',  'Quero isso aqui olha..', now() - interval '150 seconds'),
    (v_cv, 'in', 'text',  'Mas sou péssima com tamanho! Kkkk', now() - interval '140 seconds'),
    (v_cv, 'in', 'image', '[imagem recebida]', now() - interval '130 seconds'),
    (v_cv, 'in', 'text',  'Pro computador', now() - interval '120 seconds'),
    (v_cv, 'in', 'text',  'Acredito que dá pra colocar dois na mesma folha a4 pq não quero ele enorme! Mas não queria ele muito pequeno.. socorro', now() - interval '90 seconds'),
    (v_cv, 'in', 'text',  'O que vc acha? Um por folha, mas não ocupando a folha toda pra não ficar gigante no computador', now() - interval '60 seconds')
  returning id into v_m;

  -- o problema: as 6 últimas mensagens são todas do cliente
  select count(*) filter (where x.direction = 'out') into v_seis
    from (select direction from public.messages where conversation_id = v_cv order by created_at desc limit 6) x;
  perform pg_temp.chk(v_seis = 0, 'cenário reproduzido: janela antiga de 6 sem nenhuma resposta da Laura');

  -- A. histórico traz as respostas da Laura mesmo depois da rajada
  r := public.agente_contexto(v_cv);
  h := r -> 'historico';
  perform pg_temp.chk((select count(*) from jsonb_array_elements(h) e where e ->> 'direcao' = 'out') >= 3, 'histórico mantém as respostas da Laura');
  perform pg_temp.chk((select count(*) from jsonb_array_elements(h) e where e ->> 'direcao' = 'in') >= 6, 'histórico mantém a rajada do cliente');
  -- simula o nó "Adaptar contexto": corta as mensagens do cliente do fim; precisa sobrar conversa
  v_ult_out := null;
  for i in 0 .. jsonb_array_length(h) - 1 loop
    if h -> i ->> 'direcao' = 'out' then v_ult_out := i; end if;
  end loop;
  perform pg_temp.chk(v_ult_out is not null and v_ult_out >= 2, 'depois do corte do WF2 sobra a conversa (não vira "primeira mensagem")');
  perform pg_temp.chk((h -> 0 ->> 'quando')::timestamptz <= (h -> (jsonb_array_length(h) - 1) ->> 'quando')::timestamptz, 'histórico em ordem cronológica');

  -- B. memória de saudação no contexto
  perform pg_temp.chk((r -> 'memoria' ->> 'ja_respondeu_6h')::boolean, 'contexto: ja_respondeu_6h = true');
  perform pg_temp.chk(not (r -> 'memoria' ->> 'cliente_cumprimentou_agora')::boolean, 'contexto: cliente não cumprimentou de novo');
  perform pg_temp.chk((r -> 'memoria' ->> 'mensagens_cliente_pendentes')::int = 6, 'contexto: 6 mensagens pendentes');
  perform pg_temp.chk(not coalesce((r -> 'abertura' ->> 'primeira_resposta')::boolean, false), 'abertura.primeira_resposta = false');
  perform pg_temp.chk(r ? 'contato' and r ? 'regras_comerciais', 'resto do contexto intacto');

  -- D. o "não quero ele enorme" não é mais encerramento
  perform pg_temp.chk(not private.cliente_encerrado(v_cv), 'Mayara não conta como cliente que encerrou');

  -- C. saída tira só a saudação e mantém o conteúdo
  insert into public.agente_execucoes (conversation_id, contact_id, message_id, status, iniciado_em, teste)
  values (v_cv, v_ct, v_m, 'rodando', now() - interval '30 seconds', true) returning id into v_ex;
  r := public.agente_saida_segura(v_ex, t_resp);
  perform pg_temp.chk(coalesce((r ->> 'soft_only')::boolean, false), 'saída devolve texto saneado');
  perform pg_temp.chk((r ->> 'texto_saneado') like 'A folha A4 tem 21 x 30 cm%', 'saudação repetida removida do começo');
  perform pg_temp.chk((r ->> 'texto_saneado') like '%Quer que eu monte assim?', 'conteúdo e pergunta de avanço intactos');
  perform pg_temp.chk((r -> 'motivos') ? 'resaudacao_removida', 'motivo resaudacao_removida');
  perform pg_temp.chk(not ((r -> 'motivos') ? 'promessa:pergunta_apos_encerramento'), 'pergunta não é bloqueada como pós-encerramento');
  perform pg_temp.chk(exists (select 1 from public.agent_logs where conversation_id = v_cv and action = 'saida_resaudacao_removida'), 'remoção registrada no log');
  perform pg_temp.chk(private.saida_resaudacao_limpar(v_cv, 'Oi, Mayara, tudo bem?') is null, 'resposta que é só saudação não é mutilada');

  -- E. prazo urgente: alerta para o dono (o texto não muda)
  insert into public.messages (conversation_id, direction, type, body, created_at)
  values (v_cv, 'in', 'text', 'Nossa desculpa, te agradeço viu! Mas preciso pra hoje mesmo', now() - interval '5 seconds');
  perform pg_temp.chk(not private.prazo_urgente_alertar(v_cv, 'Fica pronto na quarta-feira (09/12). Posso fechar?'), 'sem recusa de prazo, sem alerta');
  perform pg_temp.chk(private.prazo_urgente_alertar(v_cv, 'Para hoje infelizmente não conseguimos, o mais rápido fica pronto na quarta (09/12).'), 'recusa de prazo urgente gera alerta');
  perform pg_temp.chk(exists (select 1 from public.alertas where conversation_id = v_cv and tipo = 'prazo_urgente' and gravidade = 'alta'), 'alerta prazo_urgente alto criado');
  perform private.prazo_urgente_alertar(v_cv, 'Para hoje infelizmente não conseguimos.');
  perform pg_temp.chk((select count(*) from public.alertas where conversation_id = v_cv and tipo = 'prazo_urgente') = 1, 'um alerta por conversa por dia');

  -- ===== Regressão: lead novo continua recebendo abertura humana =====
  insert into public.contacts (wa_id, name, tags, is_teste) values ('550000002' || floor(random() * 1e6)::text, 'Ana Souza', array['teste'], true) returning id into v_ct2;
  insert into public.conversations (contact_id, ai_handled) values (v_ct2, true) returning id into v_cv2;
  insert into public.messages (conversation_id, direction, type, body, created_at)
  values (v_cv2, 'in', 'text', 'Olá! Posso ter mais informações sobre isso?', now() - interval '40 seconds') returning id into v_m2;
  insert into public.agente_execucoes (conversation_id, contact_id, message_id, status, iniciado_em, teste)
  values (v_cv2, v_ct2, v_m2, 'rodando', now() - interval '30 seconds', true) returning id into v_ex2;
  r := public.agente_contexto(v_cv2);
  perform pg_temp.chk(not (r -> 'memoria' ->> 'ja_respondeu')::boolean, 'lead novo: ja_respondeu = false');
  perform pg_temp.chk(private.saida_resaudacao_limpar(v_cv2, 'Oi, Ana, tudo bem? Aqui é a Laura! Os 1.000 cartões saem R$ 131,99. Qual quantidade?', now() - interval '30 seconds') is null, 'lead novo: abertura não é cortada');
  -- a própria rodada mandou a foto antes do texto (caso Luciana): continua sendo primeira resposta
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv2, 'out', 'image', '[foto]', now() - interval '10 seconds');
  r := public.agente_saida_segura(v_ex2, 'Oi, Ana, tudo bem? Aqui é a Laura! Os 1.000 cartões saem R$ 131,99. Qual quantidade?');
  perform pg_temp.chk(not coalesce((r -> 'motivos') ? 'resaudacao_removida', false), 'foto da mesma rodada não tira a abertura do lead novo');

  -- ===== Regressão: cumprimento espelhado continua permitido =====
  insert into public.contacts (wa_id, name, tags, is_teste) values ('550000003' || floor(random() * 1e6)::text, 'Milton Silva', array['teste'], true) returning id into v_ct3;
  insert into public.conversations (contact_id, ai_handled) values (v_ct3, true) returning id into v_cv3;
  insert into public.messages (conversation_id, direction, type, body, created_at) values
    (v_cv3, 'in',  'text', 'oi', now() - interval '40 minutes'),
    (v_cv3, 'out', 'text', 'Oi, Milton! Me conta o que você precisa?', now() - interval '39 minutes'),
    (v_cv3, 'in',  'text', 'Boa tarde tudo bem', now() - interval '50 seconds');
  insert into public.messages (conversation_id, direction, type, body, created_at)
  values (v_cv3, 'in', 'text', 'Quanto tá saindo o milheiro do cartão de visita', now() - interval '40 seconds') returning id into v_m3;
  perform pg_temp.chk(private.saida_resaudacao_limpar(v_cv3, 'Boa tarde, Milton! O milheiro do cartão colorido frente e verso sai R$ 131,99. Fecho pra você?', now()) is null, 'cliente cumprimentou de novo: cumprimento espelhado fica');

  -- ===== D. encerramento: falsos positivos somem, acertos ficam =====
  perform pg_temp.chk(not private.msg_recusa_forte('Acredito que dá pra colocar dois na mesma folha a4 pq não quero ele enorme! Mas não queria ele muito pequeno.. socorro'), 'falso positivo: "não quero ele enorme"');
  perform pg_temp.chk(not private.msg_recusa_forte('Amigão, bom dia. Foi entregue sim, eu recebi ontem. Depois eu vou te falar um negócio da caneleira aí'), 'falso positivo: "Depois eu vou te falar"');
  perform pg_temp.chk(not private.msg_recusa_forte('Não, seria esse modelo que eu te mandei mesmo. Depois de pronto, como é que é?'), 'falso positivo: pergunta com "depois"');
  perform pg_temp.chk(not private.msg_recusa_forte('Pode ser depois das 16:30 por favor.'), 'falso positivo: horário "depois das 16:30"');
  perform pg_temp.chk(not private.msg_recusa_forte('Confirmo sim, se puder depois me encaminhar um PDF do orçamento atualizado'), 'falso positivo: "Confirmo sim... depois me encaminhar"');
  perform pg_temp.chk(not private.msg_recusa_forte('vixe, agora não tenho certeza o tamanho final'), 'falso positivo: "agora não tenho certeza"');
  perform pg_temp.chk(private.msg_recusa_forte('Agora não'), 'acerto: "Agora não"');
  perform pg_temp.chk(private.msg_recusa_forte('Não não, obrigado'), 'acerto: "Não não, obrigado"');
  perform pg_temp.chk(private.msg_recusa_forte('Nao faz sentido'), 'acerto: "Nao faz sentido"');
  perform pg_temp.chk(private.msg_recusa_forte('Não vou seguir. Obrigada.'), 'acerto: "Não vou seguir"');
  perform pg_temp.chk(private.msg_recusa_forte('depois eu vejo'), 'acerto: "depois eu vejo"');
  perform pg_temp.chk(private.msg_recusa_forte('Desisti, já fechei com outra gráfica, tudo bem?'), 'acerto: desistência com pergunta');
  perform pg_temp.chk(private.msg_encerra_conversa('Agradeço'), 'acerto (caso Roberto): "Agradeço" encerra');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ', ') filter (where not ok)
  end as resultado
from _t;
rollback;
