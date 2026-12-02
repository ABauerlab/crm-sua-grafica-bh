-- Lote 1 do plano de dezembro (02/12/2026): blindagem de dinheiro. Roda em produção SEMPRE desfeito:
-- o bloco termina em exceção com o resultado ("LOTE1 OK" ou a lista de falhas), então nada fica gravado.
-- Casos: Jonathan #512 (preço combinado não muda no checkout), Leo #515/#516 (orçamento reaproveita o pedido manual vazio),
-- card de R$ 0 não avança e Igor #491 (estorno zera receita, taxa e custo a pagar).
do $t$
declare
  v_ct uuid; v_ord uuid; v_ord2 uuid; v_orc uuid; v_item uuid; v_tok text := replace(gen_random_uuid()::text, '-', '');
  r jsonb; v_ok boolean := true; v_msg text := ''; v_n int; v_soma numeric; v_igor uuid;
begin
  -- o checkout só responde à service role (é a Edge Function checkout-dados quem chama)
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into public.contacts (wa_id, name) values ('5500000000915', 'Teste Lote 1') returning id into v_ct;

  -- 1) preço combinado à mão: checkout não troca quantidade, não acrescenta produto e não mostra seletor
  insert into public.orders (contact_id, title, stage, price_override_reason, checkout_token)
  values (v_ct, 'Teste preço combinado', 'novo', 'Manual', v_tok) returning id into v_ord;
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_ord, 'SV1200', 'Cartão teste', 1, 50, 130) returning id into v_item;
  r := public.checkout_trocar_quantidade(v_tok, v_item, 'qualquer');
  if r ->> 'erro' is distinct from 'preco_combinado' then v_ok := false; v_msg := v_msg || ' [troca de quantidade passou: ' || r::text || ']'; end if;
  r := public.checkout_adicionar_produto(v_tok, 'qualquer');
  if r ->> 'erro' is distinct from 'preco_combinado' then v_ok := false; v_msg := v_msg || ' [produto extra passou: ' || r::text || ']'; end if;
  r := public.checkout_carregar(v_tok);
  if not coalesce((r ->> 'preco_travado')::boolean, false) or jsonb_array_length(coalesce(r -> 'quantidades', '[]')) > 0 or jsonb_array_length(coalesce(r -> 'sugestoes', '[]')) > 0 then
    v_ok := false; v_msg := v_msg || ' [checkout_carregar sem trava: ' || coalesce(r ->> 'preco_travado', 'nulo') || ']';
  end if;

  -- 2) pedido manual vazio + orçamento do mesmo cliente = UM pedido só
  insert into public.orders (contact_id, title, stage, payment_method) values (v_ct, 'Novo pedido', 'novo', 'pix') returning id into v_ord2;
  insert into public.orcamentos (contact_id, status, teste) values (v_ct, 'rascunho', false) returning id into v_orc;
  insert into public.orcamento_itens (orcamento_id, sku, descricao, quantidade, preco_unitario, custo_unitario)
  values (v_orc, 'SV1200', 'Cartão de visita teste', 1, 131.99, 50);
  if private.orcamento_para_pedido(v_orc) is distinct from v_ord2 then v_ok := false; v_msg := v_msg || ' [orçamento criou outro pedido]'; end if;
  select count(*) into v_n from public.order_items where order_id = v_ord2;
  if v_n <> 1 then v_ok := false; v_msg := v_msg || ' [itens no pedido reaproveitado: ' || v_n || ']'; end if;
  if (select stage from public.orders where id = v_ord2) <> 'aguardando_pagamento' then v_ok := false; v_msg := v_msg || ' [etapa do pedido reaproveitado]'; end if;
  if (select payment_method from public.orders where id = v_ord2) <> 'pix' then v_ok := false; v_msg := v_msg || ' [perdeu a forma de pagamento manual]'; end if;

  -- 3) pedido sem itens não avança
  insert into public.orders (contact_id, title, stage) values (v_ct, 'Fantasma', 'novo') returning id into v_ord;
  begin
    update public.orders set stage = 'aguardando_pagamento' where id = v_ord;
    v_ok := false; v_msg := v_msg || ' [pedido R$ 0 avançou]';
  exception when others then null;
  end;
  if exists (select 1 from public.orders where stage = 'novo' and excluido_em is null and not coalesce(teste, false) and created_at < now() - interval '1 hour'
             and not exists (select 1 from public.order_items i where i.order_id = orders.id)
             and not exists (select 1 from public.orcamentos q where q.order_id = orders.id)) then
    v_ok := false; v_msg := v_msg || ' [ainda há fantasma de R$ 0 em Novo]';
  end if;

  -- 4) Igor #491: estorno com efeito zero no caixa e sem custo a pagar
  select id into v_igor from public.orders where number = 491;
  if v_igor is not null then
    select coalesce(sum(case when tipo = 'receita' then valor else -valor end), 0) into v_soma from public.financeiro_lancamentos where order_id = v_igor;
    if v_soma <> 0 then v_ok := false; v_msg := v_msg || ' [#491 líquido ' || v_soma || ']'; end if;
    if exists (select 1 from public.financeiro_custos where order_id = v_igor and status = 'pendente') then v_ok := false; v_msg := v_msg || ' [#491 custo ainda pendente]'; end if;
    if (select stage from public.orders where id = v_igor) <> 'perdido' or (select estornado_em from public.orders where id = v_igor) is null then v_ok := false; v_msg := v_msg || ' [#491 fora do lugar]'; end if;
  end if;

  if v_ok then raise exception 'LOTE1 OK (desfeito)'; end if;
  raise exception 'LOTE1 FALHOU:%', v_msg;
end $t$;
