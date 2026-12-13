import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'
import { requireEnv } from './http.ts'

// ÚNICO ponto de envio de WhatsApp da prospecção (botão de 1 clique e disparo automático). Reserva pelas travas do banco antes de falar
// com a Meta, cancela se a Meta recusar e confirma depois. Só o template aprovado sai daqui.
const GRAPH = 'https://graph.facebook.com/v21.0'
const TEMPLATE = 'prospeccao_evento_b2b'
// Erros da Meta que indicam risco para a qualidade ou o limite do número: o disparo automático é desligado na hora.
const CODIGOS_QUALIDADE = [130429, 131048, 131049, 131056, 368, 130472]

export type ResultadoEnvio = { status: number; body: Record<string, unknown> }

export async function enviarProspeccao(db: SupabaseClient, expositorId: string, por: string | null): Promise<ResultadoEnvio> {
  const env = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID')
  if (!env) return { status: 500, body: { error: 'Integração com o WhatsApp não configurada no servidor.' } }

  // o template precisa estar aprovado pela Meta (a lista vem do cache sincronizado)
  const { data: tpl } = await db.from('templates_cache').select('name, language, status, category, body').eq('name', TEMPLATE).eq('language', 'pt_BR').maybeSingle()
  if (!tpl) return { status: 409, body: { error: 'O template de prospecção ainda não existe no cache. Sincronize os templates em Templates.', code: 'template_nao_aprovado' } }
  if (tpl.status !== 'APPROVED') {
    return { status: 409, body: { error: `O template de prospecção ainda não foi aprovado pela Meta (status: ${tpl.status ?? 'desconhecido'}). Assim que for aprovado, sincronize os templates e o botão libera.`, code: 'template_nao_aprovado' } }
  }

  const { data: rv, error: rvErr } = await db.rpc('prospeccao_disparo_reservar', { p_expositor_id: expositorId, p_por: por })
  if (rvErr) return { status: 500, body: { error: 'Não foi possível conferir as travas do disparo. Tente novamente.' } }
  const r = rv as { ok?: boolean; motivo?: string; mensagem?: string; disparo_id?: string; wa_id?: string; variaveis?: string[] } | null
  if (!r?.ok || !r.disparo_id || !r.wa_id) return { status: 409, body: { error: r?.mensagem ?? 'Disparo bloqueado.', code: r?.motivo ?? 'bloqueado' } }
  const vars = (r.variaveis ?? []).map((v) => String(v))

  let res: Response
  try {
    res = await fetch(`${GRAPH}/${env.WHATSAPP_PHONE_NUMBER_ID}/messages`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${env.WHATSAPP_TOKEN}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        messaging_product: 'whatsapp', to: r.wa_id, type: 'template',
        template: { name: TEMPLATE, language: { code: 'pt_BR' }, components: [{ type: 'body', parameters: vars.map((v) => ({ type: 'text', text: v })) }] },
      }),
      signal: AbortSignal.timeout(20_000),
    })
  } catch {
    await db.rpc('prospeccao_disparo_cancelar', { p_disparo_id: r.disparo_id })
    return { status: 502, body: { error: 'Não foi possível falar com a API do WhatsApp. Nada foi enviado; tente de novo.' } }
  }
  const result = await res.json().catch(() => ({}))
  if (!res.ok) {
    // a Meta recusou: libera a reserva (o telefone não conta como prospectado e a vaga do dia volta)
    await db.rpc('prospeccao_disparo_cancelar', { p_disparo_id: r.disparo_id })
    const code = Number(result?.error?.code)
    console.error('Prospecção recusada pela Meta:', code)
    if (code === 131026) await db.rpc('prospeccao_expositor_invalido', { p_expositor_id: expositorId })
    if (CODIGOS_QUALIDADE.includes(code)) {
      await db.rpc('prospeccao_circuito_abrir', { p_motivo: `A Meta devolveu o erro ${code} (qualidade ou limite do número).` })
    }
    const msg = code === 131026 ? 'O número não tem WhatsApp.' : code === 132001 ? 'Template não aprovado nesse idioma.' : code === 190 ? 'Token do WhatsApp inválido ou expirado. Avise o administrador.' : `A Meta recusou o envio (${code || 'erro'}).`
    return { status: 502, body: { error: msg, meta_code: code || null } }
  }
  const waMessageId = String(result?.messages?.[0]?.id ?? '')
  const corpo = (tpl.body ?? '').replace(/\{\{(\d+)\}\}/g, (_m: string, n: string) => vars[Number(n) - 1] ?? '')
  const { data: cf, error: cfErr } = await db.rpc('prospeccao_disparo_confirmar', { p_disparo_id: r.disparo_id, p_wa_message_id: waMessageId, p_corpo: corpo })
  if (cfErr) {
    // enviou, mas o registro falhou: marca como enviado para a trava de duplicidade continuar valendo
    console.error('Prospecção enviada, mas falhou ao registrar:', cfErr.message)
    await db.from('prospeccao_disparos').update({ status: 'enviado', enviado_em: new Date().toISOString(), wa_message_id: waMessageId }).eq('id', r.disparo_id)
    return { status: 200, body: { ok: true, aviso: 'Mensagem enviada, mas o registro no CRM falhou. Confira a Inbox.' } }
  }
  const c = cf as { conversation_id?: string } | null
  return { status: 200, body: { ok: true, conversation_id: c?.conversation_id ?? null, mensagem: 'Prospecção enviada. Se o expositor responder, a Laura assume o atendimento.' } }
}
