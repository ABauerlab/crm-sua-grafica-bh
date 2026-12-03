// Lote 11: Inbox com experiência de WhatsApp Web (avatar, galeria, busca e respostas rápidas).
// Funções puras, sem React, testadas em scripts/test-inbox.ts.
import type { Message, QuickReply } from './types'

/** Sem acento e em minúsculas (mesmo critério do banco em conversa_buscar). */
export function normalizar(s: string): string {
  return s.normalize('NFD').replace(/[̀-ͯ]/g, '').toLowerCase()
}

/** Duas iniciais do nome (ou os 2 últimos dígitos do telefone, quando não há nome). */
export function iniciais(nome: string | null | undefined, waId?: string | null): string {
  const partes = (nome ?? '').replace(/[^\p{L}\p{N}\s]/gu, ' ').trim().split(/\s+/).filter(Boolean)
  if (partes.length >= 2) return (partes[0][0] + partes[partes.length - 1][0]).toUpperCase()
  if (partes.length === 1) return partes[0].slice(0, 2).toUpperCase()
  const dig = (waId ?? '').replace(/\D/g, '')
  return dig ? dig.slice(-2) : '#'
}

/** Paleta das iniciais: cores fixas com contraste AA para texto branco. */
export const CORES_AVATAR = ['#0E7490', '#1D4ED8', '#7C3AED', '#BE185D', '#B45309', '#047857', '#4338CA', '#9F1239'] as const

/** Cor estável por contato (o mesmo id sempre dá a mesma cor). */
export function corAvatar(seed: string): string {
  let h = 0
  for (let i = 0; i < seed.length; i++) h = (h * 31 + seed.charCodeAt(i)) >>> 0
  return CORES_AVATAR[h % CORES_AVATAR.length]
}

export type AbaGaleria = 'midias' | 'documentos' | 'audios'

/** Em qual aba da galeria a mensagem aparece (só mensagens com arquivo guardado ou media_id). */
export function abaDaMidia(m: Pick<Message, 'type' | 'media_id' | 'media_path' | 'deleted_at'>): AbaGaleria | null {
  if (m.deleted_at || (!m.media_id && !m.media_path)) return null
  if (m.type === 'image' || m.type === 'video' || m.type === 'sticker') return 'midias'
  if (m.type === 'document') return 'documentos'
  if (m.type === 'audio') return 'audios'
  return null
}

export function separarGaleria<T extends Pick<Message, 'type' | 'media_id' | 'media_path' | 'deleted_at'>>(lista: T[]): Record<AbaGaleria, T[]> {
  const r: Record<AbaGaleria, T[]> = { midias: [], documentos: [], audios: [] }
  for (const m of lista) {
    const a = abaDaMidia(m)
    if (a) r[a].push(m)
  }
  return r
}

/**
 * Quebra o texto em pedaços marcando onde o termo aparece (sem acento e sem maiúsculas),
 * preservando o texto original para exibir. Termo com menos de 2 letras não destaca nada.
 */
export function partesDestacadas(texto: string, termo: string): { t: string; achou: boolean }[] {
  const alvo = normalizar(termo.trim())
  if (alvo.length < 2 || !texto) return [{ t: texto, achou: false }]
  // normalizar pode mudar o tamanho (ex.: letras decompostas); mapeia índice a índice
  const mapa: number[] = []
  let norm = ''
  for (let i = 0; i < texto.length; i++) {
    const n = normalizar(texto[i])
    for (let k = 0; k < n.length; k++) mapa.push(i)
    norm += n
  }
  const partes: { t: string; achou: boolean }[] = []
  let ult = 0
  let pos = norm.indexOf(alvo)
  while (pos !== -1) {
    const ini = mapa[pos]
    const fim = mapa[pos + alvo.length - 1] + 1
    if (ini > ult) partes.push({ t: texto.slice(ult, ini), achou: false })
    partes.push({ t: texto.slice(ini, fim), achou: true })
    ult = fim
    pos = norm.indexOf(alvo, pos + alvo.length)
  }
  if (ult < texto.length) partes.push({ t: texto.slice(ult), achou: false })
  return partes.length ? partes : [{ t: texto, achou: false }]
}

/** Próximo índice ao navegar entre ocorrências (volta ao começo/fim, como no WhatsApp Web). */
export function navegarOcorrencia(atual: number, total: number, passo: 1 | -1): number {
  if (total <= 0) return -1
  if (atual < 0) return passo === 1 ? 0 : total - 1
  return (atual + passo + total) % total
}

/** Filtro das respostas rápidas por atalho, título ou texto (sem acento). */
export function filtrarRespostas(lista: QuickReply[], busca: string): QuickReply[] {
  const q = normalizar(busca.trim().replace(/^\//, ''))
  if (!q) return lista
  return lista.filter((r) => normalizar(r.shortcut).startsWith(q) || normalizar(r.title).includes(q) || normalizar(r.body).includes(q))
}

/** Atalho válido no banco (quick_replies.shortcut ~ '^[a-z0-9_-]+$'). */
export function atalhoValido(s: string): string {
  return normalizar(s.trim().replace(/^\//, '')).replace(/\s+/g, '-').replace(/[^a-z0-9_-]/g, '')
}

/** Coloca a resposta rápida no campo: com o campo vazio (ou só com "/atalho"), troca; senão, acrescenta numa linha nova. */
export function inserirResposta(atual: string, corpo: string): string {
  const t = atual.trim()
  if (!t || /^\/\S*$/.test(t)) return corpo
  return `${atual.replace(/\s+$/, '')}\n\n${corpo}`
}

/** Link wa.me do número (só dígitos). */
export function linkWaMe(waId: string): string {
  return `https://wa.me/${waId.replace(/\D/g, '')}`
}
