-- Testes do Lote 3: SKU exato, regressões da busca, cache do menu da loja e rastreio do Purchase (EMQ).
-- Transação desfeita: termina com raise exception ("LOTE3_OK ..." quando tudo passa).
do $t$
declare v_o uuid; r jsonb; ud jsonb; v_res jsonb := '{}'::jsonb; v_fal text[] := '{}'; v_skus text[]; x jsonb; v_txt numeric;
begin
  -- SKU exato: devolve o item com preço de calcular_preco (por lote) e diferencial
  x := public.buscar_produto('COM0013', 1, '{}') -> 'opcoes' -> 0;
  if x ->> 'sku' <> 'COM0013' or (x ->> 'preco')::numeric <> 204.23 or (x ->> 'diferencial') not ilike '%SEM ESTRUTURA%' then v_fal := array_append(v_fal, 'COM0013 exato'); end if;
  x := public.buscar_produto('CVL1000', 1000, '{}') -> 'opcoes' -> 0;
  select (o ->> 'preco')::numeric into v_txt from jsonb_array_elements(public.buscar_produto('cartao de visita verniz localizado frente e verso', 1000, '{}') -> 'opcoes') o where o ->> 'sku' = 'CVL1000';
  if x ->> 'sku' <> 'CVL1000' or (x ->> 'preco')::numeric is distinct from v_txt then v_fal := array_append(v_fal, 'CVL1000 exato x texto: ' || coalesce(x ->> 'preco', '?') || ' x ' || coalesce(v_txt::text, '?')); end if;
  x := public.buscar_produto('PA65G6', 1000, '{}') -> 'opcoes' -> 0;
  if x ->> 'sku' <> 'PA65G6' or (x ->> 'preco')::numeric <> 153.98 then v_fal := array_append(v_fal, 'PA65G6 exato'); end if;
  x := public.buscar_produto('rollup001', 1, '{}') -> 'opcoes' -> 0;
  if x ->> 'sku' <> 'ROLLUP001' or (x ->> 'diferencial') not ilike '%KIT COMPLETO%' then v_fal := array_append(v_fal, 'ROLLUP001 exato'); end if;
  -- regressões textuais
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(public.buscar_produto('panfleto 10x15cm frente e verso', 1000, '{}') -> 'opcoes') o;
  if v_skus[1] <> 'PA65G6' then v_fal := array_append(v_fal, 'PA65G6 por texto'); end if;
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(public.buscar_produto('cartao de visita verniz localizado frente e verso', 1000, '{}') -> 'opcoes') o;
  if v_skus[1] <> 'CVL1000' then v_fal := array_append(v_fal, 'CVL1000 por texto'); end if;
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(public.buscar_produto('rollup estrutura completa', 1, '{}') -> 'opcoes') o;
  if not (v_skus @> array['ROLLUP001', 'COM0013']) then v_fal := array_append(v_fal, 'gemeos'); end if;
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(public.buscar_produto('raspadinha', 300, '{}') -> 'opcoes') o;
  if v_skus[1] !~ '^RASP' then v_fal := array_append(v_fal, 'raspadinha'); end if;
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(public.buscar_produto('cartao de visita', 1000, '{"acabamento":"hot stamping"}'::jsonb) -> 'opcoes') o;
  v_res := v_res || jsonb_build_object('hot', v_skus);
  if v_skus is null or exists (select 1 from unnest(v_skus) s where not exists (select 1 from public.catalogo_acabamento a where a.sku = s and 'hot_stamping' = any (a.tags))) then v_fal := array_append(v_fal, 'hot stamping so com hot stamping'); end if;
  -- cache do menu da loja
  if jsonb_array_length(public.loja_arvore() -> 'verticais') < 1 or not exists (select 1 from private.loja_cache where chave = 'arvore') then v_fal := array_append(v_fal, 'cache da arvore'); end if;
  -- rastreio no Purchase do site
  select id into v_o from public.orders where payment_status is distinct from 'aprovado' and coalesce(teste, false) = false and contact_id is not null limit 1;
  update public.orders set canal = 'site', meta_tracking = null where id = v_o;
  r := public.pedido_registrar_rastreio(v_o, jsonb_build_object('fbp', 'fb.1.1700000000000.123456789', 'fbc', 'fb.1.1700000000000.AbCdEf', 'client_ip_address', '200.1.2.3', 'client_user_agent', 'UA-teste', 'event_source_url', 'https://x/y'));
  if not (r ->> 'ok')::boolean then v_fal := array_append(v_fal, 'rastreio nao gravou'); end if;
  if (public.pedido_registrar_rastreio(v_o, '{"fbp":"lixo","client_ip_address":"<script>"}'::jsonb) ->> 'ok')::boolean then v_fal := array_append(v_fal, 'rastreio invalido aceito'); end if;
  update public.orders set payment_status = 'aprovado', payment_external_id = 'lote3teste', paid_at = now(), payment_confirmed_at = now() where id = v_o;
  select user_data into ud from public.meta_eventos where event_id = 'purchase-lote3teste';
  if ud is null or not (ud ? 'fbp' and ud ? 'fbc' and ud ? 'client_ip_address' and ud ? 'client_user_agent') then v_fal := array_append(v_fal, 'purchase sem rastreio'); end if;
  if cardinality(v_fal) > 0 then raise exception 'LOTE3_FALHA % || %', v_fal, v_res; end if;
  raise exception 'LOTE3_OK %', v_res;
end $t$;
