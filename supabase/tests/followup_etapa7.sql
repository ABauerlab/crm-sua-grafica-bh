-- Etapa 7: follow-ups, pós-venda, status do pedido, observabilidade. Relógio acelerado: toda função recebe p_agora. Desfaz tudo no fim.
-- Sucesso aparece como "OK: N testes passaram"; falha lista os casos.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

-- cenário base: contato, conversa, orçamento enviado em t0 (a cliente escreveu 30 min antes do envio)
create or replace function pg_temp.mk(p_wa text, p_t0 timestamptz, p_itens jsonb default '[{"sku":"PFL02","quantidade":1},{"sku":"CFV20","quantidade":1}]') returns jsonb
language plpgsql as $$
declare v_ct uuid; v_cv uuid; v_o jsonb; v_oid uuid;
begin
  insert into public.contacts (wa_id, name) values (p_wa, 'maria souza') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento, last_inbound_at) values (v_ct, true, 'ia', p_t0 - interval '30 minutes') returning id into v_cv;
  v_o := public.montar_orcamento(v_ct, p_itens, jsonb_build_object('conversation_id', v_cv, 'bairro', 'Centro', 'arte', 'nenhuma'));
  v_oid := (v_o ->> 'orcamento_id')::uuid;
  perform public.orcamento_marcar_enviado(v_oid);
  update public.orcamentos set pdf_enviado_em = p_t0 where id = v_oid;
  return jsonb_build_object('ct', v_ct, 'cv', v_cv, 'orc', v_oid);
end $$;

do $$
declare
  t0 timestamptz := (date_trunc('day', now() at time zone 'America/Sao_Paulo') - interval '6 days' + interval '13 hours') at time zone 'America/Sao_Paulo';
  a jsonb; b jsonb; c jsonb; v_r jsonb; v_it jsonb; v_m jsonb; v_f uuid; v_n int; v_ct uuid; v_cv uuid; v_orc uuid; v_cond jsonb; v_s text;
  v_ord uuid; v_ord2 uuid; v_pag uuid; v_av uuid; v_staff uuid := gen_random_uuid(); v_sab timestamptz;
begin
  perform set_config('request.jwt.claim.role', 'service_role', true);
  update public.agente_config set ia_ligada = true, atende_24h = true where id = 1;
  update public.app_settings set value = jsonb_set(value, '{enabled}', 'true') where key = 'agent';
  -- Lote 6 (03/12/2026): F1-F4, PAG_* e F2_AD3H foram desligadas em produção e a recuperação passou para REC_*.
  -- Este bloco segue como regressão do motor: religa as regras antigas e desliga as REC só dentro da transação.
  update public.followup_regras set ativo = true where codigo in ('F1', 'F2', 'F3', 'F4', 'PAG_20M', 'PAG_6H', 'PAG_24H', 'PAG_CHK', 'F2_AD3H');
  update public.followup_regras set ativo = false where codigo like 'REC\_%';
  perform pg_temp.chk((select validade_orcamento_horas from public.parametros_comerciais) = 168, 'validade do orçamento cobre a cadência (168 h)');

  -- ===================================================================================================================
  -- A. Cadência completa COM condição no F3 (janela fechada), F4 sem benefício (a política permite 1 condição por orçamento)
  -- ===================================================================================================================
  a := pg_temp.mk('5531977000001', t0);
  v_r := public.followup_agendar(t0 + interval '1 minute');
  perform pg_temp.chk((select count(*) from public.followup_fila where contact_id = (a ->> 'ct')::uuid and regra_codigo ~ '^F[1-4]$') = 4, 'A: agendador cria F1 a F4 uma vez');
  perform public.followup_agendar(t0 + interval '2 minutes');
  perform pg_temp.chk((select count(*) from public.followup_fila where contact_id = (a ->> 'ct')::uuid) = 4, 'A: agendador é idempotente');
  perform pg_temp.chk((public.followup_reservar('cadencia', 20, t0 + interval '1 hour') -> 'itens') = '[]'::jsonb, 'A: nada vence antes de 2 horas');

  v_r := public.followup_reservar('cadencia', 20, t0 + interval '2 hours 10 minutes');
  perform pg_temp.chk(jsonb_array_length(v_r -> 'itens') = 1 and v_r #>> '{itens,0,regra}' = 'F1' and not (v_r #>> '{itens,0,precisa_condicao}')::boolean, 'A: F1 reservado, sem condição');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '2 hours 10 minutes');
  perform pg_temp.chk(v_m ->> 'acao' = 'enviar' and v_m ->> 'via' = 'livre' and v_m ->> 'texto' like 'Oi, Maria! %SG-%', 'A: F1 é mensagem livre com o nome e o número do orçamento');
  perform pg_temp.chk(v_m ->> 'texto' !~ '[—–]' and v_m ->> 'texto' !~* 'custo|margem|piso|sku', 'A: F1 sem travessão nem termo interno');
  perform public.followup_resultado(v_f, true, 'livre', 'wamid.A1', null, false, t0 + interval '2 hours 11 minutes');
  perform pg_temp.chk((select status from public.followup_fila where id = v_f) = 'enviado', 'A: F1 enviado');
  perform pg_temp.chk((public.followup_resultado(v_f, true, 'livre', 'wamid.A1x') ->> 'ja_registrado')::boolean, 'A: resultado repetido não duplica');

  v_r := public.followup_reservar('cadencia', 20, t0 + interval '20 hours 30 minutes');
  perform pg_temp.chk(v_r #>> '{itens,0,regra}' = 'F2', 'A: F2 cerca de 20 horas depois');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '20 hours 30 minutes');
  perform pg_temp.chk(v_m ->> 'via' = 'livre' and v_m ->> 'texto' like '%vale até%' and v_m ->> 'texto' like '%fica pronto dia%', 'A: F2 livre cita validade e data de pronto, sem condição');
  perform public.followup_resultado(v_f, true, 'livre', 'wamid.A2', null, false, t0 + interval '20 hours 31 minutes');

  v_r := public.followup_reservar('cadencia', 20, t0 + interval '2 days');
  perform pg_temp.chk(v_r #>> '{itens,0,regra}' = 'F3' and (v_r #>> '{itens,0,precisa_condicao}')::boolean and v_r #>> '{itens,0,gatilho}' = 'G2', 'A: F3 pede a condição G2 à ferramenta');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_cond := public.oferecer_condicao_especial((a ->> 'orc')::uuid, 'G2');
  perform pg_temp.chk(v_cond ->> 'tipo' <> 'sem_condicao', 'A: a função de condição devolveu benefício (' || coalesce(v_cond ->> 'tipo', '?') || ')');
  v_m := public.followup_montar(v_f, t0 + interval '2 days');
  perform pg_temp.chk(v_m ->> 'via' = 'template' and v_m ->> 'template' = 'condicao_especial_orcamento' and jsonb_array_length(v_m -> 'params') = 4, 'A: janela fechada usa o template condicao_especial_orcamento com 4 variáveis');
  perform pg_temp.chk((v_m ->> 'com_condicao')::boolean and v_m ->> 'texto' like '%condição especial%', 'A: texto livre traz a condição (texto_curto do banco)');
  perform pg_temp.chk((select condicao_id from public.followup_fila where id = v_f) is not null, 'A: fila guarda a condição usada');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.A3', null, false, t0 + interval '2 days 1 minute');
  perform pg_temp.chk((select followup_codigo from public.condicoes_especiais where orcamento_id = (a ->> 'orc')::uuid limit 1) = 'F3', 'A: resultado gravado em condicoes_especiais');
  perform pg_temp.chk(exists (select 1 from public.precos_praticados where orcamento_id = (a ->> 'orc')::uuid and followup_codigo = 'F3'), 'A: resultado gravado em precos_praticados');

  v_r := public.followup_reservar('cadencia', 20, t0 + interval '5 days');
  perform pg_temp.chk(v_r #>> '{itens,0,regra}' = 'F4' and v_r #>> '{itens,0,gatilho}' = 'G3', 'A: F4 no dia 5 (G3)');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_cond := public.oferecer_condicao_especial((a ->> 'orc')::uuid, 'G3');
  perform pg_temp.chk(v_cond ->> 'tipo' = 'sem_condicao', 'A: segunda condição no mesmo orçamento não existe (uma por orçamento)');
  v_m := public.followup_montar(v_f, t0 + interval '5 days');
  perform pg_temp.chk(v_m ->> 'template' = 'ultima_chance_orcamento' and jsonb_array_length(v_m -> 'params') = 2 and not (v_m ->> 'com_condicao')::boolean, 'A: sem condição, F4 vira ultima_chance_orcamento sem benefício');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.A4', null, false, t0 + interval '5 days 1 minute');
  perform pg_temp.chk((select status_lead from public.contacts where id = (a ->> 'ct')::uuid) = 'frio', 'A: depois do F4 o contato vira lead frio');
  perform pg_temp.chk(not exists (select 1 from public.followup_fila where contact_id = (a ->> 'ct')::uuid and status in ('pendente', 'reservado')), 'A: a cadência para (nada pendente)');

  -- ===================================================================================================================
  -- B. Sem condição disponível (usou condição há menos de 30 dias): lembretes simples; janela aberta usa texto livre
  -- ===================================================================================================================
  b := pg_temp.mk('5531977000002', t0);
  insert into public.orcamentos (contact_id, status, teste) values ((b ->> 'ct')::uuid, 'pago', true) returning id into v_orc;
  insert into public.condicoes_especiais (orcamento_id, contact_id, degrau, gatilho, tipo, valor, texto_curto, valida_ate, resultado)
  values (v_orc, (b ->> 'ct')::uuid, 2, 'G1', 'desconto', 10, 'condição antiga', now() - interval '3 days', 'expirada');
  perform public.followup_agendar(t0 + interval '1 minute');
  update public.followup_fila set status = 'enviado', enviado_em = t0 + interval '3 hours' where contact_id = (b ->> 'ct')::uuid and regra_codigo in ('F1', 'F2');
  v_r := public.followup_reservar('cadencia', 50, t0 + interval '2 days');
  select x into v_it from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = b ->> 'ct' and x ->> 'regra' = 'F3';
  perform pg_temp.chk(v_it is not null, 'B: F3 reservado');
  v_f := (v_it ->> 'fila_id')::uuid;
  v_cond := public.oferecer_condicao_especial((b ->> 'orc')::uuid, 'G2');
  perform pg_temp.chk(v_cond ->> 'tipo' = 'sem_condicao', 'B: quem usou condição nos últimos 30 dias não recebe outra');
  v_m := public.followup_montar(v_f, t0 + interval '2 days');
  perform pg_temp.chk(v_m ->> 'template' = 'orcamento_vence_hoje' and v_m ->> 'via' = 'template', 'B: janela fechada e sem condição manda orcamento_vence_hoje');
  -- janela aberta (a cliente respondeu e o agente reabriu a linha): texto livre
  update public.conversations set last_inbound_at = t0 + interval '2 days' - interval '2 hours' where id = (b ->> 'cv')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '2 days');
  perform pg_temp.chk(v_m ->> 'via' = 'livre' and v_m ->> 'texto' like '%vale até%' and v_m ->> 'texto' !~ 'condição especial', 'B: janela aberta e sem condição manda texto livre simples');
  -- F1 com janela fechada não gasta template
  update public.conversations set last_inbound_at = t0 - interval '3 days' where id = (b ->> 'cv')::uuid;
  update public.followup_fila set regra_codigo = 'F1' where id = v_f;
  v_m := public.followup_montar(v_f, t0 + interval '2 days');
  perform pg_temp.chk(v_m ->> 'acao' = 'pular' and v_m ->> 'motivo' = 'janela_fechada', 'B: F1 sem janela é pulado (não paga template)');
  update public.followup_fila set regra_codigo = 'F3' where id = v_f;

  -- ===================================================================================================================
  -- C. F4 com condição (política com 2 condições por orçamento) e lead frio
  -- ===================================================================================================================
  update public.politica_desconto set max_condicoes_por_orcamento = 2;
  c := pg_temp.mk('5531977000003', t0);
  perform public.followup_agendar(t0 + interval '1 minute');
  update public.followup_fila set status = 'enviado', enviado_em = t0 + interval '3 hours' where contact_id = (c ->> 'ct')::uuid and regra_codigo in ('F1', 'F2', 'F3');
  v_r := public.followup_reservar('cadencia', 50, t0 + interval '5 days');
  select x into v_it from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = c ->> 'ct' and x ->> 'regra' = 'F4';
  v_f := (v_it ->> 'fila_id')::uuid;
  v_cond := public.oferecer_condicao_especial((c ->> 'orc')::uuid, 'G3');
  perform pg_temp.chk(v_cond ->> 'tipo' <> 'sem_condicao', 'C: F4 recebe a última condição (degrau 3) quando a função permite (' || coalesce(v_cond ->> 'tipo', '?') || ')');
  v_m := public.followup_montar(v_f, t0 + interval '5 days');
  perform pg_temp.chk(v_m ->> 'template' = 'condicao_especial_orcamento' and v_m ->> 'texto' like '%Última chamada%', 'C: F4 com condição usa condicao_especial_orcamento');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.C4', null, false, t0 + interval '5 days 1 minute');
  perform pg_temp.chk((select status_lead from public.contacts where id = (c ->> 'ct')::uuid) = 'frio', 'C: marca lead frio e para');
  update public.politica_desconto set max_condicoes_por_orcamento = 1;

  -- ===================================================================================================================
  -- D. Condição expirada: link invalidado, orçamento atualizado vence, não oferece de novo e o último lembrete não cita mais
  -- ===================================================================================================================
  select orcamento_novo_id into v_orc from public.condicoes_especiais where orcamento_id = (c ->> 'orc')::uuid and resultado = 'oferecida' limit 1;
  update public.condicoes_especiais set valida_ate = now() - interval '1 hour' where orcamento_id = (c ->> 'orc')::uuid;
  perform public.expirar_condicoes_e_orcamentos();
  perform pg_temp.chk((select count(*) from public.condicoes_especiais where orcamento_id = (c ->> 'orc')::uuid and resultado = 'expirada') >= 1, 'D: condição vencida vira expirada');
  perform pg_temp.chk(v_orc is null or (select status from public.orcamentos where id = v_orc) = 'expirado', 'D: orçamento atualizado vence junto');
  perform pg_temp.chk((public.calcular_condicao_especial((c ->> 'orc')::uuid, 'G3') ->> 'tipo') = 'sem_condicao', 'D: depois de expirar a condição não se repete (volta ao preço normal)');

  -- ===================================================================================================================
  -- E. Optout, pago no meio da cadência, modo humano, IA pausada, fora do horário e limite de 1 por dia
  -- ===================================================================================================================
  a := pg_temp.mk('5531977000010', t0);   -- optout
  b := pg_temp.mk('5531977000011', t0);   -- pago no meio
  c := pg_temp.mk('5531977000012', t0);   -- modo humano
  perform public.followup_agendar(t0 + interval '1 minute');
  update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now(), marketing_consent_source = 'whatsapp' where id = (a ->> 'ct')::uuid;
  insert into public.orders (contact_id, conversation_id, title) values ((b ->> 'ct')::uuid, (b ->> 'cv')::uuid, 'Pedido') returning id into v_ord;
  update public.orders set payment_status = 'aprovado', stage = 'pago', paid_at = t0 + interval '3 hours' where id = v_ord;
  update public.conversations set modo_atendimento = 'humano', ai_handled = false where id = (c ->> 'cv')::uuid;
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '5 days');
  perform pg_temp.chk(not exists (select 1 from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' in (a ->> 'ct', b ->> 'ct', c ->> 'ct')), 'E: optout, pago e modo humano não recebem nada');
  perform pg_temp.chk((select count(*) from public.followup_fila where contact_id = (a ->> 'ct')::uuid and status = 'cancelado' and motivo = 'optout') = 4, 'E: optout cancela toda a cadência');
  perform pg_temp.chk((select count(*) from public.followup_fila where contact_id = (b ->> 'ct')::uuid and status = 'cancelado' and motivo = 'pago') = 4, 'E: pagamento no meio cancela tudo');
  perform pg_temp.chk((select count(*) from public.followup_fila where contact_id = (c ->> 'ct')::uuid and status = 'pulado' and motivo = 'modo_humano') = 4, 'E: modo humano pula tudo');

  -- IA pausada, horário e limite diário
  a := pg_temp.mk('5531977000020', t0);
  b := pg_temp.mk('5531977000021', t0, '[{"sku":"CFV20","quantidade":1}]');
  perform public.followup_agendar(t0 + interval '1 minute');
  update public.app_settings set value = jsonb_set(value, '{enabled}', 'false') where key = 'agent';
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '2 hours 10 minutes');
  perform pg_temp.chk(jsonb_array_length(v_r -> 'itens') = 0 and (select status from public.followup_fila where contact_id = (a ->> 'ct')::uuid and regra_codigo = 'F1') = 'pendente', 'E: Pausar IA segura os follow-ups (continuam pendentes)');
  update public.app_settings set value = jsonb_set(value, '{enabled}', 'true') where key = 'agent';
  -- 23h BRT (fora das 8h às 20h)
  v_r := public.followup_reservar('cadencia', 100, (date_trunc('day', t0 at time zone 'America/Sao_Paulo') + interval '23 hours') at time zone 'America/Sao_Paulo');
  perform pg_temp.chk(jsonb_array_length(v_r -> 'itens') = 0, 'E: fora das 8h às 20h nada sai');
  perform pg_temp.chk((select extract(hour from agendado_para at time zone 'America/Sao_Paulo') from public.followup_fila where contact_id = (a ->> 'ct')::uuid and regra_codigo = 'F1') = 8, 'E: o envio fica para as 8h seguintes');
  -- limite de 1 por dia: dois lembretes do mesmo contato no mesmo dia
  update public.followup_fila set agendado_para = t0 + interval '2 hours' where contact_id = (a ->> 'ct')::uuid and regra_codigo in ('F1', 'F2');
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '2 hours 10 minutes');
  perform pg_temp.chk((select count(*) from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = a ->> 'ct') = 1, 'E: no máximo 1 mensagem proativa por dia por contato');
  perform pg_temp.chk((select agendado_para from public.followup_fila where contact_id = (a ->> 'ct')::uuid and status = 'pendente' and regra_codigo in ('F1', 'F2') order by agendado_para limit 1) > t0 + interval '10 hours', 'E: a segunda fica para o dia seguinte');

  -- ===================================================================================================================
  -- F. Pagamento pendente: 1 h, 6 h e 24 h; condição vigente é avisada no último; pago cancela
  -- ===================================================================================================================
  b := pg_temp.mk('5531977000030', t0);
  select orcamento_id into v_orc from (select (b ->> 'orc')::uuid as orcamento_id) z;
  v_ord := (select (public.preparar_link_pagamento(v_orc) ->> 'order_id')::uuid);
  if v_ord is null then
    insert into public.orders (contact_id, conversation_id, title) values ((b ->> 'ct')::uuid, (b ->> 'cv')::uuid, 'Pedido do orçamento') returning id into v_ord;
    update public.orcamentos set order_id = v_ord where id = v_orc;
  end if;
  update public.pagamentos set link_ativo = false where order_id = v_ord;
  insert into public.pagamentos (order_id, eh_link, link_ativo, link, valor, status, modo, criado_em)
  values (v_ord, true, true, 'https://pagamento.exemplo/abc', 100, 'pendente', 'teste', t0) returning id into v_pag;
  perform public.followup_agendar(t0 + interval '1 minute');
  update public.followup_fila set status = 'cancelado', motivo = 'teste' where contact_id = (b ->> 'ct')::uuid and regra_codigo ~ '^F[1-4]$';
  perform pg_temp.chk((select count(*) from public.followup_fila where order_id = v_ord and regra_codigo like 'PAG_%') = 3, 'F: três lembretes de pagamento (1, 6 e 24 horas)');
  update public.conversations set last_inbound_at = t0 where id = (b ->> 'cv')::uuid;
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '1 hour 5 minutes');
  select x into v_it from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = b ->> 'ct' and x ->> 'regra' = 'PAG_1H';
  perform pg_temp.chk(v_it is not null, 'F: PAG_1H reservado');
  v_m := public.followup_montar((v_it ->> 'fila_id')::uuid, t0 + interval '1 hour 5 minutes');
  perform pg_temp.chk(v_m ->> 'via' = 'livre' and v_m ->> 'texto' like '%https://pagamento.exemplo/abc%', 'F: lembrete livre leva o link ativo');
  perform public.followup_resultado((v_it ->> 'fila_id')::uuid, true, 'livre', 'wamid.P1', null, false, t0 + interval '1 hour 6 minutes');
  -- 6 h, mesmo dia: o limite diário adia
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '6 hours 5 minutes');
  perform pg_temp.chk(not exists (select 1 from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = b ->> 'ct'), 'F: PAG_6H no mesmo dia espera o dia seguinte (1 por dia)');
  update public.followup_fila set agendado_para = t0 + interval '1 day' where order_id = v_ord and regra_codigo = 'PAG_6H';
  -- 24 h com condição vigente: avisa que expira
  insert into public.condicoes_especiais (orcamento_id, contact_id, degrau, gatilho, tipo, valor, texto_curto, valida_ate, resultado)
  values (v_orc, (b ->> 'ct')::uuid, 2, 'G2', 'desconto', 8, 'R$ 8,00 de desconto', t0 + interval '3 days', 'oferecida');
  update public.followup_fila set agendado_para = t0 + interval '2 days' where order_id = v_ord and regra_codigo = 'PAG_24H';
  update public.followup_fila set status = 'enviado', enviado_em = t0 + interval '1 day' where order_id = v_ord and regra_codigo = 'PAG_6H';
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '2 days');
  select x into v_it from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = b ->> 'ct' and x ->> 'regra' = 'PAG_24H';
  v_m := public.followup_montar((v_it ->> 'fila_id')::uuid, t0 + interval '2 days');
  perform pg_temp.chk(v_m ->> 'texto' like '%condição especial vale só até%', 'F: último lembrete avisa que a condição expira');
  perform pg_temp.chk(v_m ->> 'template' = 'pagamento_pendente' and v_m ->> 'via' = 'template', 'F: janela fechada usa pagamento_pendente');
  -- pagamento aprovado cancela o que falta
  update public.followup_fila set status = 'pendente' where id = (v_it ->> 'fila_id')::uuid;
  update public.orders set payment_status = 'aprovado', stage = 'pago', paid_at = t0 + interval '2 days' where id = v_ord;
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '2 days 5 minutes');
  perform pg_temp.chk((select status from public.followup_fila where id = (v_it ->> 'fila_id')::uuid) = 'cancelado', 'F: pedido pago cancela o lembrete pendente');

  -- ===================================================================================================================
  -- G. Falhas: tentativas e erro
  -- ===================================================================================================================
  a := pg_temp.mk('5531977000040', t0);
  perform public.followup_agendar(t0 + interval '1 minute');
  v_r := public.followup_reservar('cadencia', 100, t0 + interval '2 hours 10 minutes');
  select x into v_it from jsonb_array_elements(v_r -> 'itens') x where x ->> 'contact_id' = a ->> 'ct';
  v_f := (v_it ->> 'fila_id')::uuid;
  perform public.followup_resultado(v_f, false, null, null, 'meta_131047', false, t0 + interval '2 hours 11 minutes');
  perform pg_temp.chk((select status from public.followup_fila where id = v_f) = 'pendente' and (select agendado_para from public.followup_fila where id = v_f) > t0 + interval '2 hours 15 minutes', 'G: falha temporária volta para a fila com espera');
  update public.followup_fila set status = 'reservado', reservado_em = t0, tentativas = 3 where id = v_f;
  perform public.followup_liberar_travados(t0 + interval '1 hour');
  perform pg_temp.chk((select status from public.followup_fila where id = v_f) = 'erro', 'G: reserva travada na terceira tentativa vira erro');
  update public.followup_fila set status = 'reservado', reservado_em = t0, tentativas = 1 where id = v_f;
  perform public.followup_liberar_travados(t0 + interval '1 hour');
  perform pg_temp.chk((select status from public.followup_fila where id = v_f) = 'pendente', 'G: reserva travada com tentativas sobrando é liberada (reprocesso seguro)');
  perform public.followup_resultado(v_f, false, null, null, 'sem_optin_marketing', true);
  perform pg_temp.chk((select status from public.followup_fila where id = v_f) = 'pulado', 'G: falha permanente pula sem repetir');

  -- ===================================================================================================================
  -- H. Re-armar depois da resposta ("vou pensar")
  -- ===================================================================================================================
  b := pg_temp.mk('5531977000050', t0);
  perform public.followup_agendar(t0 + interval '1 minute');
  update public.followup_fila set status = 'cancelado', motivo = 'cliente_respondeu' where contact_id = (b ->> 'ct')::uuid;
  v_r := public.agente_agendar_followup((b ->> 'cv')::uuid, 'orcamento', 'dia2');
  perform pg_temp.chk((v_r ->> 'ok')::boolean and (select status from public.followup_fila where contact_id = (b ->> 'ct')::uuid and regra_codigo = 'F3') = 'pendente', 'H: o agente reabre o F3 depois da resposta do cliente');

  -- ===================================================================================================================
  -- I. Pós-venda e recompra
  -- ===================================================================================================================
  insert into public.contacts (wa_id, name) values ('5531977000060', 'joão pedro') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento, last_inbound_at) values (v_ct, false, 'humano', t0 - interval '10 days') returning id into v_cv;
  insert into public.orders (contact_id, conversation_id, title, stage, payment_status, paid_at, delivery_method)
  values (v_ct, v_cv, 'Cartões', 'producao', 'aprovado', t0 - interval '5 days', 'retirada') returning id into v_ord;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord, 'CFV20', 'Cartão de visita 1000 un', 1, 50, 120);
  v_r := public.pedido_marcar_entregue(v_ord);
  perform pg_temp.chk((v_r ->> 'ok')::boolean and (select stage from public.orders where id = v_ord) = 'entregue', 'I: marcar entregue move para Entregue');
  perform pg_temp.chk((select count(*) from public.followup_fila where order_id = v_ord and regra_codigo in ('POS_ENTREGA', 'RECOMPRA_CARTAO')) = 2, 'I: entrega agenda satisfação e recompra do cartão');
  perform pg_temp.chk(not exists (select 1 from public.followup_fila where order_id = v_ord and regra_codigo in ('RECOMPRA_ADESIVO', 'RECOMPRA_PANFLETO')), 'I: só o ciclo do produto comprado');
  select delivered_at into t0 from public.orders where id = v_ord;   -- a entrega aconteceu agora
  v_r := public.followup_reservar('pos', 20, t0 + interval '1 day 2 hours');
  perform pg_temp.chk(jsonb_array_length(v_r -> 'itens') = 1 and v_r #>> '{itens,0,regra}' = 'POS_ENTREGA', 'I: no dia seguinte sai só a satisfação, mesmo em modo humano');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '1 day 2 hours');
  perform pg_temp.chk(v_m ->> 'template' = 'pos_venda_satisfacao' and v_m ->> 'via' = 'template', 'I: janela fechada usa pos_venda_satisfacao');
  update public.conversations set last_inbound_at = t0 + interval '1 day' where id = v_cv;
  v_m := public.followup_montar(v_f, t0 + interval '1 day 2 hours');
  perform pg_temp.chk(v_m ->> 'via' = 'livre' and v_m ->> 'texto' like '%adesivos ou panfletos%', 'I: janela aberta manda texto livre com upsell relevante');
  perform public.followup_resultado(v_f, true, 'livre', 'wamid.I1', null, false, t0 + interval '1 day 2 hours');
  v_r := public.followup_reservar('pos', 20, t0 + interval '60 days 1 hour');
  perform pg_temp.chk(v_r #>> '{itens,0,regra}' = 'RECOMPRA_CARTAO', 'I: recompra do cartão em cerca de 60 dias');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '60 days 1 hour');
  perform pg_temp.chk(v_m ->> 'template' = 'recompra_lembrete' and jsonb_array_length(v_m -> 'params') = 2, 'I: recompra usa recompra_lembrete (nome e produto)');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.I2', null, false, t0 + interval '60 days 2 hours');
  perform pg_temp.chk(((public.recompra_disparar(v_f)) ->> 'motivo') = 'ja_enviado', 'I: recompra uma vez por ciclo (disparo manual recusa)');
  -- lista e disparo manual de outro ciclo, com optout
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  insert into auth.users (id, email) values (v_staff, 'contato.bauerlab@gmail.com');
  insert into public.profiles (id, name, role) values (v_staff, 'Dono', 'admin');
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform set_config('request.jwt.claims', jsonb_build_object('email', 'contato.bauerlab@gmail.com', 'role', 'authenticated')::text, true);
  perform pg_temp.chk(jsonb_array_length(public.recompra_lista()) >= 1, 'I: lista Recompra aparece para o dono');
  perform set_config('request.jwt.claim.role', 'service_role', true);
  update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now(), marketing_consent_source = 'whatsapp' where id = v_ct;
  update public.followup_fila set status = 'cancelado', motivo = 'x' where id = v_f;
  perform pg_temp.chk(((public.recompra_disparar(v_f)) ->> 'motivo') = 'optout', 'I: disparo manual respeita optout');
  update public.contacts set marketing_consent = 'none', marketing_consent_at = null, marketing_consent_source = null where id = v_ct;
  v_r := public.recompra_disparar(v_f);
  perform pg_temp.chk((v_r ->> 'ok')::boolean and (select manual from public.followup_fila where id = v_f), 'I: disparo manual reagenda para o próximo horário permitido');

  -- ===================================================================================================================
  -- J. Status do pedido (WF8): retirada, entrega, idempotência
  -- ===================================================================================================================
  insert into public.contacts (wa_id, name) values ('5531977000070', 'ana lima') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento, last_inbound_at) values (v_ct, false, 'humano', now() - interval '2 hours') returning id into v_cv;
  insert into public.orders (contact_id, conversation_id, title, stage, payment_status, paid_at, delivery_method)
  values (v_ct, v_cv, 'Panfletos', 'producao', 'aprovado', now() - interval '1 day', 'retirada') returning id into v_ord;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord, 'PFL01', 'Panfleto', 1, 50, 120);
  perform pg_temp.chk((select subestatus_pedido from public.orders where id = v_ord) = 'em_producao' or (select subestatus_pedido from public.orders where id = v_ord) is null, 'J: card em Produção começa em produção (ou sem subestatus em pedido antigo)');
  v_r := public.pedido_definir_subestatus(v_ord, 'pronto_retirada');
  perform pg_temp.chk((v_r ->> 'ok')::boolean and v_r ->> 'aviso' = 'agendado', 'J: pronto para retirada agenda o aviso');
  perform pg_temp.chk((public.pedido_definir_subestatus(v_ord, 'pronto_retirada') ->> 'ok')::boolean, 'J: repetir o clique não cria outro aviso');
  perform pg_temp.chk((select count(*) from public.pedido_avisos where order_id = v_ord) = 1, 'J: um aviso por pedido e tipo');
  -- segunda-feira 10h (aberto) e sábado 10h (fechado)
  v_sab := (date_trunc('week', now() at time zone 'America/Sao_Paulo') + interval '1 week' + interval '5 days 10 hours') at time zone 'America/Sao_Paulo';
  v_r := public.pedido_avisos_reservar(10, v_sab);
  perform pg_temp.chk(jsonb_array_length(v_r -> 'itens') = 1, 'J: WF8 reserva o aviso pendente');
  v_av := (v_r #>> '{itens,0,aviso_id}')::uuid;
  update public.conversations set last_inbound_at = v_sab - interval '1 hour' where id = v_cv;
  v_m := public.pedido_aviso_montar(v_av, v_sab);
  perform pg_temp.chk(v_m ->> 'via' = 'livre' and v_m ->> 'texto' like '%Rio de Janeiro, 462%' and v_m ->> 'texto' like '%sexta das 9h às 18h30%', 'J: janela aberta manda texto livre com endereço e horário');
  perform pg_temp.chk(v_m ->> 'texto' like '%Estamos fora do horário agora%' and v_m ->> 'texto' like '%segunda%', 'J: fora do expediente informa o próximo horário disponível');
  update public.conversations set last_inbound_at = v_sab - interval '3 days' where id = v_cv;
  v_m := public.pedido_aviso_montar(v_av, v_sab);
  perform pg_temp.chk(v_m ->> 'via' = 'template' and v_m ->> 'template' = 'pedido_pronto_retirada' and jsonb_array_length(v_m -> 'params') = 2, 'J: janela fechada usa pedido_pronto_retirada');
  v_m := public.pedido_aviso_montar(v_av, (date_trunc('day', now() at time zone 'America/Sao_Paulo') - ((extract(dow from now() at time zone 'America/Sao_Paulo')::int + 6) % 7) * interval '1 day' + interval '10 hours') at time zone 'America/Sao_Paulo');
  perform pg_temp.chk(v_m ->> 'texto' like '%Pode retirar hoje até as 17h%', 'J: dentro do expediente informa até que horas pode retirar');
  perform public.pedido_aviso_resultado(v_av, false, null, null, 'rede', false);
  perform pg_temp.chk((select status from public.pedido_avisos where id = v_av) = 'pendente', 'J: falha temporária repete depois');
  perform public.pedido_aviso_resultado(v_av, true, 'template', 'wamid.J1');
  perform pg_temp.chk((select status from public.pedido_avisos where id = v_av) = 'enviado' and exists (select 1 from public.order_events where order_id = v_ord and message like 'Aviso de pronto%enviado%'), 'J: aviso enviado fica no histórico do pedido');
  perform pg_temp.chk(public.pedido_definir_subestatus(v_ord, 'pronto_retirada') ->> 'aviso' = 'ja_enviado', 'J: nunca duas vezes o mesmo aviso');
  -- saída para entrega com rastreio e sem
  insert into public.orders (contact_id, conversation_id, title, stage, payment_status, paid_at, delivery_method)
  values (v_ct, v_cv, 'Entrega', 'producao', 'aprovado', now() - interval '1 day', 'uber') returning id into v_ord2;
  perform pg_temp.chk(public.pedido_definir_subestatus(v_ord2, 'pronto_retirada') ->> 'motivo' = 'entrega_nao_e_retirada', 'J: pedido de entrega não vira "pronto para retirada"');
  perform public.pedido_definir_subestatus(v_ord2, 'saiu_entrega', 'https://rastreio.exemplo/XYZ');
  v_r := public.pedido_avisos_reservar(10, now());
  v_av := (v_r #>> '{itens,0,aviso_id}')::uuid;
  update public.conversations set last_inbound_at = now() - interval '1 hour' where id = v_cv;
  v_m := public.pedido_aviso_montar(v_av, now());
  perform pg_temp.chk(v_m ->> 'texto' like '%saiu para entrega%' and v_m ->> 'texto' like '%https://rastreio.exemplo/XYZ%', 'J: saída para entrega leva o link de rastreio');
  perform public.pedido_aviso_resultado(v_av, true, 'livre', 'wamid.J2');
  insert into public.orders (contact_id, conversation_id, title, stage, payment_status, paid_at, delivery_method)
  values (v_ct, v_cv, 'Bike', 'producao', 'aprovado', now() - interval '1 day', 'retirada') returning id into v_ord2;
  perform public.pedido_definir_subestatus(v_ord2, 'saiu_entrega');
  v_av := (select id from public.pedido_avisos where order_id = v_ord2);
  perform public.pedido_avisos_reservar(10, now());
  v_m := public.pedido_aviso_montar(v_av, now());
  perform pg_temp.chk(v_m ->> 'texto' like '%O entregador já está a caminho%', 'J: entrega sem rastreio avisa que o pedido está a caminho');
  -- não pago e fora da produção
  insert into public.orders (contact_id, conversation_id, title, stage, payment_status) values (v_ct, v_cv, 'Nao pago', 'producao', 'pendente') returning id into v_ord2;
  perform public.pedido_definir_subestatus(v_ord2, 'pronto_retirada');
  v_r := public.pedido_avisos_reservar(10, now());
  perform pg_temp.chk((select status from public.pedido_avisos where order_id = v_ord2) = 'pulado', 'J: pedido não pago nunca recebe aviso');
  insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct, v_cv, 'Novo', 'novo') returning id into v_ord2;
  perform pg_temp.chk(public.pedido_definir_subestatus(v_ord2, 'saiu_entrega') ->> 'motivo' = 'fora_da_producao', 'J: subestatus só vale em Produção');

  -- ===================================================================================================================
  -- K. Painel de pedidos: lista para o fornecedor
  -- ===================================================================================================================
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  v_r := public.fornecedor_lista_pendente();
  perform pg_temp.chk(jsonb_array_length(v_r -> 'itens') >= 1 and (select bool_and(x ->> 'sku' <> '') from jsonb_array_elements(v_r -> 'itens') x), 'K: lista do fornecedor agrupa SKUs dos pedidos pagos');
  perform pg_temp.chk((select sum((x ->> 'quantidade')::int) from jsonb_array_elements(v_r -> 'itens') x where x ->> 'sku' = 'PFL01') >= 1, 'K: soma as quantidades por SKU');
  perform public.fornecedor_marcar_enviado(array(select (x ->> 'id')::uuid from jsonb_array_elements(v_r -> 'pedidos') x));
  perform pg_temp.chk(jsonb_array_length(public.fornecedor_lista_pendente() -> 'itens') = 0, 'K: depois de marcar como enviado à fábrica a lista zera');
  perform set_config('request.jwt.claim.role', 'service_role', true);

  -- ===================================================================================================================
  -- L. Observabilidade
  -- ===================================================================================================================
  v_r := public.agente_erro_registrar('GBH | WF6 | Follow-ups', 'wf6', 'Gravar no CRM', 'supabase rpc violates check', 'e1');
  perform pg_temp.chk((v_r ->> 'ok')::boolean and exists (select 1 from public.agent_logs where action = 'erro_workflow' and workflow = 'GBH | WF6 | Follow-ups'), 'L: erro do workflow vai para agent_logs');
  perform pg_temp.chk(exists (select 1 from public.alertas where tipo = 'erro_workflow' and gravidade = 'alta'), 'L: erro gera alerta de gravidade alta ao dono');
  perform public.agente_erro_registrar('GBH | WF6 | Follow-ups', 'wf6', 'Gravar no CRM', 'supabase rpc violates check', 'e2');
  perform pg_temp.chk((select count(*) from public.alertas where tipo = 'erro_workflow') = 1, 'L: o mesmo erro não repete alerta em 30 minutos');
  update public.app_settings set value = jsonb_set(value, '{teto_custo_dia_brl}', '0.01') where key = 'observabilidade';
  insert into public.conversations (contact_id) select id from public.contacts limit 1 on conflict do nothing;
  insert into public.agente_execucoes (conversation_id, message_id, status, custo_estimado)
  select cv.id, m.id, 'concluida', 0.50 from public.conversations cv join public.messages m on m.conversation_id = cv.id limit 1;
  if not exists (select 1 from public.agente_execucoes where custo_estimado = 0.50) then
    insert into public.messages (conversation_id, wa_message_id, direction, type, body) select id, 'obs1', 'in', 'text', 'oi' from public.conversations limit 1;
    insert into public.agente_execucoes (conversation_id, message_id, status, custo_estimado) select m.conversation_id, m.id, 'concluida', 0.50 from public.messages m where wa_message_id = 'obs1';
  end if;
  v_r := public.observabilidade_checar();
  perform pg_temp.chk((v_r ->> 'acima')::boolean and exists (select 1 from public.alertas where tipo = 'custo_dia'), 'L: custo do dia acima do teto avisa o dono');
  perform public.observabilidade_checar();
  perform pg_temp.chk((select count(*) from public.alertas where tipo = 'custo_dia') = 1, 'L: alerta de custo uma vez por dia');
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  v_r := public.painel_agente();
  perform pg_temp.chk(v_r ? 'conversas_ia' and v_r ? 'funil' and v_r ? 'custo_templates_mes' and v_r ? 'condicoes' and v_r ? 'margem_liquida_real_pct' and v_r ? 'erros_recentes' and v_r ? 'tempo_resposta_seg' and v_r ? 'custo_por_conversa', 'L: painel do agente devolve todas as métricas');
  perform pg_temp.chk(jsonb_array_length(v_r -> 'erros_recentes') >= 1, 'L: painel mostra erros recentes');
  perform set_config('request.jwt.claim.role', 'anon', true);
  perform set_config('request.jwt.claim.sub', '', true);
  perform set_config('request.jwt.claims', '', true);
  begin perform public.followup_reservar('cadencia'); perform pg_temp.chk(false, 'permissão: anon não reserva follow-up'); exception when others then perform pg_temp.chk(true, 'permissão: anon não reserva follow-up'); end;
  begin perform public.painel_agente(); perform pg_temp.chk(false, 'permissão: anon não vê o painel'); exception when others then perform pg_temp.chk(true, 'permissão: anon não vê o painel'); end;
end $$;

do $$
declare v_f text; v_n int; v_t int;
begin
  select count(*), string_agg(case when not ok then n || ': ' || nome end, E'\n') into v_t, v_f from _t;
  select count(*) into v_n from _t where not ok;
  if v_n > 0 then raise exception E'TESTES FALHARAM (% de %):\n%', v_n, v_t, v_f; end if;
  raise exception 'OK: % testes passaram', v_t;
end $$;
rollback;

-- ======================================================================================================================
-- Lote 6 do plano de dezembro: cadência de recuperação com no máximo 3 toques (REC_PAG_T1..T3 e REC_COT_T1..T3),
-- motivo_trava, perdido sem_resposta_ciclo e regressão anti-spam. Bloco independente: roda sozinho em produção e desfaz tudo.
-- ======================================================================================================================
begin;
create temp table _t6 (n int, ok boolean, nome text);
create or replace function pg_temp.chk6(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t6 values ((select count(*) + 1 from _t6), coalesce(p_ok, false), p_nome); end $$;

-- lead aguardando pagamento: link criado em p_t0, cliente escreveu 5 min antes
create or replace function pg_temp.mk_pag(p_wa text, p_t0 timestamptz, p_num int) returns jsonb language plpgsql as $$
declare v_ct uuid; v_cv uuid; v_ord uuid;
begin
  insert into public.contacts (wa_id, name) values (p_wa, 'ana lima') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento, last_inbound_at) values (v_ct, true, 'ia', p_t0 - interval '5 minutes') returning id into v_cv;
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values
    (v_cv, 'l6in' || p_wa, 'in', 'text', 'pode mandar o link', p_t0 - interval '5 minutes'),
    (v_cv, 'l6out' || p_wa, 'out', 'text', 'segue o link', p_t0);
  insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct, v_cv, 'Teste Lote 6', 'aguardando_pagamento') returning id into v_ord;
  insert into public.order_items (order_id, description, qty, code) values (v_ord, 'CARTÕES DE VISITA COUCHE BRILHO - 300g 4X4', 1000, 'SV1200');
  insert into public.pagamentos (order_id, valor, modo, eh_link, link_ativo, status, link, criado_em)
  values (v_ord, 150, 'teste', true, true, 'pendente', 'https://suagraficabh.com.br/pagar/teste' || p_num, p_t0);
  return jsonb_build_object('ct', v_ct, 'cv', v_cv, 'ord', v_ord);
end $$;

-- lead cotando: preço informado em p_t0 (orçamento rascunho com valor), cliente escreveu 10 min antes
create or replace function pg_temp.mk_cot(p_wa text, p_t0 timestamptz, p_num int) returns jsonb language plpgsql as $$
declare v_ct uuid; v_cv uuid; v_orc uuid;
begin
  insert into public.contacts (wa_id, name) values (p_wa, 'bruno costa') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento, last_inbound_at) values (v_ct, true, 'ia', p_t0 - interval '10 minutes') returning id into v_cv;
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values
    (v_cv, 'l6cin' || p_wa, 'in', 'text', 'quanto fica 1000 cartões?', p_t0 - interval '10 minutes'),
    (v_cv, 'l6cout' || p_wa, 'out', 'text', 'fica R$ 147,99. Posso fechar?', p_t0);
  insert into public.orcamentos (contact_id, conversation_id, status, total, criado_em, validade_ate)
  values (v_ct, v_cv, 'rascunho', 147.99, p_t0 - interval '1 minute', p_t0 + interval '7 days') returning id into v_orc;
  insert into public.orcamento_itens (orcamento_id, sku, descricao, quantidade, preco_unitario, unidades_cliente, especificacao)
  values (v_orc, 'SV1200', 'COUCHE BRILHO - 300g', 1, 147.99, 1000, '1.000 un. · 300 g · 4X4 · 91 x 51 mm');
  return jsonb_build_object('ct', v_ct, 'cv', v_cv, 'orc', v_orc);
end $$;

-- isola o teste dos leads reais: o agendador roda com datas passadas e poderia abrir ciclo para quem tinha link ou preço naquela hora
create or replace function pg_temp.isola() returns void language sql as $$
  update public.followup_fila f set status = 'cancelado', motivo = 'teste_isolado'
   where f.status in ('pendente', 'reservado')
     and not exists (select 1 from public.contacts c where c.id = f.contact_id and c.wa_id like '55319776000%');
$$;

do $$
declare
  -- quarta-feira da semana passada, 13h de Brasília (as janelas de 8h a 20h valem em todos os toques)
  t0 timestamptz := (date_trunc('week', now() at time zone 'America/Sao_Paulo') - interval '7 days' + interval '2 days 13 hours') at time zone 'America/Sao_Paulo';
  a jsonb; b jsonb; c jsonb; d jsonb; e jsonb; v_r jsonb; v_m jsonb; v_f uuid; v_txt text; v_prox timestamptz;
begin
  perform set_config('request.jwt.claim.role', 'service_role', true);
  update public.agente_config set ia_ligada = true where id = 1;
  update public.app_settings set value = jsonb_set(value, '{enabled}', 'true') where key = 'agent';
  update public.app_settings set value = value || '{"marketing_pausado": true}'::jsonb where key = 'followup';
  -- isola o teste da fila real
  update public.followup_fila set status = 'cancelado' where status in ('pendente', 'reservado');

  -- --------------------------------------------------------------------------------------------- regras
  perform pg_temp.chk6((select count(*) from public.followup_regras where ativo and codigo ~ '^REC_(PAG|COT)_T[1-3]$') = 6, 'regras: 6 toques REC ativos');
  perform pg_temp.chk6(not exists (select 1 from public.followup_regras where ativo and codigo in ('F1', 'F2', 'F3', 'F4', 'PAG_20M', 'PAG_6H', 'PAG_24H', 'PAG_CHK', 'F2_AD3H')), 'regras: cadências antigas que disputavam o lead estão desligadas');
  perform pg_temp.chk6((select array_agg(atraso_minutos order by codigo) from public.followup_regras where codigo like 'REC\_PAG\_%') = array[60, 1440, 2880], 'regras: pagamento em 1 h, 24 h e 48 h');

  -- --------------------------------------------------------------------------------------------- A. aguardando pagamento
  a := pg_temp.mk_pag('5531977600001', t0, 990601);
  perform public.followup_agendar(t0 + interval '1 minute'); perform pg_temp.isola();
  perform pg_temp.chk6((select count(*) from public.followup_fila where contact_id = (a ->> 'ct')::uuid and regra_codigo like 'REC\_PAG\_%') = 3, 'A: agendador cria T1, T2 e T3 do pagamento');
  perform public.followup_agendar(t0 + interval '5 minutes'); perform pg_temp.isola();
  perform pg_temp.chk6((select count(*) from public.followup_fila where contact_id = (a ->> 'ct')::uuid) = 3, 'A: agendador idempotente (um ciclo por pedido)');
  perform pg_temp.chk6((select bool_and(ancora_em = t0) from public.followup_fila where contact_id = (a ->> 'ct')::uuid), 'A: âncora do ciclo = criação do link');
  perform pg_temp.chk6(jsonb_array_length(public.followup_reservar('cadencia', 50, t0 + interval '30 minutes') -> 'itens') = 0, 'A: nada antes de 1 h');

  v_r := public.followup_reservar('cadencia', 50, t0 + interval '61 minutes');
  perform pg_temp.chk6(v_r #>> '{itens,0,regra}' = 'REC_PAG_T1', 'A: T1 reservado com 1 h');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '61 minutes');
  v_txt := v_m ->> 'texto';
  perform pg_temp.chk6(v_m ->> 'acao' = 'enviar' and v_m ->> 'via' = 'livre', 'A: T1 é texto livre (janela aberta)');
  perform pg_temp.chk6(private.rec_palavras(v_txt) <= 40, 'A: T1 com até 40 palavras (' || private.rec_palavras(v_txt) || ')');
  perform pg_temp.chk6(v_txt ilike '%1000 cartões de visita%' and v_txt ilike '%Praça Sete%' and v_txt ilike '%arte%' and v_txt ilike '%prazo%' and v_txt ilike '%pagamento%', 'A: T1 cita o produto exato, a arte aprovada, o balcão da Praça Sete e o diagnóstico');
  perform pg_temp.chk6(v_txt like '%?' and v_txt !~ '[—–]' and v_txt !~* '(custo|margem|piso|sku|sv1200|fornecedor)', 'A: T1 termina em pergunta, sem travessão nem dado interno');
  perform public.followup_resultado(v_f, true, 'livre', 'wamid.l6a1', null, false, t0 + interval '62 minutes');
  perform pg_temp.chk6((select recuperacao_toque from public.orders where id = (a ->> 'ord')::uuid) = 1, 'A: pedido registra o toque 1');

  -- cliente responde desconfiado: motivo_trava classificado no banco
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at)
  values ((a ->> 'cv')::uuid, 'l6a-desconf', 'in', 'text', 'é seguro pagar antes? vcs tem loja física?', t0 + interval '2 hours');
  update public.conversations set last_inbound_at = t0 + interval '2 hours' where id = (a ->> 'cv')::uuid;
  perform pg_temp.chk6((select motivo_trava from public.orders where id = (a ->> 'ord')::uuid) = 'desconfianca', 'A: motivo_trava = desconfianca pela última resposta');

  v_r := public.followup_reservar('cadencia', 50, t0 + interval '24 hours 1 minute');
  perform pg_temp.chk6(v_r #>> '{itens,0,regra}' = 'REC_PAG_T2', 'A: T2 com 24 h');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '24 hours 1 minute');
  perform pg_temp.chk6(v_m ->> 'via' = 'livre' and v_m ->> 'texto' ilike '%Pix%' and v_m ->> 'texto' ilike '%2x sem juros%' and v_m ->> 'texto' ilike '%Rua Rio de Janeiro, 462%' and v_m ->> 'texto' ilike '%/pagar/teste990601%',
                       'A: T2 reforça Pix/2x, responde a desconfiança com o balcão e leva o link');
  perform public.followup_resultado(v_f, true, 'livre', 'wamid.l6a2', null, false, t0 + interval '24 hours 2 minutes');

  -- anti-spam: outra proativa no dia do T3 empurra o T3 para o dia seguinte
  insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para, status, enviado_em)
  values ((a ->> 'ct')::uuid, (a ->> 'cv')::uuid, 'Q1', 'l6-outra-proativa', t0 + interval '46 hours', 'enviado', t0 + interval '46 hours');
  v_r := public.followup_reservar('cadencia', 50, t0 + interval '48 hours 1 minute');
  perform pg_temp.chk6(jsonb_array_length(v_r -> 'itens') = 0 and (select motivo from public.followup_fila where chave = 'REC_PAG_T3:' || (a ->> 'ord')) = 'adiado', 'A: 1 proativa por dia (proativas_hoje) adia o T3');
  v_prox := (select agendado_para from public.followup_fila where chave = 'REC_PAG_T3:' || (a ->> 'ord'));
  perform pg_temp.chk6(extract(hour from v_prox at time zone 'America/Sao_Paulo') = 8, 'A: T3 vai para as 8h do dia seguinte');
  v_r := public.followup_reservar('cadencia', 50, v_prox + interval '1 minute');
  perform pg_temp.chk6(v_r #>> '{itens,0,regra}' = 'REC_PAG_T3', 'A: T3 reservado no dia seguinte');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, v_prox + interval '1 minute');
  perform pg_temp.chk6(v_m ->> 'via' = 'template' and v_m ->> 'template' = 'pagamento_pendente' and jsonb_array_length(v_m -> 'params') = 3, 'A: T3 fora da janela usa o template UTILITY pagamento_pendente');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.l6a3', null, false, v_prox + interval '2 minutes');
  perform pg_temp.chk6((select recuperacao_toque from public.orders where id = (a ->> 'ord')::uuid) = 3, 'A: pedido registra o toque 3');
  perform public.followup_agendar(v_prox + interval '10 minutes'); perform pg_temp.isola();
  perform pg_temp.chk6((select count(*) from public.followup_fila where contact_id = (a ->> 'ct')::uuid and regra_codigo like 'REC\_%' and status = 'enviado') = 3
                       and not exists (select 1 from public.followup_fila where contact_id = (a ->> 'ct')::uuid and regra_codigo like 'REC\_%' and status = 'pendente'), 'A: para depois do 3º toque');

  -- --------------------------------------------------------------------------------------------- B. opt-out imediato
  b := pg_temp.mk_pag('5531977600002', t0, 990602);
  perform public.followup_agendar(t0 + interval '1 minute'); perform pg_temp.isola();
  update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now(), marketing_consent_source = 'whatsapp' where id = (b ->> 'ct')::uuid;
  perform public.followup_reservar('cadencia', 50, t0 + interval '61 minutes');
  perform pg_temp.chk6((select status || ':' || motivo from public.followup_fila where chave = 'REC_PAG_T1:' || (b ->> 'ord')) = 'cancelado:optout', 'B: opt-out cancela o toque na hora');
  perform pg_temp.chk6(public.followup_montar((select id from public.followup_fila where chave = 'REC_PAG_T2:' || (b ->> 'ord')), t0 + interval '24 hours') ->> 'motivo' = 'optout', 'B: a montagem também barra opt-out');

  -- --------------------------------------------------------------------------------------------- C. recusa cancela o ciclo
  c := pg_temp.mk_pag('5531977600003', t0, 990603);
  perform public.followup_agendar(t0 + interval '1 minute'); perform pg_temp.isola();
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at)
  values ((c ->> 'cv')::uuid, 'l6c-recusa', 'in', 'text', 'não quero mais, obrigado', t0 + interval '20 minutes');
  perform pg_temp.chk6((select count(*) from public.followup_fila where contact_id = (c ->> 'ct')::uuid and status = 'cancelado' and motivo = 'cliente_recusou') = 3, 'C: recusa cancela os 3 toques');

  -- --------------------------------------------------------------------------------------------- D. cotação que travou depois do preço
  d := pg_temp.mk_cot('5531977600004', t0, 990604);
  perform public.followup_agendar(t0 + interval '1 minute'); perform pg_temp.isola();
  -- B e C já foram conferidos: tira o que sobrou deles da fila para a cotação rodar sozinha
  update public.followup_fila set status = 'cancelado', motivo = 'teste_isolado' where contact_id in ((b ->> 'ct')::uuid, (c ->> 'ct')::uuid) and status = 'pendente';
  perform pg_temp.chk6((select count(*) from public.followup_fila where contact_id = (d ->> 'ct')::uuid and regra_codigo like 'REC\_COT\_%') = 3, 'D: agendador cria T1, T2 e T3 da cotação');
  perform pg_temp.chk6(not exists (select 1 from public.followup_fila where contact_id = (d ->> 'ct')::uuid and regra_codigo ~ '^Q[1-2]$'), 'D: Q1/Q2 não nascem depois do preço');
  v_r := public.followup_reservar('cadencia', 50, t0 + interval '61 minutes');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '61 minutes');
  v_txt := v_m ->> 'texto';
  perform pg_temp.chk6(v_r #>> '{itens,0,regra}' = 'REC_COT_T1' and v_m ->> 'via' = 'livre' and v_txt ilike '%opção de entrada%' and v_txt ilike '%1000 cartões de visita%' and private.rec_palavras(v_txt) <= 40,
                       'D: T1 diagnóstico com opção de entrada e produto exato, até 40 palavras');
  perform public.followup_resultado(v_f, true, 'livre', 'wamid.l6d1', null, false, t0 + interval '62 minutes');
  v_r := public.followup_reservar('cadencia', 50, t0 + interval '24 hours 1 minute');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '24 hours 1 minute');
  perform pg_temp.chk6(v_r #>> '{itens,0,regra}' = 'REC_COT_T2' and v_m ->> 'via' = 'template' and v_m ->> 'template' = 'orcamento_lembrete_pedido' and jsonb_array_length(v_m -> 'params') = 6,
                       'D: T2 fora da janela usa o template UTILITY orcamento_lembrete_pedido');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.l6d2', null, false, t0 + interval '24 hours 2 minutes');
  v_r := public.followup_reservar('cadencia', 50, t0 + interval '48 hours 1 minute');
  v_f := (v_r #>> '{itens,0,fila_id}')::uuid;
  v_m := public.followup_montar(v_f, t0 + interval '48 hours 1 minute');
  perform pg_temp.chk6(v_r #>> '{itens,0,regra}' = 'REC_COT_T3' and v_m ->> 'acao' = 'enviar', 'D: T3 sai com 48 h');
  perform public.followup_resultado(v_f, true, 'template', 'wamid.l6d3', null, false, t0 + interval '48 hours 2 minutes');
  perform pg_temp.chk6((private.rec_limpar_ciclo(t0 + interval '60 hours') ->> 'orcamentos')::int = 0, 'D: antes de 24 h do T3 nada vira perdido');
  v_r := private.rec_limpar_ciclo(t0 + interval '73 hours');
  perform pg_temp.chk6((select status || ':' || motivo_perda from public.orcamentos where id = (d ->> 'orc')::uuid) = 'perdido:sem_resposta_ciclo', 'D: 24 h sem resposta depois do T3: orçamento perdido (sem_resposta_ciclo)');
  perform pg_temp.chk6((select status_lead || ':' || motivo_perda from public.contacts where id = (d ->> 'ct')::uuid) = 'perdido:sem_resposta_ciclo', 'D: contato vai para perdido com o mesmo motivo');

  -- --------------------------------------------------------------------------------------------- E. sequência e nada retroativo
  e := pg_temp.mk_pag('5531977600005', t0 - interval '5 hours', 990605);
  perform public.followup_agendar(t0); perform pg_temp.isola();
  perform pg_temp.chk6(not exists (select 1 from public.followup_fila where contact_id = (e ->> 'ct')::uuid), 'E: link antigo (5 h) não abre ciclo retroativo');
  perform public.followup_agendar(t0 - interval '5 hours' + interval '1 minute'); perform pg_temp.isola();
  update public.followup_fila set status = 'pulado', motivo = 'teste' where chave in ('REC_PAG_T1:' || (e ->> 'ord'), 'REC_PAG_T2:' || (e ->> 'ord'));
  perform pg_temp.chk6(public.followup_montar((select id from public.followup_fila where chave = 'REC_PAG_T3:' || (e ->> 'ord')), t0 - interval '5 hours' + interval '48 hours 1 minute') ->> 'motivo' = 'sem_toque_2', 'E: T3 não sai sem o T2 enviado');
  update public.followup_fila set status = 'enviado', enviado_em = t0 + interval '19 hours' where chave = 'REC_PAG_T2:' || (e ->> 'ord');
  perform pg_temp.chk6(public.followup_montar((select id from public.followup_fila where chave = 'REC_PAG_T3:' || (e ->> 'ord')), t0 + interval '5 days') ->> 'motivo' = 'toque_atrasado', 'E: toque atrasado mais de 24 h é descartado');
  perform pg_temp.chk6(public.followup_montar((select id from public.followup_fila where chave = 'REC_PAG_T1:' || (e ->> 'ord')), t0 - interval '5 hours' + interval '3 hours') ->> 'motivo' = 't1_fora_de_1a2h', 'E: T1 só entre 1 e 2 h depois do link');

  -- --------------------------------------------------------------------------------------------- F. marketing_pausado e limite de 3
  update public.templates_cache set category = 'MARKETING' where name = 'pagamento_pendente';
  update public.followup_fila set status = 'pendente', enviado_em = null where chave = 'REC_PAG_T2:' || (e ->> 'ord');
  update public.conversations set last_inbound_at = t0 - interval '3 days' where id = (e ->> 'cv')::uuid;
  update public.followup_fila set status = 'enviado', enviado_em = t0 - interval '4 hours' where chave = 'REC_PAG_T1:' || (e ->> 'ord');
  perform pg_temp.chk6(public.followup_montar((select id from public.followup_fila where chave = 'REC_PAG_T2:' || (e ->> 'ord')), t0 - interval '5 hours' + interval '24 hours 1 minute') ->> 'acao' = 'pular',
                       'F: fora da janela só sai template UTILITY (marketing_pausado)');
  update public.templates_cache set category = 'UTILITY' where name = 'pagamento_pendente';
  insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para, status, enviado_em)
  select (e ->> 'ct')::uuid, (e ->> 'cv')::uuid, x, 'l6-lim-' || x, t0 - interval '2 days', 'enviado', t0 - interval '2 days' from unnest(array['PAG_20M', 'PAG_6H']) x;
  update public.conversations set last_inbound_at = t0 + interval '10 hours' where id = (e ->> 'cv')::uuid;
  perform pg_temp.chk6(public.followup_montar((select id from public.followup_fila where chave = 'REC_PAG_T2:' || (e ->> 'ord')), t0 - interval '5 hours' + interval '24 hours 1 minute') ->> 'motivo' = 'limite_3_toques', 'F: no máximo 3 toques por lead em 7 dias (contando os antigos)');

  -- --------------------------------------------------------------------------------------------- G. classificação do motivo da trava
  perform pg_temp.chk6(private.rec_classificar_trava('tá caro, faz por menos?') = 'preco', 'G: preço');
  perform pg_temp.chk6(private.rec_classificar_trava('fica pronto até sexta?') = 'prazo', 'G: prazo');
  perform pg_temp.chk6(private.rec_classificar_trava('vcs fazem a arte? tenho só o logo') = 'arte', 'G: arte');
  perform pg_temp.chk6(private.rec_classificar_trava('qual o frete pro Barreiro?') = 'frete', 'G: frete');
  perform pg_temp.chk6(private.rec_classificar_trava('tenho medo de golpe') = 'desconfianca', 'G: desconfiança');
  perform pg_temp.chk6(private.rec_classificar_trava('ok') is null, 'G: resposta neutra não classifica');
  perform pg_temp.chk6(private.rec_classificar_trava('aceito, logo mais te mando o comprovante') is null, 'G: sem falso positivo (aceito, logo mais, comprovante)');

  -- --------------------------------------------------------------------------------------------- H. regressão anti-spam (Lote 2): toque de hoje bloqueia a reativação manual
  update public.followup_fila set enviado_em = now() where chave = 'REC_PAG_T1:' || (a ->> 'ord');
  update public.conversations set last_inbound_at = now() - interval '1 hour' where id = (a ->> 'cv')::uuid;
  perform pg_temp.chk6(public.reativacao_reservar(null, (a ->> 'cv')::uuid, null, 'livre') ->> 'motivo' = 'trava_diaria', 'H: toque REC de hoje conta em proativas_hoje (reativação manual recusada)');
end $$;

do $$
declare v_f text; v_n int; v_t int;
begin
  select count(*), string_agg(case when not ok then n || ': ' || nome end, E'\n') into v_t, v_f from _t6;
  select count(*) into v_n from _t6 where not ok;
  if v_n > 0 then raise exception E'LOTE 6, TESTES FALHARAM (% de %):\n%', v_n, v_t, v_f; end if;
  raise exception 'OK: lote 6, % testes passaram', v_t;
end $$;
rollback;
