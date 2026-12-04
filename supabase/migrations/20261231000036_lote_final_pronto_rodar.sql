-- Lote Final (04/12/2026), complemento: "Pronto p/ Rodar" no painel das últimas 24 h e no resumo diário.
-- Mesma regra do Hub /pedidos (prontoParaRodar): pago, arte aprovada, sem nº do pedido no fornecedor, etapa pago/arte/prova/produção.
-- Só troca o corpo de duas funções (create or replace): aditiva e idempotente.
set lock_timeout = '3s';
set statement_timeout = '60s';

create or replace function public.painel_ultimas_24h()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_ate timestamptz := now(); v_de timestamptz := now() - interval '24 hours';
  b jsonb; v_links integer; v_bruto numeric; v_lim jsonb;
  v_pr integer; v_pr_parado integer; v_rodar integer; v_pe integer; v_pe_parado integer;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  b := private.painel_bloco(v_de, v_ate);
  select count(distinct p.order_id) into v_links from public.pagamentos p join public.orders o on o.id = p.order_id
   where p.criado_em >= v_de and p.criado_em < v_ate and coalesce(o.teste, false) = false and o.excluido_em is null;
  select coalesce(sum(f.total - f.cost), 0) into v_bruto
    from public.orders o join public.order_financials f on f.order_id = o.id
   where (o.payment_status = 'aprovado' or o.payment_manual) and coalesce(o.teste, false) = false
     and o.excluido_em is null and o.arquivado_em is null
     and coalesce(o.paid_at, o.created_at) >= v_de and coalesce(o.paid_at, o.created_at) < v_ate;
  v_lim := coalesce((select value -> 'stage_limit_hours' from public.app_settings where key = 'kanban'), '{}'::jsonb);
  select count(*) filter (where o.stage = 'pronto'),
         count(*) filter (where o.stage = 'pronto' and o.stage_entered_at < now() - make_interval(hours => coalesce((v_lim ->> 'pronto')::int, 48))),
         count(*) filter (where o.stage = 'pronto_envio'),
         count(*) filter (where o.stage = 'pronto_envio' and o.stage_entered_at < now() - make_interval(hours => coalesce((v_lim ->> 'pronto_envio')::int, 48)))
    into v_pr, v_pr_parado, v_pe, v_pe_parado
    from public.orders o where o.excluido_em is null and o.arquivado_em is null and coalesce(o.teste, false) = false;
  -- "Pronto para rodar" do Hub /pedidos (src/lib/pedidos-hub.ts, prontoParaRodar): pago, arte aprovada e sem nº do pedido no fornecedor
  select count(*) into v_rodar from public.orders o
   where (o.payment_status = 'aprovado' or o.payment_manual) and o.art_status = 'aprovada'
     and nullif(btrim(coalesce(o.supplier_order_no, '')), '') is null and o.cancelado_em is null
     and o.stage in ('pago', 'arte', 'prova', 'producao')
     and o.excluido_em is null and o.arquivado_em is null and coalesce(o.teste, false) = false;
  return jsonb_build_object(
    'de', v_de, 'ate', v_ate,
    'leads', coalesce((b ->> 'leads')::int, 0),
    'links', coalesce(v_links, 0),
    'pedidos_criados', coalesce((b ->> 'pedidos_criados')::int, 0),
    'pagos', coalesce((b ->> 'pedidos_pagos')::int, 0),
    'conversao_pct', case when coalesce((b ->> 'leads')::int, 0) > 0 then round(100.0 * (b ->> 'pedidos_pagos')::numeric / (b ->> 'leads')::numeric, 1) end,
    'conversao_links_pct', case when coalesce(v_links, 0) > 0 then round(100.0 * (b ->> 'pedidos_pagos')::numeric / v_links, 1) end,
    'receita', round(coalesce((b ->> 'faturamento')::numeric, 0), 2),
    'lucro_bruto', round(coalesce(v_bruto, 0), 2),
    'lucro_liquido', round(coalesce((b ->> 'lucro_liquido')::numeric, 0), 2),
    'pronto_rodar', v_rodar,
    'pronto_retirada', v_pr, 'pronto_retirada_parados', v_pr_parado,
    'pronto_envio', v_pe, 'pronto_envio_parados', v_pe_parado);
end;
$function$;
revoke all on function public.painel_ultimas_24h() from public, anon;
grant execute on function public.painel_ultimas_24h() to authenticated, service_role;

create or replace function private.resumo_diario_texto(f jsonb, p_capi text)
returns text
language sql
stable
set search_path to ''
as $function$
  select 'Resumo do dia (últimas 24 h)' || E'\n'
    || 'Leads: ' || (f ->> 'leads') || ' · Links enviados: ' || (f ->> 'links') || ' · Pagos: ' || (f ->> 'pagos')
    || ' · Conversão: ' || coalesce(replace(f ->> 'conversao_pct', '.', ',') || '%', '—') || E'\n'
    || 'Receita: ' || private.brl_milhar((f ->> 'receita')::numeric) || ' · Lucro bruto estimado: '
    || private.brl_milhar((f ->> 'lucro_bruto')::numeric) || E'\n'
    || 'Pronto p/ Rodar: ' || coalesce(f ->> 'pronto_rodar', '0') || ' · Pronto p/ Retirada: ' || (f ->> 'pronto_retirada') || ' (' || (f ->> 'pronto_retirada_parados') || ' parado(s) além do limite)'
    || ' · Pronto p/ Envio: ' || (f ->> 'pronto_envio') || ' (' || (f ->> 'pronto_envio_parados') || ' parado(s) além do limite)'
    || coalesce(E'\n\n' || p_capi, '');
$function$;
