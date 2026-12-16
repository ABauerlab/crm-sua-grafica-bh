import { createClient, type SupabaseClient } from 'npm:@supabase/supabase-js@2'
import { arquivoNoBucketFotos, fotosDoSku, urlPublicaDaVitrine } from '../_shared/foto-opcao.ts'
import { tituloOpcao } from '../_shared/fotos.ts'

// Opções com foto para o agente (uma mensagem por opção): "opcoes: <produto>; <quantidade>".
// A legenda é montada AQUI a partir de buscar_produto (preço de calcular_preco, ficha traduzida, prazo): o modelo não escreve nada,
// então custo, margem, piso, fornecedor, SKU e origem das imagens nunca aparecem. Sem foto da opção, vai só o texto.
// 18/11/2026: com a quantidade exata, só ela; sem ela, a abertura diz a verdade (não "para N unidades") e lote enorme fica de fora.
const corsHeaders = {
  'Access-Control-Allow-Origin': '*',
  'Access-Control-Allow-Headers': 'authorization, x-client-info, apikey, content-type, x-cron-secret',
  'Access-Control-Allow-Methods': 'POST, OPTIONS',
}

function json(body: unknown, status = 200): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: { ...corsHeaders, 'Content-Type': 'application/json' },
  })
}

function serviceClient(): SupabaseClient {
  return createClient(Deno.env.get('SUPABASE_URL')!, Deno.env.get('SUPABASE_SERVICE_ROLE_KEY')!, {
    auth: { persistSession: false, autoRefreshToken: false },
  })
}

function requireEnv(...names: string[]): Record<string, string> | null {
  const out: Record<string, string> = {}
  for (const n of names) {
    const v = Deno.env.get(n)
    if (!v) {
      console.error(`Segredo ausente: ${n}`)
      return null
    }
    out[n] = v
  }
  return out
}

async function ehServiceRole(token: string): Promise<boolean> {
  const url = Deno.env.get('SUPABASE_URL')
  if (!url || token.length < 20) return false
  try {
    const res = await fetch(`${url}/auth/v1/admin/users?page=1&per_page=1`, { headers: { apikey: token, Authorization: `Bearer ${token}` } })
    return res.ok
  } catch {
    return false
  }
}

async function requireOwnerOrServer(req: Request, db: SupabaseClient): Promise<'dono' | 'servidor' | null> {
  const token = req.headers.get('Authorization')?.replace(/^Bearer\s+/i, '')
  if (!token) return null
  const serviceKey = Deno.env.get('SUPABASE_SERVICE_ROLE_KEY') ?? ''
  if (serviceKey && token.length === serviceKey.length && token === serviceKey) return 'servidor'
  const { data: userData, error } = await db.auth.getUser(token)
  if (error || !userData.user) return (await ehServiceRole(token)) ? 'servidor' : null
  const { data: profile } = await db.from('profiles').select('id').eq('id', userData.user.id).maybeSingle()
  if (!profile) return null
  const { data: owner } = await db.from('app_settings').select('value').eq('key', 'owner').maybeSingle()
  const ownerEmail = String((owner?.value as { email?: string } | null)?.email ?? '').toLowerCase()
  if (ownerEmail && (userData.user.email ?? '').toLowerCase() !== ownerEmail) return null
  return 'dono'
}

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const GRAPH = 'https://graph.facebook.com/v21.0'
const WINDOW_MS = 24 * 60 * 60 * 1000
const BUCKET = 'produto-fotos'

interface Opcao {
  sku: string
  descricao_curta?: string
  titulo_produto?: string
  em_palavras?: string
  quantidade: number
  preco: number
  prazo_dias_uteis?: number
  vendavel?: boolean
}

const brl = (n: number) => 'R$ ' + (Number(n) || 0).toLocaleString('pt-BR', { minimumFractionDigits: 2, maximumFractionDigits: 2 })
const plural = (n: number, um: string, varios: string) => (n === 1 ? um : varios)

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)
  const db = serviceClient()
  if (!(await requireOwnerOrServer(req, db))) return json({ error: 'Não autorizado.' }, 401)

  let input: { termo_ou_sku?: string; conversation_id?: string }
  try { input = await req.json() } catch { return json({ error: 'Corpo da requisição inválido.' }, 400) }
  const m = String(input.termo_ou_sku ?? '').trim().match(/^opcoes:\s*(.+?)\s*;\s*(\d+)\s*$/i)
  if (!m) return json({ error: 'Use o formato "opcoes: produto; quantidade".' }, 400)
  if (!input.conversation_id || !UUID.test(input.conversation_id)) return json({ error: 'Informe a conversa.' }, 400)

  const { data: conv } = await db.from('conversations').select('id, contact_id, last_inbound_at, ad_window_until, contact:contacts(wa_id)').eq('id', input.conversation_id).maybeSingle()
  // deno-lint-ignore no-explicit-any
  const waId = (conv as any)?.contact?.wa_id as string | undefined
  if (!conv || !waId) return json({ error: 'Conversa não encontrada.' }, 404)
  const ate = Math.max(conv.last_inbound_at ? new Date(conv.last_inbound_at).getTime() + WINDOW_MS : 0, conv.ad_window_until ? new Date(conv.ad_window_until).getTime() : 0)
  if (ate <= Date.now()) return json({ error: 'A janela de atendimento está fechada.', code: 'window_closed' }, 409)
  const env = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID')
  if (!env) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)

  const { data: cfgRow } = await db.from('app_settings').select('value').eq('key', 'fotos').maybeSingle()
  const fotosLigadas = ((cfgRow?.value ?? {}) as { ligado?: boolean }).ligado !== false
  const { data: lim } = await db.rpc('foto_limites', { p_conversation: conv.id, p_contact: conv.contact_id })
  const limiteImagensDia = Math.max(1, Number(((cfgRow?.value ?? {}) as { imagens_por_contato_dia?: number }).imagens_por_contato_dia ?? 10))
  let restantesHoje = Math.max(0, limiteImagensDia - Number(lim?.imagens_hoje ?? 0))

  // Lote A (30/11/2026): sem foto para reação ou agradecimento do cliente, e sem repetir as opções na mesma rodada.
  const { data: ultimaEntrada } = await db.from('messages').select('type, body').eq('conversation_id', conv.id).eq('direction', 'in').order('created_at', { ascending: false }).limit(1).maybeSingle()
  if (ultimaEntrada && (ultimaEntrada.type === 'reaction' || /^\W*(muito\s+)?(obrigad[oa]|valeu|vlw|igualmente|agrade[cç]\w*)\W*$/i.test(String(ultimaEntrada.body ?? '')))) {
    return json({ enviadas: 0, orientacao: 'O cliente só agradeceu ou reagiu. Não envie fotos agora: responda em uma frase curta e siga a conversa.' })
  }
  const desde = new Date(Date.now() - 5 * 60_000).toISOString()
  const { count: introRecente } = await db.from('messages').select('id', { count: 'exact', head: true }).eq('conversation_id', conv.id).eq('direction', 'out').eq('type', 'text').gte('created_at', desde).ilike('body', 'Separei % op%')
  if ((introRecente ?? 0) > 0) {
    return json({ enviadas: 0, ja_enviadas_agora: true, orientacao: 'As opções com foto já foram enviadas há poucos minutos. Não envie de novo: pergunte qual delas combina.' })
  }

  const qtdPedida = Number(m[2])
  const { data: bp } = await db.rpc('buscar_produto', { p_termo: m[1], p_quantidade: qtdPedida, p_filtros: {} })
  let todas = ((bp?.opcoes ?? []) as Opcao[]).filter((o) => o.vendavel !== false)
  // Cartão de visita sem pedido explícito de só frente / preto e branco: só colorido frente e verso (4x4), nunca 4x0 ou 4x1.
  const pedeSoFrente = /(s[oó] na frente|4x0|4x1|1x0|1x1|preto|uma cor|so frente)/i.test(m[1])
  if (!pedeSoFrente && /cart[aã]o|cart[oõ]es/i.test(m[1])) {
    const f44 = todas.filter((o) => /\b4X4\b/i.test(String(o.descricao_curta ?? '')))
    if (f44.length > 0) todas = f44
  }
  const exatas = todas.filter((o) => Number(o.quantidade) === qtdPedida)
  // Com a quantidade exata, só ela. Sem ela, descarta lote enorme (mais de 12x o pedido) quando há alternativa menor.
  const razoaveis = todas.filter((o) => Number(o.quantidade) <= Math.max(qtdPedida * 12, 30))
  const ops = (exatas.length ? exatas : razoaveis.length ? razoaveis : todas).slice(0, 4)
  const semExata = !exatas.length
  const menorLote = ops.length ? Math.min(...ops.map((o) => Number(o.quantidade))) : 0
  if (!ops.length) return json({ enviadas: 0, orientacao: 'Não achei opções com esses termos. Tente outros termos em buscar_produto ou chame o dono.' })

  const enviarTexto = async (corpo: Record<string, unknown>, textoLog: string, tipoLog: string, preview: string, extra: Record<string, unknown> = {}): Promise<boolean> => {
    let r: Response
    try {
      r = await fetch(`${GRAPH}/${env.WHATSAPP_PHONE_NUMBER_ID}/messages`, {
        method: 'POST',
        headers: { Authorization: `Bearer ${env.WHATSAPP_TOKEN}`, 'Content-Type': 'application/json' },
        body: JSON.stringify(corpo),
      })
    } catch {
      return false
    }
    const out = await r.json().catch(() => ({}))
    if (!r.ok) {
      console.error('Erro da Meta ao enviar opção:', out?.error?.code)
      return false
    }
    const agora = new Date().toISOString()
    await db.from('messages').insert({
      conversation_id: conv.id,
      wa_message_id: out?.messages?.[0]?.id ?? null,
      direction: 'out',
      type: tipoLog,
      body: textoLog,
      status: 'sent',
      created_at: agora,
      ...extra,
    })
    await db.from('conversations').update({ last_message_at: agora, last_message_preview: preview }).eq('id', conv.id)
    return true
  }

  // Abertura antes das fotos (honesta: sem a quantidade exata, diz a menor tiragem em vez de "para N unidades")
  const produto = m[1].replace(/[^\p{L}\p{N} ]/gu, '').trim().slice(0, 60)
  const intro = semExata
    ? `Não tenho exatamente ${qtdPedida} ${plural(qtdPedida, 'unidade', 'unidades')} desse modelo; a menor tiragem que consigo é de ${menorLote} ${plural(menorLote, 'unidade', 'unidades')}. Separei ${ops.length} ${plural(ops.length, 'opção', 'opções')} de ${produto} pra você ver. Olha só:`
    : `Separei ${ops.length} ${plural(ops.length, 'opção', 'opções')} de ${produto} para ${qtdPedida} ${plural(qtdPedida, 'unidade', 'unidades')}. Olha só:`
  await enviarTexto({ messaging_product: 'whatsapp', to: waId, type: 'text', text: { body: intro } }, intro, 'text', 'Opções')
  await new Promise((res) => setTimeout(res, 1200))

  let enviadas = 0
  let fotos = 0
  const opcoesSemFoto: number[] = []
  let bytes = 0
  const fotosUsadasNestaRodada = new Set<string>()

  for (let i = 0; i < ops.length; i++) {
    const o = ops[i]
    const nome = tituloOpcao(o.titulo_produto, o.descricao_curta)
    const linhas = [`Opção ${i + 1}: ${nome}`]
    if (o.em_palavras) linhas.push(String(o.em_palavras))
    linhas.push(`${o.quantidade} ${plural(Number(o.quantidade), 'unidade', 'unidades')}: ${brl(Number(o.preco))}`)
    if (o.prazo_dias_uteis) linhas.push(`Pronto em ${o.prazo_dias_uteis} dia(s) útil(eis) depois da arte aprovada`)

    // Lote 7: hierarquia segura. 1) foto própria do SKU (produto_fotos ou a da página do SKU em loja_fichas);
    // 2) foto de outro tamanho/acabamento do MESMO produto (ilustrativa); 3) nada: vai só o texto. Nunca foto de grupo genérico.
    let arquivo: string | null = null
    let urlPublica: string | null = null
    let ilustrativa = false
    if (fotosLigadas && restantesHoje > 0) {
      try {
        const lista = await fotosDoSku(db, o.sku, 4)
        // Nunca repete a mesma foto em opções diferentes da mesma rodada.
        const candidatoInedito = lista.find((f) => !fotosUsadasNestaRodada.has(f.arquivo))
        if (candidatoInedito) {
          const caminho = await arquivoNoBucketFotos(db, candidatoInedito, BUCKET)
          if (caminho) {
            arquivo = caminho
            ilustrativa = candidatoInedito.aproximada
            bytes += candidatoInedito.bytes
            fotosUsadasNestaRodada.add(candidatoInedito.arquivo)
          } else {
            // a cópia para o bucket privado falhou: usa a URL pública da vitrine em vez de cair em texto sem avisar
            urlPublica = urlPublicaDaVitrine(db, candidatoInedito)
            if (urlPublica) {
              ilustrativa = candidatoInedito.aproximada
              bytes += candidatoInedito.bytes
              fotosUsadasNestaRodada.add(candidatoInedito.arquivo)
            }
          }
        }
      } catch (e) {
        console.error('foto da opção falhou', e instanceof Error ? e.message : 'erro')
      }
    }
    if ((arquivo || urlPublica) && ilustrativa) linhas.push('Foto ilustrativa: o acabamento e a medida do seu pedido podem variar.')

    const legenda = linhas.join('\n').slice(0, 1000)

    let corpo: Record<string, unknown> | null = null
    if (arquivo) {
      const { data: signed } = await db.storage.from(BUCKET).createSignedUrl(arquivo, 300)
      if (signed?.signedUrl) {
        corpo = { messaging_product: 'whatsapp', to: waId, type: 'image', image: { link: signed.signedUrl, caption: legenda } }
        restantesHoje--
        fotos++
      }
    }
    if (!corpo && urlPublica) {
      corpo = { messaging_product: 'whatsapp', to: waId, type: 'image', image: { link: urlPublica, caption: legenda } }
      restantesHoje--
      fotos++
    }
    if (!corpo) {
      opcoesSemFoto.push(i + 1)
      corpo = { messaging_product: 'whatsapp', to: waId, type: 'text', text: { body: legenda } }
    }
    const ok = await enviarTexto(corpo, corpo.type === 'image' ? `[foto] ${legenda}` : legenda, corpo.type === 'image' ? 'image' : 'text', `Opção ${i + 1}`, corpo.type === 'image' && arquivo ? { media_path: `${BUCKET}/${arquivo}`, meta: { mime_type: 'image/jpeg' } } : {})
    if (ok) {
      enviadas++
      await new Promise((res) => setTimeout(res, 1200))
    }
  }
  if (!enviadas) return json({ error: 'Não foi possível enviar as opções agora. Descreva as opções por texto.' }, 502)
  if (fotos) await db.rpc('foto_registrar_envio', { p_conversation: conv.id, p_contact: conv.contact_id, p_grupo: null, p_quantidade: fotos, p_bytes: bytes, p_via: 'cache', p_resultado: 'enviada' })
  // Honestidade: `enviadas` conta mensagens (texto ou imagem). `fotos_enviadas` conta só as imagens realmente anexadas.
  const orientacao = fotos === 0
    ? 'Nenhuma foto foi enviada (só texto). NÃO diga que enviou ou vai enviar fotos. Se o cliente quer ver foto, chame chamar_dono (gravidade baixa) pedindo a foto desses produtos e diga só que a equipe vai mandar, sem prazo.'
    : opcoesSemFoto.length
      ? `Fotos enviadas: ${fotos}. As opções ${opcoesSemFoto.join(', ')} saíram só em texto. Não diga que todas têm foto.`
      : undefined
  return json({ enviadas, fotos_enviadas: fotos, opcoes_sem_foto: opcoesSemFoto, ...(orientacao ? { orientacao } : {}), ja_enviou_abertura: true, legenda_sugerida: '' })
})
