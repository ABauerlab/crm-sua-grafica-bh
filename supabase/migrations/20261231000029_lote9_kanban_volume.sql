-- Lote 9 (dezembro): Kanban para alto volume.
-- Carga server-side por etapa/funil, com busca (SG-0000, cliente, telefone, produto/SKU e nº do pedido no fornecedor),
-- ordenação (maior valor, mais tempo parado, mais recente) e paginação ("Carregar mais") nas colunas finais.
-- As duas funções são SECURITY INVOKER: o RLS de orders/contacts/conversations/order_items/orcamentos continua valendo
-- (só quem é staff enxerga). Nenhuma regra de negócio muda: travas de lucro, follow-up, Pix direto e Hub seguem iguais.
-- Aditiva e idempotente.
set lock_timeout = '3s';

-- Colunas finais (Entregue, Recompra, Perdido) carregam por página, ordenadas por data; os índices cobrem os pedidos visíveis.
create index if not exists orders_kanban_etapa_criado_idx
  on public.orders (stage, created_at desc)
  where excluido_em is null and arquivado_em is null;
create index if not exists orders_kanban_etapa_entrada_idx
  on public.orders (stage, stage_entered_at)
  where excluido_em is null and arquivado_em is null;

-- Filtro de busca do Kanban: mesmo critério do Hub de Pedidos (casaBusca em src/lib/pedidos-hub.ts).
create or replace function private.kanban_casa_busca(o public.orders, p_busca text)
returns boolean
language sql
stable
set search_path = public
as $$
  with t as (
    select lower(btrim(coalesce(p_busca, ''))) as q,
           regexp_replace(coalesce(p_busca, ''), '\D', '', 'g') as d
  ), p as (
    select q, d, '%' || replace(replace(replace(q, '\', '\\'), '%', '\%'), '_', '\_') || '%' as l from t
  )
  select p.q = ''
      or lower('sg-' || case when o.number < 10000 then lpad(o.number::text, 4, '0') else o.number::text end) like p.l
      or (p.d <> '' and length(p.d) < 7 and o.number::text = p.d)
      or lower(coalesce(o.title, '')) like p.l
      or lower(coalesce(o.supplier_order_no, '')) like p.l
      or exists (select 1 from public.contacts c where c.id = o.contact_id
                   and (lower(coalesce(c.name, '')) like p.l or (length(p.d) >= 4 and coalesce(c.wa_id, '') like '%' || p.d || '%')))
      or exists (select 1 from public.order_items i where i.order_id = o.id
                   and (lower(coalesce(i.code, '')) like p.l or lower(coalesce(i.description, '')) like p.l))
  from p
$$;
revoke all on function private.kanban_casa_busca(public.orders, text) from public, anon;
-- authenticated precisa executar (é chamada pelas funções SECURITY INVOKER abaixo; o schema private não é exposto no PostgREST).
grant execute on function private.kanban_casa_busca(public.orders, text) to authenticated;

-- Canal do pedido: E-commerce (site legado e checkout novo) ou WhatsApp. Mesma regra de pedidoEcommerce (src/lib/orders.ts).
create or replace function private.kanban_ecommerce(o public.orders)
returns boolean
language sql
immutable
as $$
  select coalesce(o.origin_label in ('ecommerce', 'site'), false) or coalesce(o.canal in ('ecommerce', 'site'), false)
$$;
revoke all on function private.kanban_ecommerce(public.orders) from public, anon;
-- authenticated precisa executar (é chamada pelas funções SECURITY INVOKER abaixo; o schema private não é exposto no PostgREST).
grant execute on function private.kanban_ecommerce(public.orders) to authenticated;

-- Cards do Kanban, já com cliente, conversa (janela), itens (SKU), status do orçamento e financeiro (order_financials).
-- p_etapas null = todas; p_canal 'todos' | 'whatsapp' | 'ecommerce'; p_ordem 'recente' | 'valor' | 'parado'.
-- Pedido sem item (R$ 0) nunca aparece no Kanban.
create or replace function public.kanban_pedidos(
  p_etapas text[] default null,
  p_canal text default 'todos',
  p_busca text default null,
  p_desde timestamptz default null,
  p_ordem text default 'recente',
  p_limite int default 500,
  p_offset int default 0
)
returns setof jsonb
language sql
stable
security invoker
set search_path = public
as $$
  select to_jsonb(o)
         || jsonb_build_object(
              'nf_faltantes', public.nf_faltantes(o),
              'contact', (select jsonb_build_object('id', c.id, 'name', c.name, 'wa_id', c.wa_id) from public.contacts c where c.id = o.contact_id),
              'conversation', (select jsonb_build_object('id', v.id, 'ai_handled', v.ai_handled, 'unread_count', v.unread_count,
                                                         'last_inbound_at', v.last_inbound_at, 'ad_window_until', v.ad_window_until)
                                 from public.conversations v where v.id = o.conversation_id),
              'items', coalesce((select jsonb_agg(jsonb_build_object('description', i.description, 'qty', i.qty, 'code', i.code) order by i.created_at)
                                   from public.order_items i where i.order_id = o.id), '[]'::jsonb),
              'orcamento_status', (select q.status from public.orcamentos q where q.order_id = o.id order by q.criado_em desc limit 1),
              'fin', to_jsonb(f)
            )
  from public.orders o
  join public.order_financials f on f.order_id = o.id
  where o.excluido_em is null
    and o.arquivado_em is null
    and (p_etapas is null or o.stage = any (p_etapas))
    and exists (select 1 from public.order_items i where i.order_id = o.id)
    and (coalesce(p_canal, 'todos') = 'todos'
         or (p_canal = 'ecommerce' and private.kanban_ecommerce(o))
         or (p_canal = 'whatsapp' and not private.kanban_ecommerce(o)))
    and (p_desde is null or o.created_at >= p_desde)
    and private.kanban_casa_busca(o, p_busca)
  order by o.urgente desc,
           case when p_ordem = 'valor' then f.total end desc nulls last,
           case when p_ordem = 'parado' then o.stage_entered_at end asc,
           o.created_at desc
  limit least(greatest(coalesce(p_limite, 500), 1), 2000)
  offset greatest(coalesce(p_offset, 0), 0)
$$;
revoke all on function public.kanban_pedidos(text[], text, text, timestamptz, text, int, int) from public, anon;
grant execute on function public.kanban_pedidos(text[], text, text, timestamptz, text, int, int) to authenticated;

-- Resumo por etapa e canal (contagem e soma em R$, pagos, faturamento e lucro) sem baixar os cards:
-- cabeçalho das colunas finais ("20 de 134"), contagem das abas de origem e KPIs do topo.
create or replace function public.kanban_resumo(
  p_busca text default null,
  p_desde timestamptz default null
)
returns table (stage text, ecommerce boolean, qtd bigint, total numeric, pagos_qtd bigint, pagos_total numeric, pagos_lucro numeric)
language sql
stable
security invoker
set search_path = public
as $$
  select o.stage::text,
         private.kanban_ecommerce(o),
         count(*),
         coalesce(sum(f.total), 0),
         count(*) filter (where o.payment_status = 'aprovado' or o.payment_manual),
         coalesce(sum(f.total) filter (where o.payment_status = 'aprovado' or o.payment_manual), 0),
         coalesce(sum(f.net_profit) filter (where o.payment_status = 'aprovado' or o.payment_manual), 0)
  from public.orders o
  join public.order_financials f on f.order_id = o.id
  where o.excluido_em is null
    and o.arquivado_em is null
    and exists (select 1 from public.order_items i where i.order_id = o.id)
    and (p_desde is null or o.created_at >= p_desde)
    and private.kanban_casa_busca(o, p_busca)
  group by 1, 2
$$;
revoke all on function public.kanban_resumo(text, timestamptz) from public, anon;
grant execute on function public.kanban_resumo(text, timestamptz) to authenticated;
