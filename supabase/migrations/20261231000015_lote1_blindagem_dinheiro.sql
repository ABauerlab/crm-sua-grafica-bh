-- Lote 1 (plano de dezembro): blindagem de dinheiro.
-- 1) Checkout com preço combinado à mão: não mostra nem aceita troca de quantidade ou produto extra (caso Jonathan #512).
-- 2) Pedido manual vazio é reaproveitado pelo orçamento em vez de virar um 2º pedido (cards fantasmas de R$ 0).
-- 3) Pedido sem itens não avança para aguardando pagamento, pago ou produção; limpeza dos fantasmas atuais.
-- 4) Estorno completo: sai do Kanban ativo, receita, taxa e custo a pagar zerados, follow-ups cancelados (caso Igor #491).
-- Idempotente: pode rodar de novo sem efeito colateral.

-- ------------------------------------------------------------------ colunas
alter table public.orders add column if not exists estornado_em timestamptz;
alter table public.orders add column if not exists estornado_motivo text;

alter table public.financeiro_custos drop constraint if exists financeiro_custos_status_check;
alter table public.financeiro_custos add constraint financeiro_custos_status_check
  check (status = any (array['pendente', 'pago', 'ja_pago', 'cancelado']));

-- ------------------------------------------------------------------ 1. preço combinado no checkout
create or replace function private.checkout_preco_travado(p_order uuid)
returns boolean
language sql
stable
security definer
set search_path to ''
as $$
  select exists (select 1 from public.orders o where o.id = p_order and nullif(btrim(coalesce(o.price_override_reason, '')), '') is not null)
      or exists (select 1 from public.precos_manuais_log l where l.order_id = p_order);
$$;
revoke all on function private.checkout_preco_travado(uuid) from public, anon, authenticated;

create or replace function public.checkout_carregar(p_token text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare r jsonb; v record; o public.orders%rowtype;
begin
  r := public.checkout_carregar_pre_previa(p_token);
  if not coalesce((r ->> 'ok')::boolean, false) then return r; end if;
  o := private.checkout_pedido(p_token);
  -- preço combinado à mão: o cliente não vê outras quantidades, sugestões nem busca (nada que contradiga o valor combinado)
  if o.id is not null and private.checkout_preco_travado(o.id) then
    r := r || jsonb_build_object('preco_travado', true, 'quantidades', '[]'::jsonb, 'sugestoes', '[]'::jsonb);
  else
    r := r || jsonb_build_object('preco_travado', false);
  end if;
  select p.* into v from public.order_art_previews p join public.orders x on x.id = p.order_id
   where x.checkout_token = p_token order by p.version desc limit 1;
  if not found then return r; end if;
  return r || jsonb_build_object('previa', jsonb_build_object('versao', v.version, 'aprovada', v.approved_at is not null,
    'aprovada_em', v.approved_at, 'paginas', v.pages));
end;
$function$;

create or replace function public.checkout_trocar_quantidade(p_token text, p_item uuid, p_ref text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare o public.orders%rowtype; it public.order_items%rowtype; cur record; nw record; r jsonb; v_custo numeric; v_prazo integer; v_total numeric; v_link timestamptz; v_desc text;
begin
  o := private.checkout_pedido(p_token);
  if o.id is null then return jsonb_build_object('ok', false, 'erro', 'link_invalido'); end if;
  if o.payment_status = 'aprovado' then return jsonb_build_object('ok', false, 'erro', 'pedido_ja_pago'); end if;
  -- preço combinado à mão nunca é recalculado pelo checkout
  if private.checkout_preco_travado(o.id) then return jsonb_build_object('ok', false, 'erro', 'preco_combinado'); end if;
  select expira_em into v_link from public.pagamentos where order_id = o.id and eh_link and link_ativo order by criado_em desc limit 1;
  if v_link is null or v_link <= now() then return jsonb_build_object('ok', false, 'erro', 'link_expirado'); end if;
  select * into it from public.order_items where id = p_item and order_id = o.id and code is not null and qty = 1;
  if not found then return jsonb_build_object('ok', false, 'erro', 'item_nao_encontrado'); end if;
  select produto_slug, variante into cur from public.ecommerce_products where sku = it.code;
  if not found then return jsonb_build_object('ok', false, 'erro', 'produto_fora_da_vitrine'); end if;
  select sku, titulo, variante, quantidade into nw from public.ecommerce_products
   where ref = btrim(coalesce(p_ref, '')) and ativo and produto_slug = cur.produto_slug and variante is not distinct from cur.variante;
  if not found then return jsonb_build_object('ok', false, 'erro', 'opcao_invalida'); end if;
  if nw.sku = it.code then return jsonb_build_object('ok', true, 'sem_mudanca', true); end if;
  if exists (select 1 from public.order_items where order_id = o.id and code = nw.sku) then return jsonb_build_object('ok', false, 'erro', 'ja_no_pedido'); end if;
  r := public.calcular_preco(nw.sku, 1, jsonb_build_object('entrega', 'retirada'));
  if r is null or not coalesce((r ->> 'ok')::boolean, false) then return jsonb_build_object('ok', false, 'erro', 'produto_indisponivel'); end if;
  if not coalesce((r ->> 'lucro_ok')::boolean, true) then return jsonb_build_object('ok', false, 'erro', 'produto_indisponivel'); end if;
  select custo, prazo_dias_uteis into v_custo, v_prazo from public.catalogo where sku = nw.sku;
  v_desc := nw.titulo || ' · ' || coalesce(nw.quantidade, 1)::text || ' un.' || coalesce(' · ' || nw.variante, '');
  update public.order_items set code = nw.sku, description = v_desc, unit_cost = coalesce(v_custo, 0), unit_price = (r ->> 'preco_total')::numeric, lead_days = v_prazo where id = it.id;
  perform private.checkout_sincronizar_orcamento(o.id);
  insert into public.order_events (order_id, kind, message) values (o.id, 'price', 'Cliente trocou a quantidade no checkout: ' || it.description || ' por ' || v_desc || '.');
  perform private.checkout_evento(o.id, 'quantidade_trocada', jsonb_build_object('ref', p_ref));
  select total into v_total from public.order_financials where order_id = o.id;
  return jsonb_build_object('ok', true, 'total', v_total);
end;
$function$;

create or replace function public.checkout_adicionar_produto(p_token text, p_ref text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare o public.orders%rowtype; v_sku text; e record; r jsonb; v_custo numeric; v_total numeric; v_link timestamptz; v_desc text;
begin
  o := private.checkout_pedido(p_token);
  if o.id is null then return jsonb_build_object('ok', false, 'erro', 'link_invalido'); end if;
  if o.payment_status = 'aprovado' then return jsonb_build_object('ok', false, 'erro', 'pedido_ja_pago'); end if;
  if private.checkout_preco_travado(o.id) then return jsonb_build_object('ok', false, 'erro', 'preco_combinado'); end if;
  select expira_em into v_link from public.pagamentos where order_id = o.id and eh_link and link_ativo order by criado_em desc limit 1;
  if v_link is null or v_link <= now() then return jsonb_build_object('ok', false, 'erro', 'link_expirado'); end if;
  if (select count(*) from public.order_items where order_id = o.id and checkout_extra and description !~* '^(cria[cç][aã]o de arte|confer[eê]ncia e ajuste)') >= 5 then
    return jsonb_build_object('ok', false, 'erro', 'limite_de_itens');
  end if;
  select sku, titulo, variante, quantidade into e from public.ecommerce_products where ref = btrim(coalesce(p_ref, '')) and ativo;
  if not found then return jsonb_build_object('ok', false, 'erro', 'produto_nao_encontrado'); end if;
  v_sku := e.sku;
  if exists (select 1 from public.order_items where order_id = o.id and code = v_sku) then return jsonb_build_object('ok', false, 'erro', 'ja_no_pedido'); end if;
  r := public.calcular_preco(v_sku, 1, jsonb_build_object('entrega', 'retirada'));
  if r is null or not coalesce((r ->> 'ok')::boolean, false) then return jsonb_build_object('ok', false, 'erro', 'produto_indisponivel'); end if;
  select custo into v_custo from public.catalogo where sku = v_sku;
  v_desc := e.titulo || ' · ' || coalesce(e.quantidade, 1)::text || ' un.' || coalesce(' · ' || e.variante, '');
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price, checkout_extra)
  values (o.id, v_sku, v_desc, 1, coalesce(v_custo, 0), (r ->> 'preco_total')::numeric, true);
  perform private.checkout_sincronizar_orcamento(o.id);
  insert into public.order_events (order_id, kind, message) values (o.id, 'price', 'Cliente acrescentou no checkout: ' || v_desc || '.');
  perform private.checkout_evento(o.id, 'item_adicionado', jsonb_build_object('ref', p_ref));
  select total into v_total from public.order_financials where order_id = o.id;
  return jsonb_build_object('ok', true, 'total', v_total);
end;
$function$;

-- ------------------------------------------------------------------ 2. orçamento reaproveita o pedido manual vazio
create or replace function private.orcamento_para_pedido(p_orcamento uuid)
returns uuid
language plpgsql
security definer
set search_path to ''
as $function$
declare
  o public.orcamentos%rowtype; pr public.parametros_comerciais%rowtype; vazio public.orders%rowtype;
  v_order uuid; v_pct numeric; v_gross numeric; v_fee numeric; v_art text; v_del text;
begin
  select * into o from public.orcamentos where id = p_orcamento for update;
  if o.order_id is not null then return o.order_id; end if;
  select * into pr from public.parametros_comerciais where id = 1;
  v_fee := (private.taxa_pagamento(o.metodo_previsto) ->> 'pct')::numeric;
  v_art := case when o.arte_modo in ('paga', 'com_frete') then 'criamos' when o.arte_modo = 'cliente' then 'cliente' end;
  v_del := case when o.frete_modo = 'correios' then 'correios' when o.frete_modo = 'uber_cliente' then 'uber' else 'retirada' end;

  -- Pedido manual criado para o mesmo cliente, ainda vazio (sem itens nem orçamento): vira este pedido em vez de sobrar um card de R$ 0
  select x.* into vazio from public.orders x
   where x.contact_id = o.contact_id and x.excluido_em is null and x.cancelado_em is null and x.arquivado_em is null
     and x.paid_at is null and x.payment_status = 'pendente' and not coalesce(x.payment_manual, false)
     and x.stage in ('novo', 'cotando') and coalesce(x.teste, false) = coalesce(o.teste, false)
     and x.created_at > now() - interval '3 days'
     and not exists (select 1 from public.order_items i where i.order_id = x.id)
     and not exists (select 1 from public.orcamentos q where q.order_id = x.id)
   order by x.created_at desc limit 1
   for update;

  if vazio.id is not null then
    v_order := vazio.id;
  else
    insert into public.orders (contact_id, conversation_id, title, stage, tax_pct, payment_fee_pct, art_mode, delivery_method, teste)
    values (o.contact_id, o.conversation_id, 'Orçamento ' || private.orcamento_numero(o.numero), 'aguardando_pagamento', pr.imposto_pct, v_fee,
            v_art, v_del, o.teste)
    returning id into v_order;
  end if;

  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price, lead_days)
    select v_order, i.sku, i.descricao, i.quantidade, c.custo, i.preco_unitario, c.prazo_dias_uteis
      from public.orcamento_itens i join public.catalogo c on c.sku = i.sku where i.orcamento_id = o.id;
  if o.arte_valor > 0 then
    insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price)
    values (v_order, null, true, 'Criação de arte', 1, 0, o.arte_valor);
  end if;
  if o.frete_modo = 'correios' and o.frete_valor > 0 then /* frete_correios */
    perform set_config('gbh.preco_aprovado', 'on', true); /* frete_repasse_on */
    insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price)
    values (v_order, null, true, 'Frete Correios', 1, o.frete_valor, o.frete_valor);
    perform set_config('gbh.preco_aprovado', 'off', true); /* frete_repasse */
  end if;

  if vazio.id is not null then
    -- itens já entraram; agora o pedido manual assume o orçamento (a forma de pagamento escolhida à mão continua valendo)
    update public.orders set
      title = case when nullif(btrim(coalesce(title, '')), '') is null or title = 'Novo pedido' then 'Orçamento ' || private.orcamento_numero(o.numero) else title end,
      stage = 'aguardando_pagamento',
      conversation_id = coalesce(conversation_id, o.conversation_id),
      tax_pct = pr.imposto_pct,
      payment_fee_pct = case when payment_method is null or payment_method = 'outro' then v_fee else payment_fee_pct end,
      art_mode = coalesce(v_art, art_mode),
      delivery_method = v_del
    where id = v_order;
    insert into public.order_events (order_id, kind, message)
    values (v_order, 'note', 'Orçamento ' || private.orcamento_numero(o.numero) || ' ligado a este pedido manual (sem criar outro card).');
  end if;

  if o.desconto_valor > 0 then
    select sum(qty * unit_price) into v_gross from public.order_items where order_id = v_order;
    v_pct := floor(o.desconto_valor / nullif(v_gross, 0) * 10000) / 100;      -- arredonda para baixo: nunca concede mais que o orçamento
    update public.orders set discount_pct = coalesce(v_pct, 0) where id = v_order;
  end if;
  update public.orcamentos set order_id = v_order where id = o.id;
  return v_order;
end;
$function$;

-- ------------------------------------------------------------------ 3. pedido sem itens (R$ 0) não avança
create or replace function private.orders_bloquear_sem_itens()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if new.stage is distinct from old.stage
     and new.stage in ('aguardando_pagamento', 'pago', 'arte', 'prova', 'producao', 'pronto', 'entregue')
     and not coalesce(new.teste, false)
     and not exists (select 1 from public.order_items i where i.order_id = new.id) then
    raise exception 'Pedido sem itens (R$ 0,00) não pode avançar. Adicione o produto antes de mover o pedido.' using errcode = 'P0001';
  end if;
  return new;
end $$;
revoke all on function private.orders_bloquear_sem_itens() from public, anon, authenticated;

drop trigger if exists orders_bloquear_sem_itens on public.orders;
create trigger orders_bloquear_sem_itens before update of stage on public.orders
  for each row execute function private.orders_bloquear_sem_itens();

-- limpeza dos cards fantasmas atuais (novo, sem itens, sem orçamento, sem pagamento, com mais de 1 hora)
do $$
declare x record;
begin
  for x in
    select o.* from public.orders o
     where o.stage = 'novo' and o.excluido_em is null and o.paid_at is null and o.payment_status = 'pendente'
       and not coalesce(o.payment_manual, false) and not coalesce(o.teste, false)
       and o.created_at < now() - interval '1 hour'
       and not exists (select 1 from public.order_items i where i.order_id = o.id)
       and not exists (select 1 from public.orcamentos q where q.order_id = o.id)
  loop
    insert into public.pedidos_auditoria (order_id, numero, acao, motivo, por, pago, resumo)
    values (x.id, x.number, 'excluido', 'Card fantasma de R$ 0 (pedido manual sem itens), limpeza do Lote 1', null, false,
            jsonb_build_object('titulo', x.title, 'etapa', x.stage));
    update public.orders set excluido_em = now(), excluido_motivo = 'Card fantasma de R$ 0 (pedido manual sem itens), limpeza do Lote 1' where id = x.id;
    update public.followup_fila set status = 'cancelado' where order_id = x.id and status in ('pendente', 'reservado');
    update public.pedido_avisos set status = 'pulado' where order_id = x.id and status in ('pendente', 'reservado');
  end loop;
end $$;

-- ------------------------------------------------------------------ 4. estorno completo
create or replace function private.pedido_estorno_aplicar(p_order uuid, p_motivo text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare o public.orders%rowtype; v_taxa numeric; v_custo_pago boolean := false; v_motivo text;
begin
  select * into o from public.orders where id = p_order for update;
  if not found or o.payment_status <> 'estornado' then return jsonb_build_object('ok', false, 'motivo', 'nao_estornado'); end if;
  v_motivo := coalesce(nullif(btrim(coalesce(p_motivo, '')), ''), o.estornado_motivo, 'Pagamento estornado');

  -- sai do Kanban ativo (Perdido) e do faturamento; paid_at fica como histórico
  update public.orders set
    estornado_em = coalesce(estornado_em, now()),
    estornado_motivo = coalesce(estornado_motivo, v_motivo),
    payment_manual = false,
    reembolso_pendente = false,
    liquido_recebido = 0,
    motivo_perda = coalesce(motivo_perda, 'outro'),
    motivo_perda_obs = coalesce(nullif(btrim(coalesce(motivo_perda_obs, '')), ''), left('Estornado: ' || v_motivo, 500)),
    stage = 'perdido',
    cancelado_em = coalesce(cancelado_em, now()),
    cancelado_motivo = coalesce(cancelado_motivo, left('Estornado: ' || v_motivo, 500))
  where id = o.id;

  -- receita estornada (financeiro_sync_pedido) e taxa devolvida: o pedido fica com efeito zero no caixa
  perform private.financeiro_sync_pedido(o.id);
  select valor into v_taxa from public.financeiro_lancamentos where order_id = o.id and origem = 'taxa';
  if coalesce(v_taxa, 0) > 0 then
    insert into public.financeiro_lancamentos (tipo, categoria, descricao, valor, data, origem, order_id)
    values ('receita', 'Taxa devolvida no estorno', 'Pedido SG-' || o.number, v_taxa, (now() at time zone 'America/Sao_Paulo')::date, 'estorno_taxa', o.id)
    on conflict (order_id, origem) do nothing;
  end if;

  -- custo ao fornecedor ainda não pago deixa de ser conta a pagar; se já foi pago, avisa o dono
  update public.financeiro_custos set status = 'cancelado' where order_id = o.id and status = 'pendente';
  select exists (select 1 from public.financeiro_custos where order_id = o.id and status in ('pago', 'ja_pago')) into v_custo_pago;
  if v_custo_pago then
    perform public.alerta_criar('reembolso_pendente', 'alta', o.contact_id, o.conversation_id, o.id,
      'Pedido SG-' || o.number || ' estornado com custo do fornecedor já pago. Confira se dá para recuperar ou reaproveitar.', '{}'::jsonb,
      'estorno_custo_pago:' || o.id::text);
  end if;

  update public.orcamentos set status = 'cancelado' where order_id = o.id and status in ('rascunho', 'enviado', 'aceito');
  update public.pagamentos set link_ativo = false where order_id = o.id and link_ativo;
  update public.followup_fila set status = 'cancelado' where order_id = o.id and status in ('pendente', 'reservado');
  update public.pedido_avisos set status = 'pulado' where order_id = o.id and status in ('pendente', 'reservado');

  if not exists (select 1 from public.order_events where order_id = o.id and kind = 'payment' and message like 'Pagamento estornado%') then
    insert into public.order_events (order_id, kind, message)
    values (o.id, 'payment', 'Pagamento estornado: ' || v_motivo || '. Receita, taxa e custo a pagar zerados no financeiro. O evento de compra já enviado à Meta não é desfeito (a Meta não recebe estorno).');
    insert into public.pedidos_auditoria (order_id, numero, acao, motivo, por, pago, resumo)
    values (o.id, o.number, 'cancelado', left('Estornado: ' || v_motivo, 500), auth.uid(), true, jsonb_build_object('titulo', o.title, 'estorno', true));
  end if;
  return jsonb_build_object('ok', true, 'custo_ja_pago', v_custo_pago);
end $$;
revoke all on function private.pedido_estorno_aplicar(uuid, text) from public, anon, authenticated;

-- estorno que chega pelo Mercado Pago (ou por qualquer caminho) aplica a mesma limpeza
create or replace function private.orders_estorno_trigger()
returns trigger
language plpgsql
security definer
set search_path to ''
as $$
begin
  if new.payment_status = 'estornado' and old.payment_status is distinct from 'estornado' then
    perform private.pedido_estorno_aplicar(new.id, new.estornado_motivo);
  end if;
  return new;
end $$;
revoke all on function private.orders_estorno_trigger() from public, anon, authenticated;

drop trigger if exists orders_estorno_aplicar on public.orders;
create trigger orders_estorno_aplicar after update of payment_status on public.orders
  for each row execute function private.orders_estorno_trigger();

-- botão "Marcar como estornado" (só o dono)
create or replace function public.pedido_marcar_estornado(p_order uuid, p_motivo text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $$
declare o public.orders%rowtype; v_motivo text := nullif(btrim(coalesce(p_motivo, '')), '');
begin
  if not private.is_admin() then raise exception 'Só o dono pode marcar um estorno.' using errcode = '42501'; end if;
  if v_motivo is null or length(v_motivo) < 5 then raise exception 'Informe o motivo do estorno (mínimo de 5 letras).' using errcode = 'P0001'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if o.payment_status = 'estornado' then
    return private.pedido_estorno_aplicar(o.id, v_motivo) || jsonb_build_object('ja_estornado', true);
  end if;
  if o.payment_status <> 'aprovado' and not coalesce(o.payment_manual, false) and o.paid_at is null then
    raise exception 'Este pedido não tem pagamento confirmado para estornar.' using errcode = 'P0001';
  end if;
  update public.orders set estornado_motivo = v_motivo, payment_status = 'estornado' where id = o.id;
  -- o gatilho já aplicou; a chamada direta garante o retorno (é idempotente)
  return private.pedido_estorno_aplicar(o.id, v_motivo);
end $$;
revoke all on function public.pedido_marcar_estornado(uuid, text) from public, anon;
grant execute on function public.pedido_marcar_estornado(uuid, text) to authenticated, service_role;

-- correção retroativa: todo pedido já estornado (Igor #491)
do $$
declare x record;
begin
  for x in select id from public.orders where payment_status = 'estornado' loop
    perform private.pedido_estorno_aplicar(x.id, 'Estorno no Mercado Pago (correção retroativa do Lote 1)');
  end loop;
end $$;
