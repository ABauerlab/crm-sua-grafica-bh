-- Lote 7 do plano de dezembro: Pix direto pela chave (sempre com rollback; roda em produção sem deixar rastro).
-- Cobre: mensagem e registro do envio da chave, sugestão de conciliação pelo extrato, permissão só do dono,
-- confirmação (etapa Pago, método pix_direto, taxa 0 no financeiro, follow-ups REC_PAG_*/REC_COT_* cancelados,
-- evento pagamento_confirmado para o WF5, Purchase na CAPI), idempotência (não confirma 2x) e o extrato ligado ao pedido.
begin;
set local lock_timeout = '5s';
set local statement_timeout = '60s';
create temp table _r (caso text, ok boolean, detalhe text) on commit drop;
grant all on _r to authenticated;
create temp table _t (ct uuid, conv uuid, ord uuid, outro_ct uuid, mp text) on commit drop;
grant all on _t to authenticated;

do $$
declare v_ct uuid; v_conv uuid; v_ord uuid; v_outro uuid;
begin
  insert into public.contacts (wa_id, name) values ('5531900000701', 'Teste Lote7 Pix') returning id into v_ct;
  insert into public.contacts (wa_id, name) values ('5531900000702', 'Teste Lote7 Outro') returning id into v_outro;
  insert into public.conversations (contact_id, last_inbound_at) values (v_ct, now() - interval '1 hour') returning id into v_conv;
  insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct, v_conv, 'Teste Pix direto', 'novo') returning id into v_ord;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord, 'SV1200', 'Cartão teste Pix', 1, 50, 187.43);
  update public.orders set stage = 'aguardando_pagamento' where id = v_ord;
  -- toques pendentes: do pedido (REC_PAG), do contato (REC_COT) e de outro contato (não pode ser tocado)
  insert into public.followup_fila (contact_id, conversation_id, order_id, regra_codigo, chave, agendado_para, status)
  values (v_ct, v_conv, v_ord, 'REC_PAG_T1', 'lote7-teste-pag', now() + interval '1 hour', 'pendente');
  insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para, status)
  values (v_ct, v_conv, 'REC_COT_T2', 'lote7-teste-cot', now() + interval '1 hour', 'pendente'),
         (v_outro, null, 'REC_PAG_T1', 'lote7-teste-outro', now() + interval '1 hour', 'pendente');
  -- Pix recebido pela chave no extrato (sem referência SG), com o valor exato do pedido
  insert into public.mp_movimentos (mp_payment_id, modo, tipo, status, data, bruto, taxa, liquido, metodo)
  select 'lote7-teste-mp-1', 'producao', 'recebimento', 'approved', now() - interval '10 minutes', f.total, 0, f.total, 'pix'
    from public.order_financials f where f.order_id = v_ord;
  insert into _t values (v_ct, v_conv, v_ord, v_outro, 'lote7-teste-mp-1');
end $$;

-- Permissões de execução
insert into _r select 'anon sem execute', not (has_function_privilege('anon', 'public.pix_direto_confirmar(uuid,numeric,text,text)', 'execute')
  or has_function_privilege('anon', 'public.pix_direto_mensagem(uuid)', 'execute')
  or has_function_privilege('anon', 'public.pix_direto_sugestoes(uuid)', 'execute')), null;

-- Usuário logado que NÃO é admin: não confirma
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"00000000-0000-0000-0000-00000000a7a7"}', true);
set local role authenticated;
do $$
begin
  perform public.pix_direto_confirmar((select ord from _t));
  insert into _r values ('não admin bloqueado', false, 'confirmou sem ser admin');
exception when insufficient_privilege then
  insert into _r values ('não admin bloqueado', true, sqlerrm);
end $$;
reset role;

-- Dono (admin)
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"9669d774-cb9c-4547-b788-9ef2f94cd2fb"}', true);
set local role authenticated;
do $$
declare m jsonb; s jsonb; t _t%rowtype;
begin
  select * into t from _t;
  m := public.pix_direto_mensagem(t.ord);
  -- 14/12/2026: a mensagem leva o link /pagar (nunca a chave manual); cobertura completa em pix_direto_link.sql
  insert into _r values ('mensagem com link e valor',
    position('https://suagraficabh.com.br/pagar/' in m ->> 'texto') > 0 and position('R$ 187,43' in m ->> 'texto') > 0
      and position('pagamento@' in m ->> 'texto') = 0 and position('—' in m ->> 'texto') = 0, m ->> 'texto');
  insert into _r values ('janela aberta', (m ->> 'janela_aberta')::boolean, m ->> 'janela_ate');
  perform public.pix_direto_registrar_envio(t.ord, null);
  insert into _r values ('envio registrado', exists (select 1 from public.pix_direto_eventos where order_id = t.ord and tipo = 'pix_chave_enviada'), null);
  s := public.pix_direto_sugestoes(null);
  insert into _r values ('sugestão de conciliação',
    exists (select 1 from jsonb_array_elements(s) x where x ->> 'mp_payment_id' = t.mp and (x ->> 'unico')::boolean
              and x -> 'candidatos' -> 0 ->> 'order_id' = t.ord::text and x -> 'candidatos' -> 0 ->> 'chave_enviada_em' is not null), s::text);
  insert into _r values ('sugestão não baixa sozinha', (select payment_status = 'pendente' from public.orders where id = t.ord), null);

  m := public.pix_direto_confirmar(t.ord, null, 'comprovante teste', t.mp);
  insert into _r values ('confirmou', (m ->> 'ok')::boolean and (m ->> 'followups_cancelados')::int = 2 and m ->> 'divergencia' is null, m::text);
  m := public.pix_direto_confirmar(t.ord, null, null, t.mp);
  insert into _r values ('idempotente (2ª chamada)', m ->> 'motivo' = 'ja_pago', m::text);
end $$;
reset role;

insert into _r select 'pedido pago, Pix direto, taxa 0', o.payment_status = 'aprovado' and o.stage = 'pago' and o.payment_method = 'pix_direto'
  and o.payment_fee_pct = 0 and o.payment_manual and f.fee = 0, format('%s %s %s %s fee=%s', o.payment_status, o.stage, o.payment_method, o.payment_fee_pct, f.fee)
  from public.orders o join public.order_financials f on f.order_id = o.id where o.id = (select ord from _t);
insert into _r select 'financeiro sem tarifa', not exists (select 1 from public.financeiro_lancamentos where order_id = (select ord from _t) and origem = 'taxa'), null;
insert into _r select 'financeiro sem duplicidade', (select count(*) from public.financeiro_lancamentos where order_id = (select ord from _t) and origem = 'pedido') <= 1, null;
insert into _r select 'um pagamento só', (select count(*) from public.pagamentos where order_id = (select ord from _t) and status = 'aprovado') = 1, null;
insert into _r select 'REC_PAG/REC_COT cancelados', (select count(*) from public.followup_fila where chave in ('lote7-teste-pag', 'lote7-teste-cot') and status = 'cancelado' and motivo = 'pix_direto_confirmado') = 2, null;
insert into _r select 'outro contato intacto', (select status = 'pendente' from public.followup_fila where chave = 'lote7-teste-outro'), null;
insert into _r select 'evento pagamento_confirmado (WF5)', (select count(*) from public.eventos_pagamento where order_id = (select ord from _t) and tipo = 'pagamento_confirmado') = 1, null;
insert into _r select 'Purchase na CAPI (1 só)', (select count(*) from public.meta_eventos where pedido_id = (select ord from _t) and event_name = 'Purchase') = 1,
  (select string_agg(event_id || ' ' || (custom_data ->> 'value'), ', ') from public.meta_eventos where pedido_id = (select ord from _t));
insert into _r select 'extrato ligado ao pedido', (select order_id = (select ord from _t) from public.mp_movimentos where mp_payment_id = 'lote7-teste-mp-1'), null;
insert into _r select 'auditoria do dono', exists (select 1 from public.pix_direto_eventos where order_id = (select ord from _t) and tipo = 'pix_confirmado'
  and por = '9669d774-cb9c-4547-b788-9ef2f94cd2fb' and referencia = 'comprovante teste' and mp_payment_id = 'lote7-teste-mp-1'), null;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"9669d774-cb9c-4547-b788-9ef2f94cd2fb"}', true);
set local role authenticated;
insert into _r select 'sugestão some depois de confirmar', not exists (select 1 from jsonb_array_elements(public.pix_direto_sugestoes(null)) x where x ->> 'mp_payment_id' = 'lote7-teste-mp-1'), null;
reset role;

select caso, ok, detalhe from _r;
rollback;
