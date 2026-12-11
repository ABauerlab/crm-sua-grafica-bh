import type { SupabaseClient } from 'npm:@supabase/supabase-js@2'

// Catálogo oficial em PDF (05/12/2026). Um só caminho de envio para a Inbox (botão "Catálogo") e para a Laura
// (ferramenta enviar_catalogo_pdf). As travas (janela, opt-out, modo humano, negociação ativa, 1 envio da Laura por
// conversa) ficam no banco, em `catalogo_envio_reservar`; aqui só se fala com a Meta e se registra a mensagem.
// O arquivo é público no bucket `catalogo` (não tem preço nem dado interno) e vai por link, sem subir na Meta.

const GRAPH = 'https://graph.facebook.com/v21.0'
export const CATALOGO_BUCKET = 'catalogo'
export const CATALOGO_ARQUIVO = 'Catalogo_Sua_Grafica_BH.pdf'

export function catalogoUrlPublica(): string {
  return `${Deno.env.get('SUPABASE_URL')}/storage/v1/object/public/${CATALOGO_BUCKET}/${CATALOGO_ARQUIVO}`
}

export interface EnvioCatalogo {
  ok: boolean
  motivo?: string
  mensagem?: string
  wa_message_id?: string | null
  message_id?: string | null
  cenario?: string
}

interface Reserva {
  ok?: boolean
  id?: string
  wa_id?: string
  arquivo?: string
  media_path?: string
  legenda?: string
  cenario?: string
  motivo?: string
  mensagem?: string
}

export async function enviarCatalogo(
  db: SupabaseClient,
  env: { WHATSAPP_TOKEN: string; WHATSAPP_PHONE_NUMBER_ID: string },
  p: { conversationId: string; origem: 'inbox' | 'laura'; cenario?: string; por?: string | null; filaId?: string },
): Promise<EnvioCatalogo> {
  // Lote 2: a despedida automática (fila `catalogo_despedida_fila`) reserva por outra função, com as mesmas travas
  const { data, error } = p.filaId
    ? await db.rpc('catalogo_despedida_reservar', { p_fila: p.filaId })
    : await db.rpc('catalogo_envio_reservar', {
        p_conversation: p.conversationId,
        p_origem: p.origem,
        p_cenario: p.cenario ?? 'manual',
        p_por: p.por ?? null,
      })
  if (error) {
    console.error('catalogo_envio_reservar falhou:', error.code)
    return { ok: false, motivo: 'erro_banco', mensagem: 'Não foi possível conferir o envio do catálogo. Tente novamente.' }
  }
  const r = (data ?? {}) as Reserva
  if (!r.ok || !r.id || !r.wa_id) return { ok: false, motivo: r.motivo ?? 'bloqueado', mensagem: r.mensagem ?? 'Envio do catálogo bloqueado.' }

  const arquivo = r.arquivo || CATALOGO_ARQUIVO
  const legenda = String(r.legenda ?? '').slice(0, 1000)
  const concluir = (ok: boolean, wamid: string | null, erro: string | null) =>
    db.rpc('catalogo_envio_concluir', { p_id: r.id, p_ok: ok, p_wa_message_id: wamid, p_erro: erro })

  let res: Response
  let out: Record<string, unknown> = {}
  try {
    res = await fetch(`${GRAPH}/${env.WHATSAPP_PHONE_NUMBER_ID}/messages`, {
      method: 'POST',
      headers: { Authorization: `Bearer ${env.WHATSAPP_TOKEN}`, 'Content-Type': 'application/json' },
      body: JSON.stringify({
        messaging_product: 'whatsapp',
        to: r.wa_id,
        type: 'document',
        document: { link: catalogoUrlPublica(), filename: arquivo, ...(legenda ? { caption: legenda } : {}) },
      }),
    })
    out = await res.json().catch(() => ({}))
  } catch {
    await concluir(false, null, 'rede')
    return { ok: false, motivo: 'meta_indisponivel', mensagem: 'Não foi possível falar com a API do WhatsApp. Tente novamente.' }
  }
  // deno-lint-ignore no-explicit-any
  const o = out as any
  if (!res.ok) {
    const code = Number(o?.error?.code) || null
    console.error('Meta recusou o catálogo:', code)
    await concluir(false, null, `meta:${code ?? res.status}`)
    return {
      ok: false,
      motivo: code === 131047 ? 'janela_fechada' : 'meta_recusou',
      mensagem: code === 131047 ? 'A janela de atendimento está fechada.' : 'A Meta recusou o envio do catálogo.',
    }
  }

  const wamid = (o?.messages?.[0]?.id as string | undefined) ?? null
  const agora = new Date().toISOString()
  const { data: msg, error: insErr } = await db
    .from('messages')
    .insert({
      conversation_id: p.conversationId,
      wa_message_id: wamid,
      direction: 'out',
      type: 'document',
      body: legenda ? `${arquivo}\n${legenda}` : arquivo,
      media_path: r.media_path ?? `${CATALOGO_BUCKET}/${arquivo}`,
      meta: { mime_type: 'application/pdf', filename: arquivo, catalogo: true, origem: p.origem, cenario: r.cenario ?? p.cenario ?? 'manual' },
      sent_by: p.origem === 'inbox' ? p.por ?? null : null,
      status: 'sent',
      created_at: agora,
    })
    .select('id')
    .maybeSingle()
  if (insErr) console.error('Catálogo enviado, mas falhou ao gravar a mensagem:', insErr.code)
  await Promise.all([
    db.from('conversations').update({ last_message_at: agora, last_message_preview: 'Catálogo em PDF' }).eq('id', p.conversationId),
    concluir(true, wamid, null),
  ])
  return { ok: true, wa_message_id: wamid, message_id: (msg?.id as string | undefined) ?? null, cenario: r.cenario ?? p.cenario }
}

/** SHA-256 em hexadecimal (usado para publicar só o arquivo aprovado no banco). */
export async function sha256Hex(bytes: Uint8Array): Promise<string> {
  const h = await crypto.subtle.digest('SHA-256', bytes)
  return Array.from(new Uint8Array(h)).map((b) => b.toString(16).padStart(2, '0')).join('')
}
