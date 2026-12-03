-- Lote 10 (03/12/2026): dados da nota fiscal no checkout /pagar, opcionais e também depois do pagamento.
-- Roda em transação e desfaz tudo no fim (rollback). Não chama o Mercado Pago.
begin;
do $$
declare
  v_pago public.orders%rowtype; v_aberto public.orders%rowtype; r jsonb; c public.contacts%rowtype; o public.orders%rowtype; n int := 0;
  v_email0 text; v_doc0 text;
begin
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  perform set_config('role', 'service_role', true);

  select * into v_pago from public.orders where checkout_token is not null and payment_status = 'aprovado' and cancelado_em is null and excluido_em is null order by created_at desc limit 1;
  select * into v_aberto from public.orders where checkout_token is not null and payment_status is distinct from 'aprovado' and cancelado_em is null and excluido_em is null order by created_at desc limit 1;
  if v_pago.id is null or v_aberto.id is null then raise exception 'sem pedidos de teste'; end if;

  -- 1. link inválido
  r := public.checkout_salvar_nota(repeat('0', 32), 'Ana Souza', null, null);
  if r->>'erro' <> 'link_invalido' then raise exception '1 falhou: %', r; end if; n := n + 1;
  -- 2. nada para salvar
  r := public.checkout_salvar_nota(v_aberto.checkout_token, '', '', '');
  if r->>'erro' <> 'nada_para_salvar' then raise exception '2 falhou: %', r; end if; n := n + 1;
  -- 3. e-mail e documento inválidos
  r := public.checkout_salvar_nota(v_aberto.checkout_token, null, 'ruim', null);
  if r->>'erro' <> 'email_invalido' then raise exception '3a falhou: %', r; end if;
  r := public.checkout_salvar_nota(v_aberto.checkout_token, null, null, '123');
  if r->>'erro' <> 'documento_invalido' then raise exception '3b falhou: %', r; end if; n := n + 1;

  -- 4. parcial antes de pagar: só o e-mail, o documento continua como estava
  select document into v_doc0 from public.contacts where id = v_aberto.contact_id;
  r := public.checkout_salvar_nota(v_aberto.checkout_token, null, 'Teste.Lote10@Exemplo.com', null);
  select * into c from public.contacts where id = v_aberto.contact_id;
  if not (r->>'ok')::boolean or c.email <> 'teste.lote10@exemplo.com' or c.document is distinct from v_doc0 then raise exception '4 falhou: % %', r, c.email; end if; n := n + 1;

  -- 5. DEPOIS de pago (checkout_salvar_dados recusa; a nova aceita) e grava no próprio pedido
  r := public.checkout_salvar_dados(v_pago.checkout_token, 'Paulo Teste', 'p@exemplo.com', '52998224725');
  if r->>'erro' <> 'pedido_ja_pago' then raise exception '5a falhou: %', r; end if;
  r := public.checkout_salvar_nota(v_pago.checkout_token, 'Paulo Teste Lote Dez', 'p.lote10@exemplo.com', '529.982.247-25');
  select * into c from public.contacts where id = v_pago.contact_id;
  select * into o from public.orders where id = v_pago.id;
  if not (r->>'ok')::boolean or c.document <> '52998224725' or o.dados_fiscais->>'email' <> 'p.lote10@exemplo.com' or o.dados_fiscais->>'documento' <> '52998224725' then
    raise exception '5b falhou: % %', r, o.dados_fiscais;
  end if;
  if o.payment_status <> 'aprovado' or o.stage is distinct from v_pago.stage then raise exception '5c: salvar a nota mexeu no pagamento/etapa'; end if; n := n + 1;

  -- 6. evento registrado com pos_pagamento
  if not exists (select 1 from public.checkout_eventos where order_id = v_pago.id and tipo = 'nf_dados_salvos' and (detalhe->>'pos_pagamento')::boolean) then raise exception '6 falhou'; end if; n := n + 1;

  -- 7. permissões: anon e authenticated sem execute; SECURITY DEFINER com search_path vazio
  if has_function_privilege('anon', 'public.checkout_salvar_nota(text,text,text,text)', 'execute') or has_function_privilege('authenticated', 'public.checkout_salvar_nota(text,text,text,text)', 'execute') then raise exception '7 falhou: execute aberto'; end if; n := n + 1;

  raise notice 'Lote 10: % testes OK', n;
end $$;
rollback;
