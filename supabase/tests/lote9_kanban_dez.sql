-- Lote 9 (dezembro): Kanban para alto volume. Rodar em produção SEMPRE dentro de transação com rollback.
-- Cria um pedido de teste (com nº do fornecedor e SKU) e um pedido sem item, confere busca, ordenação, paginação,
-- canal, resumo e permissões (anon bloqueado; quem não é staff não vê nada pelo RLS).
begin;
set local lock_timeout = '3s';

do $$
declare
  v_contact uuid;
  v_order uuid;
  v_vazio uuid;
  v_num bigint;
  v_n int;
  v_tot numeric;
  v_vals numeric[];
  v_datas timestamptz[];
  v_staff uuid := (select id from public.profiles where role = 'admin' limit 1);
  v_email text := (select value->>'email' from public.app_settings where key = 'owner');
  v_sku text := (select code from public.order_items where code is not null order by created_at desc limit 1); -- SKU real (FK do catálogo)
begin
  -- dados de teste (somem no rollback)
  insert into public.contacts (wa_id, name) values ('5531900009999', 'Cliente Lote Nove') returning id into v_contact;
  insert into public.orders (contact_id, title, stage, supplier_order_no, origin_label)
    values (v_contact, 'Teste kanban', 'entregue', 'FORN-L9-777', 'Anuncio teste L9') returning id, number into v_order, v_num;
  insert into public.order_items (order_id, code, description, qty, unit_price, unit_cost) values (v_order, v_sku, 'Banner lote nove', 1, 99999, 10);
  insert into public.orders (contact_id, title, stage) values (v_contact, 'Sem item', 'novo') returning id into v_vazio;

  perform set_config('request.jwt.claims', json_build_object('sub', v_staff, 'role', 'authenticated', 'email', v_email)::text, true);
  set local role authenticated;

  -- 1. busca: SG, número, cliente, telefone, SKU, produto e nº do fornecedor
  for v_n in 1..7 loop
    if not exists (select 1 from public.kanban_pedidos(null, 'todos',
         (array['SG-' || lpad(v_num::text, 4, '0'), v_num::text, 'lote nove', '00009999', lower(v_sku), 'banner lote', 'forn-l9-777'])[v_n]) j
       where (j->>'id')::uuid = v_order) then
      raise exception 'busca % não achou o pedido', v_n;
    end if;
  end loop;
  if exists (select 1 from public.kanban_pedidos(null, 'todos', 'FORN-NADA-XYZ')) then raise exception 'busca com falso positivo'; end if;

  -- 2. pedido sem item nunca aparece
  if exists (select 1 from public.kanban_pedidos(null, 'todos', 'Sem item') j where (j->>'id')::uuid = v_vazio) then raise exception 'pedido sem item apareceu'; end if;

  -- 3. card traz contato, conversa, itens (SKU), financeiro e status do orçamento
  select count(*) into v_n from public.kanban_pedidos(array['entregue'], 'todos', 'forn-l9-777') j
   where j->'contact'->>'wa_id' = '5531900009999' and j->'items'->0->>'code' = v_sku and (j->'fin'->>'total')::numeric = 99999
     and j ? 'conversation' and j ? 'orcamento_status' and j ? 'nf_faltantes' and j->>'supplier_order_no' = 'FORN-L9-777';
  if v_n <> 1 then raise exception 'card incompleto'; end if;

  -- 4. ordem por valor: o pedido de teste (R$ 99.999) é o 1º não urgente de Entregue
  select array_agg((j->'fin'->>'total')::numeric) into v_vals from public.kanban_pedidos(array['entregue'], 'todos', null, null, 'valor', 5, 0) j where not (j->>'urgente')::boolean;
  if v_vals[1] <> 99999 then raise exception 'ordem por valor errada: %', v_vals; end if;
  for v_n in 2..coalesce(array_length(v_vals, 1), 1) loop
    if v_vals[v_n] > v_vals[v_n - 1] then raise exception 'ordem por valor fora de ordem: %', v_vals; end if;
  end loop;

  -- 5. ordem por tempo parado: stage_entered_at crescente
  select array_agg((j->>'stage_entered_at')::timestamptz) into v_datas from public.kanban_pedidos(array['aguardando_pagamento'], 'todos', null, null, 'parado', 50, 0) j where not (j->>'urgente')::boolean;
  for v_n in 2..coalesce(array_length(v_datas, 1), 1) loop
    if v_datas[v_n] < v_datas[v_n - 1] then raise exception 'ordem por tempo parado fora de ordem'; end if;
  end loop;

  -- 6. paginação: página 1 + página 2 = 2 primeiras páginas, sem repetição
  select count(distinct j->>'id') into v_n from (
    select * from public.kanban_pedidos(array['entregue'], 'todos', null, null, 'recente', 5, 0)
    union all select * from public.kanban_pedidos(array['entregue'], 'todos', null, null, 'recente', 5, 5)) x(j);
  if v_n <> least(10, (select count(*) from public.kanban_pedidos(array['entregue']))) then raise exception 'paginação repetiu ou perdeu pedido'; end if;
  if (select count(*) from public.kanban_pedidos(array['entregue'], 'todos', null, null, 'recente', 3, 0)) > 3 then raise exception 'limite não respeitado'; end if;

  -- 7. resumo bate com a carga completa (contagem e soma por etapa)
  select coalesce(sum(qtd), 0), coalesce(sum(total), 0) into v_n, v_tot from public.kanban_resumo() where stage = 'entregue';
  if v_n <> (select count(*) from public.kanban_pedidos(array['entregue']))
     or v_tot <> (select coalesce(sum((j->'fin'->>'total')::numeric), 0) from public.kanban_pedidos(array['entregue']) j) then
    raise exception 'resumo diferente da carga';
  end if;
  if (select sum(qtd) from public.kanban_resumo('forn-l9-777')) <> 1 then raise exception 'resumo não respeita a busca'; end if;

  -- 8. canal: WhatsApp + E-commerce = Todos
  if (select count(*) from public.kanban_pedidos(null, 'whatsapp')) + (select count(*) from public.kanban_pedidos(null, 'ecommerce'))
     <> (select count(*) from public.kanban_pedidos(null, 'todos')) then raise exception 'canais não somam o total'; end if;

  -- 9. período: pedido criado agora entra em "desde ontem"
  if not exists (select 1 from public.kanban_pedidos(null, 'todos', 'forn-l9-777', now() - interval '1 day')) then raise exception 'filtro de período'; end if;

  -- 10. autenticado que não é staff não vê nada (RLS)
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid(), 'role', 'authenticated', 'email', 'nao-staff@exemplo.com')::text, true);
  if exists (select 1 from public.kanban_pedidos()) or exists (select 1 from public.kanban_resumo()) then raise exception 'não staff enxergou pedido'; end if;

  reset role;
  -- 11. anon não executa
  if has_function_privilege('anon', 'public.kanban_pedidos(text[], text, text, timestamptz, text, int, int)', 'execute')
     or has_function_privilege('anon', 'public.kanban_resumo(text, timestamptz)', 'execute') then raise exception 'anon com execute'; end if;
  if (select prosecdef from pg_proc where oid = 'public.kanban_pedidos(text[], text, text, timestamptz, text, int, int)'::regprocedure) then raise exception 'kanban_pedidos virou SECURITY DEFINER'; end if;

  raise notice 'Lote 9 (Kanban): 11/11 OK';
end $$;

rollback;
