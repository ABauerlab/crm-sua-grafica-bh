import { renovarLinkPagar } from '@/lib/linkPagar'
import {
  DndContext,
  DragOverlay,
  KeyboardSensor,
  MouseSensor,
  TouchSensor,
  useDroppable,
  useSensor,
  useSensors,
  type DragEndEvent,
  type DragStartEvent,
} from '@dnd-kit/core'
import { Archive, Eye, Filter, Plus, Save, Search, Trash2 } from 'lucide-react'
import { lazy, Suspense, useEffect, useMemo, useState } from 'react'
import { useSearchParams } from 'react-router-dom'
import { Button } from '@/components/ui/button'
import { ErrorState } from '@/components/ui/empty-state'
import { Input } from '@/components/ui/input'
import { Modal } from '@/components/ui/sheet'
import { Select } from '@/components/ui/select'
import { Skeleton } from '@/components/ui/skeleton'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { MetodoPagamentoField, type MetodoEscolhido } from '@/features/orders/MetodoPagamentoField'
import { OrderCardView, type CardActions } from '@/features/orders/OrderCardView'
import { PerdidosColumn } from '@/features/orders/PerdidosColumn'
import { PerderPedido } from '@/features/orders/PerderPedido'
import { AvisoCliente } from '@/features/orders/AvisoCliente'
import { ReativarClientes } from '@/features/orders/ReativarClientes'
import { countStalled, desdeDoPeriodo, EMPTY_FILTERS, PRESET_VIEWS, temFiltroLocal, useEtapasOcultas, useFilteredOrders, usePreferenciaUsuario, useSavedViews, type OrderFilters } from '@/features/orders/useOrderFilters'
import { PrimeiroItem, type NovoItem } from '@/features/orders/PrimeiroItem'
import { PedidoRapidoCampos, RAPIDO_VAZIO, rapidoValido, type PedidoRapidoInput } from '@/features/orders/PedidoRapido'
import { CLIENTE_VAZIO, useAddOrderEvent, useCreateOrder, type ClienteManual, useMoveOrder, useOrdersEncerrados, useSettings } from '@/hooks/orders'
import { pedidoNumero } from '@/lib/pedidos-hub'
import { useKanbanPedidos, useKanbanResumo } from '@/hooks/kanban'
import { useAuth } from '@/auth/AuthProvider'
import { contagemCanais, ETAPAS_ABERTAS, ETAPAS_FINAIS, etapasDoFunil, FUNIS, funilMostraPerdidos, kpisDoResumo, ORDENS, ordenarPedidos, PAGINA_FINAL, resumoPorEtapa, type Funil, type Ordem } from '@/lib/kanban'
import { useConfirmarManual } from '@/hooks/payments'
import { useContacts } from '@/hooks/queries'
import { contactLabel } from '@/lib/format'
import { ORIGENS, origemObrigatoria } from '@/lib/origem'
import { formatBRL, formatPct } from '@/lib/money'
import { DEFAULT_KANBAN, isStalled, metodoValido, ORDER_STAGES, pedidoEcommerce, pedidoWhatsApp, TICKET_GRANDE, type OrderCard, type OrderStage } from '@/lib/orders'
import { cn } from '@/lib/utils'

const OrderDrawer = lazy(() => import('@/features/orders/OrderDrawer'))
const PAGE = 50

type OrigemPedidos = 'todos' | 'whatsapp' | 'ecommerce'
const ABAS_ORIGEM: { value: OrigemPedidos; label: string }[] = [
  { value: 'todos', label: 'Todos os Pedidos' },
  { value: 'whatsapp', label: 'WhatsApp (Laura)' },
  { value: 'ecommerce', label: 'E-commerce / Site' },
]

function Column({
  stage,
  orders,
  actions,
  settings,
  onHide,
  servidor,
  onCarregarMais,
  carregando = false,
}: {
  stage: (typeof ORDER_STAGES)[number]
  orders: OrderCard[]
  actions: CardActions
  settings: typeof DEFAULT_KANBAN
  onHide: () => void
  /** Coluna final paginada no servidor: total real da etapa (contagem e R$), inclusive o que não foi carregado. */
  servidor?: { qtd: number; total: number }
  onCarregarMais?: () => void
  carregando?: boolean
}) {
  const { setNodeRef, isOver } = useDroppable({ id: stage.value })
  const [limit, setLimit] = useState(PAGE)
  const total = servidor ? servidor.total : orders.reduce((n, o) => n + o.fin.total, 0)
  const faltam = servidor ? Math.max(0, servidor.qtd - orders.length) : 0
  return (
    <section
      ref={setNodeRef}
      id={`col-${stage.value}`}
      aria-label={stage.label}
      className={cn('flex min-w-[16rem] max-w-[20rem] flex-1 shrink-0 flex-col rounded-md border bg-secondary/50', isOver && 'border-primary bg-accent')}
    >
      <div className={cn('h-1 rounded-t-md', stage.bar)} />
      <header className="px-3 py-2">
        <div className="flex items-center justify-between gap-2">
          <h2 className="text-sm font-black uppercase tracking-wide">{stage.label}</h2>
          <div className="flex items-center gap-1">
            <span className="rounded-sm bg-background px-1.5 py-0.5 text-xs font-bold tabular" title={servidor ? `${orders.length} carregado(s) de ${servidor.qtd}` : undefined}>
              {servidor && servidor.qtd > orders.length ? `${orders.length} de ${servidor.qtd}` : orders.length}
            </span>
            <button type="button" onClick={onHide} aria-label={`Ocultar a coluna ${stage.label} (só no seu navegador)`} title="Ocultar esta etapa (só no seu navegador)" className="flex h-10 w-10 items-center justify-center rounded-md md:h-7 md:w-7 text-muted-foreground hover:bg-background">
              <Eye className="h-3.5 w-3.5" />
            </button>
          </div>
        </div>
        <p className="text-xs text-muted-foreground tabular" title="Soma dos pedidos da etapa">{formatBRL(total)}</p>
      </header>
      <div className="flex min-h-24 flex-1 flex-col gap-2 overflow-y-auto px-2 pb-2">
        {orders.slice(0, limit).map((o) => (
          <OrderCardView key={o.id} order={o} settings={settings} actions={actions} stalled={isStalled(o, settings)} />
        ))}
        {orders.length > limit && (
          <Button variant="ghost" size="sm" onClick={() => setLimit((l) => l + PAGE)}>
            Mostrar mais {Math.min(PAGE, orders.length - limit)}
          </Button>
        )}
        {onCarregarMais && faltam > 0 && (
          <Button variant="outline" size="sm" onClick={onCarregarMais} disabled={carregando}>
            {carregando ? 'Carregando…' : `Carregar mais ${Math.min(PAGINA_FINAL, faltam)}`}
          </Button>
        )}
        {orders.length === 0 && <p className="px-1 py-6 text-center text-xs text-muted-foreground">Nenhum pedido nesta etapa</p>}
      </div>
    </section>
  )
}

function Kpi({ label, value, hint }: { label: string; value: string; hint?: string }) {
  return (
    <div className="min-w-0 border-l-4 border-brand-cyan pl-3">
      <p className="text-[11px] font-medium uppercase tracking-[0.12em] text-muted-foreground">{label}</p>
      <p className="truncate text-xl font-black leading-tight tabular">{value}</p>
      {hint && <p className="truncate text-xs text-muted-foreground">{hint}</p>}
    </div>
  )
}

export default function Kanban() {
  const toast = useToast()
  const [params, setParams] = useSearchParams()
  const { session, profile } = useAuth()
  const dono = profile?.role === 'admin'
  const { data: appSettings } = useSettings()
  const settings = appSettings?.kanban ?? DEFAULT_KANBAN
  const move = useMoveOrder()
  const [aviso, setAviso] = useState<OrderCard | null>(null)
  const addEvent = useAddOrderEvent()
  const create = useCreateOrder()
  const confirmarManual = useConfirmarManual()
  const [payMetodo, setPayMetodo] = useState<MetodoEscolhido>({ metodo: '', parcelas: 1 })
  const { data: contacts } = useContacts()
  const saved = useSavedViews()

  const [filters, setFilters] = useState<OrderFilters>({ ...EMPTY_FILTERS, q: params.get('q') ?? '' })
  const [origemPedidos, setOrigemPedidos] = useState<OrigemPedidos>('todos')
  // Lote 9: visão do quadro (Comercial / Produção / Todos) e ordenação, salvas por usuário
  const [funil, setFunil] = usePreferenciaUsuario<Funil>('funil', session?.user.id, 'todos', ['comercial', 'producao', 'todos'])
  const [ordem, setOrdem] = usePreferenciaUsuario<Ordem>('ordem', session?.user.id, 'recente', ['recente', 'valor', 'parado'])
  const [buscaServidor, setBuscaServidor] = useState(filters.q)
  useEffect(() => {
    const t = window.setTimeout(() => setBuscaServidor(filters.q), 300)
    return () => window.clearTimeout(t)
  }, [filters.q])
  const desde = useMemo(() => desdeDoPeriodo(filters.period), [filters.period])
  const [limiteFinal, setLimiteFinal] = useState<Record<string, number>>({})
  // volta para a 1ª página quando a consulta muda
  useEffect(() => setLimiteFinal({}), [buscaServidor, desde, ordem, origemPedidos, funil])
  const [showFilters, setShowFilters] = useState(false)
  const [activeId, setActiveId] = useState<string | null>(null)
  const [mobileStage, setMobileStage] = useState<OrderStage>('novo')
  const [mobileLimite, setMobileLimite] = useState(PAGE)
  useEffect(() => setMobileLimite(PAGE), [mobileStage])
  const [payConfirm, setPayConfirm] = useState<{ order: OrderCard; then?: OrderStage } | null>(null)
  useEffect(() => {
    if (payConfirm) setPayMetodo({ metodo: metodoValido(payConfirm.order.payment_method) ? payConfirm.order.payment_method! : '', parcelas: payConfirm.order.parcelas ?? 1 })
  }, [payConfirm])
  const [note, setNote] = useState<{ order: OrderCard; text: string } | null>(null)
  const [perda, setPerda] = useState<OrderCard | null>(null)
  const [newOrder, setNewOrder] = useState<{ contactId: string; title: string; metodo: string; parcelas: number; cliente: ClienteManual; origem: string; origemDetalhe: string; item: NovoItem | null; rapido: PedidoRapidoInput | null } | null>(null)
  const precisaOrigem = origemObrigatoria((contacts ?? []).find((x) => x.id === newOrder?.contactId) ?? null)
  const [viewName, setViewName] = useState('')
  const openId = params.get('pedido')

  const { toggle: toggleEtapa, reexibirTodas: reexibirEtapas, ocultas: etapasOcultas } = useEtapasOcultas()
  const etapasFunil = etapasDoFunil(funil)
  const etapasVisiveis = useMemo(() => ORDER_STAGES.filter((s) => etapasFunil.includes(s.value) && !etapasOcultas.has(s.value)), [etapasFunil, etapasOcultas])
  const visiveis = etapasVisiveis.map((s) => s.value)
  const perdidosOculto = etapasOcultas.has('perdidos') || !funilMostraPerdidos(funil)

  // Carga server-side: etapas em andamento inteiras; colunas finais (Entregue, Recompra, Perdido) por página.
  const base = { canal: origemPedidos, busca: buscaServidor, desde, ordem }
  const abertas = useKanbanPedidos({ ...base, etapas: visiveis.filter((s) => ETAPAS_ABERTAS.includes(s)), limite: 2000 })
  const lim = (s: OrderStage) => limiteFinal[s] ?? PAGINA_FINAL
  const entregue = useKanbanPedidos({ ...base, etapas: ['entregue'], limite: lim('entregue') }, visiveis.includes('entregue'))
  const recompra = useKanbanPedidos({ ...base, etapas: ['recompra'], limite: lim('recompra') }, visiveis.includes('recompra'))
  const perdidoQ = useKanbanPedidos({ ...base, etapas: ['perdido'], limite: lim('perdido') }, visiveis.includes('perdido'))
  const finais = { entregue, recompra, perdido: perdidoQ } as Record<string, typeof entregue>
  const resumo = useKanbanResumo(buscaServidor, desde)
  const consultas = [abertas, entregue, recompra, perdidoQ]
  const error = consultas.find((q) => q.error)?.error ?? resumo.error
  const isLoading = abertas.isLoading && !abertas.data
  const refetch = () => { consultas.forEach((q) => q.refetch()); resumo.refetch() }
  const orders = useMemo(
    () => {
      // sem duplicata: depois de mover um card, ele pode estar por um instante em duas consultas até o refetch
      const vistos = new Map<string, OrderCard>()
      for (const o of [...(abertas.data ?? []), ...(visiveis.includes('entregue') ? entregue.data ?? [] : []), ...(visiveis.includes('recompra') ? recompra.data ?? [] : []), ...(visiveis.includes('perdido') ? perdidoQ.data ?? [] : [])]) {
        if (!vistos.has(o.id)) vistos.set(o.id, o)
      }
      return [...vistos.values()]
    },
    [abertas.data, entregue.data, recompra.data, perdidoQ.data, visiveis.join()],
  )
  const carregarMais = (s: OrderStage) => setLimiteFinal((m) => ({ ...m, [s]: (m[s] ?? PAGINA_FINAL) + PAGINA_FINAL }))
  const servidorPorEtapa = useMemo(() => resumoPorEtapa(resumo.data ?? [], origemPedidos), [resumo.data, origemPedidos])
  const contagemOrigem = useMemo(() => contagemCanais(resumo.data ?? [], etapasFunil), [resumo.data, etapasFunil])
  const pedidosPorOrigem = useMemo(() => {
    const lista = (orders ?? []).filter((o) => o.items.length > 0 || o.fin.total > 0)
    if (origemPedidos === 'ecommerce') return lista.filter(pedidoEcommerce)
    if (origemPedidos === 'whatsapp') return lista.filter(pedidoWhatsApp)
    return lista
  }, [orders, origemPedidos])
  const filtered = useFilteredOrders(pedidosPorOrigem, filters)
  useEffect(() => {
    if (!etapasVisiveis.some((e) => e.value === mobileStage) && etapasVisiveis[0]) setMobileStage(etapasVisiveis[0].value)
  }, [etapasVisiveis, mobileStage])
  const byStage = useMemo(() => {
    const map = new Map<OrderStage, OrderCard[]>(ORDER_STAGES.map((s) => [s.value, []]))
    for (const o of filtered) map.get(o.stage)?.push(o)
    // urgentes na frente (só ordena a fila, não muda prazo), depois a ordenação escolhida
    for (const [k, lista] of map) map.set(k, ordenarPedidos(lista, ordem))
    return map
  }, [filtered, ordem])

  const origins = useMemo(() => [...new Set((orders ?? []).map((o) => o.origin_label).filter((v): v is string => !!v && v !== 'ecommerce' && v !== 'site'))].sort(), [orders])
  // KPIs: no servidor (todas as etapas do funil, inclusive o histórico não carregado); com filtro só da tela, contam os cards carregados.
  const filtroLocal = temFiltroLocal(filters)
  const paidLocal = filtered.filter((o) => o.payment_status === 'aprovado' || o.payment_manual)
  const kServ = kpisDoResumo(resumo.data ?? [], origemPedidos, etapasFunil)
  const k = filtroLocal || !resumo.data
    ? { pedidos: filtered.length, pagos: paidLocal.length, faturamento: paidLocal.reduce((n, o) => n + o.fin.total, 0), lucro: paidLocal.reduce((n, o) => n + o.fin.net_profit, 0) }
    : kServ
  const revenue = k.faturamento
  const profit = k.lucro
  const stalledCount = countStalled(filtered, settings)

  const sensors = useSensors(
    useSensor(MouseSensor, { activationConstraint: { distance: 6 } }),
    useSensor(TouchSensor, { activationConstraint: { delay: 200, tolerance: 6 } }),
    useSensor(KeyboardSensor),
  )

  function doMove(order: OrderCard, to: OrderStage) {
    if (order.stage === to) return
    // Perdido exige motivo: abre a pergunta em vez de mover direto
    if (to === 'perdido') return setPerda(order)
    move.mutate(
      { order, to },
      {
        onSuccess: () => { if (to === 'pronto' || to === 'pronto_envio') setAviso(order) },
        onError: (e) => {
          // Bloqueio por falta de pagamento: oferece confirmar manualmente
          if (to === 'pago' && order.payment_status !== 'aprovado') setPayConfirm({ order, then: to })
          else toast('error', e.message)
        },
      },
    )
  }

  const actions: CardActions = {
    open: (o) => setParams((p) => { p.set('pedido', o.id); return p }, { replace: true }),
    openArte: (o) => setParams((p) => { p.set('pedido', o.id); p.set('aba', 'arte'); return p }, { replace: true }),
    move: doMove,
    markPaid: (o) => setPayConfirm({ order: o }),
    addNote: (o) => setNote({ order: o, text: '' }),
    copyPaymentLink: async (o) => {
      try {
        const link = await renovarLinkPagar(o.id)
        await navigator.clipboard.writeText(link)
        toast('ok', 'Link de pagamento copiado.')
      } catch (e) {
        toast('error', e instanceof Error ? e.message : 'Este pedido ainda não tem link de pagamento.')
      }
    },
  }

  function onDragStart(e: DragStartEvent) {
    setActiveId(String(e.active.id))
  }
  function onDragEnd(e: DragEndEvent) {
    setActiveId(null)
    const order = orders?.find((o) => o.id === e.active.id)
    const to = e.over?.id as OrderStage | undefined
    if (order && to && to !== order.stage) doMove(order, to)
  }

  async function confirmPaid() {
    if (!payConfirm) return
    if (!payMetodo.metodo) return toast('error', 'Escolha o método de pagamento.')
    const { order, then } = payConfirm
    try {
      await confirmarManual.mutateAsync({ orderId: order.id, metodo: payMetodo.metodo, parcelas: payMetodo.parcelas })
    } catch (e) {
      return toast('error', (e as Error).message)
    }
    setPayConfirm(null)
    toast('ok', 'Pagamento confirmado manualmente.')
    if (then) move.mutate({ order: { ...order, payment_status: 'aprovado', payment_manual: true }, to: then }, { onError: (e) => toast('error', e.message) })
  }

  const active = orders?.find((o) => o.id === activeId)
  // Lote 3: resumo (KPIs) recolhido no celular e lista de pedidos cancelados/arquivados em modo leitura
  const [resumoAberto, setResumoAberto] = useState(false)
  const [verEncerrados, setVerEncerrados] = useState(false)
  const encerrados = useOrdersEncerrados(verEncerrados)
  const encerradosFiltrados = useMemo(() => {
    const q = filters.q.trim().toLowerCase()
    return (encerrados.data ?? []).filter((o) => !q || [pedidoNumero(o), String(o.number), o.contact.name ?? '', o.contact.wa_id, o.title ?? ''].some((x) => x.toLowerCase().includes(q))).slice(0, 100)
  }, [encerrados.data, filters.q])
  const set = <K extends keyof OrderFilters>(k: K, v: OrderFilters[K]) => setFilters((f) => ({ ...f, [k]: v }))
  const hasFilters = JSON.stringify(filters) !== JSON.stringify(EMPTY_FILTERS)

  return (
    <div className="flex h-full flex-col">
      <PerderPedido order={perda} onClose={() => setPerda(null)} />
      <AvisoCliente order={aviso} titulo="Avisar o cliente que o pedido está pronto?" onClose={() => setAviso(null)} />
      <header className="max-h-[38dvh] space-y-3 overflow-y-auto border-b px-4 py-3 md:max-h-none md:overflow-visible">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <h1 className="text-xl font-black">Pedidos</h1>
          <div className="flex w-full items-center gap-2 overflow-x-auto [scrollbar-width:none] sm:w-auto sm:flex-wrap [&>*]:shrink-0">
            <Button variant="outline" size="sm" className="md:hidden" onClick={() => setResumoAberto((v) => !v)} aria-expanded={resumoAberto}>
              Resumo
            </Button>
            <ReativarClientes />
            {etapasOcultas.size > 0 && (
              <Button
                variant="outline"
                size="sm"
                onClick={reexibirEtapas}
                title={`Reexibir: ${[...etapasOcultas].map((v) => (v === 'perdidos' ? 'Perdidos' : ORDER_STAGES.find((s) => s.value === v)?.label ?? v)).join(', ')}`}
              >
                <Eye className="h-4 w-4" /> Etapas ocultas ({etapasOcultas.size})
              </Button>
            )}
            <Button variant="outline" size="sm" onClick={() => setShowFilters((v) => !v)} aria-expanded={showFilters}>
              <Filter className="h-4 w-4" /> Filtros{hasFilters ? ' (ativos)' : ''}
            </Button>
            <Button size="sm" onClick={() => setNewOrder({ contactId: '', title: '', metodo: '', parcelas: 1, cliente: CLIENTE_VAZIO, origem: '', origemDetalhe: '', item: null, rapido: RAPIDO_VAZIO })}>
              <Plus className="h-4 w-4" /> Novo pedido
            </Button>
          </div>
        </div>

        <div data-kpis className={cn('-mx-4 gap-4 overflow-x-auto px-4 pb-1 [scrollbar-width:none] md:mx-0 md:grid md:grid-cols-5 md:gap-x-4 md:gap-y-3 md:px-0 [&>*]:shrink-0 [&>*]:basis-40 md:[&>*]:basis-auto', resumoAberto ? 'flex' : 'hidden')}>
          <Kpi label="Faturamento" value={formatBRL(revenue)} hint={`${k.pagos} pedido(s) pago(s)`} />
          <Kpi label="Lucro líquido" value={formatBRL(profit)} hint={revenue > 0 ? `${formatPct((profit / revenue) * 100)} de margem` : undefined} />
          <Kpi label="Ticket médio" value={formatBRL(k.pagos ? revenue / k.pagos : 0)} />
          <Kpi label="Conversão" value={formatPct(k.pedidos ? (k.pagos / k.pedidos) * 100 : 0, 1)} hint={`${k.pagos} de ${k.pedidos} pedidos${filtroLocal ? ' carregados' : ''}`} />
          <Kpi label="Parados" value={String(stalledCount)} hint="acima do limite da etapa" />
        </div>

        <div className="flex flex-col gap-2 md:flex-row md:items-center">
          <div role="group" aria-label="Visão do quadro" className="grid shrink-0 grid-cols-3 gap-1 rounded-md border bg-card p-1">
            {FUNIS.map((f) => (
              <button
                key={f.value}
                type="button"
                onClick={() => setFunil(f.value)}
                aria-pressed={funil === f.value}
                title={f.dica}
                className={cn('min-h-10 rounded-md px-3 text-sm font-bold md:min-h-9', funil === f.value ? 'bg-ink text-white' : 'text-muted-foreground hover:bg-secondary hover:text-foreground')}
              >
                {f.label}
              </button>
            ))}
          </div>
          <div className="relative min-w-0 flex-1">
            <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted-foreground" aria-hidden />
            <Input
              aria-label="Buscar pedido"
              placeholder="Buscar SG-0000, cliente, telefone, produto, SKU ou nº do fornecedor"
              className="pl-9"
              value={filters.q}
              onChange={(e) => set('q', e.target.value)}
            />
          </div>
          <Select aria-label="Ordenar cards" className={cn('md:block md:w-48', !showFilters && 'hidden')} value={ordem} onChange={(e) => setOrdem(e.target.value as Ordem)}>
            {ORDENS.map((o) => <option key={o.value} value={o.value}>Ordenar: {o.label}</option>)}
          </Select>
        </div>

        <nav aria-label="Origem dos pedidos" className={cn('gap-1.5 overflow-x-auto rounded-md border bg-card p-1.5 md:flex', showFilters ? 'flex' : 'hidden')}>
          {ABAS_ORIGEM.map((origem) => (
            <button key={origem.value} type="button" onClick={() => setOrigemPedidos(origem.value)} aria-pressed={origemPedidos === origem.value}
              className={cn('flex min-h-10 shrink-0 items-center justify-center gap-2 rounded-md px-3 text-xs font-bold md:text-sm', origemPedidos === origem.value ? 'bg-primary text-primary-foreground' : 'text-muted-foreground hover:bg-secondary hover:text-foreground')}>
              {origem.label}
              <span className={cn('rounded-sm px-1.5 py-0.5 text-[11px] tabular', origemPedidos === origem.value ? 'bg-white/20' : 'bg-secondary')}>{contagemOrigem[origem.value]}</span>
            </button>
          ))}
        </nav>

        <nav aria-label="Etapas do pedido" className="flex gap-1.5 overflow-x-auto rounded-md border bg-card p-1.5">
          {etapasVisiveis.map((st) => (
            <button
              key={st.value}
              onClick={() => {
                setMobileStage(st.value)
                document.getElementById(`col-${st.value}`)?.scrollIntoView({ behavior: 'smooth', inline: 'start', block: 'nearest' })
              }}
              className={cn('flex min-h-11 shrink-0 flex-1 items-center justify-center gap-1.5 rounded-md px-3 text-xs font-bold md:min-h-9', st.chip, mobileStage === st.value && 'ring-2 ring-ring')}
            >
              {st.short}
              <span className="rounded-sm bg-background/80 px-1.5 tabular">{ETAPAS_FINAIS.includes(st.value) && !filtroLocal ? servidorPorEtapa.get(st.value)?.qtd ?? 0 : byStage.get(st.value)?.length ?? 0}</span>
            </button>
          ))}
        </nav>

        {showFilters && (
          <div className="space-y-3 rounded-md border bg-secondary/40 p-3">
            <div className="grid gap-2 sm:grid-cols-2 lg:grid-cols-4">
              <Select aria-label="Período" value={filters.period} onChange={(e) => set('period', e.target.value as OrderFilters['period'])}>
                <option value="all">Todo o período</option>
                <option value="7d">Últimos 7 dias</option>
                <option value="30d">Últimos 30 dias</option>
                <option value="month">Este mês</option>
              </Select>
              <Select aria-label="Origem" value={filters.origin} onChange={(e) => set('origin', e.target.value)}>
                <option value="">Todas as origens</option>
                <option value="__organico">Orgânico</option>
                {origins.map((o) => (
                  <option key={o} value={o}>
                    Anúncio: {o}
                  </option>
                ))}
              </Select>
              <Input aria-label="Produto ou kit" placeholder="Produto ou kit" value={filters.product} onChange={(e) => set('product', e.target.value)} />
              <Input aria-label="Valor mínimo" type="number" inputMode="decimal" min="0" placeholder="Valor mínimo (R$)" value={filters.minValue} onChange={(e) => set('minValue', e.target.value)} />
              <Input aria-label="Valor máximo" type="number" inputMode="decimal" min="0" placeholder="Valor máximo (R$)" value={filters.maxValue} onChange={(e) => set('maxValue', e.target.value)} />
              <Select aria-label="Quem atende" value={filters.attendant} onChange={(e) => set('attendant', e.target.value as OrderFilters['attendant'])}>
                <option value="">IA e humano</option>
                <option value="ia">Somente IA</option>
                <option value="humano">Somente humano</option>
              </Select>
              <Select aria-label="Parado há" value={filters.stalledHours} onChange={(e) => set('stalledHours', e.target.value)}>
                <option value="">Qualquer tempo na etapa</option>
                <option value="4">Parado há 4 h ou mais</option>
                <option value="24">Parado há 24 h ou mais</option>
                <option value="72">Parado há 72 h ou mais</option>
              </Select>
            </div>
            <div className="flex flex-wrap items-center gap-3">
              <label className="flex min-h-11 items-center gap-2 text-sm md:min-h-0">
                <input type="checkbox" className="h-5 w-5 accent-[var(--brand-blue)] md:h-4 md:w-4" checked={filters.unread} onChange={(e) => set('unread', e.target.checked)} />
                Só com mensagem não lida
              </label>
              <label className="flex min-h-11 items-center gap-2 text-sm md:min-h-0" title={`Antes do pagamento, travou (motivo ou toque de recuperação) e vale ${formatBRL(TICKET_GRANDE)} ou mais`}>
                <input type="checkbox" className="h-5 w-5 accent-[var(--brand-blue)] md:h-4 md:w-4" checked={!!filters.travadosGrandes} onChange={(e) => set('travadosGrandes', e.target.checked)} />
                Tickets grandes travados
              </label>
              <label className="flex min-h-11 items-center gap-2 text-sm md:min-h-0" title="Pedidos cancelados, excluídos ou arquivados, só para consulta">
                <input type="checkbox" data-ver-encerrados className="h-5 w-5 accent-[var(--brand-blue)] md:h-4 md:w-4" checked={verEncerrados} onChange={(e) => setVerEncerrados(e.target.checked)} />
                Ver cancelados/arquivados
              </label>
              <Button variant="ghost" size="sm" onClick={() => setFilters(EMPTY_FILTERS)}>Limpar filtros</Button>
            </div>
            <div className="flex flex-wrap items-center gap-2 border-t pt-3">
              <span className="text-xs font-semibold uppercase tracking-wide text-muted-foreground">Visões</span>
              {[...PRESET_VIEWS, ...saved.views].map((v) => (
                <span key={v.name} className="inline-flex items-center">
                  <button onClick={() => setFilters({ ...EMPTY_FILTERS, ...v.filters })} className="min-h-9 rounded-md border bg-background px-2.5 text-xs font-semibold hover:bg-secondary">
                    {v.name}
                  </button>
                  {saved.views.some((s) => s.name === v.name) && (
                    <button onClick={() => saved.remove(v.name)} aria-label={`Excluir visão ${v.name}`} className="ml-0.5 flex h-9 w-9 items-center justify-center text-muted-foreground hover:text-brand-red">
                      <Trash2 className="h-3.5 w-3.5" />
                    </button>
                  )}
                </span>
              ))}
              <form
                className="ml-auto flex items-center gap-1"
                onSubmit={(e) => {
                  e.preventDefault()
                  if (viewName.trim()) {
                    saved.save(viewName.trim(), filters)
                    setViewName('')
                    toast('ok', 'Visão salva neste navegador.')
                  }
                }}
              >
                <Input aria-label="Nome da visão" placeholder="Nome da visão" className="w-40" value={viewName} onChange={(e) => setViewName(e.target.value)} />
                <Button type="submit" variant="outline" size="sm"><Save className="h-4 w-4" /> Salvar</Button>
              </form>
            </div>
          </div>
        )}
      </header>
      {verEncerrados && (
        <section aria-label="Pedidos cancelados e arquivados" className="max-h-[40dvh] overflow-y-auto border-b bg-muted/40 px-4 py-3">
          <div className="mb-2 flex items-center justify-between gap-2">
            <p className="flex items-center gap-1.5 text-sm font-black"><Archive className="h-4 w-4" aria-hidden /> Cancelados, excluídos e arquivados {encerrados.data ? `(${encerradosFiltrados.length})` : ''}</p>
            <Button variant="ghost" size="sm" onClick={() => setVerEncerrados(false)}>Fechar</Button>
          </div>
          {encerrados.isLoading && <p className="text-sm text-muted-foreground">Carregando…</p>}
          {encerrados.data && !encerradosFiltrados.length && <p className="text-sm text-muted-foreground">Nenhum pedido encerrado{filters.q ? ' com essa busca' : ''}.</p>}
          <ul className="grid gap-2 sm:grid-cols-2 lg:grid-cols-3">
            {encerradosFiltrados.map((o) => (
              <li key={o.id}>
                <button type="button" onClick={() => setParams((p) => { p.set('pedido', o.id); return p }, { replace: true })}
                  className="w-full rounded-md border bg-card p-2 text-left text-sm hover:bg-secondary">
                  <span className="font-black tabular">{pedidoNumero(o)}</span> · {o.contact.name || o.contact.wa_id}
                  <span className="block text-xs text-muted-foreground">
                    {o.cancelado_em ? 'Cancelado' : o.arquivado_em ? 'Arquivado' : 'Excluído'}{o.cancelado_motivo || o.excluido_motivo ? `: ${o.cancelado_motivo ?? o.excluido_motivo}` : ''} · {formatBRL(o.fin.total)}
                  </span>
                </button>
              </li>
            ))}
          </ul>
        </section>
      )}

      {error ? (
        <ErrorState message="Não foi possível carregar os pedidos." onRetry={() => refetch()} />
      ) : isLoading ? (
        <div className="flex gap-3 overflow-hidden p-4">
          {[0, 1, 2, 3].map((i) => <Skeleton key={i} className="h-64 w-72 shrink-0" />)}
        </div>
      ) : (
        <>
          {!!resumo.data && resumo.data.length === 0 && !buscaServidor.trim() && filters.period === 'all' && (
            <div className="mx-4 mt-3 flex flex-wrap items-center justify-between gap-2 rounded-md border border-brand-cyan/40 bg-brand-cyan/10 px-3 py-2 text-sm">
              <p><strong>Nenhum pedido ainda.</strong> Cada pedido nasce de uma conversa e anda por estas etapas até a entrega.</p>
              <Button size="sm" onClick={() => setNewOrder({ contactId: '', title: '', metodo: '', parcelas: 1, cliente: CLIENTE_VAZIO, origem: '', origemDetalhe: '', item: null, rapido: RAPIDO_VAZIO })}><Plus className="h-4 w-4" /> Criar primeiro pedido</Button>
            </div>
          )}
          {/* Desktop e tablet: quadro com arrastar e soltar */}
          <DndContext sensors={sensors} onDragStart={onDragStart} onDragEnd={onDragEnd} onDragCancel={() => setActiveId(null)}>
            <div className="hidden min-h-0 flex-1 gap-3 overflow-x-auto p-4 md:flex">
              {etapasVisiveis.map((s) => (
                <Column
                  key={s.value}
                  stage={s}
                  orders={byStage.get(s.value) ?? []}
                  actions={actions}
                  settings={settings}
                  onHide={() => toggleEtapa(s.value)}
                  {...(ETAPAS_FINAIS.includes(s.value)
                    ? {
                        servidor: filtroLocal ? undefined : servidorPorEtapa.get(s.value) ?? { qtd: 0, total: 0 },
                        onCarregarMais: () => carregarMais(s.value),
                        carregando: finais[s.value]?.isFetching,
                      }
                    : {})}
                />
              ))}
              {!perdidosOculto && <PerdidosColumn onHide={() => toggleEtapa('perdidos')} />}
            </div>
            <DragOverlay>{active ? <OrderCardView order={active} settings={settings} actions={actions} stalled={isStalled(active, settings)} dragging draggable={false} /> : null}</DragOverlay>
          </DndContext>

          {/* Celular: lista por etapa com seletor */}
          <div className="min-h-0 flex-1 overflow-y-auto p-4 md:hidden">
            <Select aria-label="Etapa" value={mobileStage} onChange={(e) => setMobileStage(e.target.value as OrderStage)}>
              {etapasVisiveis.map((s) => (
                <option key={s.value} value={s.value}>
                  {s.label} ({ETAPAS_FINAIS.includes(s.value) && !filtroLocal ? servidorPorEtapa.get(s.value)?.qtd ?? 0 : byStage.get(s.value)?.length ?? 0})
                </option>
              ))}
            </Select>
            <div className="mt-3 space-y-2">
              {(byStage.get(mobileStage) ?? []).slice(0, mobileLimite).map((o) => (
                <OrderCardView key={o.id} order={o} settings={settings} actions={actions} stalled={isStalled(o, settings)} draggable={false} />
              ))}
              {(byStage.get(mobileStage) ?? []).length === 0 && <p className="py-8 text-center text-sm text-muted-foreground">Nenhum pedido nesta etapa.</p>}
              {(byStage.get(mobileStage) ?? []).length > mobileLimite && (
                <Button variant="ghost" className="w-full" onClick={() => setMobileLimite((l) => l + PAGE)}>Mostrar mais</Button>
              )}
              {ETAPAS_FINAIS.includes(mobileStage) && !filtroLocal && (servidorPorEtapa.get(mobileStage)?.qtd ?? 0) > (byStage.get(mobileStage) ?? []).length && (
                <Button variant="outline" className="w-full" disabled={finais[mobileStage]?.isFetching} onClick={() => carregarMais(mobileStage)}>
                  {finais[mobileStage]?.isFetching ? 'Carregando…' : `Carregar mais (${(byStage.get(mobileStage) ?? []).length} de ${servidorPorEtapa.get(mobileStage)?.qtd ?? 0})`}
                </Button>
              )}
            </div>
            {!perdidosOculto && <PerdidosColumn mobile onHide={() => toggleEtapa('perdidos')} />}
          </div>
        </>
      )}

      <Modal
        open={!!payConfirm}
        onOpenChange={(o) => !o && setPayConfirm(null)}
        title="Confirmar pagamento manualmente?"
        description="Use só se você já recebeu o valor e o Mercado Pago ainda não confirmou. Escolha como o cliente pagou: a taxa é calculada só desse método. Fica registrado no histórico."
      >
        <div className="mb-4"><MetodoPagamentoField value={payMetodo} onChange={setPayMetodo} /></div>
        <div className="flex justify-end gap-2">
          <Button variant="outline" onClick={() => setPayConfirm(null)}>Cancelar</Button>
          <Button onClick={confirmPaid} disabled={confirmarManual.isPending || !payMetodo.metodo}>Sim, já recebi</Button>
        </div>
      </Modal>

      <Modal open={!!note} onOpenChange={(o) => !o && setNote(null)} title="Adicionar nota">
        <Textarea aria-label="Nota" rows={4} value={note?.text ?? ''} onChange={(e) => setNote((n) => n && { ...n, text: e.target.value })} placeholder="Ex.: cliente pediu para retirar sexta" />
        <div className="mt-3 flex justify-end gap-2">
          <Button variant="outline" onClick={() => setNote(null)}>Cancelar</Button>
          <Button
            disabled={!note?.text.trim() || addEvent.isPending}
            onClick={() =>
              note &&
              addEvent.mutate(
                { orderId: note.order.id, kind: 'note', message: note.text.trim() },
                { onSuccess: () => { setNote(null); toast('ok', 'Nota adicionada.') }, onError: (e) => toast('error', e.message) },
              )
            }
          >
            Salvar nota
          </Button>
        </div>
      </Modal>

      <Modal open={!!newOrder} onOpenChange={(o) => !o && setNewOrder(null)} title="Novo pedido" description="Pedido rápido: cliente, o que é, valor e forma de pagamento. Desligue o pedido rápido para o pedido completo (produto do catálogo, dados fiscais e origem).">
        <div className="space-y-3">
          <Select aria-label="Contato" value={newOrder?.contactId ?? ''} onChange={(e) => {
            const c = (contacts ?? []).find((x) => x.id === e.target.value)
            setNewOrder((n) => n && { ...n, contactId: e.target.value, origem: '', origemDetalhe: '', cliente: c ? { name: c.name ?? '', whatsapp: c.wa_id, email: c.email ?? '', document: c.document ?? '', address: c.address ?? '' } : CLIENTE_VAZIO })
          }}>
            <option value="">Novo cliente (preencha abaixo)</option>
            {(contacts ?? []).map((c) => (
              <option key={c.id} value={c.id}>
                {contactLabel(c)}
              </option>
            ))}
          </Select>
          <div className="grid gap-2 sm:grid-cols-2">
            <Input aria-label="Nome" placeholder="Nome ou razão social" value={newOrder?.cliente.name ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, cliente: { ...n.cliente, name: e.target.value } })} />
            <Input aria-label="WhatsApp" inputMode="tel" placeholder="WhatsApp com DDD" disabled={!!newOrder?.contactId} value={newOrder?.cliente.whatsapp ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, cliente: { ...n.cliente, whatsapp: e.target.value } })} />
            {!newOrder?.rapido && <Input aria-label="E-mail" type="email" placeholder="E-mail" value={newOrder?.cliente.email ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, cliente: { ...n.cliente, email: e.target.value } })} />}
            {!newOrder?.rapido && <Input aria-label="CPF ou CNPJ" inputMode="numeric" placeholder="CPF ou CNPJ" value={newOrder?.cliente.document ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, cliente: { ...n.cliente, document: e.target.value } })} />}
          </div>
          {!newOrder?.rapido && <Input aria-label="Endereço" placeholder="Endereço completo com CEP" value={newOrder?.cliente.address ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, cliente: { ...n.cliente, address: e.target.value } })} />}
          <PedidoRapidoCampos dono={dono} value={newOrder?.rapido ?? null} onChange={(rapido) => setNewOrder((n) => n && { ...n, rapido })} />
          {!newOrder?.rapido && <PrimeiroItem value={newOrder?.item ?? null} onChange={(item) => setNewOrder((n) => n && { ...n, item })} />}
          {!newOrder?.rapido && <Input aria-label="Título do pedido" placeholder="Título (opcional; padrão: o produto)" value={newOrder?.title ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, title: e.target.value })} />}
          <MetodoPagamentoField label="Como o cliente vai pagar" value={{ metodo: newOrder?.metodo ?? '', parcelas: newOrder?.parcelas ?? 1 }} onChange={(m) => setNewOrder((n) => n && { ...n, ...m })} />
          {newOrder?.rapido ? null : precisaOrigem ? (
            <div className="space-y-2">
              <Select aria-label="Como o cliente conheceu a Sua Gráfica (opcional)" value={newOrder?.origem ?? ''} onChange={(e) => setNewOrder((n) => n && { ...n, origem: e.target.value })}>
                <option value="">Como o cliente conheceu a Sua Gráfica? (opcional)</option>
                {ORIGENS.map((o) => <option key={o.value} value={o.value}>{o.label}</option>)}
              </Select>
              {newOrder?.origem === 'indicacao' && (
                <Input aria-label="Quem indicou" placeholder="Quem indicou (opcional)" value={newOrder.origemDetalhe} onChange={(e) => setNewOrder((n) => n && { ...n, origemDetalhe: e.target.value })} />
              )}
            </div>
          ) : (
            <p className="text-xs text-muted-foreground">Origem do cliente já registrada.</p>
          )}
        </div>
        <div className="mt-4 flex justify-end gap-2">
          <Button variant="outline" onClick={() => setNewOrder(null)}>Cancelar</Button>
          <Button
            disabled={(!newOrder?.contactId && (newOrder?.cliente.whatsapp.replace(/\D/g, '').length ?? 0) < 10) || !newOrder?.metodo || (newOrder?.rapido ? !rapidoValido(newOrder.rapido) : !newOrder?.item) || create.isPending}
            onClick={() =>
              newOrder &&
              create.mutate(newOrder, {
                onSuccess: (id) => {
                  setNewOrder(null)
                  setParams((p) => { p.set('pedido', id); return p }, { replace: true })
                },
                onError: (e) => toast('error', e.message),
              })
            }
          >
            Criar pedido
          </Button>
        </div>
      </Modal>

      {openId && (
        <Suspense fallback={null}>
          <OrderDrawer orderId={openId} onClose={() => setParams((p) => { p.delete('pedido'); return p }, { replace: true })} />
        </Suspense>
      )}
    </div>
  )
}
