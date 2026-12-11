import type { NovoItem } from '@/features/orders/PrimeiroItem'
import { rapidoValido, type PedidoRapidoInput } from '@/features/orders/PedidoRapido'
import { parseMoney } from '@/lib/money'
import { origemObrigatoria } from '@/lib/origem'
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import {
  blockReason,
  DEFAULT_KANBAN,
  type KanbanSettings,
  type Order,
  type OrderCard,
  type OrderEvent,
  type OrderFile,
  type OrderFinancials,
  type OrderItem,
  type OrderStage,
} from '@/lib/orders'
import type { OrcamentoStatus } from '@/lib/orcamentos'
import { DEFAULT_PRICING, type PricingRules } from '@/lib/pricing'

const ORDER_SELECT =
  '*, nf_faltantes, contact:contacts(id,name,wa_id), conversation:conversations(id,ai_handled,unread_count,last_inbound_at,ad_window_until), items:order_items(description,qty,code), orcamentos(status,criado_em)'

type OrderRow = Omit<OrderCard, 'fin' | 'orcamento_status'> & { orcamentos?: { status: OrcamentoStatus; criado_em: string }[] }

function montarCards(rows: OrderRow[], fins: OrderFinancials[]): OrderCard[] {
  const byId = new Map(fins.map((f) => [f.order_id, f]))
  return rows.map(({ orcamentos, ...o }) => ({
    ...o,
    // status do orçamento mais recente do pedido, para o cartão do kanban
    orcamento_status: [...(orcamentos ?? [])].sort((a, b) => b.criado_em.localeCompare(a.criado_em))[0]?.status ?? null,
    fin: byId.get(o.id) ?? { order_id: o.id, gross: 0, total: 0, cost: 0, tax: 0, fee: 0, net_profit: 0, margin_pct: 0 },
  })) as OrderCard[]
}

export function useOrders() {
  return useQuery({
    queryKey: ['orders'],
    queryFn: async (): Promise<OrderCard[]> => {
      const [orders, fins] = await Promise.all([
        supabase.from('orders').select(ORDER_SELECT).is('excluido_em', null).is('arquivado_em', null).order('created_at', { ascending: false }).limit(2000),
        supabase.from('order_financials').select('*').limit(2000),
      ])
      if (orders.error) throw orders.error
      if (fins.error) throw fins.error
      return montarCards(orders.data as unknown as OrderRow[], fins.data as OrderFinancials[])
    },
  })
}

/** Lote 3: pedidos cancelados, excluídos ou arquivados (só leitura). Carrega só quando a tela pede. */
export function useOrdersEncerrados(ativo: boolean) {
  return useQuery({
    queryKey: ['orders', 'encerrados'],
    enabled: ativo,
    queryFn: async (): Promise<OrderCard[]> => {
      const { data, error } = await supabase.from('orders').select(ORDER_SELECT)
        .or('excluido_em.not.is.null,arquivado_em.not.is.null,cancelado_em.not.is.null')
        .order('created_at', { ascending: false }).limit(500)
      if (error) throw error
      const ids = (data ?? []).map((o) => (o as { id: string }).id)
      const fins = ids.length ? await supabase.from('order_financials').select('*').in('order_id', ids) : { data: [], error: null }
      if (fins.error) throw fins.error
      return montarCards(data as unknown as OrderRow[], (fins.data ?? []) as OrderFinancials[])
    },
  })
}

/** Pedido encerrado (cancelado/excluído/arquivado) é só leitura. */
export const pedidoSomenteLeitura = (o: { excluido_em?: string | null; arquivado_em?: string | null; cancelado_em?: string | null }) =>
  !!(o.excluido_em || o.arquivado_em || o.cancelado_em)

export function useOrderItems(orderId: string | undefined) {
  return useQuery({
    queryKey: ['order-items', orderId],
    enabled: !!orderId,
    queryFn: async () => {
      const { data, error } = await supabase.from('order_items').select('*').eq('order_id', orderId!).order('created_at')
      if (error) throw error
      return data as OrderItem[]
    },
  })
}

/** Unidades reais de cada item (a quantidade do item é em pacotes: 1 pacote de 5 = 5 un.). */
export function useOrderItemUnits(orderId: string | undefined) {
  return useQuery({
    queryKey: ['order-item-units', orderId],
    enabled: !!orderId,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('pedido_itens_unidades', { p_order: orderId! })
      if (error) throw error
      return Object.fromEntries(((data ?? []) as { item_id: string; unidades: number }[]).map((r) => [r.item_id, r.unidades])) as Record<string, number>
    },
  })
}

export function useOrderEvents(orderId: string | undefined) {
  return useQuery({
    queryKey: ['order-events', orderId],
    enabled: !!orderId,
    queryFn: async () => {
      const { data, error } = await supabase.from('order_events').select('*').eq('order_id', orderId!).order('created_at', { ascending: false })
      if (error) throw error
      return data as OrderEvent[]
    },
  })
}

export function useOrderFiles(orderId: string | undefined) {
  return useQuery({
    queryKey: ['order-files', orderId],
    enabled: !!orderId,
    queryFn: async () => {
      const { data, error } = await supabase.from('order_files').select('*').eq('order_id', orderId!).order('created_at', { ascending: false })
      if (error) throw error
      return data as OrderFile[]
    },
  })
}

export interface AppSettings {
  pricing: PricingRules
  kanban: KanbanSettings
}

export function useSettings() {
  return useQuery({
    queryKey: ['settings'],
    staleTime: 60_000,
    queryFn: async (): Promise<AppSettings> => {
      const { data, error } = await supabase.from('app_settings').select('key,value')
      if (error) throw error
      const get = (k: string) => data.find((r) => r.key === k)?.value as Record<string, unknown> | undefined
      const kanban = get('kanban') as Partial<KanbanSettings> | undefined
      return {
        pricing: { ...DEFAULT_PRICING, ...(get('pricing') as Partial<PricingRules> | undefined) },
        kanban: { stage_limit_hours: { ...DEFAULT_KANBAN.stage_limit_hours, ...(kanban?.stage_limit_hours ?? {}) } },
      }
    },
  })
}

export function useInvalidateOrders() {
  const qc = useQueryClient()
  return (orderId?: string) => {
    qc.invalidateQueries({ queryKey: ['orders'] })
    if (orderId) {
      qc.invalidateQueries({ queryKey: ['order-items', orderId] })
      qc.invalidateQueries({ queryKey: ['order-events', orderId] })
      qc.invalidateQueries({ queryKey: ['order-files', orderId] })
    }
  }
}

/** Mover etapa com atualização otimista, regras de bloqueio e reversão em caso de erro. */
const MENSAGEM_PERDA_PEDIDO: Record<string, string> = {
  motivo_invalido: 'Escolha um motivo da lista.',
  obs_obrigatoria: 'Quando o motivo é Outro, escreva a observação.',
  pedido_pago: 'Pedido pago não pode ser marcado como perdido.',
  nao_encontrado: 'Pedido não encontrado.',
}

/** Marca o pedido como perdido com motivo (obrigatório). Pedido pago não entra. */
export function useRegistrarPerdaPedido() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (v: { orderId: string; motivo: string; obs: string | null }) => {
      const { data, error } = await supabase.rpc('pedido_registrar_perda', { p_order: v.orderId, p_motivo: v.motivo, p_obs: v.obs })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; motivo?: string }
      if (!r.ok) throw new Error(MENSAGEM_PERDA_PEDIDO[r.motivo ?? ''] ?? 'Não foi possível marcar como perdido.')
      return r
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['orders'] })
      qc.invalidateQueries({ queryKey: ['order-events'] })
    },
  })
}

export function useMoveOrder() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async ({ order, to }: { order: OrderCard; to: OrderStage }) => {
      const reason = blockReason(order, to)
      if (reason) throw new Error(reason)
      const { error } = await supabase.from('orders').update({ stage: to }).eq('id', order.id)
      if (error) throw new Error(error.message)
    },
    onMutate: async ({ order, to }) => {
      await qc.cancelQueries({ queryKey: ['orders'] })
      // Lote 9: o Kanban guarda os cards em várias consultas (['orders', 'kanban', ...]); atualiza todas as listas de pedidos.
      const prev = qc.getQueriesData<unknown>({ queryKey: ['orders'] })
      qc.setQueriesData<unknown>({ queryKey: ['orders'] }, (old: unknown) =>
        Array.isArray(old) && (old.length === 0 || (old[0] as Partial<OrderCard>).stage_entered_at !== undefined)
          ? (old as OrderCard[]).map((o) => (o.id === order.id ? { ...o, stage: to, stage_entered_at: new Date().toISOString() } : o))
          : old,
      )
      return { prev }
    },
    onError: (_e, _v, ctx) => ctx?.prev.forEach(([key, data]) => qc.setQueryData(key, data)),
    onSettled: (_d, _e, v) => {
      qc.invalidateQueries({ queryKey: ['orders'] })
      qc.invalidateQueries({ queryKey: ['order-events', v.order.id] })
    },
  })
}

export function useUpdateOrder() {
  const invalidate = useInvalidateOrders()
  return useMutation({
    mutationFn: async ({ id, patch }: { id: string; patch: Partial<Order> }) => {
      const { error } = await supabase.from('orders').update(patch).eq('id', id)
      if (error) throw new Error(error.message)
    },
    onSettled: (_d, _e, v) => invalidate(v.id),
  })
}

export function useAddOrderEvent() {
  const invalidate = useInvalidateOrders()
  return useMutation({
    mutationFn: async ({ orderId, kind, message }: { orderId: string; kind: OrderEvent['kind']; message: string }) => {
      const { error } = await supabase.from('order_events').insert({ order_id: orderId, kind, message })
      if (error) throw new Error(error.message)
    },
    onSettled: (_d, _e, v) => invalidate(v.orderId),
  })
}

export interface ClienteManual { name: string; whatsapp: string; email: string; document: string; address: string }
export const CLIENTE_VAZIO: ClienteManual = { name: '', whatsapp: '', email: '', document: '', address: '' }

/** Pedido manual: cria o cliente (WhatsApp novo) ou atualiza os dados informados (só os campos preenchidos). Devolve o id do contato. */
async function salvarCliente(contactId: string, c?: ClienteManual): Promise<string> {
  const campos = {
    ...(c?.name.trim() ? { name: c.name.trim() } : {}),
    ...(c?.email.trim() ? { email: c.email.trim().toLowerCase() } : {}),
    ...(c?.document.trim() ? { document: c.document.replace(/\D/g, '') } : {}),
    ...(c?.address.trim() ? { address: c.address.trim() } : {}),
  }
  if (contactId) {
    if (Object.keys(campos).length) {
      const { error } = await supabase.from('contacts').update(campos).eq('id', contactId)
      if (error) throw new Error('Não foi possível atualizar os dados do cliente.')
    }
    return contactId
  }
  const digits = (c?.whatsapp ?? '').replace(/\D/g, '')
  if (digits.length < 10) throw new Error('Informe o WhatsApp com DDD ou escolha um contato existente.')
  const wa_id = digits.length <= 11 ? `55${digits}` : digits
  const { data, error } = await supabase.from('contacts').insert({ wa_id, ...campos }).select('id').single()
  if (!error && data) return data.id as string
  if (error?.code === '23505') {
    const { data: ex, error: e2 } = await supabase.from('contacts').select('id').eq('wa_id', wa_id).single()
    if (e2 || !ex) throw new Error('Já existe um contato com esse WhatsApp, mas não foi possível abri-lo.')
    if (Object.keys(campos).length) await supabase.from('contacts').update(campos).eq('id', ex.id)
    return ex.id as string
  }
  throw new Error('Não foi possível criar o cliente.')
}

export function useCreateOrder() {
  const invalidate = useInvalidateOrders()
  return useMutation({
    mutationFn: async (input: { contactId: string; title: string; metodo: string; parcelas?: number | null; cliente?: ClienteManual; origem?: string; origemDetalhe?: string; item: NovoItem | null; rapido?: PedidoRapidoInput | null }) => {
      if (!input.metodo) throw new Error('Escolha o método de pagamento.')
      // Lote Extra 2: pedido rápido sem SKU nasce pelo banco (pedido_manual_rapido, só atendente logado) com um item
      // manual; com valor R$ 0 ele não passa de Novo/Cotando. Fora disso, o item do catálogo continua obrigatório (Lote 1).
      if (input.rapido) {
        if (!rapidoValido(input.rapido)) throw new Error('Informe o que é o pedido ou o valor combinado.')
      } else if (!input.item || !input.item.code || !(input.item.unit_price > 0)) throw new Error('Escolha o produto do pedido no catálogo.')
      const contactId = await salvarCliente(input.contactId, input.cliente)
      const { data: contact, error: cErr } = await supabase
        .from('contacts')
        .select('id, first_referral, origem_declarada, conversations(id)')
        .eq('id', contactId)
        .single()
      if (cErr) throw new Error(cErr.message)
      const ref = (contact as { first_referral: Record<string, string> | null }).first_referral
      // A origem não trava o pedido: o anúncio já vem do contato (first_referral). Se alguém informar a origem, salva sem sobrescrever.
      if (input.origem && origemObrigatoria(contact as { first_referral: Record<string, string> | null; origem_declarada: string | null })) {
        await supabase.from('contacts').update({
          origem_declarada: input.origem, origem_fonte: 'dono', origem_declarada_em: new Date().toISOString(),
          ...(input.origemDetalhe?.trim() ? { origem_detalhe: input.origemDetalhe.trim().slice(0, 120) } : {}),
        }).eq('id', contactId).is('origem_declarada', null)
      }
      const conv = (contact as { conversations: { id: string }[] | { id: string } | null }).conversations
      const convId = Array.isArray(conv) ? conv[0]?.id : conv?.id
      if (input.rapido) {
        const custo = parseMoney(input.rapido.custo)
        const { data: rr, error: er } = await supabase.rpc('pedido_manual_rapido', {
          p_contact: contactId,
          p_titulo: input.rapido.titulo.trim() || input.title.trim() || null,
          p_valor: parseMoney(input.rapido.valor) || null,
          p_custo: custo > 0 ? custo : null,
        })
        if (er) throw new Error(er.message)
        const r = rr as { ok: boolean; order_id?: string; mensagem?: string; erro?: string }
        if (!r?.ok || !r.order_id) throw new Error(r?.mensagem ?? (r?.erro === 'sem_permissao_custo' ? 'Só o dono informa o custo.' : 'Não foi possível criar o pedido rápido.'))
        await supabase.from('orders').update({
          payment_method: input.metodo,
          parcelas: input.metodo === 'cartao_credito' ? Math.max(1, input.parcelas ?? 1) : null,
          origin_ad_id: ref?.source_id ?? null,
          origin_label: ref?.headline ?? null,
          origin_url: ref?.source_url ?? null,
        }).eq('id', r.order_id)
        return r.order_id
      }
      const item = input.item!
      const { data, error } = await supabase
        .from('orders')
        .insert({
          contact_id: contactId,
          conversation_id: convId ?? null,
          title: input.title.trim() || item.description.slice(0, 80),
          payment_method: input.metodo,
          parcelas: input.metodo === 'cartao_credito' ? Math.max(1, input.parcelas ?? 1) : null,
          origin_ad_id: ref?.source_id ?? null,
          origin_label: ref?.headline ?? null,
          origin_url: ref?.source_url ?? null,
        })
        .select('id')
        .single()
      if (error) throw new Error(error.message)
      const { error: eItem } = await supabase.from('order_items').insert({
        order_id: data.id, code: item.code, fora_catalogo: false, description: item.description, qty: item.qty,
        unit_cost: item.unit_cost, unit_price: item.unit_price, lead_days: item.lead_days,
      })
      if (eItem) {
        // sem o item o pedido não pode ficar: some da lista (exclusão lógica auditada)
        await supabase.rpc('pedido_excluir', { p_order: data.id, p_motivo: 'Falha ao gravar o produto do pedido manual' })
        throw new Error(`O pedido não foi criado: ${eItem.message}`)
      }
      return data.id as string
    },
    onSettled: () => invalidate(),
  })
}

// ---------------------------------------------------------------- reativação de pagamentos pendentes
export interface PagamentoPendente {
  order_id: string
  conversation_id: string
  number: number
  contact_name: string | null
  wa_id: string
  stage: 'cotando' | 'aguardando_pagamento' | 'perdido'
  title: string | null
  total: number
  payment_link: string | null
  motivo_perda: string | null
  marketing_consent: 'none' | 'opted_in' | 'opted_out'
  janela_aberta: boolean
  created_at: string
  dias_aberto: number
  ultima_reativacao_em: string | null
  /** Idade do orçamento (ou do pedido, se não houver) em horas. */
  idade_horas: number
  /** O contato já recebeu uma mensagem proativa hoje (follow-up ou reativação). */
  proativa_hoje: boolean
  /** Quantas reativações manuais este pedido já recebeu (máximo 2). */
  total_reativacoes: number
  /** Os 6 parâmetros do template orcamento_lembrete_pedido, ou nulo se o orçamento não está mais válido. */
  lembrete_params: string[] | null
}

/** Pedidos "cotando" (orçamento já enviado), "aguardando_pagamento" (link ativo) ou "perdido" (reabre a conversa),
 * excluindo os orçados hoje (botão "Reativar pagamentos pendentes" do Kanban). */
export function usePagamentosPendentes() {
  return useQuery({
    queryKey: ['pagamentos_pendentes_reativar'],
    queryFn: async (): Promise<PagamentoPendente[]> => {
      const { data, error } = await supabase.rpc('pagamentos_pendentes_reativar_listar')
      if (error) throw new Error(error.message)
      return (data ?? []) as PagamentoPendente[]
    },
  })
}

/** Número do ORÇAMENTO que o cliente viu (PDF/checkout) por pedido, para os textos de reativação.
 * Sem orçamento, o banco devolve o número do pedido. Enquanto carrega, devolve `undefined` (a tela não envia). */
export function useOrcamentoNumeros(orderIds: string[]) {
  const ids = [...new Set(orderIds)].sort()
  return useQuery({
    queryKey: ['orcamento_numeros_dos_pedidos', ids],
    enabled: ids.length > 0,
    queryFn: async (): Promise<Map<string, string>> => {
      const { data, error } = await supabase.rpc('orcamento_numeros_dos_pedidos', { p_orders: ids })
      if (error) throw new Error(error.message)
      return new Map(((data ?? []) as { order_id: string; numero: string }[]).map((r) => [r.order_id, r.numero]))
    },
  })
}

/** Registra que uma reativação foi enviada (histórico, para não reenviar e incomodar de novo). */
export function useRegistrarReativacao() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (v: { orderId: string; conversationId: string; stage: string; canal: 'template' | 'livre'; templateName?: string }) => {
      const { data: userData } = await supabase.auth.getUser()
      const { error } = await supabase.from('reativacoes_enviadas').insert({
        order_id: v.orderId,
        conversation_id: v.conversationId,
        stage: v.stage,
        canal: v.canal,
        template_name: v.templateName ?? null,
        enviado_por: userData.user?.id ?? null,
      })
      if (error) throw new Error(error.message)
    },
    onSettled: () => void qc.invalidateQueries({ queryKey: ['pagamentos_pendentes_reativar'] }),
  })
}

// ---------------------------------------------------------------- reativação do dia
export interface ReativarHoje {
  conversation_id: string
  contact_name: string | null
  wa_id: string
  last_inbound_at: string | null
  /** Pedido em aberto (não pago) do contato, se houver. Quem só pediu orçamento vem sem pedido. */
  order_id: string | null
  number: number | null
  stage: 'cotando' | 'arte_sem_pagamento' | 'aguardando_pagamento' | null
  title: string | null
  total: number
  payment_link: string | null
  /** A Laura já mandou follow-up automático hoje: desde o Lote 2 bloqueia (1 proativa por dia, conferido no servidor). */
  laura_hoje: boolean
  /** Uma linha resumida de quem é a pessoa: empresa, produto e situação. */
  perfil: string
}

/** Conversas em que o cliente escreveu desde a meia-noite de Brasília. O banco já tira perdidos, opt-out, quem já pagou
 * algum pedido, quem JÁ FOI REATIVADO hoje e números de teste. */
export function useReativarHoje() {
  return useQuery({
    queryKey: ['reativar_hoje'],
    queryFn: async (): Promise<ReativarHoje[]> => {
      const { data, error } = await supabase.rpc('reativar_hoje_listar')
      if (error) throw new Error(error.message)
      return (data ?? []) as ReativarHoje[]
    },
  })
}
