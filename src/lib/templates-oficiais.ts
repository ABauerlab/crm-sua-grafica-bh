/**
 * Lote 3 (11/12/2026): ÚNICA lista de templates do WhatsApp que o CRM pode usar.
 * Espelha o `templates_cache` APROVADO na Meta (snapshot de 11/12/2026) e é a mesma de
 * `supabase/functions/_shared/templates.ts`. O `npm test` (contratos) falha se o código citar um template fora daqui,
 * e a tela Templates avisa se algum destes deixar de estar aprovado.
 * Para incluir um template novo: aprovar na Meta, sincronizar na tela Templates e acrescentar aqui e no _shared.
 */

export type CategoriaTemplate = 'UTILITY' | 'MARKETING'

export interface TemplateOficial {
  name: string
  language: 'pt_BR'
  category: CategoriaTemplate
  /** quantidade de variáveis {{n}} do corpo */
  vars: number
}

export const TEMPLATES_OFICIAIS = [
  { name: 'alerta_atencao_dono', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'aprovacao_arte', language: 'pt_BR', category: 'UTILITY', vars: 1 },
  { name: 'arte_previa_disponivel', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'atualizacao_pedido', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'condicao_especial_orcamento', language: 'pt_BR', category: 'MARKETING', vars: 4 },
  { name: 'novidade_promocao', language: 'pt_BR', category: 'MARKETING', vars: 2 },
  { name: 'orcamento_lembrete_pedido', language: 'pt_BR', category: 'UTILITY', vars: 6 },
  { name: 'orcamento_pronto', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'orcamento_vence_hoje', language: 'pt_BR', category: 'MARKETING', vars: 3 },
  { name: 'pagamento_pendente', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'pedido_pago_confirmacao', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'pedido_pago_confirmacao_v2', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'pedido_pago_dono', language: 'pt_BR', category: 'UTILITY', vars: 6 },
  { name: 'pedido_pronto', language: 'pt_BR', category: 'UTILITY', vars: 2 },
  { name: 'pedido_pronto_retirada', language: 'pt_BR', category: 'UTILITY', vars: 2 },
  { name: 'pedido_saiu_entrega', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'avaliacao_google_pos_entrega', language: 'pt_BR', category: 'UTILITY', vars: 3 },
  { name: 'felicitacao_fim_de_ano_2026', language: 'pt_BR', category: 'MARKETING', vars: 1 },
  { name: 'pos_venda_avaliacao', language: 'pt_BR', category: 'MARKETING', vars: 2 },
  { name: 'pos_venda_satisfacao', language: 'pt_BR', category: 'UTILITY', vars: 2 },
  { name: 'recompra_lembrete', language: 'pt_BR', category: 'MARKETING', vars: 2 },
  { name: 'retomar_orcamento', language: 'pt_BR', category: 'MARKETING', vars: 2 },
  { name: 'retorno_combinado', language: 'pt_BR', category: 'UTILITY', vars: 2 },
  { name: 'ultima_chance_orcamento', language: 'pt_BR', category: 'MARKETING', vars: 2 },
] as const satisfies readonly TemplateOficial[]

export type NomeTemplate = (typeof TEMPLATES_OFICIAIS)[number]['name']

/** Intenção do CRM -> template aprovado (utilidade, sem oferta). */
export const TEMPLATE_POR_INTENCAO = {
  /** aviso livre do operador e "reabrir a conversa": "Olá, {{1}}! Atualização do seu pedido {{2}} na Sua Gráfica BH: {{3}}." */
  aviso: 'atualizacao_pedido',
  /** pedido pronto, cliente vai retirar na Praça Sete */
  pronto_retirada: 'pedido_pronto_retirada',
  /** pedido pronto com envio ou entrega ainda a combinar */
  pronto_entrega: 'pedido_pronto',
  /** confirmação do pagamento ao cliente */
  pago: 'pedido_pago_confirmacao_v2',
} as const satisfies Record<string, NomeTemplate>

export function templateOficial(name: string): TemplateOficial | undefined {
  return TEMPLATES_OFICIAIS.find((t) => t.name === name)
}

/** Nomes usados pelo CRM que não estão aprovados no cache atual (para o alerta da tela Templates). */
export function templatesForaDoCache(cache: { name: string; status: string }[]): string[] {
  const aprovados = new Set(cache.filter((t) => t.status === 'APPROVED').map((t) => t.name))
  return TEMPLATES_OFICIAIS.map((t) => t.name).filter((n) => !aprovados.has(n))
}
