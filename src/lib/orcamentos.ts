export type OrcamentoStatus = 'rascunho' | 'enviado' | 'aceito' | 'pago' | 'expirado' | 'perdido' | 'cancelado'

export interface Orcamento {
  id: string
  numero: number
  order_id: string | null
  contact_id: string
  conversation_id: string | null
  origem_id: string | null
  status: OrcamentoStatus
  subtotal: number
  arte_modo: 'nenhuma' | 'cliente' | 'paga' | 'com_frete'
  arte_valor: number
  frete_modo: 'retirada' | 'bike_gratis' | 'uber_cliente'
  desconto_valor: number
  total: number
  validade_ate: string | null
  data_prevista: string | null
  regra_preco: string | null
  confianca_preco: 'alta' | 'media' | 'baixa' | null
  margem_liquida_pct: number | null
  lucro_liquido: number | null
  pdf_path: string | null
  pdf_gerado_em: string | null
  pdf_enviado_em: string | null
  link_pagamento: string | null
  teste: boolean
  criado_em: string
  motivo_perda: MotivoPerda | null
  motivo_perda_em: string | null
  motivo_perda_obs: string | null
  /** padrao: soma dos itens. comparativo: opções x tiragens em orcamento_cenarios, sem total (nunca soma cenários). */
  modo?: 'padrao' | 'comparativo'
  comparativo_enviado_em?: string | null
}

/** Uma tiragem de uma opção do orçamento comparativo (orcamento_cenarios). Lucro e piso só para o dono. */
export interface OrcamentoCenario {
  id: string
  orcamento_id: string
  grupo_opcao: number
  titulo_opcao: string
  ordem: number
  recomendada: boolean
  sku: string
  descricao: string | null
  especificacao: string | null
  quantidade: number
  unidades: number | null
  valor_unitario: number | null
  preco_total: number
  lucro_liquido: number | null
  lucro_bruto: number | null
  piso: number | null
  prazo_dias: number | null
  data_pronto: string | null
  escolhido_em: string | null
}

/** Aviso fixo do comparativo (o mesmo do PDF, em supabase/functions/_shared/orcamento-html.ts). */
export const AVISO_COMPARATIVO = 'Valores por cenário. Escolha uma opção para gerarmos o pedido e o link de pagamento.'

/** Faixa do comparativo para listas e cards: nunca "R$ 0,00". */
export function faixaComparativo(valores: number[], fmt: (n: number) => string): string {
  const v = valores.filter((n) => Number.isFinite(n) && n > 0)
  if (!v.length) return 'Sem cenários'
  const min = Math.min(...v)
  const max = Math.max(...v)
  return Math.abs(max - min) < 0.01 ? fmt(min) : `${fmt(min)} a ${fmt(max)}`
}

/** Agrupa os cenários por opção, na ordem da opção e da tiragem. */
export function agruparCenarios(cenarios: OrcamentoCenario[]): { grupo: number; titulo: string; recomendada: boolean; tiragens: OrcamentoCenario[] }[] {
  const mapa = new Map<number, OrcamentoCenario[]>()
  for (const c of cenarios) mapa.set(c.grupo_opcao, [...(mapa.get(c.grupo_opcao) ?? []), c])
  return [...mapa.entries()]
    .sort((a, b) => a[0] - b[0])
    .map(([grupo, t]) => {
      const tiragens = [...t].sort((a, b) => a.ordem - b.ordem)
      return { grupo, titulo: tiragens[0]?.titulo_opcao ?? `Opção ${grupo}`, recomendada: tiragens.some((x) => x.recomendada), tiragens }
    })
}

export type MotivoPerda = 'preco' | 'prazo' | 'sumiu' | 'decidiu_depois' | 'abandonou_checkout' | 'sem_resposta_ciclo' | 'outro'

export const MOTIVO_PERDA: Record<MotivoPerda, string> = {
  preco: 'Preço',
  prazo: 'Prazo',
  sumiu: 'Sumiu, não respondeu',
  decidiu_depois: 'Vai decidir depois',
  abandonou_checkout: 'Abandonou o pagamento',
  sem_resposta_ciclo: 'Sem resposta aos 3 toques',
  outro: 'Outro',
}

/** Motivos que o atendente escolhe à mão (os mesmos que contato_marcar_perdido, pedido_registrar_perda e
 *  orcamento_registrar_perda aceitam). sem_resposta_ciclo é só automático (fim da cadência de follow-up). */
export const MOTIVOS_PERDA_MANUAIS: MotivoPerda[] = ['preco', 'prazo', 'sumiu', 'decidiu_depois', 'abandonou_checkout', 'outro']

export const ORCAMENTO_STATUS: Record<OrcamentoStatus, { label: string; chip: string }> = {
  rascunho: { label: 'Rascunho', chip: 'bg-ink/10 text-ink' },
  enviado: { label: 'Enviado', chip: 'bg-brand-cyan/15 text-ink' },
  aceito: { label: 'Aceito', chip: 'bg-brand-yellow/30 text-ink' },
  pago: { label: 'Pago', chip: 'bg-brand-green/10 text-brand-green' },
  expirado: { label: 'Vencido', chip: 'bg-brand-red/10 text-brand-red' },
  perdido: { label: 'Perdido', chip: 'bg-brand-red/10 text-brand-red' },
  cancelado: { label: 'Cancelado', chip: 'bg-ink/10 text-ink' },
}

export const orcamentoNumero = (n: number) => `SG-${String(n).padStart(4, '0')}`

export const REGRA_PRECO: Record<string, string> = {
  mercado: 'Pesquisa de mercado',
  mercado_com_ancora_vendas: 'Mercado + vendas anteriores',
  historico_vendas: 'Vendas anteriores',
  custo_x_multiplicador: 'Custo x multiplicador (sem mercado)',
  piso: 'Piso de lucro',
}

export const CONFIANCA_PRECO: Record<string, string> = { alta: 'Alta', media: 'Média', baixa: 'Baixa' }

export const ARTE_LABEL: Record<Orcamento['arte_modo'], string> = { nenhuma: 'Arte a definir', cliente: 'Arte do cliente', paga: 'Criação de arte', com_frete: 'Arte com frete grátis' }
