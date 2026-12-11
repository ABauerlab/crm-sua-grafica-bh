import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { invokeFunction } from '@/lib/api'
import type { Orcamento, OrcamentoCenario } from '@/lib/orcamentos'
import { supabase } from '@/lib/supabase'

const COLUNAS =
  'id, numero, order_id, contact_id, conversation_id, origem_id, status, subtotal, arte_modo, arte_valor, frete_modo, desconto_valor, total, validade_ate, data_prevista, regra_preco, confianca_preco, margem_liquida_pct, lucro_liquido, pdf_path, pdf_gerado_em, pdf_enviado_em, link_pagamento, teste, criado_em, motivo_perda, motivo_perda_em, motivo_perda_obs, modo, comparativo_enviado_em'

/** Orçamentos perdidos (sem teste) com o nome do contato, para a coluna Perdidos do Kanban. */
export interface OrcamentoPerdido extends Orcamento {
  contact: { name: string | null; phone: string | null } | null
}

export function useOrcamentosPerdidos() {
  return useQuery({
    queryKey: ['orcamentos-perdidos'],
    queryFn: async (): Promise<OrcamentoPerdido[]> => {
      const { data, error } = await supabase
        .from('orcamentos')
        .select(`${COLUNAS}, contact:contacts(name, phone)`)
        .eq('status', 'perdido')
        .eq('teste', false)
        .order('motivo_perda_em', { ascending: false })
        .limit(200)
      if (error) throw error
      return data as unknown as OrcamentoPerdido[]
    },
  })
}

const MENSAGEM_PERDA: Record<string, string> = {
  motivo_invalido: 'Escolha um motivo da lista.',
  obs_obrigatoria: 'Quando o motivo é Outro, escreva a observação.',
  orcamento_pago: 'Orçamento pago não pode ser marcado como perdido.',
  nao_encontrado: 'Orçamento não encontrado.',
}

export function useRegistrarPerda() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (v: { orcamentoId: string; motivo: string; obs: string | null }) => {
      const { data, error } = await supabase.rpc('orcamento_registrar_perda', { p_orcamento: v.orcamentoId, p_motivo: v.motivo, p_obs: v.obs })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; motivo?: string }
      if (!r.ok) throw new Error(MENSAGEM_PERDA[r.motivo ?? ''] ?? 'Não foi possível marcar como perdido.')
      return r
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['orcamentos'] })
      qc.invalidateQueries({ queryKey: ['orcamentos-perdidos'] })
    },
  })
}

/** Orçamentos do pedido, mais os do mesmo contato que ainda não têm pedido ligado (o pedido nasce quando o link é gerado). */
export function useOrcamentosDoPedido(orderId: string, contactId: string) {
  return useQuery({
    queryKey: ['orcamentos', orderId],
    enabled: !!orderId,
    queryFn: async (): Promise<Orcamento[]> => {
      const { data, error } = await supabase
        .from('orcamentos')
        .select(COLUNAS)
        .or(`order_id.eq.${orderId},and(order_id.is.null,contact_id.eq.${contactId})`)
        .order('criado_em', { ascending: false })
        .limit(30)
      if (error) throw error
      return data as Orcamento[]
    },
  })
}

interface Reenvio {
  ok: boolean
  numero: string
  renovado: boolean
  enviado: boolean
  pdf_url?: string
  ja_enviado?: boolean
}

/** Gera o PDF de novo se algo mudou (ou reaproveita) e envia como documento no WhatsApp. Orçamento vencido vira um novo, recalculado. */
export function useReenviarOrcamento() {
  const qc = useQueryClient()
  return useMutation({
    /** texto: a legenda exata que o cliente vai ler (a mesma mostrada na confirmação) */
    mutationFn: (v: { orcamentoId: string; texto: string }) =>
      invokeFunction<Reenvio>('orcamento-pdf', { orcamento_id: v.orcamentoId, acao: 'reenviar', texto: v.texto }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['orcamentos'] })
      qc.invalidateQueries({ queryKey: ['orders'] })
    },
  })
}

/** Gera (ou reaproveita) o PDF para conferir antes do envio. Não envia nada ao cliente. */
export function usePreverOrcamento() {
  return useMutation({
    mutationFn: (orcamentoId: string) => invokeFunction<Reenvio>('orcamento-pdf', { orcamento_id: orcamentoId, acao: 'gerar' }),
  })
}

/** Só gera (ou reaproveita) o PDF e guarda no pedido, sem enviar nada ao cliente. `forcar` = botão "Regerar PDF" (Lote 3). */
export function useGerarPdfOrcamento() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: (arg: string | { id: string; forcar: boolean }) =>
      invokeFunction<Reenvio>('orcamento-pdf', typeof arg === 'string' ? { orcamento_id: arg, acao: 'gerar' } : { orcamento_id: arg.id, acao: 'gerar', forcar: arg.forcar }),
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['orcamentos'] })
      qc.invalidateQueries({ queryKey: ['orcamento_pdf_situacao'] })
    },
  })
}

/** Lote 3: selo "PDF desatualizado" (itens, valores, cliente, entrega ou data mudaram depois do PDF). */
export function usePdfSituacao(ids: string[]) {
  const chave = [...ids].sort()
  return useQuery({
    queryKey: ['orcamento_pdf_situacao', chave],
    enabled: chave.length > 0,
    queryFn: async (): Promise<Set<string>> => {
      const { data, error } = await supabase.rpc('orcamento_pdf_situacao', { p_orcamentos: chave })
      if (error) throw new Error(error.message)
      return new Set(((data ?? []) as { orcamento_id: string; desatualizado: boolean }[]).filter((r) => r.desatualizado).map((r) => r.orcamento_id))
    },
  })
}

/** Link assinado de 5 minutos para abrir o PDF (o arquivo fica em bucket privado). */
export async function abrirPdfOrcamento(path: string): Promise<void> {
  const { data, error } = await supabase.storage.from('orcamentos').createSignedUrl(path, 300)
  if (error || !data?.signedUrl) throw new Error('Não foi possível abrir o PDF.')
  window.open(data.signedUrl, '_blank', 'noopener')
}

/** Pedido manual: validade do orçamento (dia, vale até 23:59 de Brasília) e data de entrega prevista. Vazio limpa o campo. */
export function useDefinirPrazosOrcamento() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (v: { orcamentoId: string; validadeDia: string; dataPrevista: string }) => {
      const validade = v.validadeDia ? new Date(`${v.validadeDia}T23:59:00-03:00`).toISOString() : null
      const { error } = await supabase.rpc('orcamento_definir_prazos', { p_orcamento: v.orcamentoId, p_validade_ate: validade, p_data_prevista: v.dataPrevista || null })
      if (error) throw new Error(error.message)
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ['orcamentos'] }),
  })
}

/** Cenários dos orçamentos comparativos da lista (uma consulta só). */
export function useCenariosComparativos(orcamentoIds: string[]) {
  const ids = [...orcamentoIds].sort()
  return useQuery({
    queryKey: ['orcamento-cenarios', ids],
    enabled: ids.length > 0,
    queryFn: async (): Promise<OrcamentoCenario[]> => {
      const { data, error } = await supabase
        .from('orcamento_cenarios')
        .select('id, orcamento_id, grupo_opcao, titulo_opcao, ordem, recomendada, sku, descricao, especificacao, quantidade, unidades, valor_unitario, preco_total, lucro_liquido, lucro_bruto, piso, prazo_dias, data_pronto, escolhido_em')
        .in('orcamento_id', ids)
        .order('grupo_opcao')
        .order('ordem')
      if (error) throw error
      return data as OrcamentoCenario[]
    },
  })
}

export interface CenarioPrevia {
  ok: boolean
  motivo?: string
  sku: string
  descricao?: string
  especificacao?: string
  quantidade?: number
  unidades?: number
  preco_total?: number
  valor_unitario?: number
  lucro_liquido?: number
  lucro_bruto?: number
  piso?: number
  prazo_dias?: number | null
  data_pronto?: string | null
}

/** Prévia de uma tiragem pela regra oficial (planilha + travas de lucro), antes de salvar. */
export function useCenarioPrevia(sku: string, quantidade: number) {
  return useQuery({
    queryKey: ['orcamento-cenario-previa', sku, quantidade],
    enabled: !!sku && quantidade >= 1,
    staleTime: 60_000,
    queryFn: async (): Promise<CenarioPrevia> => {
      const { data, error } = await supabase.rpc('orcamento_cenario_previa', { p_sku: sku, p_quantidade: quantidade })
      if (error) throw new Error(error.message)
      return data as CenarioPrevia
    },
  })
}

export interface OpcaoComparativoInput {
  titulo: string
  recomendada: boolean
  tiragens: { sku: string; quantidade: number }[]
}

/** Cria (ou recalcula, com orcamentoId) o orçamento comparativo. Preço, prazo e lucro vêm do banco. */
export function useSalvarComparativo() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (v: { contactId: string; opcoes: OpcaoComparativoInput[]; orcamentoId?: string | null }) => {
      const { data, error } = await supabase.rpc('orcamento_comparativo_salvar', { p_contact: v.contactId, p_opcoes: v.opcoes, p_orcamento: v.orcamentoId ?? null })
      if (error) throw new Error(error.message)
      return data as { ok: boolean; orcamento_id: string; numero: string; cenarios: number; opcoes: number }
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['orcamentos'] })
      qc.invalidateQueries({ queryKey: ['orcamento-cenarios'] })
    },
  })
}

/** Escolhe um cenário: o comparativo vira orçamento padrão com 1 item e segue o fluxo normal (PDF final + link). */
export function useEscolherCenario() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (v: { orcamentoId: string; cenarioId: string }) => {
      const { data, error } = await supabase.rpc('orcamento_comparativo_escolher', { p_orcamento: v.orcamentoId, p_cenario_id: v.cenarioId })
      if (error) throw new Error(error.message)
      return data as { ok: boolean; numero: string; total: number; preco_atualizado: boolean }
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['orcamentos'] })
      qc.invalidateQueries({ queryKey: ['orcamento-cenarios'] })
      qc.invalidateQueries({ queryKey: ['orders'] })
    },
  })
}
