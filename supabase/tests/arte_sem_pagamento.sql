-- Prompt 1 (30/11/2026): etapa arte_sem_pagamento, alertas arte_sem_pagamento e cliente_quer_ligar, cron da prévia pausado.
-- Roda em produção SEMPRE com ROLLBACK (o bloco termina em exceção com o resultado). Cria contato, conversa e pedido de teste.
do $t$
declare
  v_ct uuid; v_cv uuid; v_od uuid; v_ok boolean := true; v_msg text := ''; r jsonb; v_n int;
begin
  insert into public.contacts (wa_id, name, is_teste) values ('5531900000099', 'Teste arte sem pagamento', true) returning id into v_ct;
  insert into public.conversations (contact_id) values (v_ct) returning id into v_cv;
  insert into public.orders (contact_id, conversation_id, title, stage, teste) values (v_ct, v_cv, 'Pedido teste', 'cotando', true) returning id into v_od;

  -- 1) etapa aceita no pedido e queries existentes seguem funcionando
  update public.orders set stage = 'arte_sem_pagamento' where id = v_od;
  update public.orders set stage = 'cotando' where id = v_od;
  if (select count(*) from public.order_financials where order_id = v_od) <> 1 then v_ok := false; v_msg := v_msg || ' [order_financials]'; end if;

  -- 2) sem orçamento combinado (etapa novo) a ferramenta recusa
  update public.orders set stage = 'novo' where id = v_od;
  r := public.arte_sem_pagamento_abrir(v_cv, null, null);
  if (r ->> 'ok')::boolean or r ->> 'motivo' <> 'sem_orcamento_combinado' then v_ok := false; v_msg := v_msg || ' [abriu sem orcamento]'; end if;
  update public.orders set stage = 'cotando' where id = v_od;

  -- 3) sem material: pede o briefing e o card NÃO se move
  r := public.arte_sem_pagamento_abrir(v_cv, null, 'nao');
  if r ->> 'status' <> 'aguardando_briefing' or (select stage from public.orders where id = v_od) <> 'cotando' then v_ok := false; v_msg := v_msg || ' [briefing]'; end if;

  -- 4) resposta curta ("ok") não move; texto longo move, pausa a IA e alerta alto com link da conversa
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (v_cv, 'wamid.TESTE_ASP_1', 'in', 'text', 'ok', now() + interval '1 second');
  if (select stage from public.orders where id = v_od) <> 'cotando' then v_ok := false; v_msg := v_msg || ' [ok curto moveu]'; end if;
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (v_cv, 'wamid.TESTE_ASP_2', 'in', 'text', 'Logo azul, texto: Studio Bela, WhatsApp 31 99999-0000, cores azul e branco', now() + interval '2 seconds');
  if (select stage from public.orders where id = v_od) <> 'arte_sem_pagamento' then v_ok := false; v_msg := v_msg || ' [texto longo nao moveu]'; end if;
  if (select ai_handled from public.conversations where id = v_cv) or (select modo_atendimento from public.conversations where id = v_cv) <> 'humano' then v_ok := false; v_msg := v_msg || ' [IA nao pausou]'; end if;
  select count(*) into v_n from public.alertas where tipo = 'arte_sem_pagamento' and gravidade = 'alta' and order_id = v_od and dados ->> 'url' like '%/inbox/' || v_cv::text;
  if v_n <> 1 then v_ok := false; v_msg := v_msg || ' [alerta arte_sem_pagamento]'; end if;

  -- 5) já enviou material (imagem depois do orçamento): move na hora, e uma segunda chamada não duplica o alerta
  update public.orders set stage = 'cotando', arte_sem_pagamento_em = null, arte_sem_pagamento_pedida_em = null where id = v_od;
  delete from public.alertas where order_id = v_od;
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (v_cv, 'wamid.TESTE_ASP_3', 'in', 'image', null, now() + interval '3 seconds');
  r := public.arte_sem_pagamento_abrir(v_cv, null, 'sim');
  if r ->> 'status' <> 'movido' or (select stage from public.orders where id = v_od) <> 'arte_sem_pagamento' then v_ok := false; v_msg := v_msg || ' [material ja enviado]'; end if;
  perform public.arte_sem_pagamento_abrir(v_cv, null, 'sim');
  if (select count(*) from public.alertas where tipo = 'arte_sem_pagamento' and order_id = v_od) <> 1 then v_ok := false; v_msg := v_msg || ' [alerta duplicado]'; end if;

  -- 6) pedido pago nunca é movido; pagar a partir de arte_sem_pagamento leva a Pago
  update public.orders set payment_status = 'aprovado', payment_manual = true where id = v_od;
  update public.orders set stage = 'pago' where id = v_od;
  if (select stage from public.orders where id = v_od) <> 'pago' then v_ok := false; v_msg := v_msg || ' [nao foi para pago]'; end if;
  if (private.arte_sem_pagamento_mover(v_od) ->> 'motivo') <> 'ja_pago' then v_ok := false; v_msg := v_msg || ' [moveu pedido pago]'; end if;

  -- 7) cliente quer ligar: detecção, alerta alto com link da conversa e dedupe de 15 minutos
  if not (private.msg_quer_ligar('Posso ligar pra vocês?') and private.msg_quer_ligar('me liga por favor') and private.msg_quer_ligar('qual o telefone fixo de vocês?')
          and private.msg_quer_ligar('prefiro falar por telefone') and private.msg_quer_ligar('Quero ligar aí na gráfica')) then v_ok := false; v_msg := v_msg || ' [ligar nao detectado]'; end if;
  if private.msg_quer_ligar('quero 1000 cartões, qual o valor?') or private.msg_quer_ligar('não consigo abrir o link') or private.msg_quer_ligar('vou ligar o computador e mando a logo') then v_ok := false; v_msg := v_msg || ' [falso positivo ligar]'; end if;
  delete from public.alertas where conversation_id = v_cv;
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (v_cv, 'wamid.TESTE_LIG_1', 'in', 'text', 'Posso ligar pra vocês agora?', now() + interval '4 seconds');
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (v_cv, 'wamid.TESTE_LIG_2', 'in', 'text', 'me liga por favor', now() + interval '5 seconds');
  select count(*) into v_n from public.alertas where tipo = 'cliente_quer_ligar' and gravidade = 'alta' and conversation_id = v_cv and dados ->> 'url' like '%/inbox/' || v_cv::text;
  if v_n <> 1 then v_ok := false; v_msg := v_msg || ' [alerta ligar: ' || v_n || ']'; end if;

  -- 8) cron da prévia pausado e categorias
  if exists (select 1 from cron.job where jobname = 'previa-arte-processar' and active) then v_ok := false; v_msg := v_msg || ' [cron previa ativo]'; end if;
  if private.alerta_categoria('arte_sem_pagamento') <> 'arte_sem_pagamento' or private.alerta_categoria('cliente_quer_ligar') <> 'cliente_quer_ligar' then v_ok := false; v_msg := v_msg || ' [categorias]'; end if;

  raise exception 'ARTE_SEM_PAGAMENTO ok=% %', v_ok, v_msg;
end $t$;
