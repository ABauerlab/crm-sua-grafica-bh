import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'

// Lote 5 (dezembro): toda mídia da conversa fica guardada no CRM.
//
// `messages.media_path` guarda "<bucket>/<caminho>". Buckets aceitos (privados, exceto catalogo):
//   chat-midias   -> cópia da mídia recebida e dos anexos enviados pelo CRM
//   orcamentos    -> PDF do orçamento enviado ao cliente
//   produto-fotos -> foto de produto enviada pela Laura
//   catalogo      -> catálogo oficial em PDF (bucket público; a tela usa a mesma URL assinada)
// A tela nunca lê o bucket direto: pede a `whatsapp-media` uma URL assinada (só para quem está em `profiles`).
// Logs nunca incluem o conteúdo das mensagens nem das transcrições.

export const GRAPH = 'https://graph.facebook.com/v21.0'
export const BUCKET_MIDIAS = 'chat-midias'
export const BUCKETS_PERMITIDOS = ['chat-midias', 'orcamentos', 'produto-fotos', 'catalogo'] as const
/** Acima disso a mídia recebida não é copiada (continua acessível pelo media_id enquanto a Meta guardar, 30 dias). */
export const LIMITE_COPIA_BYTES = 50 * 1024 * 1024
/** Áudio maior que isso não é transcrito (limite prático dos provedores e do tempo da função). */
export const LIMITE_TRANSCRICAO_BYTES = 20 * 1024 * 1024

const EXTENSOES: Record<string, string> = {
  'audio/ogg': 'ogg', 'audio/opus': 'ogg', 'audio/mpeg': 'mp3', 'audio/mp3': 'mp3', 'audio/mp4': 'm4a', 'audio/aac': 'aac', 'audio/amr': 'amr', 'audio/webm': 'webm', 'audio/wav': 'wav',
  'image/jpeg': 'jpg', 'image/png': 'png', 'image/webp': 'webp', 'image/gif': 'gif',
  'video/mp4': 'mp4', 'video/3gpp': '3gp', 'video/quicktime': 'mov',
  'application/pdf': 'pdf', 'text/plain': 'txt',
  'application/msword': 'doc', 'application/vnd.openxmlformats-officedocument.wordprocessingml.document': 'docx',
  'application/vnd.ms-excel': 'xls', 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet': 'xlsx',
  'application/vnd.ms-powerpoint': 'ppt', 'application/vnd.openxmlformats-officedocument.presentationml.presentation': 'pptx',
}

/** Mime sem parâmetros ("audio/ogg; codecs=opus" -> "audio/ogg"). */
export function mimeBase(mime: string | null | undefined): string {
  return String(mime ?? '').split(';')[0].trim().toLowerCase() || 'application/octet-stream'
}

export function extensaoDoMime(mime: string | null | undefined): string {
  return EXTENSOES[mimeBase(mime)] ?? 'bin'
}

/** "orcamentos/abc/SG-0001.pdf" -> { bucket: 'orcamentos', caminho: 'abc/SG-0001.pdf' }. Bucket fora da lista ou caminho estranho -> null. */
export function separarMediaPath(mediaPath: string | null | undefined): { bucket: string; caminho: string } | null {
  const p = String(mediaPath ?? '').trim()
  const i = p.indexOf('/')
  if (i <= 0) return null
  const bucket = p.slice(0, i)
  const caminho = p.slice(i + 1)
  if (!(BUCKETS_PERMITIDOS as readonly string[]).includes(bucket)) return null
  if (!caminho || caminho.startsWith('/') || caminho.split('/').some((s) => s === '..' || s === '')) return null
  return { bucket, caminho }
}

export function montarMediaPath(bucket: (typeof BUCKETS_PERMITIDOS)[number], caminho: string): string {
  return `${bucket}/${caminho}`
}

/** Caminho da cópia no bucket chat-midias: "in|out/<conversa>/<mensagem ou id>.<ext>". */
export function caminhoMidia(direcao: 'in' | 'out', conversa: string, id: string, mime: string | null | undefined): string {
  return `${direcao}/${conversa}/${id}.${extensaoDoMime(mime)}`
}

/** Guarda um anexo no bucket chat-midias e devolve o media_path. Falha nunca derruba o envio (devolve null). */
export async function guardarMidia(db: SupabaseClient, caminho: string, dados: Blob | ArrayBuffer | Uint8Array, mime: string): Promise<string | null> {
  const { error } = await db.storage.from(BUCKET_MIDIAS).upload(caminho, dados, { contentType: mimeBase(mime), upsert: true })
  if (error) {
    console.error('Falha ao guardar a mídia no CRM:', error.message)
    return null
  }
  return montarMediaPath(BUCKET_MIDIAS, caminho)
}

/** Baixa uma mídia da Meta pelo media_id. */
export async function baixarDaMeta(mediaId: string, token: string): Promise<{ bytes: Uint8Array; mime: string } | { erro: string }> {
  const info = await fetch(`${GRAPH}/${encodeURIComponent(mediaId)}`, { headers: { Authorization: `Bearer ${token}` } })
    .then((r) => (r.ok ? r.json() : null))
    .catch(() => null)
  if (!info?.url) return { erro: 'meta_sem_arquivo' }
  if (Number(info.file_size) > LIMITE_COPIA_BYTES) return { erro: 'grande_demais' }
  const file = await fetch(info.url, { headers: { Authorization: `Bearer ${token}` } }).catch(() => null)
  if (!file?.ok) return { erro: 'download_falhou' }
  const bytes = new Uint8Array(await file.arrayBuffer())
  if (bytes.byteLength > LIMITE_COPIA_BYTES) return { erro: 'grande_demais' }
  return { bytes, mime: mimeBase(info.mime_type ?? file.headers.get('content-type')) }
}

interface MensagemMidia {
  id: string
  conversation_id: string
  direction: 'in' | 'out'
  type: string
  media_id: string | null
  media_path: string | null
  meta: Record<string, unknown> | null
}

const TIPOS_MIDIA = ['image', 'audio', 'document', 'video', 'sticker']

/**
 * Copia para o bucket a mídia de uma mensagem que só tem media_id (recebida ou enviada pelo CRM antes do Lote 5).
 * Idempotente: se já tem media_path, não faz nada. Devolve o media_path ou o motivo de não ter copiado.
 */
export async function copiarMidiaDaMensagem(db: SupabaseClient, messageId: string, token: string): Promise<{ media_path: string; bytes?: Uint8Array; mime?: string } | { erro: string }> {
  const { data } = await db.from('messages').select('id, conversation_id, direction, type, media_id, media_path, meta').eq('id', messageId).maybeSingle()
  const m = data as MensagemMidia | null
  if (!m) return { erro: 'mensagem_nao_encontrada' }
  if (m.media_path) return { media_path: m.media_path }
  if (!m.media_id || !TIPOS_MIDIA.includes(m.type)) return { erro: 'sem_midia' }
  const baixado = await baixarDaMeta(m.media_id, token)
  if ('erro' in baixado) return baixado
  const caminho = caminhoMidia(m.direction, m.conversation_id, m.id, baixado.mime)
  const mediaPath = await guardarMidia(db, caminho, baixado.bytes, baixado.mime)
  if (!mediaPath) return { erro: 'upload_falhou' }
  const meta = { ...(m.meta ?? {}), mime_type: (m.meta?.mime_type as string | undefined) ?? baixado.mime, tamanho: (m.meta?.tamanho as number | undefined) ?? baixado.bytes.byteLength }
  const { error } = await db.from('messages').update({ media_path: mediaPath, meta }).eq('id', m.id).is('media_path', null)
  if (error) console.error('Mídia guardada, mas falhou ao ligar na mensagem:', error.message)
  return { media_path: mediaPath, bytes: baixado.bytes, mime: baixado.mime }
}

/** Lê os bytes de uma mídia já guardada (media_path). */
export async function lerMidiaGuardada(db: SupabaseClient, mediaPath: string): Promise<{ bytes: Uint8Array; mime: string } | null> {
  const alvo = separarMediaPath(mediaPath)
  if (!alvo) return null
  const { data, error } = await db.storage.from(alvo.bucket).download(alvo.caminho)
  if (error || !data) return null
  return { bytes: new Uint8Array(await data.arrayBuffer()), mime: mimeBase(data.type) }
}

// ---------------------------------------------------------------------------------------------------------------------
// Transcrição de áudio
// ---------------------------------------------------------------------------------------------------------------------

function base64(bytes: Uint8Array): string {
  let s = ''
  const passo = 0x8000
  for (let i = 0; i < bytes.length; i += passo) s += String.fromCharCode(...bytes.subarray(i, i + passo))
  return btoa(s)
}

/** Texto limpo da transcrição (sem aspas, sem rótulo, sem espaços sobrando). Vazio = não deu para ouvir. */
export function limparTranscricao(texto: unknown): string {
  let t = String(texto ?? '').replace(/\r/g, '').trim()
  t = t.replace(/^(transcri[cç][aã]o|transcript(ion)?)\s*:\s*/i, '').trim()
  t = t.replace(/^["“”']+|["“”']+$/g, '').trim()
  if (/^\[?(sil[eê]ncio|inaud[ií]vel|sem fala|no speech)\]?\.?$/i.test(t)) return ''
  return t.slice(0, 4000)
}

async function transcreverGroq(bytes: Uint8Array, mime: string, chave: string): Promise<{ texto: string; modelo: string } | null> {
  const form = new FormData()
  // o Groq recusa "oga" sem nome: o arquivo ganha nome e extensão conhecidos
  const ext = extensaoDoMime(mime) === 'bin' ? 'ogg' : extensaoDoMime(mime)
  form.append('file', new File([bytes as BlobPart], `audio.${ext}`, { type: ext === 'ogg' ? 'audio/ogg' : mime }))
  form.append('model', 'whisper-large-v3-turbo')
  form.append('language', 'pt')
  form.append('response_format', 'json')
  form.append('temperature', '0')
  const r = await fetch('https://api.groq.com/openai/v1/audio/transcriptions', { method: 'POST', headers: { Authorization: `Bearer ${chave}` }, body: form }).catch(() => null)
  if (!r?.ok) {
    console.error('Transcrição (Groq) falhou:', r?.status ?? 'sem resposta')
    return null
  }
  const j = await r.json().catch(() => null)
  return { texto: limparTranscricao(j?.text), modelo: 'whisper-large-v3-turbo' }
}

async function transcreverGemini(bytes: Uint8Array, mime: string, chave: string): Promise<{ texto: string; modelo: string } | null> {
  const preferido = Deno.env.get('AUDIO_TRANSCRICAO_MODELO')
  const modelos = [...new Set([preferido, 'gemini-flash-latest', 'gemini-2.0-flash'].filter(Boolean) as string[])]
  const corpo = {
    contents: [{
      role: 'user',
      parts: [
        { text: 'Transcreva este áudio em português do Brasil, palavra por palavra, sem resumir, sem comentar e sem traduzir. Devolva só o texto falado. Se não houver fala, devolva vazio.' },
        { inline_data: { mime_type: mimeBase(mime) === 'application/octet-stream' ? 'audio/ogg' : mimeBase(mime), data: base64(bytes) } },
      ],
    }],
    generationConfig: { temperature: 0 },
  }
  for (const modelo of modelos) {
    const r = await fetch(`https://generativelanguage.googleapis.com/v1beta/models/${modelo}:generateContent?key=${chave}`, {
      method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify(corpo),
    }).catch(() => null)
    if (!r?.ok) {
      console.error('Transcrição (Gemini) falhou:', modelo, r?.status ?? 'sem resposta')
      continue
    }
    const j = await r.json().catch(() => null)
    // deno-lint-ignore no-explicit-any
    const texto = (j?.candidates?.[0]?.content?.parts ?? []).map((p: any) => p?.text ?? '').join('')
    return { texto: limparTranscricao(texto), modelo }
  }
  return null
}

/** Provedor de transcrição configurado: Groq (o mesmo do WF1) se houver GROQ_API_KEY, senão Gemini. */
export function provedorTranscricao(): 'groq' | 'gemini' | null {
  if (Deno.env.get('GROQ_API_KEY')) return 'groq'
  if (Deno.env.get('GEMINI_API_KEY')) return 'gemini'
  return null
}

export async function transcrever(bytes: Uint8Array, mime: string): Promise<{ texto: string; modelo: string } | null> {
  const groq = Deno.env.get('GROQ_API_KEY')
  if (groq) {
    const r = await transcreverGroq(bytes, mime, groq)
    if (r) return r
  }
  const gemini = Deno.env.get('GEMINI_API_KEY')
  if (gemini) return await transcreverGemini(bytes, mime, gemini)
  return null
}

/**
 * Transcreve o áudio de uma mensagem e grava em messages.meta.transcricao (pelo banco, `mensagem_gravar_transcricao`).
 * Nunca muda o body (o body do áudio é o que as travas do agente leem). Idempotente: se já tem transcrição, não refaz,
 * a menos que `forcar` seja true.
 */
export async function transcreverMensagem(db: SupabaseClient, messageId: string, token: string | null, forcar = false): Promise<{ ok: boolean; motivo?: string; texto?: string }> {
  const { data } = await db.from('messages').select('id, type, media_id, media_path, meta').eq('id', messageId).maybeSingle()
  const m = data as MensagemMidia | null
  if (!m || m.type !== 'audio') return { ok: false, motivo: 'nao_e_audio' }
  if (!forcar && typeof m.meta?.transcricao === 'string' && m.meta.transcricao) return { ok: true, motivo: 'ja_transcrito', texto: m.meta.transcricao }
  if (!provedorTranscricao()) return { ok: false, motivo: 'sem_provedor' }

  let audio: { bytes: Uint8Array; mime: string } | null = null
  if (m.media_path) audio = await lerMidiaGuardada(db, m.media_path)
  if (!audio && token) {
    const copia = await copiarMidiaDaMensagem(db, m.id, token)
    if ('bytes' in copia && copia.bytes) audio = { bytes: copia.bytes, mime: copia.mime ?? 'audio/ogg' }
    else if ('media_path' in copia) audio = await lerMidiaGuardada(db, copia.media_path)
  }
  if (!audio) {
    await db.rpc('mensagem_gravar_transcricao', { p_message: m.id, p_texto: null, p_modelo: null, p_erro: 'audio_indisponivel' })
    return { ok: false, motivo: 'audio_indisponivel' }
  }
  if (audio.bytes.byteLength > LIMITE_TRANSCRICAO_BYTES) {
    await db.rpc('mensagem_gravar_transcricao', { p_message: m.id, p_texto: null, p_modelo: null, p_erro: 'grande_demais' })
    return { ok: false, motivo: 'grande_demais' }
  }
  const r = await transcrever(audio.bytes, audio.mime)
  if (!r) {
    await db.rpc('mensagem_gravar_transcricao', { p_message: m.id, p_texto: null, p_modelo: null, p_erro: 'provedor_falhou' })
    return { ok: false, motivo: 'provedor_falhou' }
  }
  const { error } = await db.rpc('mensagem_gravar_transcricao', { p_message: m.id, p_texto: r.texto, p_modelo: r.modelo, p_erro: r.texto ? null : 'sem_fala' })
  if (error) {
    console.error('Falha ao gravar a transcrição:', error.message)
    return { ok: false, motivo: 'gravar_falhou' }
  }
  return { ok: true, texto: r.texto }
}
