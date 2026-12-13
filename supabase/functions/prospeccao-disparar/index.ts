import { corsHeaders, json, requireEnv, requireStaff, serviceClient } from '../_shared/http.ts'

// Ponte segura entre o CRM (/prospeccao) e os workflows do n8n (PROSP-1 radar, PROSP-2 extrator).
// Só equipe logada. As URLs e o token dos webhooks ficam em segredos; nada disso vai ao front.
// Os workflows do n8n NUNCA enviam mensagem. O único envio de WhatsApp da prospecção sai daqui, da ação `prospectar_whatsapp`,
// e só nasce do botão "Prospectar no WhatsApp (1 clique)" do operador logado, com as travas do banco (prospeccao_disparo_reservar):
// um disparo por telefone para sempre, nada para quem pediu para parar, nada para conversa recente e no máximo 20 por dia.
const GRAPH = 'https://graph.facebook.com/v21.0'
const TEMPLATE = 'prospeccao_evento_b2b'

const TIMEOUT_MS = 20_000

async function chamarWebhook(url: string, token: string | undefined, corpo: unknown): Promise<{ ok: boolean; erro?: string }> {
  try {
    const res = await fetch(url, {
      method: 'POST',
      headers: { 'Content-Type': 'application/json', ...(token ? { 'x-prospeccao-token': token } : {}) },
      body: JSON.stringify(corpo),
      signal: AbortSignal.timeout(TIMEOUT_MS),
    })
    if (!res.ok) return { ok: false, erro: `O n8n respondeu com erro ${res.status}.` }
    return { ok: true }
  } catch (e) {
    const timeout = e instanceof DOMException && e.name === 'TimeoutError'
    return { ok: false, erro: timeout ? 'O n8n demorou demais para responder.' : 'Não foi possível falar com o n8n.' }
  }
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)

  const db = serviceClient()
  const staff = await requireStaff(req, db)
  if (!staff) return json({ error: 'Não autorizado.' }, 401)

  const body = await req.json().catch(() => ({}))
  const acao = String(body?.acao ?? '')
  const token = Deno.env.get('N8N_PROSPECCAO_TOKEN') || undefined

  if (acao === 'rodar_radar') {
    const url = Deno.env.get('N8N_PROSPECCAO_RADAR_WEBHOOK_URL')
    if (!url) return json({ error: 'O radar ainda não foi conectado. Cadastre N8N_PROSPECCAO_RADAR_WEBHOOK_URL nos segredos das Edge Functions.' }, 500)
    const r = await chamarWebhook(url, token, { origem: 'crm', manual: true })
    if (!r.ok) return json({ error: r.erro }, 502)
    return json({ ok: true, mensagem: 'Radar iniciado. Os eventos novos aparecem em alguns minutos.' })
  }

  if (acao === 'extrair_expositores') {
    const eventoId = String(body?.evento_id ?? '')
    if (!/^[0-9a-f-]{36}$/i.test(eventoId)) return json({ error: 'Evento inválido.' }, 400)
    const { data: ev } = await db
      .from('prospeccao_eventos')
      .select('id, nome, cidade, data_inicio, url_oficial, url_expositores, status')
      .eq('id', eventoId)
      .maybeSingle()
    if (!ev) return json({ error: 'Evento não encontrado.' }, 404)
    if (!['aprovado', 'extraindo', 'pronto'].includes(ev.status)) return json({ error: 'Aprove o evento antes de buscar os expositores.' }, 400)

    const marcar = (status: 'extraindo' | 'aprovado', erro?: string) =>
      db.rpc('prospeccao_evento_marcar', { p_evento_id: eventoId, p_status: status, p_erro: erro ?? null })

    const url = Deno.env.get('N8N_PROSPECCAO_EXTRATOR_WEBHOOK_URL')
    if (!url) {
      const msg = 'A extração ainda não foi conectada (falta N8N_PROSPECCAO_EXTRATOR_WEBHOOK_URL). Use Adicionar expositores.'
      await marcar('aprovado', msg)
      return json({ error: msg }, 500)
    }
    await marcar('extraindo')
    const r = await chamarWebhook(url, token, {
      evento_id: ev.id, nome: ev.nome, cidade: ev.cidade, data_inicio: ev.data_inicio,
      url_oficial: ev.url_oficial, url_expositores: ev.url_expositores,
    })
    if (!r.ok) {
      await marcar('aprovado', r.erro)
      return json({ error: `${r.erro} O evento voltou para Aprovado; tente de novo ou adicione os expositores à mão.` }, 502)
    }
    return json({ ok: true, mensagem: 'Busca de expositores iniciada.' })
  }

  if (acao === 'prospectar_whatsapp') {
    const expositorId = String(body?.expositor_id ?? '')
    if (!/^[0-9a-f-]{36}$/i.test(expositorId)) return json({ error: 'Expositor inválido.' }, 400)
    const env = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID')
    if (!env) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)

    // o template precisa estar aprovado pela Meta (a lista vem do cache sincronizado)
    const { data: tpl } = await db.from('templates_cache').select('name, language, status, category, body').eq('name', TEMPLATE).eq('language', 'pt_BR').maybeSingle()
    if (!tpl) return json({ error: 'O template de prospecção ainda não existe no cache. Sincronize os templates em Templates.', code: 'template_nao_aprovado' }, 409)
    if (tpl.status !== 'APPROVED') {
      return json({ error: `O template de prospecção ainda não foi aprovado pela Meta (status: ${tpl.status ?? 'desconhecido'}). Assim que for aprovado, sincronize os templates e o botão libera.`, code: 'template_nao_aprovado' }, 409)
    }

    const { data: rv, error: rvErr } = await db.rpc('prospeccao_disparo_reservar', { p_expositor_id: expositorId, p_por: staff.userId })
    if (rvErr) return json({ error: 'Não foi possível conferir as travas do disparo. Tente novamente.' }, 500)
    const r = rv as { ok?: boolean; motivo?: string; mensagem?: string; disparo_id?: string; wa_id?: string; variaveis?: string[] } | null
    if (!r?.ok || !r.disparo_id || !r.wa_id) return json({ error: r?.mensagem ?? 'Disparo bloqueado.', code: r?.motivo ?? 'bloqueado' }, 409)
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
      return json({ error: 'Não foi possível falar com a API do WhatsApp. Nada foi enviado; tente de novo.' }, 502)
    }
    const result = await res.json().catch(() => ({}))
    if (!res.ok) {
      // a Meta recusou: libera a reserva (o telefone não conta como prospectado)
      await db.rpc('prospeccao_disparo_cancelar', { p_disparo_id: r.disparo_id })
      const code = Number(result?.error?.code)
      console.error('Prospecção recusada pela Meta:', code)
      const msg = code === 131026 ? 'O número não tem WhatsApp.' : code === 132001 ? 'Template não aprovado nesse idioma.' : code === 190 ? 'Token do WhatsApp inválido ou expirado. Avise o administrador.' : `A Meta recusou o envio (${code || 'erro'}).`
      return json({ error: msg, meta_code: code || null }, 502)
    }
    const waMessageId = String(result?.messages?.[0]?.id ?? '')
    const corpo = (tpl.body ?? '').replace(/\{\{(\d+)\}\}/g, (_m: string, n: string) => vars[Number(n) - 1] ?? '')
    const { data: cf, error: cfErr } = await db.rpc('prospeccao_disparo_confirmar', { p_disparo_id: r.disparo_id, p_wa_message_id: waMessageId, p_corpo: corpo })
    if (cfErr) {
      // enviou, mas o registro falhou: marca como enviado para a trava de duplicidade continuar valendo
      console.error('Prospecção enviada, mas falhou ao registrar:', cfErr.message)
      await db.from('prospeccao_disparos').update({ status: 'enviado', enviado_em: new Date().toISOString(), wa_message_id: waMessageId }).eq('id', r.disparo_id)
      return json({ ok: true, aviso: 'Mensagem enviada, mas o registro no CRM falhou. Confira a Inbox.' })
    }
    const c = cf as { conversation_id?: string } | null
    return json({ ok: true, conversation_id: c?.conversation_id ?? null, mensagem: 'Prospecção enviada. Se o expositor responder, a Laura assume o atendimento.' })
  }

  return json({ error: 'Ação inválida.' }, 400)
})
