// Lote 9 (dezembro): Kanban para alto volume. Regras puras (sem React) para a tela e para os testes.
import { hoursInStage, pedidoEcommerce, type KanbanSettings, type Order, type OrderCard, type OrderStage } from './orders.ts'

/** Visão do quadro: só as colunas comerciais, só as de produção, ou todas. */
export type Funil = 'comercial' | 'producao' | 'todos'

export const FUNIS: { value: Funil; label: string; dica: string }[] = [
  { value: 'comercial', label: 'Comercial', dica: 'Novo, Cotando, Arte s/ Pagamento, Aguardando pagamento e Perdidos' },
  { value: 'producao', label: 'Produção', dica: 'Pago, Arte, Prova, Produção, Pronto p/ Retirada, Pronto p/ Envio, Entregue e Recompra' },
  { value: 'todos', label: 'Todos', dica: 'Todas as etapas' },
]

export const ETAPAS_COMERCIAL: OrderStage[] = ['novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'perdido']
export const ETAPAS_PRODUCAO: OrderStage[] = ['pago', 'arte', 'prova', 'producao', 'pronto', 'pronto_envio', 'entregue', 'recompra']

/** Colunas finais: o histórico cresce sem parar, então carregam por página no servidor ("Carregar mais"). */
export const ETAPAS_FINAIS: OrderStage[] = ['entregue', 'recompra', 'perdido']
export const ETAPAS_ABERTAS: OrderStage[] = [...ETAPAS_COMERCIAL, ...ETAPAS_PRODUCAO].filter((s) => !ETAPAS_FINAIS.includes(s))
/** Cards por página nas colunas finais. */
export const PAGINA_FINAL = 20

const ETAPAS_TODAS: OrderStage[] = [...ETAPAS_COMERCIAL.filter((s) => s !== 'perdido'), ...ETAPAS_PRODUCAO, 'perdido']

export function etapasDoFunil(f: Funil): OrderStage[] {
  if (f === 'comercial') return ETAPAS_COMERCIAL
  if (f === 'producao') return ETAPAS_PRODUCAO
  return ETAPAS_TODAS
}

/** A coluna Perdidos (orçamentos perdidos) é comercial. */
export const funilMostraPerdidos = (f: Funil) => f !== 'producao'

export type Ordem = 'recente' | 'valor' | 'parado'

export const ORDENS: { value: Ordem; label: string }[] = [
  { value: 'recente', label: 'Mais recente' },
  { value: 'valor', label: 'Maior valor' },
  { value: 'parado', label: 'Mais tempo parado' },
]

/** Ordena os cards da coluna: urgentes sempre na frente (só ordena a fila, não muda prazo). Mesma ordem do servidor. */
export function ordenarPedidos<T extends Pick<OrderCard, 'urgente' | 'created_at' | 'stage_entered_at' | 'fin'>>(lista: T[], ordem: Ordem): T[] {
  return [...lista].sort((a, b) => {
    const u = Number(!!b.urgente) - Number(!!a.urgente)
    if (u) return u
    if (ordem === 'valor' && b.fin.total !== a.fin.total) return b.fin.total - a.fin.total
    if (ordem === 'parado') {
      const p = new Date(a.stage_entered_at).getTime() - new Date(b.stage_entered_at).getTime()
      if (p) return p
    }
    return b.created_at.localeCompare(a.created_at)
  })
}

/** Cor do SLA (tempo parado na etapa contra o limite configurado): ok até 50%, atenção até 100%, estourado acima. */
export type NivelSla = 'sem_limite' | 'ok' | 'atencao' | 'estourado'

export function slaNivel(o: Pick<Order, 'stage' | 'stage_entered_at'>, settings: KanbanSettings, now = Date.now()): NivelSla {
  const limite = settings.stage_limit_hours[o.stage] ?? 0
  if (limite <= 0) return 'sem_limite'
  const h = hoursInStage(o, now)
  if (h > limite) return 'estourado'
  if (h >= limite / 2) return 'atencao'
  return 'ok'
}

/** Origem do lead em uma palavra para o card: Site, Anúncio ou Direto (orgânico). */
export function origemCurta(o: Pick<Order, 'origin_label' | 'origin_ad_id' | 'canal'>): 'Site' | 'Anúncio' | 'Direto' {
  if (pedidoEcommerce(o)) return 'Site'
  return o.origin_label || o.origin_ad_id ? 'Anúncio' : 'Direto'
}

/** Linha do resumo do servidor (kanban_resumo): uma por etapa e canal. */
export interface ResumoLinha {
  stage: OrderStage
  ecommerce: boolean
  qtd: number
  total: number
  pagos_qtd: number
  pagos_total: number
  pagos_lucro: number
}

export type Canal = 'todos' | 'whatsapp' | 'ecommerce'

const doCanal = (r: ResumoLinha, c: Canal) => c === 'todos' || (c === 'ecommerce' ? r.ecommerce : !r.ecommerce)

/** Soma do resumo por etapa no canal escolhido (contagem e R$ da coluna, inclusive o que ainda não foi carregado). */
export function resumoPorEtapa(linhas: ResumoLinha[], canal: Canal): Map<OrderStage, { qtd: number; total: number }> {
  const m = new Map<OrderStage, { qtd: number; total: number }>()
  for (const r of linhas) {
    if (!doCanal(r, canal)) continue
    const at = m.get(r.stage) ?? { qtd: 0, total: 0 }
    m.set(r.stage, { qtd: at.qtd + Number(r.qtd), total: at.total + Number(r.total) })
  }
  return m
}

/** Contagem das abas de origem (Todos, WhatsApp, E-commerce) dentro das etapas do funil. */
export function contagemCanais(linhas: ResumoLinha[], etapas: OrderStage[]): Record<Canal, number> {
  const c = { todos: 0, whatsapp: 0, ecommerce: 0 }
  for (const r of linhas) {
    if (!etapas.includes(r.stage)) continue
    c.todos += Number(r.qtd)
    if (r.ecommerce) c.ecommerce += Number(r.qtd)
    else c.whatsapp += Number(r.qtd)
  }
  return c
}

/** KPIs do topo calculados no servidor (todas as etapas do funil, não só os cards carregados). */
export function kpisDoResumo(linhas: ResumoLinha[], canal: Canal, etapas: OrderStage[]) {
  let pedidos = 0
  let pagos = 0
  let faturamento = 0
  let lucro = 0
  for (const r of linhas) {
    if (!doCanal(r, canal) || !etapas.includes(r.stage)) continue
    pedidos += Number(r.qtd)
    pagos += Number(r.pagos_qtd)
    faturamento += Number(r.pagos_total)
    lucro += Number(r.pagos_lucro)
  }
  return { pedidos, pagos, faturamento, lucro }
}

/** Status da arte em poucas palavras para o card. */
export const ARTE_CURTA: Record<Order['art_status'], string> = {
  aguardando: 'aguardando',
  em_criacao: 'em ajuste',
  enviada: 'recebida',
  aprovada: 'aprovada',
  ajuste: 'ajuste pedido',
}
