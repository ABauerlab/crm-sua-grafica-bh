-- Testes do Lote 3 de dezembro (02/12/2026): fechamento híbrido, pausa real, rodada sem mudez, trava de buscas,
-- saudação única, SKU fixo do anúncio, troca crachá x credencial, lote de cordão e frete coerente.
-- Casos reais reproduzidos com dados fictícios: Carlos, Ciro, Leo, Gabe e Filipe (docs/agente/manobras-do-dono.md).
-- Rodar no SQL Editor ou pelo conector: tudo é desfeito no fim (a transação termina em exceção de propósito).
-- Não chama o Gemini nem o n8n (os POSTs do pg_net também são desfeitos).
do $t$
declare
  falhas text[] := '{}'; r jsonb; v_ct uuid; v_cv uuid; v_ex uuid; v_m uuid; v_orc uuid; v_ord uuid; i int;
  v_ct2 uuid; v_cv2 uuid; v_ex2 uuid; v_m2 uuid;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);

  -- ===================================================================== CARLOS (anúncio de cartões, 18 buscas, rodada muda)
  insert into public.contacts (wa_id, name, first_referral)
  values ('5531900000301', 'Teste Lote3 Carlos', jsonb_build_object('source_id', '120248170691500160', 'headline', '1.000 Cartões 300g 4x4 · R$ 133,90 + Arte Grátis'))
  returning id into v_ct;
  insert into public.conversations (contact_id, modo_atendimento, ai_handled) values (v_ct, 'ia', true) returning id into v_cv;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'Oi, quero os cartões do anúncio', now() - interval '5 minutes') returning id into v_m;

  -- SKU fixo do anúncio em primeiro lugar
  r := public.buscar_produto('cartão de visita', null, jsonb_build_object('conversation_id', v_cv));
  if coalesce(r -> 'opcoes' -> 0 ->> 'sku', '') <> 'SV1200' or not coalesce((r ->> 'padrao_anuncio')::boolean, false) then
    falhas := falhas || ('carlos: SV1200 não veio em 1º (' || coalesce(r -> 'opcoes' -> 0 ->> 'sku', 'nada') || ')');
  end if;
  r := public.buscar_produto('cartão de visita', 1000, jsonb_build_object('conversation_id', v_cv));
  if coalesce(r -> 'opcoes' -> 0 ->> 'sku', '') <> 'SV1200' then falhas := falhas || text 'carlos: SV1200 não veio em 1º com 1000 un.'; end if;

  -- Trava de 3 buscas por item e reinício da tentativa
  insert into public.agente_execucoes (conversation_id, contact_id, message_id, status) values (v_cv, v_ct, v_m, 'rodando') returning id into v_ex;
  r := public.agente_tool_inicio(p_execucao => v_ex, p_ferramenta => 'buscar_produto', p_args => '{"termo": "cartao de visita", "quantidade": 1000}'::jsonb);
  r := public.agente_tool_inicio(p_execucao => v_ex, p_ferramenta => 'buscar_produto', p_args => '{"termo": "cartao visita couche 300g", "quantidade": 1000}'::jsonb);
  r := public.agente_tool_inicio(p_execucao => v_ex, p_ferramenta => 'buscar_produto', p_args => '{"termo": "cartao 4x4 verniz", "quantidade": 1000}'::jsonb);
  if not coalesce((r ->> 'permitido')::boolean, false) then falhas := falhas || text 'carlos: 3ª busca foi barrada'; end if;
  r := public.agente_tool_inicio(p_execucao => v_ex, p_ferramenta => 'buscar_produto', p_args => '{"termo": "cartoes premium", "quantidade": 1000}'::jsonb);
  if coalesce((r ->> 'permitido')::boolean, true) or r ->> 'motivo' is distinct from 'limite_buscas' then falhas := falhas || text 'carlos: 4ª busca do mesmo item passou'; end if;
  r := public.agente_tool_inicio(p_execucao => v_ex, p_ferramenta => 'buscar_produto', p_args => '{"termo": "banner lona", "quantidade": 1}'::jsonb);
  if not coalesce((r ->> 'permitido')::boolean, false) then falhas := falhas || text 'carlos: busca de outro item foi barrada'; end if;
  perform public.agente_rodada_reiniciar(v_ex);
  r := public.agente_tool_inicio(p_execucao => v_ex, p_ferramenta => 'buscar_produto', p_args => '{"termo": "cartao fosco", "quantidade": 1000}'::jsonb);
  if not coalesce((r ->> 'permitido')::boolean, false) then falhas := falhas || text 'carlos: reinício não liberou a busca'; end if;

  -- Fechamento híbrido: sem confirmação o PDF não sai; com "pode ser" sai
  r := public.montar_orcamento(v_ct, '[{"sku": "SV1200", "quantidade": 1}]'::jsonb, jsonb_build_object('conversation_id', v_cv));
  if r ->> 'status' is distinct from 'ok' then raise exception 'carlos: montar_orcamento falhou: %', r; end if;
  v_orc := (r ->> 'orcamento_id')::uuid;
  r := public.orcamento_arte_primeiro(v_orc);
  if coalesce((r ->> 'permitido')::boolean, true) or r ->> 'motivo' is distinct from 'aguardando_confirmacao' then falhas := falhas || ('carlos: PDF liberado sem confirmação ' || r::text); end if;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'Pode ser, fechado', now() - interval '2 minutes');
  r := public.orcamento_arte_primeiro(v_orc);
  if not coalesce((r ->> 'permitido')::boolean, false) then falhas := falhas || text 'carlos: confirmação não liberou o PDF'; end if;
  if not coalesce((private.cerebro_recalcular(v_cv) ->> 'confirmou_pedido')::boolean, false) then falhas := falhas || text 'carlos: cérebro sem confirmou_pedido'; end if;

  -- arte_sem_pagamento com orçamento sem pedido: liga ao pedido e pede o PDF antes (não fica "sem_orcamento_combinado")
  r := public.arte_sem_pagamento_abrir(v_cv, null, null);
  if r ->> 'motivo' is distinct from 'enviar_orcamento_primeiro' then falhas := falhas || ('carlos: arte s/ pagamento ' || r::text); end if;
  if (select order_id from public.orcamentos where id = v_orc) is null then falhas := falhas || text 'carlos: orçamento não foi ligado a um pedido'; end if;

  -- Rodada com saída bloqueada não termina "concluida" muda
  update public.agente_execucoes set motivo = 'bloqueada:["vazamento:custo"]' where id = v_ex;
  perform public.agente_finalizar(v_ex, 'concluida', null);
  if (select status from public.agente_execucoes where id = v_ex) <> 'bloqueada' then falhas := falhas || text 'carlos: rodada bloqueada terminou como concluida'; end if;

  -- ===================================================================== GABE (retry gerou 2 PDFs e 2 links)
  insert into public.agente_execucoes (conversation_id, contact_id, message_id, status, iniciado_em)
  values (v_cv, v_ct, (select id from public.messages where conversation_id = v_cv and body = 'Pode ser, fechado'), 'rodando', now() - interval '30 seconds')
  returning id into v_ex2;
  update public.orcamentos set pdf_enviado_em = now(), pagamento_gerado_em = now(), status = 'enviado' where id = v_orc;
  foreach r in array array['"gerar_pdf_orcamento"', '"gerar_link_pagamento"', '"montar_orcamento"']::jsonb[] loop
    if coalesce((public.agente_tool_inicio(p_execucao => v_ex2, p_ferramenta => r #>> '{}', p_args => '{}'::jsonb) ->> 'motivo'), '') <> 'ja_enviado_na_rodada' then
      falhas := falhas || ('gabe: retry liberou ' || (r #>> '{}'));
    end if;
  end loop;
  if coalesce((public.agente_tool_inicio(p_execucao => v_ex2, p_ferramenta => 'buscar_conhecimento', p_args => '{}'::jsonb) ->> 'permitido')::boolean, false) is false then falhas := falhas || text 'gabe: bloqueou ferramenta que não é de orçamento'; end if;

  -- Agora com o PDF enviado: arte_sem_pagamento pede o material uma vez e depois não repete
  r := public.arte_sem_pagamento_abrir(v_cv, null, null);
  if r ->> 'status' is distinct from 'aguardando_briefing' then falhas := falhas || ('gabe: material da arte ' || r::text); end if;
  r := public.arte_sem_pagamento_abrir(v_cv, null, null);
  if r ->> 'status' is distinct from 'ja_pedido' then falhas := falhas || text 'gabe: pedido do material repetido'; end if;

  -- Mensagem nova no meio da rodada: ferramentas param cedo, a rodada vira "descartada"
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'e o prazo?', now());
  r := public.agente_tool_inicio(p_execucao => v_ex2, p_ferramenta => 'buscar_conhecimento', p_args => '{}'::jsonb);
  if r ->> 'motivo' is distinct from 'mensagem_nova' then falhas := falhas || text 'gabe: mensagem nova não parou a ferramenta'; end if;
  r := public.agente_pode_enviar_rodada(v_cv, (select message_id from public.agente_execucoes where id = v_ex2));
  if coalesce((r ->> 'pode')::boolean, true) then falhas := falhas || text 'gabe: rodada velha pode enviar'; end if;
  perform public.agente_finalizar(v_ex2, 'concluida', null);
  if (select status from public.agente_execucoes where id = v_ex2) <> 'descartada' then falhas := falhas || text 'gabe: rodada não ficou descartada'; end if;

  -- ===================================================================== CIRO (pausa real e saudação única)
  update public.conversations set needs_human = true where id = v_cv;
  if public.agente_bloqueio(v_cv) is distinct from 'modo_humano' then falhas := falhas || text 'ciro: needs_human não pausou a IA'; end if;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'out', 'text', 'Oi! Recebi sua mensagem e já volto com a resposta.', now());
  if public.agente_bloqueio(v_cv) is not null and public.agente_bloqueio(v_cv) = 'modo_humano' then falhas := falhas || text 'ciro: mensagem de espera travou a retomada'; end if;
  update public.conversations set needs_human = false where id = v_cv;
  v_ord := (select order_id from public.orcamentos where id = v_orc);
  update public.orders set stage = 'arte_sem_pagamento' where id = v_ord;
  if public.agente_bloqueio(v_cv) is distinct from 'modo_humano' then falhas := falhas || text 'ciro: Arte s/ Pagamento não pausou a IA'; end if;
  update public.orders set stage = 'aguardando_pagamento' where id = v_ord;

  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'out', 'text', 'Oi, tudo bem? Aqui é a Laura, da Sua Gráfica BH.', now() - interval '4 minutes');
  insert into public.agente_execucoes (conversation_id, contact_id, status) values (v_cv, v_ct, 'rodando') returning id into v_ex;
  r := public.agente_saida_segura(v_ex, 'Oi, tudo bem? Aqui é a Laura, da Sua Gráfica BH. Vc prefere retirar na Praça Sete ou receber no centro?');
  if not (r -> 'motivos' ? 'reapresentacao') or coalesce(r ->> 'texto_saneado', '') ~* 'laura' or coalesce(r ->> 'texto_saneado', '') !~* 'retirar' then
    falhas := falhas || ('ciro: reapresentação passou ' || r::text);
  end if;
  r := public.agente_saida_segura(v_ex, 'Vc prefere retirar na Praça Sete ou receber no centro de BH?');
  if r -> 'motivos' ? 'reapresentacao' then falhas := falhas || text 'ciro: texto sem apresentação marcado'; end if;

  -- Ciro "vou informar": pedido para ver a arte antes de pagar vira a única porta da Arte s/ Pagamento
  if not private.msg_quer_ver_arte('consegue me mostrar a arte antes de pagar?') then falhas := falhas || text 'ciro: pedido de ver a arte não reconhecido'; end if;
  if private.msg_confirma_pedido('vou ver e te informo') then falhas := falhas || text 'ciro: "vou ver e te informo" virou confirmação'; end if;

  -- ===================================================================== FILIPE (crachá x credencial e lote de cordão)
  insert into public.contacts (wa_id, name, first_referral)
  values ('5531900000302', 'Teste Lote3 Filipe', jsonb_build_object('source_id', '120248170692360160', 'headline', 'Crachá com Cordão'))
  returning id into v_ct2;
  insert into public.conversations (contact_id, modo_atendimento, ai_handled) values (v_ct2, 'ia', true) returning id into v_cv2;
  insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv2, 'in', 'text', 'quero 20 credenciais com cordão', now() - interval '1 minute') returning id into v_m2;
  r := public.buscar_produto('credencial pvc', 20, jsonb_build_object('conversation_id', v_cv2));
  if r -> 'troca_de_produto' is null or coalesce(r ->> 'orientacao_troca', '') !~* 'credencial' then falhas := falhas || text 'filipe: troca crachá x credencial sem aviso'; end if;
  r := public.buscar_produto('cordão para crachá', 20, jsonb_build_object('conversation_id', v_cv2));
  if r -> 'troca_de_produto' is not null then falhas := falhas || text 'filipe: cordão (complemento) marcado como troca'; end if;

  r := public.montar_orcamento(v_ct2, '[{"sku": "COR07C", "unidades": 20}]'::jsonb, jsonb_build_object('conversation_id', v_cv2));
  if r ->> 'status' is distinct from 'ok' then falhas := falhas || ('filipe: montar cordão ' || r::text);
  elsif coalesce(r ->> 'aviso_lote', '') !~ '12 unidades' or (r -> 'quantidade_ajustada' -> 0 ->> 'quantidade_ajustada')::int <> 24 then
    falhas := falhas || ('filipe: lote de cordão sem ajuste ' || coalesce(r ->> 'aviso_lote', 'sem aviso'));
  end if;
  r := public.montar_orcamento(v_ct2, '[{"sku": "CP491225C", "quantidade": 1}, {"sku": "COR07C", "quantidade": 1}]'::jsonb, jsonb_build_object('conversation_id', v_cv2));
  if r ->> 'status' = 'ok' and coalesce(r ->> 'aviso_lote', '') !~* 'diferente' then falhas := falhas || text 'filipe: 12 cordões x credenciais sem aviso'; end if;

  -- ===================================================================== LEO (frete com a cotação exata do produto)
  update public.conversations set needs_human = false where id = v_cv2;
  insert into public.frete_cotacoes (conversation_id, cep, servico, nome, valor, prazo_dias, skus)
  values (v_cv2, '01310100', 'pac', 'PAC', 28.43, 6, array['SV1200']);
  r := public.montar_orcamento(v_ct2, '[{"sku": "SV1200", "quantidade": 1}]'::jsonb,
                               jsonb_build_object('conversation_id', v_cv2, 'cep', '01310-100', 'frete_servico', 'pac'));
  if r ->> 'status' is distinct from 'ok' then falhas := falhas || ('leo: montar com frete ' || r::text);
  else
    if (select frete_cotacao_id from public.orcamentos where id = (r ->> 'orcamento_id')::uuid) is null then falhas := falhas || text 'leo: orçamento sem a cotação usada'; end if;
    if (select frete_valor from public.orcamentos where id = (r ->> 'orcamento_id')::uuid) <> 28.43 then falhas := falhas || text 'leo: frete diferente da cotação'; end if;
  end if;

  if array_length(falhas, 1) > 0 then raise exception 'FALHAS: %', array_to_string(falhas, ' | '); end if;
  raise exception 'OK lote 3 (desfeito de propósito)';
end $t$;
