-- Lote B: reativação renova o link /pagar antes de enviar, 3% aparece no checkout, e a falha assíncrona da Meta na prospecção.
-- Sempre com rollback; roda em produção sem deixar rastro. Nenhum cenário usa o Gemini nem a Meta.
begin;
set local lock_timeout = '5s';
create temp table _r (caso text, ok boolean, detalhe text) on commit drop;
grant all on _r to authenticated;
create temp table _t (ct uuid, conv uuid, ord uuid, tok text, ct2 uuid, conv2 uuid, ord2 uuid, tok2 text, r1 jsonb, r2 jsonb, pg jsonb) on commit drop;
grant all on _t to authenticated;
grant all on _r to service_role;
grant all on _t to service_role;

do $$
declare v_ct uuid; v_conv uuid; v_ord uuid; v_tok text; v_ct2 uuid; v_conv2 uuid; v_ord2 uuid; v_tok2 text;
begin
  -- 1) janela aberta, SEM payment_link e com link vencido
  insert into public.contacts (wa_id, name) values ('5531900000881', 'Teste Reativa Aberta') returning id into v_ct;
  insert into public.conversations (contact_id, last_inbound_at) values (v_ct, now() - interval '1 hour') returning id into v_conv;
  insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct, v_conv, 'Teste reativa aberta', 'novo') returning id, checkout_token into v_ord, v_tok;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord, 'SV1200', 'Cartão teste reativa', 1, 50, 187.43);
  update public.orders set stage = 'aguardando_pagamento' where id = v_ord;
  update public.orders set payment_link = null where id = v_ord;
  delete from public.pagamentos where order_id = v_ord;
  insert into public.pagamentos (order_id, eh_link, link_ativo, valor, status, modo, expira_em) values (v_ord, true, true, 187.43, 'pendente', 'producao', now() - interval '3 days');
  -- 2) janela fechada, sem opt-in: template de utilidade com o link renovado
  insert into public.contacts (wa_id, name) values ('5531900000882', 'Teste Reativa Fechada') returning id into v_ct2;
  insert into public.conversations (contact_id, last_inbound_at) values (v_ct2, now() - interval '5 days') returning id into v_conv2;
  insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct2, v_conv2, 'Teste reativa fechada', 'novo') returning id, checkout_token into v_ord2, v_tok2;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord2, 'SV1200', 'Cartão teste reativa 2', 1, 50, 187.43);
  update public.orders set stage = 'aguardando_pagamento' where id = v_ord2;
  update public.orders set payment_link = null where id = v_ord2;
  delete from public.pagamentos where order_id = v_ord2;
  insert into public.pagamentos (order_id, eh_link, link_ativo, valor, status, modo, expira_em) values (v_ord2, true, true, 187.43, 'pendente', 'producao', now() - interval '10 days');
  insert into _t (ct, conv, ord, tok, ct2, conv2, ord2, tok2) values (v_ct, v_conv, v_ord, v_tok, v_ct2, v_conv2, v_ord2, v_tok2);
end $$;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"9669d774-cb9c-4547-b788-9ef2f94cd2fb"}', true);
set local role authenticated;
do $$
declare t _t%rowtype; a jsonb; b jsonb; rv jsonb;
begin
  select * into t from _t;
  rv := public.link_pagar_renovar_para_envio(t.ord);
  insert into _r values ('renovar_para_envio devolve o /pagar do token', (rv ->> 'ok')::boolean and rv ->> 'link' = 'https://suagraficabh.com.br/pagar/' || t.tok, rv::text);
  insert into _r values ('renovar_para_envio deixa a validade no futuro', (rv ->> 'expira_em')::timestamptz > now() + interval '40 hours', rv ->> 'expira_em');
  a := public.reativa3_preparar(t.ord);
  b := public.reativa3_preparar(t.ord2);
  update _t set r1 = a, r2 = b;
  insert into _r values ('janela aberta: preparou mesmo sem payment_link', (a ->> 'ok')::boolean and a ->> 'via' = 'livre', a::text);
  insert into _r values ('janela aberta: texto leva o /pagar do token', position('https://suagraficabh.com.br/pagar/' || t.tok in a ->> 'texto') > 0, null);
  insert into _r values ('janela aberta: texto mostra de X por Y e 3%', (a ->> 'texto') like '%3% de desconto%' and (a ->> 'texto') like '%R$ 187,43%' and (a ->> 'texto') like '%R$ 181,81%', a ->> 'texto');
  insert into _r values ('janela fechada: template de utilidade com o /pagar', (b ->> 'ok')::boolean and b ->> 'template' = 'pagamento_pendente' and b -> 'variaveis' ->> 2 = 'https://suagraficabh.com.br/pagar/' || t.tok2, b::text);
  insert into _r values ('janela fechada: sem desconto aplicado', not (b ->> 'desconto_aplicado')::boolean, null);
end $$;
reset role;

-- link vencido foi renovado nos dois caminhos e o payment_link foi preenchido
insert into _r select 'link da janela aberta renovado (validade >= 70 h, 3% valido)', (select min(p.expira_em) from public.pagamentos p where p.order_id = (select ord from _t) and p.eh_link and p.link_ativo) > now() + interval '70 hours', null;
insert into _r select 'link da janela fechada renovado (48 h)', (select min(p.expira_em) from public.pagamentos p where p.order_id = (select ord2 from _t) and p.eh_link and p.link_ativo) > now() + interval '40 hours', null;
insert into _r select 'payment_link preenchido com o /pagar', (select payment_link from public.orders where id = (select ord from _t)) = 'https://suagraficabh.com.br/pagar/' || (select tok from _t), null;
insert into _r select 'pagamento ativo com o valor com 3%', (select p.valor from public.pagamentos p where p.order_id = (select ord from _t) and p.eh_link and p.link_ativo) = 181.81, null;

-- a página /pagar mostra valor original, 3% e total final
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
do $$
declare t _t%rowtype; c jsonb;
begin
  select * into t from _t;
  c := public.checkout_carregar(t.tok);
  update _t set pg = c;
  insert into _r values ('página: estado aberto (nunca expirado)', c ->> 'estado' = 'aberto', c ->> 'estado');
  insert into _r values ('página: desconto de 3% visível (pct e valor)', (c ->> 'desconto_pct')::numeric = 3 and (c ->> 'desconto_valor')::numeric = 5.62, (c ->> 'desconto_pct') || ' / ' || (c ->> 'desconto_valor'));
  insert into _r values ('página: original - desconto = total', round((c ->> 'subtotal')::numeric - (c ->> 'desconto_valor')::numeric, 2) = (c ->> 'total')::numeric and (c ->> 'total')::numeric = 181.81, c ->> 'total');
  c := public.checkout_carregar(t.tok2);
  insert into _r values ('página sem desconto: estado aberto e sem 3%', c ->> 'estado' = 'aberto' and (c ->> 'desconto_valor')::numeric = 0, c ->> 'estado');
end $$;
reset role;

-- follow-up: o montador renova o link antes (contrato da função)
insert into _r select 'followup_montar renova o link antes de montar', pg_get_functiondef('public.followup_montar(uuid,timestamptz)'::regprocedure) like '%checkout_link_garantir%', null;
insert into _r select 'reativa3_preparar renova em todos os caminhos', (select length(pg_get_functiondef('public.reativa3_preparar(uuid)'::regprocedure)) - length(replace(pg_get_functiondef('public.reativa3_preparar(uuid)'::regprocedure), 'checkout_link_garantir', ''))) / length('checkout_link_garantir') >= 2, null;
insert into _r select 'anon sem execute no renovar', not has_function_privilege('anon', 'public.link_pagar_renovar_para_envio(uuid)', 'execute'), null;

-- Prospecção: falha assíncrona da Meta ----------------------------------------------------------------------------------
do $$
declare v_ev uuid; v_ex uuid; v_d uuid; r jsonb; n_antes int; n_depois int; v_cfg_antes jsonb; v_tel text := '5531988880001';
begin
  select value into v_cfg_antes from public.app_settings where key = 'prospeccao';
  insert into public.prospeccao_eventos (nome, cidade, data_inicio, chave_dedup, status) values ('Teste falha Meta', 'Belo Horizonte', current_date + 30, 'teste-falha-meta-lote-b', 'pronto') returning id into v_ev;
  insert into public.prospeccao_expositores (evento_id, nome_empresa, telefone_normalizado, chave_dedup_evento, status) values (v_ev, 'Empresa Teste Falha', v_tel, 'teste-falha-lote-b', 'whatsapp_aberto') returning id into v_ex;
  insert into public.prospeccao_disparos (telefone_normalizado, expositor_id, evento_id, template, status, wa_message_id, enviado_em) values (v_tel, v_ex, v_ev, 'prospeccao_evento_b2b', 'enviado', 'wamid.TESTE.LOTEB', now()) returning id into v_d;
  n_antes := private.prospeccao_disparos_hoje();
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  r := public.prospeccao_disparo_falha_meta('wamid.TESTE.LOTEB', 131049);
  n_depois := private.prospeccao_disparos_hoje();
  insert into _r values ('falha 131049: disparo vira falhou', (select status = 'falhou' and erro_codigo = 131049 from public.prospeccao_disparos where id = v_d), r::text);
  insert into _r values ('falha 131049: a vaga do dia volta', n_depois = n_antes - 1, n_antes || ' -> ' || n_depois);
  insert into _r values ('falha 131049: telefone segue bloqueado (1 por telefone)', private.prospeccao_bloqueio_disparo(v_tel) = 'ja_prospectado', null);
  insert into _r values ('falha 131049: disjuntor aberto', (r ->> 'circuito_aberto')::boolean and not coalesce((select (value ->> 'disparo_automatico')::boolean from public.app_settings where key = 'prospeccao'), true), r::text);
  insert into _r values ('falha 131049: expositor volta para a fila de ligações', (select status = 'retentar' from public.prospeccao_expositores where id = v_ex), null);
  r := public.prospeccao_disparo_falha_meta('wamid.TESTE.LOTEB', 131049);
  insert into _r values ('falha repetida é ignorada (idempotente)', coalesce((r ->> 'ignorado')::boolean, false), r::text);
  insert into _r values ('anon sem execute na falha', not has_function_privilege('anon', 'public.prospeccao_disparo_falha_meta(text,integer)', 'execute'), null);
end $$;

select case when count(*) filter (where not ok) = 0 then 'OK: ' || count(*) || ' testes passaram' else 'FALHOU: ' || string_agg(caso || coalesce(' [' || detalhe || ']', ''), ' | ') filter (where not ok) end as resultado from _r;
rollback;
