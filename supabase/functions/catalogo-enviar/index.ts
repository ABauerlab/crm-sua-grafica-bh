import { corsHeaders, json, requireEnv, requireServiceRole, serviceClient } from '../_shared/http.ts'
import { CATALOGO_ARQUIVO, CATALOGO_BUCKET, catalogoUrlPublica, enviarCatalogo, sha256Hex } from '../_shared/catalogo.ts'

// Catálogo oficial em PDF (05/12/2026).
//
// POST { conversation_id, cenario: 'pedido' | 'despedida', execucao_id? }  (só service role: ferramenta
//   enviar_catalogo_pdf da Laura, via despachar do n8n). As travas ficam no banco (catalogo_envio_reservar).
// POST ?modo=publicar  (corpo = bytes do PDF, sem autenticação): grava o arquivo no bucket público `catalogo`
//   SOMENTE se o SHA-256 dos bytes for o aprovado em app_settings.catalogo.sha256. Ninguém troca o catálogo
//   por outro arquivo; trocar o catálogo exige migration nova com o hash novo.
// POST ?modo=fila  (x-cron-secret ou service role): envia os catálogos de despedida agendados pelo banco (Lote 2).

const LIMITE = 5 * 1024 * 1024
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i

const ORIENTACAO: Record<string, string> = {
  pedido:
    'Catálogo enviado. Responda em no máximo 2 linhas, sem repetir o que tem no PDF, perguntando qual item o cliente quer orçar (ex.: cartões, panfletos, adesivos).',
  despedida:
    'Catálogo enviado. Despeça-se com leveza em 1 ou 2 linhas, sem pergunta, sem travessão e sem insistir: diga que deixou o catálogo pra quando ele precisar.',
}

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)
  const db = serviceClient()
  const modo = new URL(req.url).searchParams.get('modo')

  if (modo === 'publicar') {
    const tamanho = Number(req.headers.get('content-length') ?? '0')
    if (tamanho > LIMITE) return json({ error: 'Arquivo acima de 5 MB.' }, 413)
    const bytes = new Uint8Array(await req.arrayBuffer())
    if (bytes.byteLength === 0 || bytes.byteLength > LIMITE) return json({ error: 'Arquivo inválido.' }, 400)
    const { data: cfg } = await db.from('app_settings').select('value').eq('key', 'catalogo').maybeSingle()
    const esperado = String((cfg?.value as { sha256?: string } | null)?.sha256 ?? '').toLowerCase()
    const hash = await sha256Hex(bytes)
    if (!esperado || hash !== esperado) return json({ error: 'Este arquivo não é o catálogo aprovado.' }, 403)
    const { error } = await db.storage
      .from(CATALOGO_BUCKET)
      .upload(CATALOGO_ARQUIVO, bytes, { contentType: 'application/pdf', upsert: true, cacheControl: '3600' })
    if (error) {
      console.error('Falha ao publicar o catálogo:', error.message)
      return json({ error: 'Não foi possível gravar o catálogo.' }, 500)
    }
    return json({ ok: true, url: catalogoUrlPublica(), sha256: hash, bytes: bytes.byteLength })
  }

  if (modo === 'fila') {
    // Lote 2 (11/12/2026): catálogo de despedida determinístico. O banco agenda quando o cliente encerra com
    // "vou analisar", "vou pensar", "te retorno"... (catalogo_despedida_fila); o agendamento chama aqui a cada minuto.
    const cronSecret = Deno.env.get('CRON_SECRET')
    const sent = req.headers.get('x-cron-secret')
    const fromCron = !!cronSecret && !!sent && sent.length === cronSecret.length && sent === cronSecret
    if (!fromCron && !(await requireServiceRole(req))) return json({ error: 'Não autorizado.' }, 401)
    const envF = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID')
    if (!envF) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)
    const { data: pend, error: e1 } = await db.rpc('catalogo_despedida_pendentes', { p_limite: 10 })
    if (e1) return json({ error: 'Não foi possível ler a fila do catálogo.' }, 500)
    let enviados = 0
    let pulados = 0
    for (const f of (pend ?? []) as { id: string; conversation_id: string }[]) {
      const r = await enviarCatalogo(db, envF, { conversationId: f.conversation_id, origem: 'laura', cenario: 'despedida', filaId: f.id })
      if (r.ok) enviados++
      else pulados++
    }
    return json({ ok: true, enviados, pulados })
  }

  if (!(await requireServiceRole(req))) return json({ error: 'Não autorizado.' }, 401)
  const env = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID')
  if (!env) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)

  let body: { conversation_id?: string; cenario?: string; execucao_id?: string }
  try {
    body = await req.json()
  } catch {
    return json({ error: 'Corpo da requisição inválido.' }, 400)
  }
  const conversationId = String(body.conversation_id ?? '')
  const cenario = String(body.cenario ?? '').trim().toLowerCase()
  if (!UUID.test(conversationId)) return json({ error: 'conversation_id inválido.' }, 400)
  if (cenario !== 'pedido' && cenario !== 'despedida') return json({ ok: false, enviado: false, motivo: 'cenario_invalido', mensagem: 'Use cenario "pedido" ou "despedida".' })

  const r = await enviarCatalogo(db, env, { conversationId, origem: 'laura', cenario })
  if (!r.ok) {
    // bloqueio é resposta normal para a Laura (200): ela segue o atendimento sem citar o catálogo
    return json({ ok: false, enviado: false, motivo: r.motivo, mensagem: `${r.mensagem ?? 'Envio bloqueado.'} Não diga que mandou o catálogo.` })
  }
  return json({ ok: true, enviado: true, cenario, orientacao: ORIENTACAO[cenario] })
})
