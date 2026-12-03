import { useEffect, useMemo, useState } from 'react'
import { casaBusca } from '@/lib/pedidos-hub'
import { isStalled, pedidoTravado, TICKET_GRANDE, type KanbanSettings, type OrderCard } from '@/lib/orders'

export interface OrderFilters {
  q: string
  period: 'all' | '7d' | '30d' | 'month'
  origin: string
  product: string
  minValue: string
  maxValue: string
  attendant: '' | 'ia' | 'humano'
  unread: boolean
  stalledHours: string
  /** Lote 6: só pedidos antes do pagamento que travaram (motivo ou toque de recuperação) com ticket a partir de TICKET_GRANDE. */
  travadosGrandes?: boolean
}

export const EMPTY_FILTERS: OrderFilters = {
  q: '',
  period: 'all',
  origin: '',
  product: '',
  minValue: '',
  maxValue: '',
  attendant: '',
  unread: false,
  stalledHours: '',
  travadosGrandes: false,
}

export interface SavedView {
  name: string
  filters: OrderFilters
}

export const PRESET_VIEWS: SavedView[] = [
  { name: 'Todos', filters: EMPTY_FILTERS },
  { name: 'Mensagens não lidas', filters: { ...EMPTY_FILTERS, unread: true } },
  { name: 'Parados há mais de 24h', filters: { ...EMPTY_FILTERS, stalledHours: '24' } },
  { name: 'Tickets grandes travados', filters: { ...EMPTY_FILTERS, travadosGrandes: true } },
  { name: 'Últimos 7 dias', filters: { ...EMPTY_FILTERS, period: '7d' } },
]

const STORAGE_KEY = 'sgbh.kanban.views'

export function useSavedViews() {
  const [views, setViews] = useState<SavedView[]>(() => {
    try {
      return JSON.parse(localStorage.getItem(STORAGE_KEY) ?? '[]') as SavedView[]
    } catch {
      return []
    }
  })
  useEffect(() => {
    try {
      localStorage.setItem(STORAGE_KEY, JSON.stringify(views))
    } catch {
      /* sem armazenamento */
    }
  }, [views])
  return {
    views,
    save: (name: string, filters: OrderFilters) => setViews((v) => [...v.filter((x) => x.name !== name), { name, filters }]),
    remove: (name: string) => setViews((v) => v.filter((x) => x.name !== name)),
  }
}

function periodStart(p: OrderFilters['period'], now = new Date()): number {
  if (p === '7d') return now.getTime() - 7 * 86_400_000
  if (p === '30d') return now.getTime() - 30 * 86_400_000
  if (p === 'month') return new Date(now.getFullYear(), now.getMonth(), 1).getTime()
  return 0
}

export function filterOrders(orders: OrderCard[], f: OrderFilters, now = Date.now()): OrderCard[] {
  const q = f.q.trim().toLowerCase()
  const start = periodStart(f.period)
  const min = f.minValue ? Number(f.minValue) : null
  const max = f.maxValue ? Number(f.maxValue) : null
  const product = f.product.trim().toLowerCase()
  return orders.filter((o) => {
    if (start && new Date(o.created_at).getTime() < start) return false
    if (q) {
      // Lote 9: mesma busca do Hub e do servidor (SG-0000, nº, cliente, telefone, produto, SKU e nº do pedido no fornecedor)
      if (!casaBusca(o, q)) return false
    }
    if (f.origin === '__organico' ? !!o.origin_label || !!o.origin_ad_id : f.origin ? o.origin_label !== f.origin : false) return false
    if (product && !o.items.some((i) => i.description.toLowerCase().includes(product)) && !o.title.toLowerCase().includes(product)) return false
    if (min !== null && o.fin.total < min) return false
    if (max !== null && o.fin.total > max) return false
    if (f.attendant === 'ia' && !o.conversation?.ai_handled) return false
    if (f.attendant === 'humano' && o.conversation?.ai_handled) return false
    if (f.unread && !(o.conversation && o.conversation.unread_count > 0)) return false
    if (f.travadosGrandes && !(pedidoTravado(o) && o.fin.total >= TICKET_GRANDE)) return false
    if (f.stalledHours) {
      const h = (now - new Date(o.stage_entered_at).getTime()) / 3_600_000
      if (h < Number(f.stalledHours)) return false
    }
    return true
  })
}

export function useFilteredOrders(orders: OrderCard[] | undefined, f: OrderFilters) {
  return useMemo(() => filterOrders(orders ?? [], f), [orders, f])
}

export const countStalled = (orders: OrderCard[], settings: KanbanSettings) => orders.filter((o) => isStalled(o, settings)).length

// ---------------------------------------------------------------- etapas ocultas no Kanban (olhinho na coluna)
const ETAPAS_OCULTAS_KEY = 'sgbh.kanban.etapas-ocultas'

/** Esconder uma etapa (coluna) inteira do Kanban é só uma preferência deste navegador: fica em
 * localStorage, não afeta outros atendentes. "perdidos" é a chave da coluna Perdidos (fora de ORDER_STAGES). */
export function useEtapasOcultas() {
  const [ocultas, setOcultas] = useState<Set<string>>(() => {
    try {
      return new Set(JSON.parse(localStorage.getItem(ETAPAS_OCULTAS_KEY) ?? '[]') as string[])
    } catch {
      return new Set()
    }
  })
  useEffect(() => {
    try {
      localStorage.setItem(ETAPAS_OCULTAS_KEY, JSON.stringify([...ocultas]))
    } catch {
      /* sem armazenamento */
    }
  }, [ocultas])
  return {
    ocultas,
    isOculta: (v: string) => ocultas.has(v),
    toggle: (v: string) =>
      setOcultas((s) => {
        const next = new Set(s)
        if (next.has(v)) next.delete(v)
        else next.add(v)
        return next
      }),
    reexibirTodas: () => setOcultas(new Set()),
  }
}

// ---------------------------------------------------------------- Lote 9: visão (funil) e ordenação salvas por usuário
/** Preferência do Kanban guardada por usuário (chave com o id do usuário logado) neste navegador. */
export function usePreferenciaUsuario<T extends string>(nome: string, userId: string | undefined, padrao: T, validos: readonly T[]) {
  const chave = `sgbh.kanban.${nome}.${userId ?? 'anon'}`
  const ler = (): T => {
    try {
      const v = localStorage.getItem(chave) as T | null
      return v && validos.includes(v) ? v : padrao
    } catch {
      return padrao
    }
  }
  const [valor, setValor] = useState<T>(ler)
  // troca de usuário no mesmo navegador: relê a preferência dele
  useEffect(() => setValor(ler()), [chave])
  return [
    valor,
    (v: T) => {
      setValor(v)
      try {
        localStorage.setItem(chave, v)
      } catch {
        /* sem armazenamento */
      }
    },
  ] as const
}

/** Primeiro instante do período do filtro (para a carga no servidor), ou null para todo o período. */
export function desdeDoPeriodo(p: OrderFilters['period'], now = new Date()): string | null {
  const t = periodStart(p, now)
  return t ? new Date(t).toISOString() : null
}

/** Filtros que só existem na tela (o servidor não conhece): com eles ativos, os KPIs contam os cards carregados. */
export function temFiltroLocal(f: OrderFilters): boolean {
  return !!(f.origin || f.product.trim() || f.minValue || f.maxValue || f.attendant || f.unread || f.stalledHours || f.travadosGrandes)
}
