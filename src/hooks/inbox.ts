// Lote 11: dados da Inbox estilo WhatsApp Web (busca na conversa, galeria, foto do contato,
// orçamentos do contato e cadastro das respostas rápidas). Tudo passa pelo RLS do atendente.
import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { atalhoValido } from '@/lib/inbox'
import type { Orcamento } from '@/lib/orcamentos'
import { supabase } from '@/lib/supabase'
import type { Contact, Message, QuickReply } from '@/lib/types'

export interface Ocorrencia {
  id: string
  wa_message_id: string | null
  created_at: string
  /** quantas mensagens (da mais nova para trás) carregar para a ocorrência aparecer */
  posicao: number
  origem: 'mensagem' | 'transcricao' | 'arquivo'
  trecho: string | null
}

/** Busca dentro da conversa (texto, transcrição de áudio e nome do arquivo), sem acento, no banco. */
export function useBuscaConversa(conversationId: string, termo: string) {
  const t = termo.trim()
  return useQuery({
    queryKey: ['busca-conversa', conversationId, t],
    enabled: t.length >= 2,
    staleTime: 15_000,
    queryFn: async (): Promise<Ocorrencia[]> => {
      const { data, error } = await supabase.rpc('conversa_buscar', { p_conversation: conversationId, p_termo: t, p_limite: 300 })
      if (error) throw new Error(error.message)
      return ((data ?? []) as Ocorrencia[]).map((o) => ({ ...o, posicao: Number(o.posicao) }))
    },
  })
}

/** Mídias, documentos e áudios da conversa (mais recentes primeiro), reaproveitando o bucket chat-midias do Lote 5. */
export function useGaleria(conversationId: string, enabled: boolean) {
  return useQuery({
    queryKey: ['messages', conversationId, 'galeria'],
    enabled,
    staleTime: 30_000,
    queryFn: async (): Promise<Message[]> => {
      const { data, error } = await supabase
        .from('messages')
        .select('*')
        .eq('conversation_id', conversationId)
        .in('type', ['image', 'video', 'sticker', 'document', 'audio'])
        .is('deleted_at', null)
        .order('created_at', { ascending: false })
        .limit(300)
      if (error) throw new Error(error.message)
      return data as Message[]
    },
  })
}

const BUCKET_AVATAR = 'contato-avatares'

/** URL assinada (1 h) da foto/logo do contato, quando a equipe enviou uma. */
export function useAvatarUrl(path: string | null | undefined) {
  return useQuery({
    queryKey: ['contato-avatar', path],
    enabled: !!path,
    staleTime: 50 * 60 * 1000,
    retry: 0,
    queryFn: async () => {
      const { data, error } = await supabase.storage.from(BUCKET_AVATAR).createSignedUrl(path!, 3600)
      if (error) throw new Error(error.message)
      return data.signedUrl
    },
  })
}

/** Envia/troca (arquivo) ou remove (null) a foto do contato. A Cloud API oficial não expõe a foto do WhatsApp. */
export function useTrocarAvatar(contact: Pick<Contact, 'id' | 'avatar_path'>) {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (file: File | null) => {
      if (file) {
        if (!['image/jpeg', 'image/png', 'image/webp'].includes(file.type)) throw new Error('Envie uma imagem JPG, PNG ou WEBP.')
        if (file.size > 2 * 1024 * 1024) throw new Error('A imagem pode ter até 2 MB.')
      }
      let novo: string | null = null
      if (file) {
        const ext = file.type === 'image/png' ? 'png' : file.type === 'image/webp' ? 'webp' : 'jpg'
        novo = `${contact.id}/${Date.now()}.${ext}`
        const { error } = await supabase.storage.from(BUCKET_AVATAR).upload(novo, file, { contentType: file.type, upsert: true })
        if (error) throw new Error(error.message)
      }
      const { error } = await supabase.from('contacts').update({ avatar_path: novo }).eq('id', contact.id)
      if (error) throw new Error(error.message)
      if (contact.avatar_path && contact.avatar_path !== novo) await supabase.storage.from(BUCKET_AVATAR).remove([contact.avatar_path])
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['conversations'] })
      qc.invalidateQueries({ queryKey: ['contacts'] })
    },
  })
}

/** Orçamentos do contato (todos os pedidos), para a gaveta do perfil. */
export function useOrcamentosDoContato(contactId: string, enabled: boolean) {
  return useQuery({
    queryKey: ['orcamentos', 'contato', contactId],
    enabled,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('orcamentos')
        .select('id, numero, order_id, status, total, criado_em, validade_ate, teste, modo')
        .eq('contact_id', contactId)
        .order('criado_em', { ascending: false })
        .limit(20)
      if (error) throw new Error(error.message)
      return data as Pick<Orcamento, 'id' | 'numero' | 'order_id' | 'status' | 'total' | 'criado_em' | 'validade_ate' | 'teste' | 'modo'>[]
    },
  })
}

/** Cadastro simples das respostas rápidas (criar, editar e excluir). */
export function useSalvarResposta() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (r: { id?: string; shortcut: string; title: string; body: string }) => {
      const linha = { shortcut: atalhoValido(r.shortcut), title: r.title.trim(), body: r.body.trim() }
      if (!linha.shortcut) throw new Error('Informe um atalho (letras, números, - ou _).')
      if (!linha.title || !linha.body) throw new Error('Preencha o título e o texto da resposta.')
      const q = r.id ? supabase.from('quick_replies').update(linha).eq('id', r.id) : supabase.from('quick_replies').insert(linha)
      const { error } = await q
      if (error) throw new Error(error.code === '23505' ? `Já existe uma resposta com o atalho /${linha.shortcut}.` : error.message)
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ['quick-replies'] }),
  })
}

export function useApagarResposta() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.from('quick_replies').delete().eq('id', id)
      if (error) throw new Error(error.message)
    },
    onMutate: (id) => qc.setQueryData<QuickReply[]>(['quick-replies'], (a) => a?.filter((r) => r.id !== id)),
    onSettled: () => qc.invalidateQueries({ queryKey: ['quick-replies'] }),
  })
}
