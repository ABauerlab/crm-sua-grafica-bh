-- Painel (/painel): filtros de período completos (hoje, ontem, este mês, mês passado, 7/30/90 dias,
-- personalizado e mês específico), todos com corte em America/Sao_Paulo, calculado no front e enviado
-- como timestamptz (instante absoluto), para não depender do fuso do navegador do atendente.
--
-- Antes: o Dashboard buscava até 2000 orders e 2000 contacts no cliente e agregava tudo em JavaScript
-- com Date nativo (fuso do navegador). Agora os números financeiros e os KPIs principais vêm de RPCs
-- enxutas que agregam no banco (fonte de verdade: order_financials), excluindo pedidos e contatos de
-- teste e pedidos excluídos/arquivados, do mesmo jeito que ad_performance e painel_comercial já fazem.
-- Pedidos parados e o pipeline em aberto continuam vindo de useOrders() no cliente (volume pequeno,
-- não é KPI financeiro). Aditiva e idempotente.

-- Bloco de agregação de um período (não exposta via REST: schema private). Reaproveitada duas vezes
-- por painel_resumo (período atual + período anterior de mesmo tamanho) para não duplicar a lógica.
create or replace function private.painel_bloco(p_from timestamptz, p_to timestamptz)
returns jsonb
language sql
stable
security definer
set search_path = ''
as $$
  with pagos as (
    select o.id, o.origin_ad_id, f.total, f.net_profit
    from public.orders o
    join public.order_financials f on f.order_id = o.id
    where (o.payment_status = 'aprovado' or o.payment_manual)
      and coalesce(o.teste, false) = false
      and o.excluido_em is null
      and o.arquivado_em is null
      and coalesce(o.paid_at, o.created_at) >= p_from
      and coalesce(o.paid_at, o.created_at) < p_to
  ),
  criados as (
    select o.id, o.origin_ad_id
    from public.orders o
    where coalesce(o.teste, false) = false
      and o.excluido_em is null
      and o.arquivado_em is null
      and o.created_at >= p_from
      and o.created_at < p_to
  ),
  leads as (
    select c.id, (c.first_referral ->> 'source_id' is not null) as de_anuncio
    from public.contacts c
    where coalesce(c.is_teste, false) = false
      and c.created_at >= p_from
      and c.created_at < p_to
  )
  select jsonb_build_object(
    'de', p_from,
    'ate', p_to,
    'faturamento', coalesce((select sum(total) from pagos), 0),
    'lucro_liquido', coalesce((select sum(net_profit) from pagos), 0),
    'pedidos_pagos', (select count(*) from pagos),
    'pedidos_criados', (select count(*) from criados),
    'leads', (select count(*) from leads),
    'ticket_medio', round(coalesce((select sum(total) from pagos), 0) / nullif((select count(*) from pagos), 0), 2),
    'margem_pct', round(coalesce((select sum(net_profit) from pagos), 0) / nullif((select sum(total) from pagos), 0) * 100, 1),
    'conversao_pct', round((select count(*) from pagos)::numeric / nullif((select count(*) from criados), 0) * 100, 1),
    'anuncio', jsonb_build_object(
      'leads', (select count(*) from leads where de_anuncio),
      'pedidos_criados', (select count(*) from criados where origin_ad_id is not null),
      'pedidos_pagos', (select count(*) from pagos where origin_ad_id is not null),
      'faturamento', coalesce((select sum(total) from pagos where origin_ad_id is not null), 0),
      'lucro_liquido', coalesce((select sum(net_profit) from pagos where origin_ad_id is not null), 0),
      'conversao_pct', round((select count(*) from pagos where origin_ad_id is not null)::numeric / nullif((select count(*) from criados where origin_ad_id is not null), 0) * 100, 1)
    ),
    'organico', jsonb_build_object(
      'leads', (select count(*) from leads where not de_anuncio),
      'pedidos_criados', (select count(*) from criados where origin_ad_id is null),
      'pedidos_pagos', (select count(*) from pagos where origin_ad_id is null),
      'faturamento', coalesce((select sum(total) from pagos where origin_ad_id is null), 0),
      'lucro_liquido', coalesce((select sum(net_profit) from pagos where origin_ad_id is null), 0),
      'conversao_pct', round((select count(*) from pagos where origin_ad_id is null)::numeric / nullif((select count(*) from criados where origin_ad_id is null), 0) * 100, 1)
    )
  )
$$;
revoke all on function private.painel_bloco(timestamptz, timestamptz) from public, anon, authenticated;

-- KPIs do período filtrado + período anterior de mesmo tamanho (comparativo automático), em uma só ida ao banco.
create or replace function public.painel_resumo(p_from timestamptz, p_to timestamptz)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_dur interval;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'Período inválido.' using errcode = '22023'; end if;
  v_dur := p_to - p_from;
  return jsonb_build_object(
    'atual', private.painel_bloco(p_from, p_to),
    'anterior', private.painel_bloco(p_from - v_dur, p_from)
  );
end;
$$;
revoke all on function public.painel_resumo(timestamptz, timestamptz) from public, anon;
grant execute on function public.painel_resumo(timestamptz, timestamptz) to authenticated;

-- Série diária (faturamento e lucro líquido de pedidos pagos) do período, com o dia calculado em
-- America/Sao_Paulo. O front agrupa em semanas quando o período passa de 45 dias.
create or replace function public.painel_serie_diaria(p_from timestamptz, p_to timestamptz)
returns table (dia date, faturamento numeric, lucro_liquido numeric)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'Período inválido.' using errcode = '22023'; end if;
  return query
    with dias as (
      select generate_series(
        date_trunc('day', p_from at time zone 'America/Sao_Paulo'),
        date_trunc('day', (p_to - interval '1 millisecond') at time zone 'America/Sao_Paulo'),
        interval '1 day'
      )::date as dia
    ),
    pagos as (
      select date_trunc('day', coalesce(o.paid_at, o.created_at) at time zone 'America/Sao_Paulo')::date as dia,
             f.total as total, f.net_profit as net_profit
      from public.orders o
      join public.order_financials f on f.order_id = o.id
      where (o.payment_status = 'aprovado' or o.payment_manual)
        and coalesce(o.teste, false) = false
        and o.excluido_em is null
        and o.arquivado_em is null
        and coalesce(o.paid_at, o.created_at) >= p_from
        and coalesce(o.paid_at, o.created_at) < p_to
    )
    select dd.dia, coalesce(sum(pg.total), 0), coalesce(sum(pg.net_profit), 0)
    from dias dd
    left join pagos pg on pg.dia = dd.dia
    group by dd.dia
    order by dd.dia;
end;
$$;
revoke all on function public.painel_serie_diaria(timestamptz, timestamptz) from public, anon;
grant execute on function public.painel_serie_diaria(timestamptz, timestamptz) to authenticated;

-- Faturamento por origem (anúncio por nome, ou "Orgânico") no período, para o gráfico "De onde vem o faturamento".
create or replace function public.painel_origem(p_from timestamptz, p_to timestamptz)
returns table (origin_label text, faturamento numeric, pedidos_pagos bigint)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_from is null or p_to is null or p_to <= p_from then raise exception 'Período inválido.' using errcode = '22023'; end if;
  return query
    select o.origin_label,
           coalesce(sum(f.total), 0) as faturamento,
           count(*)::bigint as pedidos_pagos
    from public.orders o
    join public.order_financials f on f.order_id = o.id
    where (o.payment_status = 'aprovado' or o.payment_manual)
      and coalesce(o.teste, false) = false
      and o.excluido_em is null
      and o.arquivado_em is null
      and coalesce(o.paid_at, o.created_at) >= p_from
      and coalesce(o.paid_at, o.created_at) < p_to
    group by o.origin_label
    order by faturamento desc
    limit 8;
end;
$$;
revoke all on function public.painel_origem(timestamptz, timestamptz) from public, anon;
grant execute on function public.painel_origem(timestamptz, timestamptz) to authenticated;
