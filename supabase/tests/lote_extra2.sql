-- Lote Extra 2 (03/12/2026): frete pago no pedido + Pronto p/ Envio, várias artes no /pagar e pedido manual rápido.
-- Roda em transação e desfaz tudo no fim (rollback). Não chama WhatsApp nem Mercado Pago.
begin;
do $$
declare
  v_dono uuid; v_ct uuid; v_conv uuid; o public.orders%rowtype; v_o uuid; v_o2 uuid; v_it uuid; v_av uuid; r jsonb; n int := 0; v_tok text;
  v_ver1 int; v_ver2 int; v_ver3 int; v_cnt int;
begin
  select id into v_dono from public.profiles where role = 'admin' limit 1;
  select id into v_ct from public.contacts where is_teste order by created_at limit 1;
  if v_dono is null or v_ct is null then raise exception 'sem dono ou contato de teste'; end if;
  select id into v_conv from public.conversations where contact_id = v_ct limit 1;
  update public.contacts set logradouro = 'Rua Teste Lote Extra', numero = '100', complemento = 'apto 2', bairro = 'Savassi', municipio = 'Belo Horizonte', uf = 'MG', cep = '30140071' where id = v_ct;

  -- ===== 1. Backfill: nenhum pedido pago ficou sem método de entrega
  select count(*) into v_cnt from public.orders where paid_at is not null and delivery_method is null;
  if v_cnt <> 0 then raise exception '1 falhou: % pagos sem delivery_method', v_cnt; end if; n := n + 1;

  -- ===== 2. Linha de frete SEDEX -> pedido com correios, SEDEX, valor e endereço completo com CEP
  insert into public.orders (contact_id, conversation_id, title, stage, teste) values (v_ct, v_conv, 'LX2 frete', 'novo', true) returning id into v_o;
  insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price) values (v_o, null, true, 'Item LX2', 1, 10, 100);
  select * into o from public.orders where id = v_o;
  if o.delivery_method <> 'retirada' then raise exception '2a falhou: %', o.delivery_method; end if;
  insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price, checkout_extra)
    values (v_o, null, true, 'Frete Correios SEDEX · prazo de 3 dias úteis', 1, 35.90, 35.90, true);
  select * into o from public.orders where id = v_o;
  if o.delivery_method <> 'correios' or o.delivery_service <> 'SEDEX' or o.delivery_fee <> 35.90 or o.delivery_origem <> 'item'
     or o.delivery_address not like 'Rua Teste Lote Extra, 100, apto 2 - Savassi - Belo Horizonte/MG - CEP 30140-071' then
    raise exception '2b falhou: % % % % %', o.delivery_method, o.delivery_service, o.delivery_fee, o.delivery_origem, o.delivery_address;
  end if;
  -- total do pedido não soma o frete duas vezes
  if (select total from public.order_financials where order_id = v_o) <> 135.90 then raise exception '2c falhou: total'; end if; n := n + 1;

  -- ===== 3. Produção -> "Pronto" vira "Pronto p/ Envio"; subestatus de retirada recusado; aviso de retirada pulado sem alerta
  update public.orders set payment_manual = true, payment_status = 'aprovado', art_status = 'aprovada' where id = v_o;
  update public.orders set stage = 'pago' where id = v_o;
  update public.orders set stage = 'producao' where id = v_o;
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_dono)::text, true);
  r := public.pedido_definir_subestatus(v_o, 'pronto_retirada', null);
  if (r ->> 'ok')::boolean or r ->> 'motivo' <> 'entrega_nao_e_retirada' then raise exception '3a falhou: %', r; end if;
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  insert into public.pedido_avisos (order_id, tipo) values (v_o, 'pronto_retirada') returning id into v_av;
  r := public.pedido_aviso_montar(v_av, now());
  if r ->> 'acao' <> 'pular' or r ->> 'motivo' <> 'pedido_com_envio' or r::text ilike '%Rio de Janeiro%' then raise exception '3b falhou: %', r; end if;
  r := public.pedido_aviso_resultado(v_av, false, null, null, 'pedido_com_envio', true, now());
  if r ->> 'status' <> 'pulado' or exists (select 1 from public.alertas where order_id = v_o and tipo = 'aviso_pedido_falhou') then raise exception '3c falhou: %', r; end if;
  update public.orders set stage = 'pronto' where id = v_o;
  select * into o from public.orders where id = v_o;
  if o.stage <> 'pronto_envio' then raise exception '3d falhou: %', o.stage; end if; n := n + 1;

  -- ===== 4. Retirada continua em "Pronto" (p/ Retirada); arrastar para "Pronto p/ Envio" volta para "Pronto"
  insert into public.orders (contact_id, conversation_id, title, stage, teste, payment_manual, payment_status, art_status)
    values (v_ct, v_conv, 'LX2 retirada', 'novo', true, true, 'aprovado', 'aprovada') returning id into v_o2;
  insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price) values (v_o2, null, true, 'Item LX2 B', 1, 10, 100);
  update public.orders set stage = 'pronto_envio' where id = v_o2;
  select * into o from public.orders where id = v_o2;
  if o.stage <> 'pronto' or o.delivery_method <> 'retirada' then raise exception '4a falhou: % %', o.stage, o.delivery_method; end if;
  -- dono muda para motoboy: endereço preenchido e etapa vira Pronto p/ Envio; rastreio salvo
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_dono)::text, true);
  r := public.pedido_definir_entrega(v_o2, 'motoboy', 'Motoboy', null, 'BR123456789');
  select * into o from public.orders where id = v_o2;
  if not (r ->> 'ok')::boolean or o.stage <> 'pronto_envio' or o.delivery_origem <> 'manual' or o.delivery_tracking <> 'BR123456789' or o.delivery_address not like '%CEP 30140-071' then
    raise exception '4b falhou: % % %', r, o.stage, o.delivery_address;
  end if; n := n + 1;

  -- ===== 5. Várias artes no mesmo pedido, aprovação por arte, mesmo token
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_dono)::text, true);
  insert into public.orders (contact_id, conversation_id, title, stage, teste) values (v_ct, v_conv, 'LX2 artes', 'aguardando_pagamento', true) returning id, checkout_token into v_o, v_tok;
  insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price) values (v_o, null, true, 'Cartão', 1, 10, 100) returning id into v_it;
  r := public.arte_previa_publicar_grupo(v_o, jsonb_build_array(jsonb_build_object('path', v_o || '/a-p1.jpg')), v_o || '/a.pdf', 'a.pdf', null, 'Cartão de Visita', v_it);
  if not (r ->> 'ok')::boolean or (r ->> 'grupo')::int <> 1 then raise exception '5a falhou: %', r; end if; v_ver1 := (r ->> 'versao')::int;
  r := public.arte_previa_publicar_grupo(v_o, jsonb_build_array(jsonb_build_object('path', v_o || '/b-p1.jpg'), jsonb_build_object('path', v_o || '/b-p2.jpg')), v_o || '/b.pdf', 'b.pdf', null, 'Panfleto A5', null);
  if not (r ->> 'ok')::boolean or (r ->> 'grupo')::int <> 2 or (r ->> 'artes')::int <> 2 or r ->> 'token' <> v_tok then raise exception '5b falhou: %', r; end if; v_ver2 := (r ->> 'versao')::int;
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  r := public.checkout_aprovar_arte(v_tok, v_ver1);
  if not (r ->> 'ok')::boolean or (r ->> 'todas_aprovadas')::boolean or (r ->> 'faltam')::int <> 1 then raise exception '5c falhou: %', r; end if;
  if (select art_status from public.orders where id = v_o) = 'aprovada' then raise exception '5d falhou: aprovada com uma arte pendente'; end if;
  r := public.checkout_aprovar_arte(v_tok, v_ver2);
  if not (r ->> 'todas_aprovadas')::boolean or (select art_status from public.orders where id = v_o) <> 'aprovada' then raise exception '5e falhou: %', r; end if;
  -- substituir a arte 1 (nova versão do grupo 1): pedido volta a esperar; versão antiga não aprova mais
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_dono)::text, true);
  r := public.arte_previa_publicar_grupo(v_o, jsonb_build_array(jsonb_build_object('path', v_o || '/c-p1.jpg')), v_o || '/c.pdf', 'c.pdf', 1, null, null);
  v_ver3 := (r ->> 'versao')::int;
  if (r ->> 'grupo')::int <> 1 or r ->> 'rotulo' <> 'Cartão de Visita' or (select art_status from public.orders where id = v_o) = 'aprovada' then raise exception '5f falhou: %', r; end if;
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  r := public.checkout_aprovar_arte(v_tok, v_ver1);
  if r ->> 'erro' <> 'versao_desatualizada' then raise exception '5g falhou: %', r; end if;
  select count(*) into v_cnt from private.arte_previas_ativas(v_o);
  if v_cnt <> 2 then raise exception '5h falhou: % ativas', v_cnt; end if;
  -- remover a arte 2: sobra só a 1 (pendente); aprovar a v3 fecha o pedido como aprovado
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_dono)::text, true);
  r := public.arte_previa_remover(v_o, 2);
  if not (r ->> 'ok')::boolean or (r ->> 'artes')::int <> 1 then raise exception '5i falhou: %', r; end if;
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  r := public.checkout_aprovar_arte(v_tok, v_ver3);
  if not (r ->> 'todas_aprovadas')::boolean then raise exception '5j falhou: %', r; end if;
  -- compatibilidade: as artes antigas ficaram no grupo 1, sem remoção
  if exists (select 1 from public.order_art_previews where created_at < now() - interval '1 minute' and (grupo <> 1 or removida_em is not null)) then raise exception '5k falhou: antigas mexidas'; end if;
  n := n + 1;

  -- ===== 6. checkout_carregar devolve "previas" (lista) e "previa" (compatível) num token real com prévia
  select o2.checkout_token into v_tok from public.order_art_previews p join public.orders o2 on o2.id = p.order_id
   where p.created_at < now() - interval '1 minute' and o2.excluido_em is null order by p.created_at desc limit 1;
  if v_tok is not null then
    r := public.checkout_carregar(v_tok);
    if (r ->> 'ok')::boolean and (r -> 'previa' is null or jsonb_typeof(r -> 'previas') <> 'array' or jsonb_array_length(r -> 'previas') < 1
        or (r #>> '{previa,versao}')::int <> (select max(p.version) from public.order_art_previews p join public.orders x on x.id = p.order_id where x.checkout_token = v_tok)) then
      raise exception '6 falhou: %', r - 'itens';
    end if;
  end if; n := n + 1;

  -- ===== 7. Pedido manual rápido (dono): sem SKU, com valor combinado e custo; trava o /pagar; auditado
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', v_dono)::text, true);
  r := public.pedido_manual_rapido(v_ct, null, null, null);
  if r ->> 'erro' <> 'informe_titulo_ou_valor' then raise exception '7a falhou: %', r; end if;
  r := public.pedido_manual_rapido(v_ct, 'Adesivo vinil', 50, 60);
  if r ->> 'erro' <> 'prejuizo' then raise exception '7b falhou: %', r; end if;
  r := public.pedido_manual_rapido(v_ct, 'Adesivo vinil 50 un', 180, 60);
  v_o := (r ->> 'order_id')::uuid;
  select * into o from public.orders where id = v_o;
  if not (r ->> 'ok')::boolean or o.stage <> 'novo' or not private.checkout_preco_travado(v_o)
     or not exists (select 1 from public.order_items i where i.order_id = v_o and i.fora_catalogo and i.code is null and i.unit_price = 180 and i.unit_cost = 60)
     or not exists (select 1 from public.pedido_item_valores_log l where l.order_id = v_o and l.acao = 'pedido_rapido') then
    raise exception '7c falhou: %', r;
  end if; n := n + 1;

  -- ===== 8. Só título (R$ 0): aparece, mas não avança; vincular SKU puxa produto, custo, preço sugerido e prazo
  r := public.pedido_manual_rapido(v_ct, 'Cartão de visita do Zé', null, null);
  v_o := (r ->> 'order_id')::uuid; v_it := (r ->> 'item_id')::uuid;
  begin
    update public.orders set stage = 'aguardando_pagamento' where id = v_o;
    raise exception '8a falhou: avançou com R$ 0';
  exception when sqlstate 'P0001' then null;
  end;
  r := public.pedido_item_vincular_sku(v_it, 'cv4x41000c', null, true);
  if not (r ->> 'ok')::boolean or (r ->> 'preco_sugerido')::numeric <= 0 or not (r ->> 'usa_sugerido')::boolean or (r ->> 'custo')::numeric <= 0 or r ->> 'prazo_dias_uteis' is null
     or exists (select 1 from public.order_items where id = v_it and code is not null) then raise exception '8b falhou: %', r; end if;
  r := public.pedido_item_vincular_sku(v_it, 'CV4X41000C', null, false);
  if not (r ->> 'ok')::boolean or not exists (select 1 from public.order_items where id = v_it and code = 'CV4X41000C' and not fora_catalogo and unit_price = (r ->> 'preco_aplicado')::numeric and unit_cost > 0)
     or not exists (select 1 from public.pedido_item_valores_log where order_item_id = v_it and acao = 'vincular_sku') then raise exception '8c falhou: %', r; end if;
  update public.orders set stage = 'aguardando_pagamento' where id = v_o; -- agora tem valor: avança
  n := n + 1;

  -- ===== 9. Edição livre de custo e venda (dono): simulação, prejuízo recusado, gravação auditada
  r := public.pedido_item_editar_valores(v_it, 10, 50, null, true);
  if not (r ->> 'prejuizo')::boolean then raise exception '9a falhou: %', r; end if;
  r := public.pedido_item_editar_valores(v_it, 10, 50, null, false);
  if r ->> 'erro' <> 'prejuizo' then raise exception '9b falhou: %', r; end if;
  r := public.pedido_item_editar_valores(v_it, 199.90, 80, 'Cliente fechou no balcão', false);
  if not (r ->> 'ok')::boolean or not exists (select 1 from public.order_items where id = v_it and unit_price = 199.90 and unit_cost = 80)
     or not exists (select 1 from public.pedido_item_valores_log where order_item_id = v_it and acao = 'editar' and preco_depois = 199.90 and custo_depois = 80 and motivo = 'Cliente fechou no balcão' and usuario = v_dono)
     or not private.checkout_preco_travado(v_o) then raise exception '9c falhou: %', r; end if;
  n := n + 1;

  -- ===== 10. Permissões: quem não é dono não cria pedido rápido nem mexe em valor; anon sem execute
  perform set_config('request.jwt.claims', json_build_object('role', 'authenticated', 'sub', gen_random_uuid())::text, true);
  begin
    perform public.pedido_manual_rapido(v_ct, 'x', 10, null);
    raise exception '10a falhou';
  exception when sqlstate '42501' then null;
  end;
  begin
    perform public.pedido_item_editar_valores(v_it, 300, 10, null, false);
    raise exception '10b falhou';
  exception when sqlstate '42501' then null;
  end;
  perform set_config('request.jwt.claims', json_build_object('role', 'service_role')::text, true);
  begin
    perform public.pedido_manual_rapido(v_ct, 'IA tentando', 10, null);
    raise exception '10c falhou: servidor criou pedido rápido';
  exception when sqlstate '42501' then null;
  end;
  if has_function_privilege('anon', 'public.pedido_manual_rapido(uuid, text, numeric, numeric)', 'execute')
     or has_function_privilege('anon', 'public.pedido_definir_entrega(uuid, text, text, text, text)', 'execute')
     or has_function_privilege('anon', 'public.arte_previa_publicar_grupo(uuid, jsonb, text, text, integer, text, uuid)', 'execute')
     or has_function_privilege('anon', 'public.checkout_definir_frete(text, numeric, text, integer, text, jsonb)', 'execute')
     or has_function_privilege('authenticated', 'public.checkout_definir_frete(text, numeric, text, integer, text, jsonb)', 'execute')
     or has_table_privilege('anon', 'public.pedido_item_valores_log', 'select') then
    raise exception '10d falhou: privilégio aberto';
  end if;
  n := n + 1;

  raise notice 'Lote Extra 2: %/10 OK', n;
end
$$;
rollback;
