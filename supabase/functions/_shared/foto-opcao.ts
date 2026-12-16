import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'
import type { FotoOpcao } from './fotos.ts'

/**
 * Hierarquia de foto por SKU (Lote 7): `foto_opcao_candidatas` devolve, em ordem, a foto própria do SKU (nível 1) e a de outro
 * tamanho/acabamento do mesmo produto (nível 2). Nunca foto de grupo genérico. Sem candidata, o chamador cai em sem foto.
 */
export async function fotosDoSku(db: SupabaseClient, sku: string, limite = 4): Promise<FotoOpcao[]> {
  const { data, error } = await db.rpc('foto_opcao_candidatas', { p_sku: sku, p_limite: limite })
  if (error) { console.error('foto_opcao_candidatas falhou', error.code); return [] }
  return ((data ?? []) as FotoOpcao[]).filter((f) => f && typeof f.arquivo === 'string' && f.arquivo.length > 0)
}

/**
 * A foto da vitrine (bucket loja-produtos) é copiada com o mesmo nome neutro para o bucket produto-fotos, o único que a
 * tela do CRM e a URL assinada do WhatsApp usam. Devolve o caminho dentro de produto-fotos, ou null se não deu.
 */
export async function arquivoNoBucketFotos(db: SupabaseClient, f: FotoOpcao, bucketFotos: string): Promise<string | null> {
  if (f.bucket === bucketFotos) return f.arquivo
  // Auditoria 16/12/2026: a cópia falhava em silêncio e a opção saía só em texto; agora tenta duas vezes antes de desistir.
  for (let tentativa = 0; tentativa < 2; tentativa++) {
    try {
      const { data: blob, error } = await db.storage.from(f.bucket).download(f.arquivo)
      if (!error && blob) {
        const { error: up } = await db.storage.from(bucketFotos).upload(f.arquivo, blob, { contentType: 'image/jpeg', upsert: true, cacheControl: '31536000' })
        if (!up) return f.arquivo
      }
    } catch { /* tenta de novo */ }
    await new Promise((res) => setTimeout(res, 400))
  }
  return null
}

/** Último recurso: a vitrine (bucket público loja-produtos) tem URL pública; vale para o WhatsApp, sem passar pelo bucket privado. */
export function urlPublicaDaVitrine(db: SupabaseClient, f: FotoOpcao): string | null {
  if (f.bucket !== 'loja-produtos') return null
  const { data } = db.storage.from(f.bucket).getPublicUrl(f.arquivo)
  return data?.publicUrl ?? null
}
