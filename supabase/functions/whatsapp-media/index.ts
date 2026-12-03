import { json, requireEnv, requireServiceRole, requireStaff, serviceClient } from '../_shared/http.ts'
import { baixarDaMeta, copiarMidiaDaMensagem, mimeBase, separarMediaPath } from '../_shared/midia.ts'

const cors = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type',
  'Access-Control-Allow-Methods': 'GET, OPTIONS',
}
const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const VALIDADE_URL_S = 3600

/** Nome de arquivo seguro para o download. */
function nomeSeguro(nome: unknown, padrao: string): string {
  const n = String(nome ?? '').replace(/[^\w.\- ()À-ÿ]/g, '_').trim().slice(0, 120)
  return n || padrao
}

// Entrega a mídia de uma mensagem (recebida ou enviada). O token da Meta fica só aqui no servidor.
//   ?message_id=<uuid>            -> o arquivo (bytes). Usado pelo n8n (transcrição) e como plano B da tela.
//   ?message_id=<uuid>&modo=url   -> { url, download_url, mime, nome, origem } com URL assinada de 1 h (Lote 5).
// Ordem: media_path (bucket privado) e, sem ele, media_id (Meta, 30 dias). No modo url, a mídia que só tem media_id é
// copiada para o bucket chat-midias na hora (fica guardada para sempre).
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: cors })
  if (req.method !== 'GET') return json({ error: 'Método não permitido.' }, 405)

  const db = serviceClient()
  // atendente logado (tela do CRM) ou o n8n com a service role (transcrição de áudio do agente)
  if (!(await requireStaff(req, db)) && !(await requireServiceRole(req))) return json({ error: 'Não autorizado.' }, 401)

  const params = new URL(req.url).searchParams
  const messageId = params.get('message_id') ?? ''
  if (!UUID.test(messageId)) return json({ error: 'Mensagem inválida.' }, 400)
  const modoUrl = params.get('modo') === 'url'

  const { data: msg } = await db.from('messages').select('id, type, media_id, media_path, meta').eq('id', messageId).maybeSingle()
  if (!msg?.media_id && !msg?.media_path) return json({ error: 'Esta mensagem não tem arquivo.' }, 404)
  const env = requireEnv('WHATSAPP_TOKEN')

  if (modoUrl) {
    let mediaPath = msg.media_path as string | null
    if (!mediaPath && env) {
      const copia = await copiarMidiaDaMensagem(db, msg.id, env.WHATSAPP_TOKEN)
      if ('media_path' in copia) mediaPath = copia.media_path
      else return json({ url: null, motivo: copia.erro })
    }
    const alvo = separarMediaPath(mediaPath)
    if (!alvo) return json({ url: null, motivo: 'caminho_invalido' })
    const meta = (msg.meta ?? {}) as Record<string, unknown>
    const ext = alvo.caminho.split('.').pop() ?? 'bin'
    const nome = nomeSeguro(meta.filename, `arquivo.${ext}`)
    const [ver, baixar] = await Promise.all([
      db.storage.from(alvo.bucket).createSignedUrl(alvo.caminho, VALIDADE_URL_S),
      db.storage.from(alvo.bucket).createSignedUrl(alvo.caminho, VALIDADE_URL_S, { download: nome }),
    ])
    if (!ver.data?.signedUrl) return json({ url: null, motivo: 'arquivo_nao_encontrado' })
    return json({
      url: ver.data.signedUrl,
      download_url: baixar.data?.signedUrl ?? ver.data.signedUrl,
      mime: typeof meta.mime_type === 'string' ? mimeBase(meta.mime_type) : null,
      nome,
      origem: alvo.bucket,
      expira_em: new Date(Date.now() + VALIDADE_URL_S * 1000).toISOString(),
    })
  }

  // bytes: primeiro do bucket, senão da Meta
  const alvo = separarMediaPath(msg.media_path)
  if (alvo) {
    const { data, error } = await db.storage.from(alvo.bucket).download(alvo.caminho)
    if (!error && data) {
      return new Response(data, { headers: { ...cors, 'Content-Type': mimeBase(data.type), 'Cache-Control': 'private, max-age=3600' } })
    }
  }
  if (!msg.media_id) return json({ error: 'Arquivo não encontrado no CRM.' }, 404)
  if (!env) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)
  const baixado = await baixarDaMeta(msg.media_id, env.WHATSAPP_TOKEN)
  if ('erro' in baixado) {
    const texto = baixado.erro === 'grande_demais'
      ? 'Arquivo grande demais para abrir pelo CRM.'
      : 'A Meta não encontrou o arquivo (pode ter expirado, eles ficam disponíveis por 30 dias).'
    return json({ error: texto }, 502)
  }
  return new Response(baixado.bytes as BodyInit, { headers: { ...cors, 'Content-Type': baixado.mime, 'Cache-Control': 'private, max-age=3600' } })
})
