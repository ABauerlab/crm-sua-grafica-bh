import { supabase } from './supabase'

interface RenovarResposta {
  ok: boolean
  link?: string
  mensagem?: string
}

/**
 * Valida e renova o link /pagar do pedido NO BANCO antes de qualquer envio (reativação, follow-up, botão Link).
 * Devolve o endereço vivo (o mesmo token, com validade e valor atuais). Se o banco recusar (ex.: trava de lucro),
 * lança uma mensagem em português e o envio não acontece.
 */
export async function renovarLinkPagar(orderId: string): Promise<string> {
  const { data, error } = await supabase.rpc('link_pagar_renovar_para_envio', { p_order: orderId })
  if (error) throw new Error('Não foi possível conferir o link de pagamento. Tente de novo.')
  const r = data as RenovarResposta | null
  if (!r?.ok || !r.link) throw new Error(r?.mensagem || 'O pedido não tem link de pagamento válido.')
  return r.link
}
