import { corsHeaders, json, requireStaff, serviceClient } from '../_shared/http.ts'

// Ponte segura entre o CRM (/prospeccao) e os workflows do n8n (PROSP-1 radar, PROSP-2 extrator).
// Só equipe logada. As URLs e o token dos webhooks ficam em segredos; nada disso vai ao front.
// Esta função NÃO envia nada por mensagem: ela só aciona a busca de eventos e a extração de expositores.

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
  if (!(await requireStaff(req, db))) return json({ error: 'Não autorizado.' }, 401)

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

  return json({ error: 'Ação inválida.' }, 400)
})
