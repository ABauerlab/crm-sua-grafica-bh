// Lote C: fila "Ligar agora". Funções puras (sem imports) usadas pela tela e pelo teste de contratos.
export type CategoriaLigacao = 'aguardando_pagamento' | 'parado_arte' | 'orcamento_quente'
export type AcaoLigacao = 'ligou_retornar' | 'reativado' | 'descartado'

export interface LinhaLigacao {
  categoria: CategoriaLigacao
  prioridade: number
  order_id: string
  conversation_id: string
  contact_id: string
  nome: string | null
  telefone: string
  titulo: string | null
  item_principal: string | null
  quantidade: number | null
  itens: number
  total: number
  etapa: string
  numero_orcamento: string | null
  parado_desde: string
  horas_parado: number
  ultima_msg_cliente: string | null
  ultima_msg_equipe: string | null
  ligacoes: number
  ultima_acao: string | null
  ultima_acao_em: string | null
}

export const CATEGORIAS_LIGACAO: { value: CategoriaLigacao; label: string; curto: string; dica: string }[] = [
  { value: 'aguardando_pagamento', label: 'Aguardando pagamento', curto: 'Pagamento', dica: 'Link ou orçamento gerado e ainda não pago. Prioridade máxima.' },
  { value: 'parado_arte', label: 'Parado na arte', curto: 'Arte', dica: 'Aceitou o orçamento e travou antes de mandar os arquivos (padrão Duarte).' },
  { value: 'orcamento_quente', label: 'Orçamento quente', curto: 'Orçamento', dica: 'Recebeu a cotação nas últimas 72 h e esfriou.' },
]

export const ETAPA_PARADA: Record<string, string> = {
  novo: 'Orçamento em montagem',
  cotando: 'Orçamento enviado',
  arte_sem_pagamento: 'Arte sem pagamento',
  aguardando_pagamento: 'Aguardando pagamento',
}

/** Só os dígitos do telefone, sempre com 55 na frente. */
export function telefoneDigitos(waId: string): string {
  const d = String(waId ?? '').replace(/\D/g, '')
  return d.startsWith('55') ? d : `55${d}`
}

/** Link tel: para discar direto (E.164). */
export function telHref(waId: string): string {
  return `tel:+${telefoneDigitos(waId)}`
}

/** (31) 98489-1672, sem o 55, para ler e ditar. */
export function telefoneBonito(waId: string): string {
  const d = telefoneDigitos(waId).slice(2)
  const m = /^(\d{2})(9?\d{4})(\d{4})$/.exec(d)
  return m ? `(${m[1]}) ${m[2]}-${m[3]}` : `+${telefoneDigitos(waId)}`
}

/** "há 3 h", "há 2 dias", "há 40 min". */
export function tempoParado(horas: number): string {
  const h = Number(horas)
  if (!Number.isFinite(h) || h < 0) return 'agora'
  if (h < 1) return `há ${Math.max(1, Math.round(h * 60))} min`
  if (h < 48) return `há ${Math.round(h)} h`
  return `há ${Math.round(h / 24)} dias`
}

const brl = (v: number) => v.toLocaleString('pt-BR', { style: 'currency', currency: 'BRL' })

/** Resumo curto e objetivo, montado só com dados reais do pedido. */
export function resumoLigacao(l: Pick<LinhaLigacao, 'item_principal' | 'quantidade' | 'itens' | 'total' | 'etapa' | 'horas_parado' | 'titulo' | 'ligacoes'>): string {
  const produto = (l.item_principal ?? l.titulo ?? 'Pedido').trim()
  const qtd = l.quantidade && l.quantidade > 1 ? `${l.quantidade}x ` : ''
  const mais = l.itens > 1 ? ` (+${l.itens - 1} ${l.itens - 1 === 1 ? 'item' : 'itens'})` : ''
  const etapa = ETAPA_PARADA[l.etapa] ?? l.etapa
  const lig = l.ligacoes > 0 ? ` · já ligou ${l.ligacoes}x` : ''
  return `${qtd}${produto}${mais} · ${brl(l.total)} · parou em "${etapa}" ${tempoParado(l.horas_parado)}${lig}`
}

export const SNOOZE_OPCOES: { horas: number; label: string }[] = [
  { horas: 2, label: 'Em 2 horas' },
  { horas: 24, label: 'Amanhã' },
  { horas: 72, label: 'Em 3 dias' },
]

/** Separa em abas e mantém a ordem que o banco já entregou (prioridade, depois valor). */
export function agruparPorCategoria(linhas: LinhaLigacao[]): Record<CategoriaLigacao, LinhaLigacao[]> {
  const out: Record<CategoriaLigacao, LinhaLigacao[]> = { aguardando_pagamento: [], parado_arte: [], orcamento_quente: [] }
  for (const l of linhas) out[l.categoria]?.push(l)
  return out
}
