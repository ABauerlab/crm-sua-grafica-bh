import { windowInfo } from '@/lib/window'
import { TEMPLATE_POR_INTENCAO } from '@/lib/templates-oficiais'

/**
 * Avisos do operador ao cliente (pedido pronto, reabrir a conversa, orientação de Pix).
 * Lote 3 (11/12/2026): o antigo template de aviso operacional nunca foi aprovado pela Meta. Com a janela fechada
 * sai SEMPRE um template aprovado de utilidade (sem oferta): atualizacao_pedido, pedido_pronto ou pedido_pronto_retirada.
 */
export type IntencaoAviso = 'aviso' | 'pronto_retirada' | 'pronto_entrega'

/** O WhatsApp não aceita quebra de linha nem 4 espaços seguidos em variável de template. */
export const limparVariavel = (t: string) => t.replace(/\s*\n+\s*/g, ' ').replace(/ {2,}/g, ' ').trim()

export const primeiroNome = (nome: string | null | undefined) => (nome?.trim().split(/\s+/)[0]) || 'tudo bem'

export const ENDERECO_RETIRADA = 'Rua Rio de Janeiro, 462, sala 2217, Edifício Helena Passig (Praça Sete)'

/**
 * Texto do aviso de pedido pronto. Lote Extra 2: pedido com envio NUNCA cita a retirada na Praça Sete.
 * Lote 3: frete ainda não pago (sem entrega escolhida ou retirada) -> oferece as opções reais, sem inventar valor.
 */
export function textoPedidoPronto(entrega: string | null, opts: { fretePago?: boolean; pedido?: string } = {}): string {
  const ref = opts.pedido ? ` ${opts.pedido}` : ''
  if (entrega === 'correios') return `Seu pedido${ref} está pronto e embalado, e já vai ser postado. Assim que sair, mandamos o código de rastreio por aqui.`
  if (entrega === 'motoboy') {
    return opts.fretePago
      ? `Seu pedido${ref} está pronto e embalado, e já vamos combinar a entrega no seu endereço por aqui.`
      : `Seu pedido${ref} está pronto e embalado! A entrega é grátis aqui no Centro de BH. Qual o melhor horário pra gente levar?`
  }
  if (entrega === 'uber') return `Seu pedido${ref} está pronto e embalado, e já vamos combinar a entrega por aplicativo por aqui. A corrida é cotada na hora, antes de sair.`
  return (
    `Seu pedido${ref} está pronto e embalado! Como prefere receber? ` +
    `1) Retirada agendada na ${ENDERECO_RETIRADA}, sem custo. ` +
    '2) Entrega grátis nos bairros centrais de BH. ' +
    '3) Entrega em outros bairros de BH e região metropolitana por motoboy ou aplicativo, com o valor cotado antes. ' +
    '4) Envio pelos Correios, com o frete cotado antes. Me fala qual fica melhor pra você.'
  )
}

/** Template certo para o pedido pronto: retirada escolhida usa o de retirada; o resto pede para combinar. */
export function intencaoPronto(entrega: string | null): IntencaoAviso {
  return entrega === 'retirada' ? 'pronto_retirada' : 'pronto_entrega'
}

/** Variáveis do template de cada intenção. */
export function variaveisTemplate(intencao: IntencaoAviso, nome: string | null | undefined, detalhe: string, pedido?: string): string[] {
  const ref = limparVariavel(pedido || '') || 'em andamento'
  if (intencao === 'aviso') return [primeiroNome(nome), ref, limparVariavel(detalhe)]
  return [primeiroNome(nome), ref]
}

/**
 * Corpo que será enviado: texto livre com a janela aberta, ou o template aprovado quando fechada.
 * Com a janela fechada o texto completo (ex.: as opções de entrega) vai quando o cliente responder.
 */
export function montarAviso(
  conv: { last_inbound_at: string | null; ad_window_until?: string | null } | null,
  nome: string | null | undefined,
  detalhe: string,
  opts: { intencao?: IntencaoAviso; pedido?: string } = {},
) {
  const aberta = !!conv && windowInfo(conv).open
  const intencao = opts.intencao ?? 'aviso'
  const d = limparVariavel(detalhe)
  const template = TEMPLATE_POR_INTENCAO[intencao]
  return aberta
    ? { aberta, template: null, body: { text: `Olá, ${primeiroNome(nome)}! ${d}` } as Record<string, unknown> & { variables?: string[] } }
    : { aberta, template, body: { template_name: template, language: 'pt_BR', variables: variaveisTemplate(intencao, nome, detalhe, opts.pedido) } as Record<string, unknown> & { variables?: string[] } }
}

/** Prévia do template como o cliente vai ler. */
export function previaTemplate(intencao: IntencaoAviso, vars: string[]): string {
  if (intencao === 'aviso') return `Olá, ${vars[0]}! Atualização do seu pedido ${vars[1]} na Sua Gráfica BH: ${vars[2] || '(sua mensagem)'}. Qualquer dúvida, é só responder esta mensagem.`
  if (intencao === 'pronto_retirada') return `Oi, ${vars[0]}! Seu pedido ${vars[1]} está pronto para retirada. Endereço: R. Rio de Janeiro, 462, 22º andar, Sala 2217, Centro, Belo Horizonte. Atendimento: segunda a quinta das 9h às 17h e sexta das 9h às 18h30. Quando chegar, é só avisar por aqui.`
  return `Olá ${vars[0]}, seu pedido ${vars[1]} está pronto! Responda esta mensagem para combinar a retirada ou a entrega.`
}
