-- Lote 4 (11/12/2026): AQUECE_2M, BOM_DIA_9H, REATIVA_3 e reativacao-perder-3d.
-- Roda em produção com rollback: cada bloco termina com uma exceção que traz o resumo e nada é gravado.
-- Parte 1: AQUECE_2M e BOM_DIA_9H. Parte 2: REATIVA_3 (3% único, piso, WABA) e cron de 3 dias.
begin;
do $t$
declare
  r text := ''; falhas text := '';
  v_base timestamptz := ((now() at time zone 'America/Sao_Paulo')::date + time '12:00') at time zone 'America/Sao_Paulo';
  v_9h timestamptz := ((now() at time zone 'America/Sao_Paulo')::date + time '09:30') at time zone 'America/Sao_Paulo';
  v_anc timestamptz; v_o record; v_cv uuid; v_ct uuid; v_f uuid; v_n integer; j jsonb; v_item jsonb; v_status text; v_motivo text; v_txt text;
  v_staff uuid;
begin
  select id into v_staff from public.profiles limit 1;
  select q.id, q.contact_id, q.conversation_id into v_o
    from public.orcamentos q join public.contacts c on c.id = q.contact_id
   where q.status in ('enviado', 'rascunho') and q.total > 0 and coalesce(q.modo, 'padrao') = 'padrao' and q.conversation_id is not null
     and not private.contato_ja_pagou(q.contact_id) and not coalesce(q.teste, false)
   order by q.criado_em desc limit 1;
  if v_o.id is null then raise exception 'sem fixture de orçamento'; end if;
  v_ct := v_o.contact_id; v_cv := v_o.conversation_id; v_anc := v_base - interval '5 minutes';
  update public.contacts set marketing_consent = 'none', marketing_consent_at = null, status_lead = 'novo' where id = v_ct;
  delete from public.followup_fila where contact_id = v_ct;
  delete from public.reativacoes_enviadas where conversation_id = v_cv;
  update public.orcamentos set criado_em = v_base - interval '1 hour', status = 'enviado', validade_ate = v_base + interval '2 days' where id = v_o.id;
  update public.conversations set modo_atendimento = 'ia', last_inbound_at = v_base - interval '30 minutes' where id = v_cv;
  delete from public.messages where conversation_id = v_cv and created_at > v_base - interval '2 hours';
  insert into public.messages (conversation_id, direction, type, body, status, created_at, wa_message_id)
  values (v_cv, 'out', 'text', 'O valor ficou R$ 120,00 para 100 unidades.', 'sent', v_anc, 'l4test-' || gen_random_uuid());

  -- agenda 2 min depois, uma vez por orçamento
  v_n := private.fu_agendar_aquece(v_base);
  select id, agendado_para into v_f, v_anc from public.followup_fila where contact_id = v_ct and regra_codigo = 'AQUECE_2M';
  if v_f is null then falhas := falhas || ' aquece_nao_agendou'; end if;
  if v_anc <> (v_base - interval '3 minutes') then falhas := falhas || ' aquece_nao_e_2min'; end if;
  perform private.fu_agendar_aquece(v_base);
  if (select count(*) from public.followup_fila where orcamento_id = v_o.id and regra_codigo = 'AQUECE_2M') <> 1 then falhas := falhas || ' aquece_mais_de_um_por_orcamento'; end if;

  -- fora do horário (7h) cancela
  update public.followup_fila set agendado_para = ((now() at time zone 'America/Sao_Paulo')::date + time '06:50') at time zone 'America/Sao_Paulo' where id = v_f;
  perform private.followup_reservar_aquece(10, ((now() at time zone 'America/Sao_Paulo')::date + time '07:00') at time zone 'America/Sao_Paulo');
  select motivo into v_motivo from public.followup_fila where id = v_f;
  if v_motivo is distinct from 'fora_do_horario' then falhas := falhas || ' aquece_fora_do_horario(' || coalesce(v_motivo, '') || ')'; end if;
  update public.followup_fila set status = 'pendente', motivo = null, agendado_para = v_base - interval '3 minutes' where id = v_f;

  -- resposta do cliente em menos de 2 min cancela
  update public.conversations set last_inbound_at = v_base - interval '4 minutes' where id = v_cv;
  perform private.followup_reservar_aquece(10, v_base);
  select status, motivo into v_status, v_motivo from public.followup_fila where id = v_f;
  if v_status <> 'cancelado' or v_motivo <> 'cliente_respondeu' then falhas := falhas || ' resposta_nao_cancelou(' || coalesce(v_status, '') || '/' || coalesce(v_motivo, '') || ')'; end if;

  -- mensagem humana da equipe cancela
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  update public.conversations set last_inbound_at = v_base - interval '30 minutes' where id = v_cv;
  insert into public.messages (conversation_id, direction, type, body, status, created_at, sent_by, wa_message_id)
  values (v_cv, 'out', 'text', 'Oi, aqui é da equipe.', 'sent', v_base - interval '4 minutes', v_staff, 'l4test-' || gen_random_uuid());
  perform private.followup_reservar_aquece(10, v_base);
  select status, motivo into v_status, v_motivo from public.followup_fila where id = v_f;
  if v_status <> 'cancelado' or v_motivo <> 'mensagem_humana' then falhas := falhas || ' humano_nao_cancelou(' || coalesce(v_motivo, '') || ')'; end if;
  delete from public.messages where conversation_id = v_cv and sent_by is not null and created_at > v_base - interval '1 hour';

  -- modo humano
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  update public.conversations set modo_atendimento = 'humano' where id = v_cv;
  perform private.followup_reservar_aquece(10, v_base);
  select motivo into v_motivo from public.followup_fila where id = v_f;
  if v_motivo <> 'modo_humano' then falhas := falhas || ' modo_humano_nao_barrou'; end if;
  update public.conversations set modo_atendimento = 'ia' where id = v_cv;

  -- janela fechada: nunca envia (nem template)
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  update public.conversations set last_inbound_at = v_base - interval '30 hours', ad_window_until = null where id = v_cv;
  perform private.followup_reservar_aquece(10, v_base);
  select motivo into v_motivo from public.followup_fila where id = v_f;
  if v_motivo <> 'janela_fechada' then falhas := falhas || ' aquece_janela_fechada'; end if;
  update public.conversations set last_inbound_at = v_base - interval '30 minutes' where id = v_cv;

  -- caminho feliz: texto livre, termina em pergunta, sem preço
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  j := private.followup_reservar_aquece(10, v_base);
  if not exists (select 1 from jsonb_array_elements(j -> 'itens') e where e ->> 'fila_id' = v_f::text) then falhas := falhas || ' aquece_nao_reservou'; end if;
  v_item := public.followup_montar(v_f, v_base);
  if v_item ->> 'acao' <> 'enviar' or v_item ->> 'via' <> 'livre' or v_item ->> 'template' is not null then falhas := falhas || ' aquece_montar_nao_livre(' || v_item::text || ')'; end if;
  v_txt := v_item ->> 'texto';
  if v_txt !~ '\?$' then falhas := falhas || ' aquece_sem_pergunta'; end if;
  if v_txt ~ 'R\$' or v_txt ~ '—' then falhas := falhas || ' aquece_texto_invalido'; end if;
  -- "arte grátis" só enquanto a campanha vigente existir
  update public.app_settings set value = jsonb_set(jsonb_set(value, '{ativo}', 'true'), '{inicio}', to_jsonb(to_char(now() at time zone 'America/Sao_Paulo' - interval '5 days', 'YYYY-MM-DD')))
         || jsonb_build_object('ate', to_char((now() at time zone 'America/Sao_Paulo')::date + 3, 'YYYY-MM-DD')) where key = 'black_friday';
  if (public.followup_montar(v_f, v_base) ->> 'texto') !~* 'arte é grátis' then falhas := falhas || ' aquece_sem_campanha_vigente'; end if;
  update public.app_settings set value = value || jsonb_build_object('ate', to_char((now() at time zone 'America/Sao_Paulo')::date - 2, 'YYYY-MM-DD')) where key = 'black_friday';
  if (public.followup_montar(v_f, v_base) ->> 'texto') ~* 'gr[aá]tis' then falhas := falhas || ' aquece_arte_gratis_fora_da_vigencia'; end if;

  -- não consome a trava diária da cadência, mas conta no anti-spam global
  perform public.followup_resultado(v_f, true, 'livre', 'wamid-l4', null, false, v_base);
  if private.proativas_hoje(v_ct, v_base) <> 0 then falhas := falhas || ' aquece_consumiu_trava_diaria'; end if;
  if private.proativas_hoje_total(v_ct, v_base) <> 1 then falhas := falhas || ' aquece_fora_do_anti_spam_global'; end if;

  -- BOM_DIA_9H
  delete from public.followup_fila where contact_id = v_ct;
  update public.conversations set last_inbound_at = v_9h - interval '18 hours', ad_window_until = null, modo_atendimento = 'ia' where id = v_cv;
  update public.orcamentos set criado_em = v_9h - interval '20 hours', status = 'enviado' where id = v_o.id;
  v_n := private.fu_agendar_bomdia(v_9h);
  select id into v_f from public.followup_fila where contact_id = v_ct and regra_codigo = 'BOM_DIA_9H' and agendado_para = ((v_9h at time zone 'America/Sao_Paulo')::date + time '09:00') at time zone 'America/Sao_Paulo';
  if v_f is null then falhas := falhas || ' bomdia_nao_agendou_9h'; end if;
  j := private.followup_reservar_aquece(50, v_9h);
  if not exists (select 1 from jsonb_array_elements(j -> 'itens') e where e ->> 'fila_id' = v_f::text) then falhas := falhas || ' bomdia_nao_reservou'; end if;
  v_item := public.followup_montar(v_f, v_9h);
  if v_item ->> 'via' <> 'livre' or v_item ->> 'template' is not null or (v_item ->> 'texto') !~* '^Bom dia' then falhas := falhas || ' bomdia_texto'; end if;
  -- quem já recebeu proativa hoje é pulado
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  insert into public.reativacoes_enviadas (order_id, conversation_id, stage, canal, template_name, enviado_em) values (null, v_cv, 'conversa', 'livre', null, v_9h);
  perform private.followup_reservar_aquece(50, v_9h);
  select status, motivo into v_status, v_motivo from public.followup_fila where id = v_f;
  if v_status <> 'pulado' or v_motivo <> 'proativa_hoje' then falhas := falhas || ' bomdia_proativa_hoje(' || coalesce(v_motivo, '') || ')'; end if;
  delete from public.reativacoes_enviadas where conversation_id = v_cv;
  -- janela fechada: pula e nunca gasta template
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  update public.conversations set last_inbound_at = v_9h - interval '27 hours' where id = v_cv;
  perform private.followup_reservar_aquece(50, v_9h);
  select status, motivo into v_status, v_motivo from public.followup_fila where id = v_f;
  if v_status <> 'pulado' or v_motivo <> 'janela_fechada' then falhas := falhas || ' bomdia_janela_fechada(' || coalesce(v_motivo, '') || ')'; end if;
  if (public.followup_montar(v_f, v_9h) ->> 'acao') <> 'pular' then falhas := falhas || ' bomdia_montou_com_janela_fechada'; end if;
  -- opt-out, retorno agendado e modo humano
  update public.conversations set last_inbound_at = v_9h - interval '18 hours' where id = v_cv;
  update public.followup_fila set status = 'pendente', motivo = null where id = v_f;
  update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now() where id = v_ct;
  perform private.followup_reservar_aquece(50, v_9h);
  if (select motivo from public.followup_fila where id = v_f) <> 'optout' then falhas := falhas || ' bomdia_optout'; end if;
  update public.contacts set marketing_consent = 'none', marketing_consent_at = null where id = v_ct;
  delete from public.followup_fila where contact_id = v_ct;
  insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para) values (v_ct, v_cv, 'RETORNO', 'RETORNO:l4test:' || v_ct::text, v_9h + interval '1 day');
  perform private.fu_agendar_bomdia(v_9h);
  if exists (select 1 from public.followup_fila where contact_id = v_ct and regra_codigo = 'BOM_DIA_9H') then falhas := falhas || ' bomdia_com_retorno_agendado'; end if;
  delete from public.followup_fila where contact_id = v_ct;
  update public.conversations set modo_atendimento = 'humano' where id = v_cv;
  perform private.fu_agendar_bomdia(v_9h);
  if exists (select 1 from public.followup_fila where contact_id = v_ct and regra_codigo = 'BOM_DIA_9H') then falhas := falhas || ' bomdia_modo_humano'; end if;
  update public.conversations set modo_atendimento = 'ia' where id = v_cv;

  r := case when falhas = '' then 'OK todos os checks (aquece e bom dia)' else 'FALHAS:' || falhas end;
  raise exception 'LOTE4_PARTE1 %', r;
end $t$;
rollback;

begin;
do $t$
declare
  r text := ''; falhas text := '';
  j jsonb; v_status text; v_ords uuid[]; v_a uuid; v_b uuid; v_c uuid; v_cv uuid; v_ct uuid; v_pg_antes uuid; v_pg_depois uuid; v_total numeric; v_gross numeric; v_cat text; v_cond integer;
begin
  -- pedidos em aguardo cujo 3% cabe no piso (lucro bruto mínimo e custo x multiplicador)
  select array_agg(id) into v_ords from (
    select o.id from public.orders o cross join public.parametros_comerciais pr
      cross join lateral (select coalesce(sum(qty * unit_price), 0) gross, coalesce(sum(qty * unit_cost), 0) cost from public.order_items i where i.order_id = o.id) s
     where pr.id = 1 and o.stage = 'aguardando_pagamento' and o.excluido_em is null and o.cancelado_em is null and not coalesce(o.teste, false) and o.payment_link is not null
       and o.conversation_id is not null and not private.contato_ja_pagou(o.contact_id) and coalesce(o.discount_pct, 0) = 0
       and (select count(*) from public.pagamentos p where p.order_id = o.id and p.eh_link and p.link_ativo) = 1
       and s.cost > 0 and round(s.gross * 0.97, 2) - s.cost >= pr.lucro_bruto_minimo + 5 and round(s.gross * 0.97, 2) >= round(s.cost * pr.multiplicador_piso, 2) + 5
       and exists (select 1 from public.orcamentos q where q.order_id = o.id and coalesce(q.desconto_valor, 0) = 0)
     order by o.created_at desc limit 3) z;
  if coalesce(array_length(v_ords, 1), 0) < 3 then raise exception 'sem 3 pedidos de fixture (%)', coalesce(array_length(v_ords, 1), 0); end if;
  v_a := v_ords[1]; v_b := v_ords[2]; v_c := v_ords[3];

  -- 3% abaixo do piso recusa (custo simulado alto), sem aplicar nada; o bloco interno é desfeito
  select conversation_id, contact_id into v_cv, v_ct from public.orders where id = v_c;
  delete from public.reativacoes_enviadas where conversation_id = v_cv;
  delete from public.followup_fila where contact_id = v_ct;
  update public.contacts set marketing_consent = 'none', marketing_consent_at = null where id = v_ct;
  update public.conversations set last_inbound_at = now() - interval '1 hour', ad_window_until = null where id = v_cv;
  begin
    set local session_replication_role = replica;
    update public.order_items set unit_cost = unit_price * 0.98 where order_id = v_c;
    j := public.reativa3_preparar(v_c);
    v_status := (select discount_pct::text from public.orders where id = v_c);
    raise exception 'DESFAZER';
  exception when others then
    if sqlerrm <> 'DESFAZER' then raise; end if;
  end;
  if coalesce((j ->> 'ok')::boolean, true) or j ->> 'motivo' <> 'abaixo_do_piso' then falhas := falhas || ' piso_nao_recusou(' || j::text || ')'; end if;
  if v_status::numeric <> 0 then falhas := falhas || ' piso_aplicou_desconto'; end if;

  -- pedido A: janela aberta aplica uma vez; o segundo clique não gera novo desconto; mesmo link, valor novo
  select conversation_id, contact_id into v_cv, v_ct from public.orders where id = v_a;
  delete from public.reativacoes_enviadas where conversation_id = v_cv;
  delete from public.followup_fila where contact_id = v_ct;
  update public.contacts set marketing_consent = 'none', marketing_consent_at = null where id = v_ct;
  update public.conversations set last_inbound_at = now() - interval '1 hour', ad_window_until = null where id = v_cv;
  select id into v_pg_antes from public.pagamentos where order_id = v_a and eh_link and link_ativo;
  select coalesce(sum(qty * unit_price), 0) into v_gross from public.order_items where order_id = v_a;
  j := public.reativa3_preparar(v_a);
  if not coalesce((j ->> 'ok')::boolean, false) or not (j ->> 'desconto_aplicado')::boolean or j ->> 'via' <> 'livre' then falhas := falhas || ' reativa3_primeiro_clique(' || j::text || ')'; end if;
  if (j ->> 'texto') !~ '3%' or (j ->> 'texto') !~ '\?$' then falhas := falhas || ' reativa3_texto'; end if;
  select total into v_total from public.order_financials where order_id = v_a;
  if v_total <> round(v_gross * 0.97, 2) or (select discount_pct from public.orders where id = v_a) <> 3 then falhas := falhas || ' reativa3_total_errado'; end if;
  select id into v_pg_depois from public.pagamentos where order_id = v_a and eh_link and link_ativo;
  if v_pg_antes is distinct from v_pg_depois or (select valor from public.pagamentos where id = v_pg_depois) <> v_total then falhas := falhas || ' reativa3_link_nao_atualizou'; end if;
  j := public.reativa3_preparar(v_a);
  if not coalesce((j ->> 'ok')::boolean, false) or (j ->> 'desconto_aplicado')::boolean or not (j ->> 'ja_aplicado')::boolean then falhas := falhas || ' reativa3_segundo_clique_novo_desconto(' || j::text || ')'; end if;
  if (select discount_pct from public.orders where id = v_a) <> 3 or (select total from public.order_financials where order_id = v_a) <> v_total then falhas := falhas || ' reativa3_acumulou'; end if;
  select count(*) into v_cond from public.condicoes_especiais c join public.orcamentos q on q.id = c.orcamento_id where q.order_id = v_a and c.gatilho = 'REATIVA_3';
  if v_cond <> 1 then falhas := falhas || ' reativa3_condicao(' || v_cond || ')'; end if;

  -- 3 dias sem resposta e sem pagamento vão para Perdido; com resposta o pedido segue aberto, sem mexer no valor
  update public.orders set reativa3_em = now() - interval '4 days' where id = v_a;
  update public.conversations set last_inbound_at = now() - interval '1 day' where id = v_cv;
  perform public.reativacao_perder_3d_executar(now());
  if (select stage from public.orders where id = v_a) <> 'aguardando_pagamento' then falhas := falhas || ' perdeu_mesmo_com_resposta'; end if;
  if (select total from public.order_financials where order_id = v_a) <> v_total then falhas := falhas || ' resposta_mexeu_no_valor'; end if;
  update public.conversations set last_inbound_at = now() - interval '5 days' where id = v_cv;
  perform public.reativacao_perder_3d_executar(now());
  if (select stage from public.orders where id = v_a) <> 'perdido' or (select motivo_perda from public.orders where id = v_a) <> 'sem_resposta_reativacao' then falhas := falhas || ' nao_foi_para_perdido'; end if;

  -- pedido B: janela fechada sem opt-in manda utilidade SEM desconto (nunca marketing)
  select conversation_id, contact_id into v_cv, v_ct from public.orders where id = v_b;
  delete from public.reativacoes_enviadas where conversation_id = v_cv;
  delete from public.followup_fila where contact_id = v_ct;
  update public.contacts set marketing_consent = 'none', marketing_consent_at = null where id = v_ct;
  update public.conversations set last_inbound_at = now() - interval '30 hours', ad_window_until = null where id = v_cv;
  j := public.reativa3_preparar(v_b);
  select upper(category) into v_cat from public.templates_cache where name = j ->> 'template' and status = 'APPROVED' limit 1;
  if not coalesce((j ->> 'ok')::boolean, false) or j ->> 'via' <> 'template' or j ->> 'template' <> 'pagamento_pendente' or v_cat <> 'UTILITY' then falhas := falhas || ' janela_fechada_sem_optin(' || j::text || ')'; end if;
  if (j ->> 'desconto_aplicado')::boolean or (select discount_pct from public.orders where id = v_b) <> 0 or (j ->> 'variaveis') ~ '3%' then falhas := falhas || ' janela_fechada_citou_desconto'; end if;

  -- pedido C: janela fechada com opt-in pode usar o template de marketing com o desconto
  select conversation_id, contact_id into v_cv, v_ct from public.orders where id = v_c;
  update public.contacts set marketing_consent = 'opted_in', marketing_consent_at = now() where id = v_ct;
  update public.conversations set last_inbound_at = now() - interval '30 hours', ad_window_until = null where id = v_cv;
  j := public.reativa3_preparar(v_c);
  select upper(category) into v_cat from public.templates_cache where name = j ->> 'template' and status = 'APPROVED' limit 1;
  if not coalesce((j ->> 'ok')::boolean, false) or j ->> 'template' <> 'condicao_especial_orcamento' or v_cat <> 'MARKETING' or not (j ->> 'desconto_aplicado')::boolean then falhas := falhas || ' janela_fechada_com_optin(' || j::text || ')'; end if;

  r := case when falhas = '' then 'OK todos os checks (reativa3)' else 'FALHAS:' || falhas end;
  raise exception 'LOTE4_PARTE2 %', r;
end $t$;
rollback;
