-- Botão "Pix direto" envia o link /pagar (nunca a chave manual). Sempre com rollback; roda em produção sem deixar rastro.
-- Nenhum cenário usa o Gemini nem a Meta.
begin;
set local lock_timeout = '5s';
create temp table _r (caso text, ok boolean, detalhe text) on commit drop;
grant all on _r to authenticated;
create temp table _t (ct uuid, conv uuid, ord uuid, tok text, txt text) on commit drop;
grant all on _t to authenticated;

do $$
declare v_ct uuid; v_conv uuid; v_ord uuid; v_tok text;
begin
  insert into public.contacts (wa_id, name) values ('5531900000771', 'Teste Pix Link Op') returning id into v_ct;
  insert into public.conversations (contact_id, last_inbound_at) values (v_ct, now() - interval '1 hour') returning id into v_conv;
  insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct, v_conv, 'Teste Pix link', 'novo') returning id, checkout_token into v_ord, v_tok;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord, 'SV1200', 'Cartão teste Pix link', 1, 50, 187.43);
  update public.orders set stage = 'aguardando_pagamento' where id = v_ord;
  insert into _t (ct, conv, ord, tok) values (v_ct, v_conv, v_ord, v_tok);
end $$;

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"9669d774-cb9c-4547-b788-9ef2f94cd2fb"}', true);
set local role authenticated;
do $$
declare m jsonb; t _t%rowtype; v_txt text;
begin
  select * into t from _t;
  m := public.pix_direto_mensagem(t.ord);
  v_txt := m ->> 'texto';
  update _t set txt = v_txt;
  insert into _r values ('mensagem leva o link /pagar do pedido', position('https://suagraficabh.com.br/pagar/' || t.tok in v_txt) > 0 and m ->> 'link' = 'https://suagraficabh.com.br/pagar/' || t.tok, v_txt);
  insert into _r values ('mensagem sem chave manual', position('pagamento@' in v_txt) = 0 and not (m ? 'chave') and v_txt !~* 'chave', null);
  insert into _r values ('mensagem com valor e razão social', position('R$ 187,43' in v_txt) > 0 and position('58.481.181 João Victor Bauer Rocha Gomes' in v_txt) > 0 and position('58.481.181/0001-03' in v_txt) > 0, null);
  insert into _r values ('mensagem sem travessão', position('—' in v_txt) = 0, null);
  insert into _r values ('janela aberta', (m ->> 'janela_aberta')::boolean, m ->> 'janela_ate');
  perform public.pix_direto_registrar_envio(t.ord, null);
  insert into _r values ('envio registrado como link', exists (select 1 from public.pix_direto_eventos where order_id = t.ord and tipo = 'pix_chave_enviada')
    and exists (select 1 from public.order_events where order_id = t.ord and message ~ 'Link de pagamento'), null);
end $$;
reset role;

-- A mensagem do operador também passa na trava de saída da Laura (sem chave manual)
insert into _r select 'mensagem passa na trava de saída', coalesce(array_length(private.saida_travas_pagamento((select conv from _t), (select txt from _t)), 1), 0) = 0, null;
insert into _r select 'resposta rápida /pix sem a chave', not exists (select 1 from public.quick_replies where body ~* 'pagamento@'), null;
insert into _r select 'anon sem execute', not has_function_privilege('anon', 'public.pix_direto_mensagem(uuid)', 'execute'), null;

select case when count(*) filter (where not ok) = 0 then 'OK: ' || count(*) || ' testes passaram' else 'FALHOU: ' || string_agg(caso || coalesce(' [' || detalhe || ']', ''), ' | ') filter (where not ok) end as resultado from _r;
rollback;
