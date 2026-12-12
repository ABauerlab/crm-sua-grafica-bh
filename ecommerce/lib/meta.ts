'use client'
// Rastreamento Meta (Pixel no navegador + cópia para a Conversions API pelo servidor), com o MESMO event_id para deduplicar.
// Só roda com consentimento (LGPD). Dados pessoais vão em SHA-256.
import { carrinho } from './carrinho'

declare global { interface Window { fbq?: (...a: unknown[]) => void } }

export type EventoMeta = 'PageView' | 'ViewContent' | 'AddToCart' | 'InitiateCheckout' | 'Lead'
const CHAVE_CONSENTIMENTO = 'sgbh:consentimento:v1'

export function consentimento(): 'sim' | 'nao' | null {
  try { return (localStorage.getItem(CHAVE_CONSENTIMENTO) as 'sim' | 'nao' | null) } catch { return null }
}
export function definirConsentimento(v: 'sim' | 'nao') {
  try { localStorage.setItem(CHAVE_CONSENTIMENTO, v) } catch { /* sem armazenamento */ }
  window.dispatchEvent(new Event('sgbh:consentimento'))
}

function cookie(nome: string) {
  return document.cookie.split('; ').find((c) => c.startsWith(`${nome}=`))?.split('=')[1] ?? null
}
function fbc(): string | null {
  const c = cookie('_fbc')
  if (c) return c
  const id = new URLSearchParams(location.search).get('fbclid')
  return id ? `fb.1.${Date.now()}.${id}` : null
}
async function hash(v: string) {
  const d = await crypto.subtle.digest('SHA-256', new TextEncoder().encode(v.trim().toLowerCase()))
  return [...new Uint8Array(d)].map((b) => b.toString(16).padStart(2, '0')).join('')
}

/** Cookies da Meta e página atual para o checkout (EMQ). Só existe com consentimento; sem ele nada sai do navegador. */
export function rastreioMeta(): { consentimento: true; fbp?: string; fbc?: string; url: string } | undefined {
  if (consentimento() !== 'sim') return undefined
  return { consentimento: true, fbp: cookie('_fbp') ?? undefined, fbc: fbc() ?? undefined, url: location.href }
}

const TIPO_LOJA: Partial<Record<EventoMeta, 'page_view' | 'add_to_cart' | 'begin_checkout'>> = { PageView: 'page_view', AddToCart: 'add_to_cart', InitiateCheckout: 'begin_checkout' }
let ultimaPagina = ''

/** Funil próprio da loja (loja_eventos): sessão anônima, tipo, produto e valor. Não identifica ninguém, por isso não depende do consentimento do Pixel. */
function registrarLoja(nome: EventoMeta, eventId: string, dados: Record<string, unknown>) {
  const tipo = TIPO_LOJA[nome]
  if (!tipo) return
  if (tipo === 'page_view') { if (ultimaPagina === location.href) return; ultimaPagina = location.href }
  const ids = Array.isArray(dados.content_ids) ? dados.content_ids : []
  const corpo = JSON.stringify({ tipo, event_id: eventId, sessao: carrinho.sessao(), url: location.href, ref: ids.length === 1 ? String(ids[0]) : null, valor: typeof dados.value === 'number' ? dados.value : null })
  try {
    if (!navigator.sendBeacon?.('/api/v1/loja-eventos', new Blob([corpo], { type: 'application/json' }))) {
      void fetch('/api/v1/loja-eventos', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: corpo, keepalive: true })
    }
  } catch { /* o funil nunca atrapalha a compra */ }
}

/** Dispara o evento no Pixel (com consentimento) e manda a cópia para o servidor. O funil próprio recebe o MESMO event_id. Devolve o event_id do Pixel. */
export async function rastrear(nome: EventoMeta, dados: Record<string, unknown> = {}): Promise<string | null> {
  const eventId = `${nome.toLowerCase()}-${crypto.randomUUID()}`
  registrarLoja(nome, eventId, dados)
  if (consentimento() !== 'sim') return null
  window.fbq?.('track', nome, dados, { eventID: eventId })
  const cli = carrinho.cliente()
  const user_data: Record<string, string> = {}
  if (cli?.whatsapp) {
    const d = cli.whatsapp.replace(/\D/g, '')
    user_data.ph = await hash(d.startsWith('55') ? d : `55${d}`)
    user_data.external_id = await hash(d.startsWith('55') ? d : `55${d}`)
  }
  const fbp = cookie('_fbp'); const c = fbc()
  if (fbp) user_data.fbp = fbp
  if (c) user_data.fbc = c
  const corpo = JSON.stringify({ event_name: nome, event_id: eventId, event_source_url: location.href, user_data, custom_data: dados })
  try {
    if (!navigator.sendBeacon?.('/api/v1/eventos', new Blob([corpo], { type: 'application/json' }))) {
      void fetch('/api/v1/eventos', { method: 'POST', headers: { 'Content-Type': 'application/json' }, body: corpo, keepalive: true })
    }
  } catch { /* rastreamento nunca atrapalha a compra */ }
  return eventId
}
