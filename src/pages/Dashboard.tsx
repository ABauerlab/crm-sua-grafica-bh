import { BarChart3, FlaskConical } from 'lucide-react'
import { lazy, Suspense, useMemo, useState, type ReactNode } from 'react'
import { Bar, BarChart, CartesianGrid, Legend, Line, LineChart, ResponsiveContainer, Tooltip, XAxis, YAxis } from 'recharts'
import { Link } from 'react-router-dom'
import { Button } from '@/components/ui/button'
import { EmptyState } from '@/components/ui/empty-state'
import { Skeleton } from '@/components/ui/skeleton'
import { Switch } from '@/components/ui/switch'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { buildDemo } from '@/features/dashboard/demo'
import { PeriodoFiltro } from '@/features/dashboard/PeriodoFiltro'
import { ResultadoDoMes } from '@/features/dashboard/ResultadoDoMes'
import { useAdTotals } from '@/hooks/campaigns'
import { usePainelOrigem, usePainelResumo, usePainelSerieDiaria, usePainelUltimas24h, type PainelBloco, type PainelBlocoCanal, type PainelOrigem, type PainelResumo as PainelResumoData, type PainelSerieDia } from '@/hooks/painel'
import { usePeriodFilter } from '@/hooks/period'
import { useSetting } from '@/hooks/settings'
import { goalState, metrics as adMetrics } from '@/lib/campaigns'
import { useOrders, useSettings } from '@/hooks/orders'
import { useContacts } from '@/hooks/queries'
import { BRAND, SERIES } from '@/lib/brand'
import { formatBRL, formatBRLCompact, formatNumber, formatPct } from '@/lib/money'
import { DEFAULT_KANBAN, isStalled, ORDER_STAGES, stageInfo, type OrderCard } from '@/lib/orders'
import { periodDays, type Period } from '@/lib/period'
import type { Contact } from '@/lib/types'
import { cn } from '@/lib/utils'

const DAY = 86_400_000
const isPaid = (o: OrderCard) => o.payment_status === 'aprovado' || o.payment_manual
const paidTime = (o: OrderCard) => new Date(o.paid_at ?? o.created_at).getTime()

// ---------------------------------------------------------------------------------------------------
// Modo demonstração: a mesma agregação que as RPCs fazem no banco, mas em JavaScript sobre dados
// fictícios (nada é gravado). Mantém o painel inteiro — inclusive o período filtrado — funcionando
// sem depender do Supabase, para apresentações comerciais.
function demoCanal(pagos: OrderCard[], criados: OrderCard[], leads: Contact[], deAnuncio: (o: OrderCard) => boolean, leadDeAnuncio: (c: Contact) => boolean): PainelBlocoCanal {
  const p = pagos.filter(deAnuncio)
  const c = criados.filter(deAnuncio)
  const l = leads.filter(leadDeAnuncio)
  const faturamento = p.reduce((n, o) => n + o.fin.total, 0)
  const lucro_liquido = p.reduce((n, o) => n + o.fin.net_profit, 0)
  return { leads: l.length, pedidos_criados: c.length, pedidos_pagos: p.length, faturamento, lucro_liquido, conversao_pct: c.length ? (p.length / c.length) * 100 : null }
}
function demoBloco(orders: OrderCard[], contacts: Contact[], from: number, to: number): PainelBloco {
  const pagos = orders.filter((o) => isPaid(o) && paidTime(o) >= from && paidTime(o) < to)
  const criados = orders.filter((o) => new Date(o.created_at).getTime() >= from && new Date(o.created_at).getTime() < to)
  const leads = contacts.filter((c) => new Date(c.created_at).getTime() >= from && new Date(c.created_at).getTime() < to)
  const faturamento = pagos.reduce((n, o) => n + o.fin.total, 0)
  const lucro_liquido = pagos.reduce((n, o) => n + o.fin.net_profit, 0)
  return {
    de: new Date(from).toISOString(),
    ate: new Date(to).toISOString(),
    faturamento,
    lucro_liquido,
    pedidos_pagos: pagos.length,
    pedidos_criados: criados.length,
    leads: leads.length,
    ticket_medio: pagos.length ? faturamento / pagos.length : null,
    margem_pct: faturamento ? (lucro_liquido / faturamento) * 100 : null,
    conversao_pct: criados.length ? (pagos.length / criados.length) * 100 : null,
    anuncio: demoCanal(pagos, criados, leads, (o) => !!o.origin_ad_id, (c) => !!c.first_referral?.source_id),
    organico: demoCanal(pagos, criados, leads, (o) => !o.origin_ad_id, (c) => !c.first_referral?.source_id),
  }
}
function demoResumo(orders: OrderCard[], contacts: Contact[], period: Period): PainelResumoData {
  const dur = period.to.getTime() - period.from.getTime()
  return {
    atual: demoBloco(orders, contacts, period.from.getTime(), period.to.getTime()),
    anterior: demoBloco(orders, contacts, period.from.getTime() - dur, period.from.getTime()),
  }
}
function demoSerie(orders: OrderCard[], from: number, to: number): PainelSerieDia[] {
  const out: PainelSerieDia[] = []
  const start = Math.floor(from / DAY) * DAY
  const end = Math.ceil(to / DAY) * DAY
  for (let t = start; t < end; t += DAY) {
    const pagos = orders.filter((o) => isPaid(o) && paidTime(o) >= t && paidTime(o) < t + DAY)
    out.push({ dia: new Date(t).toISOString().slice(0, 10), faturamento: pagos.reduce((n, o) => n + o.fin.total, 0), lucro_liquido: pagos.reduce((n, o) => n + o.fin.net_profit, 0) })
  }
  return out
}
function demoOrigem(orders: OrderCard[], from: number, to: number): PainelOrigem[] {
  const pagos = orders.filter((o) => isPaid(o) && paidTime(o) >= from && paidTime(o) < to)
  const map = new Map<string | null, PainelOrigem>()
  for (const o of pagos) {
    const k = o.origin_label ?? null
    const cur = map.get(k) ?? { origin_label: k, faturamento: 0, pedidos_pagos: 0 }
    cur.faturamento += o.fin.total
    cur.pedidos_pagos += 1
    map.set(k, cur)
  }
  return [...map.values()].sort((a, b) => b.faturamento - a.faturamento).slice(0, 8)
}

// ---------------------------------------------------------------------------------------------------
function Delta({ now, before, invert = false }: { now: number; before: number | null; invert?: boolean }) {
  if (!before) return <span className="text-xs text-muted-foreground">sem período anterior</span>
  const pct = ((now - before) / before) * 100
  if (Math.round(pct) === 0) return <span className="text-xs text-muted-foreground">sem variação vs período anterior</span>
  const good = invert ? pct <= 0 : pct >= 0
  return (
    <span className={cn('text-xs font-semibold tabular', good ? 'text-brand-green' : 'text-brand-red')}>
      {pct >= 0 ? '▲' : '▼'} {formatPct(Math.abs(pct), 0)} <span className="font-normal text-muted-foreground">vs período anterior</span>
    </span>
  )
}

function Tile({ label, value, children }: { label: string; value: string; children?: ReactNode }) {
  return (
    <div className="min-w-0 rounded-md border bg-card p-3 sm:p-4">
      <p className="truncate text-[11px] font-medium uppercase tracking-[0.12em] text-muted-foreground">{label}</p>
      <p className="mt-1 whitespace-nowrap text-[clamp(1rem,4.7vw,1.5rem)] font-black leading-tight tabular sm:text-3xl">{value}</p>
      <div className="mt-2 min-h-4">{children}</div>
    </div>
  )
}

/** Funil das últimas 24 h no topo do Painel (Lote Final): o mesmo número do resumo diário das 08h30. */
function Ultimas24h({ enabled }: { enabled: boolean }) {
  const q = usePainelUltimas24h(enabled)
  if (!enabled || q.isError) return null
  const d = q.data
  const parados = (n: number) => (n > 0 ? <span className="text-xs font-semibold text-brand-red">{formatNumber(n)} parado(s) além do limite</span> : <span className="text-xs text-muted-foreground">nenhum parado</span>)
  return (
    <section className="rounded-md border bg-card p-4" aria-label="Últimas 24 horas">
      <div className="mb-3">
        <h2 className="text-base font-black">Últimas 24 h</h2>
        <p className="text-xs text-muted-foreground">Funil do dia e pedidos prontos esperando. Atualiza a cada 5 minutos.</p>
      </div>
      {!d ? (
        <div className="grid grid-cols-2 gap-3 md:grid-cols-4">{[0, 1, 2, 3].map((i) => <Skeleton key={i} className="h-20" />)}</div>
      ) : (
        <div className="grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-5">
          <Tile label="Leads" value={formatNumber(d.leads)} />
          <Tile label="Links enviados" value={formatNumber(d.links)} />
          <Tile label="Pagos" value={formatNumber(d.pagos)} />
          <Tile label="Conversão" value={d.conversao_pct === null ? '—' : formatPct(d.conversao_pct, 1)} />
          <Tile label="Receita" value={formatBRL(d.receita)} />
          <Tile label="Lucro bruto est." value={formatBRL(d.lucro_bruto)} />
          <Tile label="Pronto p/ Rodar" value={formatNumber(d.pronto_rodar ?? 0)}><span className="text-xs text-muted-foreground">pago, arte aprovada, sem nº do fornecedor</span></Tile>
          <Tile label="Pronto p/ Retirada" value={formatNumber(d.pronto_retirada)}>{parados(d.pronto_retirada_parados)}</Tile>
          <Tile label="Pronto p/ Envio" value={formatNumber(d.pronto_envio)}>{parados(d.pronto_envio_parados)}</Tile>
        </div>
      )}
    </section>
  )
}

function ChartCard({ title, subtitle, table, children }: { title: string; subtitle?: string; table: { head: string[]; rows: (string | number)[][] }; children: ReactNode }) {
  const [asTable, setAsTable] = useState(false)
  return (
    <section className="rounded-md border bg-card p-4">
      <div className="mb-3 flex items-start justify-between gap-3">
        <div>
          <h2 className="text-base font-black">{title}</h2>
          {subtitle && <p className="text-xs text-muted-foreground">{subtitle}</p>}
        </div>
        <button onClick={() => setAsTable((v) => !v)} className="min-h-11 text-xs font-semibold text-link underline md:min-h-0" aria-pressed={asTable}>
          {asTable ? 'Ver gráfico' : 'Ver como tabela'}
        </button>
      </div>
      {asTable ? (
        <div className="max-h-72 overflow-auto">
          <table className="w-full text-sm">
            <thead>
              <tr className="border-b text-left text-xs uppercase tracking-wide text-muted-foreground">
                {table.head.map((h) => <th key={h} className="py-1.5 pr-3 font-medium">{h}</th>)}
              </tr>
            </thead>
            <tbody>
              {table.rows.map((r, i) => (
                <tr key={i} className="border-b last:border-0">
                  {r.map((c, j) => <td key={j} className="py-1.5 pr-3 tabular">{c}</td>)}
                </tr>
              ))}
            </tbody>
          </table>
        </div>
      ) : (
        children
      )}
    </section>
  )
}

/** Bloco Anúncio Meta x Direto/Orgânico: leads, pedidos pagos, faturamento, lucro líquido e conversão. */
function CanalComparativo({ titulo, c }: { titulo: string; c: PainelBlocoCanal }) {
  return (
    <div className="min-w-0 rounded-md border p-3">
      <p className="text-xs font-bold uppercase tracking-wide text-muted-foreground">{titulo}</p>
      <dl className="mt-2 grid grid-cols-2 gap-2 text-sm">
        <div><dt className="text-[11px] text-muted-foreground">Leads</dt><dd className="font-bold tabular">{formatNumber(c.leads)}</dd></div>
        <div><dt className="text-[11px] text-muted-foreground">Pedidos pagos</dt><dd className="font-bold tabular">{formatNumber(c.pedidos_pagos)}</dd></div>
        <div><dt className="text-[11px] text-muted-foreground">Faturamento</dt><dd className="font-bold tabular">{formatBRL(c.faturamento)}</dd></div>
        <div><dt className="text-[11px] text-muted-foreground">Lucro líquido</dt><dd className="font-bold tabular">{formatBRL(c.lucro_liquido)}</dd></div>
        <div className="col-span-2"><dt className="text-[11px] text-muted-foreground">Conversão</dt><dd className="font-bold tabular">{c.conversao_pct === null ? '—' : formatPct(c.conversao_pct, 1)}</dd></div>
      </dl>
    </div>
  )
}

const axis = { fontSize: 12, fill: 'hsl(var(--muted-foreground))' }
const tooltipStyle = { border: '1px solid hsl(var(--border))', borderRadius: 10, boxShadow: 'none', fontSize: 12, color: 'hsl(var(--foreground))', background: 'hsl(var(--elevated))' }
const diaLabel = (iso: string) => `${iso.slice(8, 10)}/${iso.slice(5, 7)}`

/** Pipeline: Cotando, Arte s/ Pagamento e Aguardando Pagamento (valor total em negociação agora, não é filtrado pelo período). */
const PIPELINE_STAGES = ['cotando', 'arte_sem_pagamento', 'aguardando_pagamento'] as const

const AgentPanel = lazy(() => import('@/features/agent/AgentPanel'))

function VisaoGeral() {
  const { period, raw, setPeriod } = usePeriodFilter()
  const { data: realOrders, isLoading: ordersLoading } = useOrders()
  const { data: realContacts } = useContacts()
  const { data: settings } = useSettings()
  const [demo, setDemo] = useState(false)
  const demoData = useMemo(() => (demo ? buildDemo() : null), [demo])
  const kanban = settings?.kanban ?? DEFAULT_KANBAN

  const resumoQ = usePainelResumo(period, !demo)
  const serieQ = usePainelSerieDiaria(period, !demo)
  const origemQ = usePainelOrigem(period, !demo)
  const adReal = useAdTotals(period, !demo)
  const { data: goalsData } = useSetting('campaign_goals')
  const goals = goalsData ?? { max_cost_per_conversation: 6, max_cost_per_sale: 60, min_roas: 4 }

  const resumo = useMemo<PainelResumoData | undefined>(
    () => (demo && demoData ? demoResumo(demoData.orders, demoData.contacts, period) : resumoQ.data),
    [demo, demoData, period, resumoQ.data],
  )
  const serie = useMemo<PainelSerieDia[]>(
    () => (demo && demoData ? demoSerie(demoData.orders, period.from.getTime(), period.to.getTime()) : serieQ.data ?? []),
    [demo, demoData, period, serieQ.data],
  )
  const origem = useMemo<PainelOrigem[]>(
    () => (demo && demoData ? demoOrigem(demoData.orders, period.from.getTime(), period.to.getTime()) : origemQ.data ?? []),
    [demo, demoData, period, origemQ.data],
  )

  const weekly = periodDays(period) > 45
  const serieChart = useMemo(() => {
    if (!weekly) return serie.map((d) => ({ label: diaLabel(d.dia), Faturamento: d.faturamento, Lucro: d.lucro_liquido }))
    const out: { label: string; Faturamento: number; Lucro: number }[] = []
    for (let i = 0; i < serie.length; i += 7) {
      const chunk = serie.slice(i, i + 7)
      out.push({ label: diaLabel(chunk[0].dia), Faturamento: chunk.reduce((n, d) => n + d.faturamento, 0), Lucro: chunk.reduce((n, d) => n + d.lucro_liquido, 0) })
    }
    return out
  }, [serie, weekly])

  const origemChart = useMemo(
    () => origem.map((o) => ({ origem: o.origin_label ? `Anúncio: ${o.origin_label}` : 'Orgânico', Faturamento: Math.round(o.faturamento) })),
    [origem],
  )

  // Pedidos parados e pipeline em aberto: estado atual do kanban (não filtrado pelo período), volume pequeno.
  const orders = useMemo(() => (demo && demoData ? demoData.orders : realOrders ?? []), [demo, demoData, realOrders])
  const contacts = useMemo(() => (demo && demoData ? demoData.contacts : realContacts ?? []), [demo, demoData, realContacts])
  const stalled = useMemo(
    () => ORDER_STAGES.map((s) => ({ etapa: s.label, Parados: orders.filter((o) => o.stage === s.value && isStalled(o, kanban)).length })).filter((x) => x.Parados > 0),
    [orders, kanban],
  )
  const pipeline = useMemo(() => {
    const rows = PIPELINE_STAGES.map((stage) => {
      const list = orders.filter((o) => o.stage === stage)
      return { stage, label: stageInfo(stage).label, pedidos: list.length, valor: list.reduce((n, o) => n + o.fin.total, 0) }
    })
    return { rows, total_pedidos: rows.reduce((n, r) => n + r.pedidos, 0), total_valor: rows.reduce((n, r) => n + r.valor, 0) }
  }, [orders])
  const consent = useMemo(
    () => ({
      aceita: contacts.filter((c) => c.marketing_consent === 'opted_in').length,
      parar: contacts.filter((c) => c.marketing_consent === 'opted_out').length,
      semRegistro: contacts.filter((c) => c.marketing_consent === 'none').length,
    }),
    [contacts],
  )

  // Campanhas: dados reais do banco ou, no modo demonstração, números de exemplo coerentes com o resumo do período.
  const ads = useMemo(() => {
    if (demo && resumo) {
      const spend = Math.round(resumo.atual.faturamento * 0.14)
      const convs = Math.round(resumo.atual.pedidos_criados * 1.4)
      return adMetrics({ spend, conversations: convs, quotes: Math.round(convs * 0.5), paid_orders: resumo.atual.pedidos_pagos, revenue: resumo.atual.faturamento, net_profit: resumo.atual.lucro_liquido })
    }
    return adReal.data ?? null
  }, [demo, resumo, adReal.data])
  const showAds = !!ads && (ads.spend > 0 || ads.conversations > 0)

  const isLoading = !demo && (ordersLoading || resumoQ.isLoading)
  const noData = !demo && !ordersLoading && (realOrders ?? []).length === 0
  const r = resumo?.atual
  const prev = resumo?.anterior

  return (
    <div className="h-full overflow-y-auto">
      <header className="flex flex-wrap items-center justify-between gap-3 border-b px-4 py-3">
        <div>
          <h1 className="text-xl font-black">Painel</h1>
          <p className="text-xs text-muted-foreground">{demo ? 'Dados de exemplo para apresentação. Nada é gravado.' : 'Resumo do negócio em tempo real.'}</p>
        </div>
        <div className="flex flex-wrap items-center gap-3">
          <label className="flex min-h-11 cursor-pointer items-center gap-2 text-sm font-medium md:min-h-0">
            <FlaskConical className="h-4 w-4" aria-hidden />
            Modo demonstração
            <Switch checked={demo} onCheckedChange={setDemo} aria-label="Modo demonstração" />
          </label>
          <PeriodoFiltro period={period} raw={raw} onChange={setPeriod} />
        </div>
      </header>

      {isLoading ? (
        <div className="grid gap-4 p-4 sm:grid-cols-2 lg:grid-cols-3">{[0, 1, 2, 3, 4, 5].map((i) => <Skeleton key={i} className="h-28" />)}</div>
      ) : noData ? (
        <EmptyState
          icon={BarChart3}
          title="O painel começa quando entrar o primeiro pedido"
          action={
            <div className="flex gap-2">
              <Button asChild><Link to="/kanban">Criar pedido</Link></Button>
              <Button variant="outline" onClick={() => setDemo(true)}>Ver com dados de exemplo</Button>
            </div>
          }
        >
          Faturamento, lucro, funil e origem dos clientes aparecem aqui assim que os pedidos forem criados e pagos.
        </EmptyState>
      ) : r && prev ? (
        <div className="space-y-4 p-4">
          <Ultimas24h enabled={!demo} />
          <div className="grid grid-cols-2 gap-3 xl:grid-cols-3 2xl:grid-cols-6">
            <Tile label="Faturamento" value={formatBRL(r.faturamento)}><Delta now={r.faturamento} before={prev.faturamento} /></Tile>
            <Tile label="Lucro líquido real" value={formatBRL(r.lucro_liquido)}><Delta now={r.lucro_liquido} before={prev.lucro_liquido} /></Tile>
            <Tile label="Margem líquida" value={r.margem_pct === null ? '—' : formatPct(r.margem_pct, 1)}><Delta now={r.margem_pct ?? 0} before={prev.margem_pct} /></Tile>
            <Tile label="Pedidos pagos" value={formatNumber(r.pedidos_pagos)}><Delta now={r.pedidos_pagos} before={prev.pedidos_pagos} /></Tile>
            <Tile label="Ticket médio" value={r.ticket_medio === null ? '—' : formatBRL(r.ticket_medio)}><Delta now={r.ticket_medio ?? 0} before={prev.ticket_medio} /></Tile>
            <Tile label="Taxa de conversão" value={r.conversao_pct === null ? '—' : formatPct(r.conversao_pct, 1)}>
              <Delta now={r.conversao_pct ?? 0} before={prev.conversao_pct} />
            </Tile>
          </div>

          <ResultadoDoMes />

          {showAds && ads && (
            <section aria-label="Campanhas" className="rounded-md border bg-card p-4">
              <div className="mb-3 flex items-baseline justify-between gap-2">
                <h2 className="text-base font-black">Campanhas no período</h2>
                <Link to="/campanhas" className="text-sm font-semibold text-link underline">Ver detalhes</Link>
              </div>
              <div className="grid grid-cols-2 gap-3 md:grid-cols-5">
                {[
                  { l: 'Investimento', v: formatBRL(ads.spend), st: 'none' as const },
                  { l: 'Custo por conversa', v: ads.cpc === null ? '—' : formatBRL(ads.cpc), st: goalState('cost', ads.cpc, goals.max_cost_per_conversation) },
                  { l: 'Custo por venda', v: ads.cps === null ? '—' : formatBRL(ads.cps), st: goalState('cost', ads.cps, goals.max_cost_per_sale) },
                  { l: 'ROAS', v: ads.roas === null ? '—' : `${ads.roas.toFixed(1).replace('.', ',')}x`, st: goalState('roas', ads.roas, goals.min_roas) },
                  { l: 'Lucro após anúncio', v: formatBRL(ads.profitAfterAds), st: (ads.profitAfterAds >= 0 ? 'good' : 'bad') as 'good' | 'bad' },
                ].map((t) => (
                  <div key={t.l} className={cn('min-w-0 border-l-4 pl-3', t.st === 'good' ? 'border-brand-green' : t.st === 'bad' ? 'border-brand-red' : 'border-brand-cyan')}>
                    <p className="truncate text-[11px] font-medium uppercase tracking-[0.12em] text-muted-foreground">{t.l}</p>
                    <p className="whitespace-nowrap text-[clamp(1rem,4.7vw,1.25rem)] font-black tabular">{t.v}</p>
                  </div>
                ))}
              </div>
            </section>
          )}

          <section aria-label="Anúncio Meta x Direto/Orgânico" className="rounded-md border bg-card p-4">
            <h2 className="text-base font-black">Anúncio Meta x Direto/Orgânico</h2>
            <p className="text-xs text-muted-foreground">Leads, pedidos pagos, faturamento, lucro líquido e conversão no período filtrado</p>
            <div className="mt-3 grid gap-3 sm:grid-cols-2">
              <CanalComparativo titulo="Anúncio Meta" c={r.anuncio} />
              <CanalComparativo titulo="Direto / Orgânico" c={r.organico} />
            </div>
          </section>

          <div className="grid gap-4 xl:grid-cols-2">
            <ChartCard
              title="Faturamento e lucro líquido"
              subtitle={weekly ? 'Por semana, pedidos pagos' : 'Por dia, pedidos pagos'}
              table={{ head: ['Data', 'Faturamento', 'Lucro'], rows: serieChart.map((d) => [d.label, formatBRL(d.Faturamento), formatBRL(d.Lucro)]) }}
            >
              <div role="img" aria-label="Gráfico de linhas com faturamento e lucro líquido no período" className="h-64">
                <ResponsiveContainer width="100%" height="100%">
                  <LineChart data={serieChart} margin={{ top: 8, right: 12, left: 0, bottom: 0 }}>
                    <CartesianGrid stroke="hsl(var(--border))" vertical={false} />
                    <XAxis dataKey="label" tick={axis} tickLine={false} axisLine={{ stroke: 'hsl(var(--input))' }} minTickGap={24} />
                    <YAxis tick={axis} tickLine={false} axisLine={false} tickFormatter={formatBRLCompact} width={76} />
                    <Tooltip contentStyle={tooltipStyle} formatter={(v) => formatBRL(Number(v))} />
                    <Legend iconType="plainline" wrapperStyle={{ fontSize: 12 }} />
                    <Line type="monotone" dataKey="Faturamento" stroke={SERIES[0]} strokeWidth={2} dot={false} activeDot={{ r: 4, stroke: '#fff', strokeWidth: 2 }} />
                    <Line type="monotone" dataKey="Lucro" name="Lucro líquido" stroke={SERIES[1]} strokeWidth={2} dot={false} activeDot={{ r: 4, stroke: '#fff', strokeWidth: 2 }} />
                  </LineChart>
                </ResponsiveContainer>
              </div>
            </ChartCard>

            <ChartCard title="Funil de pedidos" subtitle="Quantos pedidos estão em cada etapa agora" table={{ head: ['Etapa', 'Pedidos'], rows: ORDER_STAGES.map((s) => [s.label, orders.filter((o) => o.stage === s.value).length]) }}>
              <div role="img" aria-label="Gráfico de barras com a quantidade de pedidos por etapa" className="h-64">
                <ResponsiveContainer width="100%" height="100%">
                  <BarChart data={ORDER_STAGES.map((s) => ({ etapa: s.label, Pedidos: orders.filter((o) => o.stage === s.value).length }))} layout="vertical" margin={{ top: 0, right: 32, left: 0, bottom: 0 }}>
                    <CartesianGrid stroke="hsl(var(--border))" horizontal={false} />
                    <XAxis type="number" tick={axis} tickLine={false} axisLine={false} allowDecimals={false} />
                    <YAxis type="category" dataKey="etapa" tick={axis} tickLine={false} axisLine={false} width={150} />
                    <Tooltip contentStyle={tooltipStyle} cursor={{ fill: 'hsl(var(--secondary))' }} />
                    <Bar dataKey="Pedidos" fill={SERIES[0]} radius={[0, 4, 4, 0]} barSize={14} label={{ position: 'right', fontSize: 12, fill: 'hsl(var(--foreground))' }} />
                  </BarChart>
                </ResponsiveContainer>
              </div>
            </ChartCard>

            <ChartCard title="De onde vem o faturamento" subtitle="Pedidos pagos por origem, no período filtrado" table={{ head: ['Origem', 'Faturamento'], rows: origemChart.map((o) => [o.origem, formatBRL(o.Faturamento)]) }}>
              {origemChart.length === 0 ? (
                <p className="py-10 text-center text-sm text-muted-foreground">Sem pedidos pagos no período.</p>
              ) : (
                <div role="img" aria-label="Gráfico de barras com faturamento por origem" className="h-64">
                  <ResponsiveContainer width="100%" height="100%">
                    <BarChart data={origemChart} layout="vertical" margin={{ top: 0, right: 64, left: 0, bottom: 0 }}>
                      <CartesianGrid stroke="hsl(var(--border))" horizontal={false} />
                      <XAxis type="number" tick={axis} tickLine={false} axisLine={false} tickFormatter={formatBRLCompact} />
                      <YAxis type="category" dataKey="origem" tick={axis} tickLine={false} axisLine={false} width={170} />
                      <Tooltip contentStyle={tooltipStyle} cursor={{ fill: 'hsl(var(--secondary))' }} formatter={(v) => formatBRL(Number(v))} />
                      <Bar dataKey="Faturamento" fill={SERIES[1]} radius={[0, 4, 4, 0]} barSize={14} label={{ position: 'right', fontSize: 12, fill: 'hsl(var(--foreground))', formatter: (v: unknown) => formatBRLCompact(Number(v)) }} />
                    </BarChart>
                  </ResponsiveContainer>
                </div>
              )}
            </ChartCard>

            <ChartCard title="Pipeline em aberto" subtitle="Cotando, arte sem pagamento e aguardando pagamento, agora" table={{ head: ['Etapa', 'Pedidos', 'Valor'], rows: pipeline.rows.map((p) => [p.label, p.pedidos, formatBRL(p.valor)]) }}>
              <div className="space-y-2">
                {pipeline.rows.map((p) => (
                  <div key={p.stage} className="flex items-center justify-between rounded-md border px-3 py-2 text-sm">
                    <span className="font-semibold">{p.label}</span>
                    <span className="tabular text-muted-foreground">{p.pedidos} pedido(s)</span>
                    <span className="font-bold tabular">{formatBRL(p.valor)}</span>
                  </div>
                ))}
                <div className="flex items-center justify-between rounded-md bg-secondary px-3 py-2 text-sm font-black">
                  <span>Total em negociação</span>
                  <span className="tabular">{pipeline.total_pedidos} pedido(s)</span>
                  <span className="tabular">{formatBRL(pipeline.total_valor)}</span>
                </div>
              </div>
            </ChartCard>
          </div>

          <div className="grid gap-4 lg:grid-cols-2">
            <section className="rounded-md border bg-card p-4">
              <h2 className="text-base font-black">Pedidos parados</h2>
              <p className="text-xs text-muted-foreground">Acima do tempo limite de cada etapa (ajuste em Configurações)</p>
              {stalled.length === 0 ? (
                <p className="mt-4 text-sm text-brand-green font-semibold">Nenhum pedido parado. Tudo andando.</p>
              ) : (
                <ul className="mt-3 space-y-2">
                  {stalled.map((s) => (
                    <li key={s.etapa} className="flex items-center justify-between rounded-md border border-l-4 border-l-brand-red px-3 py-2 text-sm">
                      <span className="font-semibold">{s.etapa}</span>
                      <span className="tabular">{s.Parados} pedido(s)</span>
                    </li>
                  ))}
                </ul>
              )}
            </section>

            <section className="rounded-md border bg-card p-4">
              <h2 className="text-base font-black">Base de contatos e promoções</h2>
              <p className="text-xs text-muted-foreground">Consentimento para receber promoções no WhatsApp</p>
              <div className="mt-3 grid grid-cols-3 gap-3 text-center">
                <div><p className="text-2xl font-black tabular text-brand-green">{formatNumber(consent.aceita)}</p><p className="text-xs text-muted-foreground">aceitam promoções</p></div>
                <div><p className="text-2xl font-black tabular">{formatNumber(consent.semRegistro)}</p><p className="text-xs text-muted-foreground">sem registro</p></div>
                <div><p className="text-2xl font-black tabular text-brand-red">{formatNumber(consent.parar)}</p><p className="text-xs text-muted-foreground">pediram para parar</p></div>
              </div>
              <div className="mt-4 flex h-3 overflow-hidden rounded-sm" role="img" aria-label="Proporção de contatos por consentimento">
                {[
                  [consent.aceita, BRAND.green],
                  [consent.semRegistro, BRAND.gray],
                  [consent.parar, BRAND.red],
                ].map(([n, c], i) => (
                  <span key={i} style={{ width: `${(Number(n) / Math.max(1, contacts.length)) * 100}%`, background: String(c) }} className={i ? 'ml-0.5' : ''} />
                ))}
              </div>
            </section>
          </div>
        </div>
      ) : (
        <div className="grid gap-4 p-4 sm:grid-cols-2 lg:grid-cols-3">{[0, 1, 2, 3, 4, 5].map((i) => <Skeleton key={i} className="h-28" />)}</div>
      )}
    </div>
  )
}

export default function Dashboard() {
  return (
    <Tabs defaultValue="geral" className="flex h-full min-h-0 flex-col">
      <TabsList>
        <TabsTrigger value="geral">Visão geral</TabsTrigger>
        <TabsTrigger value="agente">Agente</TabsTrigger>
      </TabsList>
      <TabsContent value="geral" className="min-h-0 flex-1 overflow-auto"><VisaoGeral /></TabsContent>
      <TabsContent value="agente" className="min-h-0 flex-1 overflow-auto"><Suspense fallback={<Skeleton className="m-4 h-40" />}><AgentPanel /></Suspense></TabsContent>
    </Tabs>
  )
}
