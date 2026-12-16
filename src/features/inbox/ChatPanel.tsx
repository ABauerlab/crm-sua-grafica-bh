import { renovarLinkPagar } from '@/lib/linkPagar'
import { useMutation, useQueryClient } from '@tanstack/react-query'
import { ArrowLeft, Bot, ChevronDown, ChevronUp, FileText, Info, Link2, Loader2, Lock, Mic, MoreVertical, Paperclip, Printer, Search, Send, Sparkles, Square, StickyNote, User, X } from 'lucide-react'
import { useEffect, useLayoutEffect, useMemo, useRef, useState, type KeyboardEvent } from 'react'
import { useAuth } from '@/auth/AuthProvider'
import { Link, useNavigate } from 'react-router-dom'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Menu, MenuContent, MenuItem, MenuSeparator, MenuTrigger } from '@/components/ui/menu'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { useOrders } from '@/hooks/orders'
import { useOrcamentosDoPedido } from '@/hooks/orcamentos'
import { EnviarPdfDialog } from '@/features/orders/EnviarPdfDialog'
import { PixDiretoAcoes } from '@/features/orders/PixDireto'
import { useNotes, useQuickReplies } from '@/hooks/crm'
import { useMessages } from '@/hooks/queries'
import { useSetting } from '@/hooks/settings'
import { fetchMedia, invokeFunction } from '@/lib/api'
import { normalizarAnexo } from '@/lib/midia-normalizar'
import { contactLabel, formatDay, formatPhone, formatTime } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import { reacoesPorMensagem, resumo } from '@/lib/messages'
import type { ConversationWithContact, Message } from '@/lib/types'
import { windowInfo } from '@/lib/window'
import { cn } from '@/lib/utils'
import { MessageBubble } from './MessageBubble'
import { MessageInfo } from './MessageInfo'
import { previaTemplate, variaveisTemplate } from '@/lib/aviso-operacional'
import { orcamentoNumero } from '@/lib/orcamentos'
import { pedidoNumero } from '@/lib/pedidos-hub'
import { TEMPLATE_POR_INTENCAO } from '@/lib/templates-oficiais'
import { TemplatePicker } from './TemplatePicker'
import { PerderContato } from '@/features/inbox/PerderContato'
import { mensagemProdutoNaMaquina } from '@/lib/nota-fiscal'
import { mensagemAprovacaoArte } from '@/lib/arte-aprovacao'
import { useBuscaConversa } from '@/hooks/inbox'
import { inserirResposta, navegarOcorrencia } from '@/lib/inbox'
import { AvatarContato } from './AvatarContato'
import { DestaqueContext } from './destaque'
import { PerfilDrawer, type AbaPerfil } from './PerfilDrawer'
import { IconeRaio, PainelRespostas } from './RespostasRapidas'
import { CatalogoBotao } from './CatalogoBotao'
import { FreteBotao } from './FreteBotao'
import { RetornoBotao } from './RetornoBotao'

const PAGE = 60

export function ChatPanel({ conversation }: { conversation: ConversationWithContact }) {
  const qc = useQueryClient()
  const toast = useToast()
  const [limit, setLimit] = useState(PAGE)
  const { data: messages, isLoading } = useMessages(conversation.id, limit)
  const { data: notes } = useNotes(conversation.id)
  const { data: quick } = useQuickReplies()
  const { data: labelsList } = useSetting('labels')
  const { data: orders } = useOrders()
  const [text, setText] = useState('')
  const [mode, setMode] = useState<'reply' | 'note'>('reply')
  const [error, setError] = useState<string | null>(null)
  const [now, setNow] = useState(() => Date.now())
  const [forceTemplate, setForceTemplate] = useState(false)
  const scroller = useRef<HTMLDivElement>(null)
  const bottomRef = useRef<HTMLDivElement>(null)
  const prevHeight = useRef(0)

  const win = windowInfo(conversation, now)
  const ai = conversation.ai_handled
  const linked = useMemo(() => (orders ?? []).filter((o) => o.contact_id === conversation.contact_id), [orders, conversation.contact_id])
  const openOrder = linked.find((o) => !['entregue', 'recompra'].includes(o.stage)) ?? linked[0]
  const { data: orcs } = useOrcamentosDoPedido(openOrder?.id ?? '', conversation.contact_id)
  const orcAtivo = (orcs ?? []).find((o) => ['rascunho', 'enviado', 'aceito'].includes(o.status))
  const [pdfDialog, setPdfDialog] = useState(false)
  const [perdidoAberto, setPerdidoAberto] = useState(false)
  const fileInput = useRef<HTMLInputElement>(null)
  const [replyTo, setReplyTo] = useState<Message | null>(null)
  const [arquivos, setArquivos] = useState<File[]>([])
  const [arrastando, setArrastando] = useState(false)
  const [info, setInfo] = useState<Message | null>(null)
  const [gravando, setGravando] = useState<{ rec: MediaRecorder; inicio: number } | null>(null)
  const [segundos, setSegundos] = useState(0)
  // Lote 11: gaveta do perfil, busca na conversa e respostas rápidas
  const [perfilAberto, setPerfilAberto] = useState(false)
  const [abaPerfil, setAbaPerfil] = useState<AbaPerfil>('perfil')
  const abrirPerfil = (aba: AbaPerfil = 'perfil') => { setAbaPerfil(aba); setPerfilAberto(true) }
  const [buscaAberta, setBuscaAberta] = useState(false)
  const [termoDigitado, setTermoDigitado] = useState('')
  const [termo, setTermo] = useState('')
  const [atual, setAtual] = useState(-1)
  const [respostasAbertas, setRespostasAbertas] = useState(false)

  useEffect(() => {
    const id = setInterval(() => setNow(Date.now()), 30_000)
    return () => clearInterval(id)
  }, [])

  // Abrir a conversa zera as não lidas
  useEffect(() => {
    if (conversation.unread_count > 0) {
      supabase
        .from('conversations')
        .update({ unread_count: 0 })
        .eq('id', conversation.id)
        .then(() => qc.invalidateQueries({ queryKey: ['conversations'] }))
    }
  }, [conversation.id, conversation.unread_count, qc])

  const count = (messages?.length ?? 0) + (notes?.length ?? 0)
  // Mensagem nova: desce até o fim. Carregar anteriores: mantém a posição de leitura.
  useLayoutEffect(() => {
    const el = scroller.current
    if (!el) return
    if (prevHeight.current && limit > PAGE) {
      el.scrollTop = el.scrollHeight - prevHeight.current
      prevHeight.current = 0
    } else {
      bottomRef.current?.scrollIntoView({ block: 'end' })
    }
  }, [count, conversation.id, limit])

  // Botão "Responder com IA": a IA escreve uma sugestão (voz da Laura) no campo; o atendente revisa e envia. Nada é enviado ao cliente.
  const conversaAtual = useRef(conversation.id)
  conversaAtual.current = conversation.id
  const rascunhoIA = useMutation({
    mutationFn: async () => {
      const r = await invokeFunction<{ rascunho_id: string }>('ia-rascunho', { conversation_id: conversation.id })
      const inicio = Date.now()
      while (Date.now() - inicio < 240000) {
        await new Promise((ok) => setTimeout(ok, 2500))
        const { data } = await supabase.from('ia_rascunhos').select('status, texto, erro').eq('id', r.rascunho_id).maybeSingle()
        if (data?.status === 'pronto' && data.texto) return { texto: data.texto as string, conversa: conversation.id }
        if (data?.status === 'erro') throw new Error(String(data.erro ?? 'A IA não conseguiu responder agora.'))
      }
      throw new Error('A IA demorou demais. Tente de novo em instantes.')
    },
    onSuccess: ({ texto, conversa }) => {
      if (conversa !== conversaAtual.current) return
      setText((atual) => (atual.trim() ? `${atual.trim()}\n\n${texto}` : texto))
      taRef.current?.focus()
      toast('ok', 'Sugestão da IA no campo. Revise e envie.')
    },
    onError: (e: Error) => toast('error', e.message),
  })

  const send = useMutation({
    mutationFn: (body: Record<string, unknown>) => invokeFunction('whatsapp-send', { conversation_id: conversation.id, ...body }),
    // UI otimista: a mensagem de texto aparece na conversa na hora; some e avisa só se o envio falhar
    onMutate: (body) => {
      const texto = typeof body.text === 'string' ? body.text : ''
      if (!texto) return { tmp: null as string | null }
      const tmp = `tmp-${Date.now()}`
      const msg: Message = {
        id: tmp, conversation_id: conversation.id, wa_message_id: null, direction: 'out', type: 'text', body: texto,
        template_name: null, media_id: null, media_path: null, status: 'sending' as Message['status'], error: null, created_at: new Date().toISOString(),
      }
      qc.setQueriesData<Message[]>({ queryKey: ['messages', conversation.id] }, (a) => (a ? [...a, msg] : a))
      return { tmp }
    },
    onSuccess: () => {
      setError(null)
      qc.invalidateQueries({ queryKey: ['conversations'] })
    },
    onError: (e: Error) => setError(e.message),
    onSettled: (_d, _e, _v, ctx) => {
      if (ctx?.tmp) qc.setQueriesData<Message[]>({ queryKey: ['messages', conversation.id] }, (a) => a?.filter((m) => m.id !== ctx.tmp))
      qc.invalidateQueries({ queryKey: ['messages', conversation.id] })
    },
  })

  // /resetchat: apaga TODO o histórico deste número (mensagens, notas, tarefas, orçamentos, pedidos não pagos, logs e execuções do agente),
  // como se fosse um cliente novo. Só funciona para números cadastrados como "números de teste" (Configurações) e sem pedido pago.
  const resetChat = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('resetar_chat_completo', { p_conversation: conversation.id })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; erro?: string } | null
      if (!r?.ok) {
        if (r?.erro === 'numero_nao_e_de_teste') throw new Error('Este número não está cadastrado como número de teste (Configurações > Números de teste). Nada foi apagado.')
        if (r?.erro === 'tem_pedido_pago') throw new Error('Este contato tem pedido pago. Pedido pago nunca é apagado. Nada foi apagado.')
        throw new Error('Não foi possível limpar a conversa.')
      }
    },
    onSuccess: () => {
      setText('')
      setError(null)
      qc.invalidateQueries({ queryKey: ['messages', conversation.id] })
      qc.invalidateQueries({ queryKey: ['conversations'] })
      qc.invalidateQueries({ queryKey: ['orders'] })
    },
    onError: (e: Error) => setError(e.message),
  })

  // Apagar conversa (só admin): remove mensagens, orçamentos e pedidos não pagos do contato. Pedido pago nunca é apagado.
  const navegar = useNavigate()
  const { profile } = useAuth()
  const apagarConversa = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('excluir_conversa', { p_conversation: conversation.id, p_motivo: 'Apagada pelo menu do chat' })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; erro?: string } | null
      if (!r?.ok) {
        if (r?.erro === 'tem_pedido_pago') throw new Error('Este contato tem pedido pago. Pedido pago nunca é apagado. Nada foi apagado.')
        throw new Error('Não foi possível apagar a conversa.')
      }
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['conversations'] })
      qc.invalidateQueries({ queryKey: ['orders'] })
      navegar('/inbox')
    },
    onError: (e: Error) => setError(e.message),
  })

  const sendFile = useMutation({
    mutationFn: async (arg: { file: File; caption: string; replyTo?: string | null }) => {
      // Lote 3: imagem vira JPEG sRGB 8 bits e áudio fora de MP3/OGG vira MP3 (evita o 131053 da Meta)
      const pronto = await normalizarAnexo(arg.file)
      const form = new FormData()
      form.append('conversation_id', conversation.id)
      form.append('file', pronto)
      if (arg.caption) form.append('caption', arg.caption)
      if (arg.replyTo) form.append('reply_to', arg.replyTo)
      return invokeFunction('whatsapp-send', form)
    },
    onError: (e: Error) => setError(e.message),
  })

  /** apagar no CRM, restaurar e reagir (ações sobre uma mensagem) */
  const acaoMsg = useMutation({
    mutationFn: (body: Record<string, unknown>) => invokeFunction('whatsapp-send', { conversation_id: conversation.id, ...body }),
    onSuccess: () => {
      setError(null)
      qc.invalidateQueries({ queryKey: ['messages', conversation.id] })
    },
    onError: (e: Error) => setError(e.message),
  })

  /** Envia os arquivos escolhidos (a legenda e a resposta vão no primeiro que aceita legenda) e depois o texto que sobrar. */
  async function enviarComArquivos() {
    const t = text.trim()
    const naoAceitaLegenda = (f: File) => f.type.startsWith('audio/') || f.type === 'image/webp'
    const idxLegenda = t ? arquivos.findIndex((f) => !naoAceitaLegenda(f)) : -1
    let primeiro = true
    try {
      for (let i = 0; i < arquivos.length; i++) {
        await sendFile.mutateAsync({ file: arquivos[i], caption: i === idxLegenda ? t : '', replyTo: primeiro ? replyTo?.wa_message_id : null })
        primeiro = false
      }
      if (t && idxLegenda === -1) await send.mutateAsync({ text: t, ...(primeiro && replyTo?.wa_message_id ? { reply_to: replyTo.wa_message_id } : {}) })
      setArquivos([])
      setText('')
      setReplyTo(null)
      setError(null)
      qc.invalidateQueries({ queryKey: ['messages', conversation.id] })
      qc.invalidateQueries({ queryKey: ['conversations'] })
    } catch {
      /* o erro já aparece no aviso acima */
    }
  }

  /** Lote 3: reenvia uma mensagem que falhou. Anexo é baixado do CRM, normalizado de novo e sobe outra vez. */
  async function reenviar(m: Message) {
    setError(null)
    try {
      if (m.type === 'text') {
        await send.mutateAsync({ text: m.body ?? '' })
      } else {
        const blob = await fetchMedia(m.id)
        const meta = (m.meta ?? {}) as { filename?: string }
        const nome = meta.filename || `${m.type}-${Date.now()}`
        await sendFile.mutateAsync({ file: new File([blob], nome, { type: blob.type || 'application/octet-stream' }), caption: '' })
      }
      toast('ok', 'Mensagem reenviada.')
      qc.invalidateQueries({ queryKey: ['messages', conversation.id] })
    } catch (e) {
      setError(e instanceof Error ? e.message : 'Não foi possível reenviar.')
    }
  }

  function adicionarArquivos(lista: FileList | File[] | null) {
    const novos = Array.from(lista ?? []).filter((f) => f.size > 0)
    if (!novos.length) return
    setError(null)
    setArquivos((a) => [...a, ...novos].slice(0, 10))
  }

  async function alternarGravacao() {
    if (gravando) {
      gravando.rec.stop()
      return
    }
    if (typeof MediaRecorder === 'undefined') {
      setError('Este navegador não grava áudio. Grave pelo celular ou anexe um arquivo de áudio (MP3, OGG, M4A).')
      return
    }
    try {
      const stream = await navigator.mediaDevices.getUserMedia({ audio: true })
      const rec = new MediaRecorder(stream)
      const partes: BlobPart[] = []
      rec.ondataavailable = (e) => e.data.size && partes.push(e.data)
      rec.onstop = async () => {
        stream.getTracks().forEach((t) => t.stop())
        setGravando(null)
        if (!partes.length) return
        try {
          // o navegador grava em webm/mp4 (a Meta recusa com o erro 131053); converte para MP3 antes de anexar
          const { gravacaoParaMp3 } = await import('@/lib/audio-mp3')
          const mp3 = await gravacaoParaMp3(new Blob(partes, { type: rec.mimeType }))
          if (mp3.size > 0) setArquivos((a) => [...a, new File([mp3], `audio-${Date.now()}.mp3`, { type: 'audio/mpeg' })])
        } catch {
          setError('Não consegui preparar o áudio. Tente gravar de novo ou anexe um arquivo MP3.')
        }
      }
      rec.start()
      setSegundos(0)
      setGravando({ rec, inicio: Date.now() })
    } catch {
      setError('Não consegui usar o microfone. Libere a permissão do navegador e tente de novo.')
    }
  }

  useEffect(() => {
    if (!gravando) return
    const id = setInterval(() => setSegundos(Math.floor((Date.now() - gravando.inicio) / 1000)), 500)
    return () => clearInterval(id)
  }, [gravando])

  function enviarOrcamentoPdf() {
    if (!orcAtivo) return setError('Este pedido não tem orçamento ativo para enviar em PDF.')
    setPdfDialog(true)
  }

  const addNote = useMutation({
    mutationFn: async (body: string) => {
      const { error } = await supabase.from('conversation_notes').insert({ conversation_id: conversation.id, body })
      if (error) throw new Error(error.message)
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ['notes', conversation.id] }),
    onError: (e: Error) => toast('error', e.message),
  })

  const updateConv = useMutation({
    mutationFn: async (patch: Record<string, unknown>) => {
      const { error } = await supabase.from('conversations').update(patch).eq('id', conversation.id)
      if (error) throw new Error(error.message)
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ['conversations'] }),
    onError: (e: Error) => toast('error', e.message),
  })

  const logAction = (action: string, reason: string) =>
    supabase.from('agent_logs').insert({ conversation_id: conversation.id, actor: 'humano', action, detail: { reason }, result: 'ok' })

  // trava contra clique repetido: o estado do mutation só atualiza no próximo render, então a ref barra o segundo clique do mesmo instante
  const assumindoRef = useRef(false)
  function takeOver() {
    if (assumindoRef.current || updateConv.isPending || !conversation.ai_handled) return
    assumindoRef.current = true
    updateConv.mutate(
      { ai_handled: false, attendant_changed_at: new Date().toISOString(), attendant_change_reason: 'Assumido pelo dono', needs_human: false },
      {
        onSuccess: () => {
          void logAction('assumiu_conversa', 'Assumido pelo dono')
        },
        onSettled: () => { assumindoRef.current = false },
      },
    )
  }
  function giveBack() {
    updateConv.mutate({ ai_handled: true, attendant_changed_at: new Date().toISOString(), attendant_change_reason: 'Devolvido para a IA' })
    void logAction('devolveu_para_ia', 'Devolvido para a IA')
  }

  function submit() {
    const t = text.trim()
    if (mode === 'reply' && t.toLowerCase() === '/resetchat') {
      if (resetChat.isPending) return
      if (!window.confirm('Apagar TODO o histórico deste número (mensagens, notas, tarefas, orçamentos, pedidos não pagos e logs do agente)? Só funciona em número de teste. Não dá para desfazer.')) return
      return void resetChat.mutate()
    }
    if (mode === 'reply' && arquivos.length) return void enviarComArquivos()
    if (!t) return
    if (mode === 'note') {
      addNote.mutate(t, { onSuccess: () => setText('') })
      return
    }
    const resp = replyTo?.wa_message_id
    setText('')
    setReplyTo(null)
    send.mutate({ text: t, ...(resp ? { reply_to: resp } : {}) }, { onError: () => setText((atual) => atual || t) })
  }

  // Atalho "/": sugere respostas rápidas
  const slash = mode === 'reply' && text.startsWith('/') && !text.includes(' ') ? text.slice(1).toLowerCase() : null
  const suggestions = slash === null ? [] : (quick ?? []).filter((q) => q.shortcut.startsWith(slash) || q.title.toLowerCase().includes(slash)).slice(0, 5)

  function onKeyDown(e: KeyboardEvent<HTMLTextAreaElement>) {
    if (e.key === 'Enter' && !e.shiftKey) {
      e.preventDefault()
      if (suggestions.length === 1 && slash !== null) setText(suggestions[0].body)
      else submit()
    }
  }

  // campo de mensagem cresce com o texto (até 140 px) e volta ao normal depois de enviar
  const taRef = useRef<HTMLTextAreaElement>(null)
  useLayoutEffect(() => {
    const t = taRef.current
    if (!t) return
    t.style.height = 'auto'
    t.style.height = `${Math.min(t.scrollHeight, 140)}px`
  }, [text, mode])

  const timeline = useMemo(() => {
    const items = [
      ...(messages ?? []).filter((m) => m.type !== 'reaction').map((m) => ({ kind: 'msg' as const, at: m.created_at, m })),
      ...(notes ?? []).map((n) => ({ kind: 'note' as const, at: n.created_at, n })),
    ]
    return items.sort((a, b) => a.at.localeCompare(b.at))
  }, [messages, notes])

  const reacoes = useMemo(() => reacoesPorMensagem(messages ?? []), [messages])
  const irPara = (waId: string) => document.getElementById(`msg-${waId}`)?.scrollIntoView({ behavior: 'smooth', block: 'center' })

  // Lote 11: busca na conversa (no banco, inclui transcrição de áudio e mensagens antigas ainda não carregadas)
  useEffect(() => {
    const id = setTimeout(() => setTermo(termoDigitado.trim()), 300)
    return () => clearTimeout(id)
  }, [termoDigitado])
  const busca = useBuscaConversa(conversation.id, buscaAberta ? termo : '')
  const ocorrencias = useMemo(() => (buscaAberta && termo.length >= 2 ? busca.data ?? [] : []), [buscaAberta, termo, busca.data])
  // como no WhatsApp Web, começa pela ocorrência mais recente
  useEffect(() => setAtual(ocorrencias.length ? ocorrencias.length - 1 : -1), [ocorrencias])
  const ocorrenciaAtual = atual >= 0 ? ocorrencias[atual] : undefined
  useEffect(() => {
    if (!ocorrenciaAtual) return
    // a mensagem ainda não foi carregada: carrega até ela (e um pouco antes)
    if (ocorrenciaAtual.posicao > limit) return void setLimit(ocorrenciaAtual.posicao + 10)
    const el = scroller.current?.querySelector(`[data-msg-id="${ocorrenciaAtual.id}"]`)
    el?.scrollIntoView({ block: 'center' })
  }, [ocorrenciaAtual, limit, messages])
  function fecharBusca() {
    setBuscaAberta(false)
    setTermoDigitado('')
    setTermo('')
  }
  let lastDay = ''
  const canReply = !ai && win.open && !forceTemplate

  return (
    <div
      className="relative flex h-full flex-col bg-secondary/40"
      onDragOver={(e) => {
        if (mode !== 'reply' || !canReply || !e.dataTransfer.types.includes('Files')) return
        e.preventDefault()
        setArrastando(true)
      }}
      onDragLeave={(e) => {
        if (e.currentTarget === e.target) setArrastando(false)
      }}
      onDrop={(e) => {
        if (mode !== 'reply' || !canReply) return
        e.preventDefault()
        setArrastando(false)
        adicionarArquivos(e.dataTransfer.files)
      }}
    >
      {arrastando && (
        <div className="pointer-events-none absolute inset-0 z-30 flex items-center justify-center border-4 border-dashed border-brand-cyan bg-brand-cyan/10 text-lg font-black">
          Solte para anexar (foto, vídeo, áudio ou documento)
        </div>
      )}
      <MessageInfo m={info} onClose={() => setInfo(null)} />
      <PerfilDrawer open={perfilAberto} onOpenChange={setPerfilAberto} conversation={conversation} pedidos={linked} aba={abaPerfil} onAba={setAbaPerfil} />
      <EnviarPdfDialog
        open={pdfDialog}
        onOpenChange={setPdfDialog}
        orcamento={orcAtivo ? { id: orcAtivo.id, numero: orcAtivo.numero, pdf_enviado_em: orcAtivo.pdf_enviado_em ?? null } : null}
        janelaAberta={win.open}
      />
      <header className="border-b bg-card">
        <div className="flex items-center gap-1 px-2 py-1.5 md:gap-3 md:px-4 md:py-3">
          <Link to="/inbox" className="flex h-11 w-11 shrink-0 items-center justify-center rounded-md hover:bg-secondary md:hidden" aria-label="Voltar para a lista">
            <ArrowLeft className="h-5 w-5" />
          </Link>
          {/* Lote 11: cabeçalho clicável abre a gaveta do perfil (como no WhatsApp Web) */}
          <button
            type="button"
            onClick={() => abrirPerfil('perfil')}
            aria-label={`Abrir perfil de ${contactLabel(conversation.contact)}`}
            title="Dados do contato, pedidos, mídias e documentos"
            className="flex min-h-11 min-w-0 flex-1 items-center gap-2 rounded-md px-1 text-left hover:bg-secondary md:min-w-fit md:flex-none md:pr-3"
          >
            <AvatarContato contact={conversation.contact} className="h-9 w-9 text-xs md:h-10 md:w-10" />
            <span className="min-w-0">
              <span className={cn('block text-base font-black leading-tight md:text-sm', conversation.contact.name?.trim() ? 'truncate' : 'whitespace-nowrap')}>{contactLabel(conversation.contact)}</span>
              {conversation.contact.name?.trim() ? <span className="block whitespace-nowrap text-xs text-muted-foreground">{formatPhone(conversation.contact.wa_id)}</span> : <span className="block text-xs text-muted-foreground">Toque para ver o perfil</span>}
            </span>
          </button>
          {/* Desktop: todas as ações à vista */}
          <div className="ml-auto hidden min-w-0 flex-wrap items-center justify-end gap-2 md:flex">
            <span className={cn('flex items-center gap-1 rounded-sm px-2 py-1 text-xs font-bold', ai ? 'bg-brand-blue text-white' : 'bg-ink/10 text-ink')}>
              {ai ? <Bot className="h-3.5 w-3.5" aria-hidden /> : <User className="h-3.5 w-3.5" aria-hidden />}
              {ai ? 'IA atendendo' : 'Humano atendendo'}
            </span>
            {ai ? (
              <Button size="sm" onClick={takeOver} disabled={updateConv.isPending}>Assumir conversa</Button>
            ) : (
              <Button size="sm" variant="outline" onClick={giveBack} disabled={updateConv.isPending}>Devolver para a IA</Button>
            )}
            <Button variant="outline" size="icon" aria-label="Buscar na conversa" title="Buscar na conversa" aria-pressed={buscaAberta} onClick={() => (buscaAberta ? fecharBusca() : setBuscaAberta(true))}>
              <Search className="h-4 w-4" />
            </Button>
            <Button variant="outline" size="sm" onClick={() => abrirPerfil('perfil')}>
              Perfil
            </Button>
          </div>
          {/* Celular: só o essencial; o resto vai no menu (divulgação progressiva) */}
          <div className="flex shrink-0 items-center md:hidden">
            <span
              className={cn('mr-1 flex h-8 items-center gap-1 rounded-full px-2.5 text-xs font-bold', ai ? 'bg-brand-blue text-white' : 'bg-ink/10 text-ink')}
              role="status"
            >
              {ai ? <Bot className="h-3.5 w-3.5" aria-hidden /> : <User className="h-3.5 w-3.5" aria-hidden />}
              {ai ? 'IA' : 'Você'}
            </span>
            <button onClick={() => (buscaAberta ? fecharBusca() : setBuscaAberta(true))} aria-label="Buscar na conversa" aria-pressed={buscaAberta} className="flex h-11 w-10 items-center justify-center rounded-md hover:bg-secondary">
              <Search className="h-5 w-5" />
            </button>
            <Menu>
              <MenuTrigger aria-label="Mais ações" className="flex h-11 w-11 items-center justify-center rounded-md hover:bg-secondary">
                <MoreVertical className="h-5 w-5" />
              </MenuTrigger>
              <MenuContent align="end">
                <MenuItem onSelect={() => abrirPerfil('perfil')}>
                  <Info className="h-4 w-4" /> Perfil do contato
                </MenuItem>
                <MenuItem onSelect={() => abrirPerfil('midias')}>
                  <FileText className="h-4 w-4" /> Mídias e documentos
                </MenuItem>
                <MenuSeparator />
                <MenuItem onSelect={ai ? takeOver : giveBack} disabled={updateConv.isPending}>
                  {ai ? <User className="h-4 w-4" /> : <Bot className="h-4 w-4" />} {ai ? 'Assumir conversa' : 'Devolver para a IA'}
                </MenuItem>
                <MenuItem onSelect={() => updateConv.mutate({ needs_human: !conversation.needs_human })}>
                  {conversation.needs_human ? 'Tirar marca de atenção' : 'Marcar: precisa de atenção'}
                </MenuItem>
                {conversation.contact.status_lead !== 'perdido' && (
                  <MenuItem onSelect={() => setPerdidoAberto(true)}>
                    <span className="text-destructive">Marcar cliente como perdido</span>
                  </MenuItem>
                )}
                {profile?.role === 'admin' && (
                  <>
                    <MenuSeparator />
                    <MenuItem
                      disabled={apagarConversa.isPending}
                      onSelect={() => { if (window.confirm('Apagar esta conversa inteira (mensagens, notas, orçamentos e pedidos não pagos)? Pedido pago nunca é apagado. O contato continua cadastrado. Não dá para desfazer.')) apagarConversa.mutate() }}
                    >
                      <span className="text-destructive">Apagar conversa</span>
                    </MenuItem>
                  </>
                )}
                {openOrder && (
                  <>
                    <MenuSeparator />
                    <MenuItem asChild>
                      <Link to={`/kanban?pedido=${openOrder.id}`}>Abrir pedido #{openOrder.number}</Link>
                    </MenuItem>
                  </>
                )}
              </MenuContent>
            </Menu>
          </div>
        </div>
        {buscaAberta && (
          <div className="flex items-center gap-1 border-t px-2 py-1.5 md:px-4" role="search" aria-label="Buscar na conversa">
            <Search className="h-4 w-4 shrink-0 text-muted-foreground" aria-hidden />
            <input
              autoFocus
              value={termoDigitado}
              onChange={(e) => setTermoDigitado(e.target.value)}
              onKeyDown={(e) => {
                if (e.key === 'Escape') fecharBusca()
                if (e.key === 'Enter') { e.preventDefault(); setAtual((a) => navegarOcorrencia(a, ocorrencias.length, e.shiftKey ? 1 : -1)) }
              }}
              placeholder="Buscar mensagens e áudios"
              aria-label="Termo da busca"
              className="min-h-10 min-w-0 flex-1 bg-transparent text-sm outline-none"
            />
            <span className="shrink-0 text-xs tabular text-muted-foreground" aria-live="polite">
              {termo.length < 2 ? '' : busca.isFetching ? 'Buscando…' : ocorrencias.length ? `${atual + 1} de ${ocorrencias.length}` : 'Nada encontrado'}
            </span>
            <button type="button" aria-label="Ocorrência anterior" disabled={!ocorrencias.length} onClick={() => setAtual((a) => navegarOcorrencia(a, ocorrencias.length, -1))} className="flex h-10 w-9 items-center justify-center rounded-md hover:bg-secondary disabled:opacity-40">
              <ChevronUp className="h-4 w-4" />
            </button>
            <button type="button" aria-label="Próxima ocorrência" disabled={!ocorrencias.length} onClick={() => setAtual((a) => navegarOcorrencia(a, ocorrencias.length, 1))} className="flex h-10 w-9 items-center justify-center rounded-md hover:bg-secondary disabled:opacity-40">
              <ChevronDown className="h-4 w-4" />
            </button>
            <button type="button" aria-label="Fechar busca" onClick={fecharBusca} className="flex h-10 w-9 items-center justify-center rounded-md hover:bg-secondary">
              <X className="h-4 w-4" />
            </button>
          </div>
        )}
        <PerderContato open={perdidoAberto} onOpenChange={setPerdidoAberto} contactId={conversation.contact_id} nome={conversation.contact.name || 'Cliente'} />
        {/* Etiquetas: uma linha só, com rolagem lateral no celular (nada de 3 linhas de botões) */}
        <div className="flex items-center gap-1.5 overflow-x-auto px-3 pb-2 [scrollbar-width:none] md:flex-wrap md:px-4 md:pb-3 [&>*]:shrink-0 md:[&>*]:shrink">
          {openOrder && (
            <Link to={`/kanban?pedido=${openOrder.id}`} className="order-first inline-flex min-h-11 items-center gap-1 rounded-full border bg-background md:min-h-9 px-3 text-xs font-semibold text-link underline md:order-last md:ml-auto md:rounded-sm md:px-2">
              Pedido #{openOrder.number}
            </Link>
          )}
          <button
            onClick={() => updateConv.mutate({ needs_human: !conversation.needs_human })}
            aria-pressed={!!conversation.needs_human}
            className={cn(
              'min-h-11 whitespace-nowrap rounded-full border px-3 text-xs font-semibold md:min-h-9 md:rounded-sm md:px-2',
              conversation.needs_human ? 'border-brand-red bg-brand-red text-white' : 'hidden bg-background text-muted-foreground hover:bg-secondary md:block',
            )}
          >
            {conversation.needs_human ? 'Precisa de atenção' : 'Marcar: precisa de atenção'}
          </button>
          {(labelsList ?? []).map((l) => {
            const on = conversation.labels?.includes(l)
            return (
              <button
                key={l}
                aria-pressed={!!on}
                onClick={() => updateConv.mutate({ labels: on ? (conversation.labels ?? []).filter((x) => x !== l) : [...(conversation.labels ?? []), l] })}
                className={cn('min-h-11 whitespace-nowrap rounded-full border px-3 text-xs font-medium md:min-h-9 md:rounded-sm md:px-2', on ? 'border-brand-cyan bg-brand-cyan/20 font-bold text-ink' : 'bg-background text-muted-foreground hover:bg-secondary')}
              >
                {l}
              </button>
            )
          })}
        </div>
      </header>

      <DestaqueContext.Provider value={buscaAberta ? termo : ''}>
      <div ref={scroller} className="min-h-0 flex-1 space-y-1 overflow-y-auto px-4 py-4">
        {(messages?.length ?? 0) >= limit && (
          <div className="text-center">
            <Button
              variant="outline"
              size="sm"
              onClick={() => {
                prevHeight.current = scroller.current?.scrollHeight ?? 0
                setLimit((l) => l + PAGE)
              }}
            >
              Carregar mensagens anteriores
            </Button>
          </div>
        )}
        {isLoading && <p className="text-center text-sm text-muted-foreground">Carregando mensagens…</p>}
        {timeline.map((item) => {
          const day = formatDay(item.at)
          const showDay = day !== lastDay
          lastDay = day
          const dayEl = showDay && (
            <p className="my-3 text-center text-xs text-muted-foreground">
              <span className="rounded-full bg-card px-3 py-1 shadow-sm">{day}</span>
            </p>
          )
          if (item.kind === 'note') {
            return (
              <div key={`n-${item.n.id}`}>
                {dayEl}
                <div className="flex justify-center">
                  <div className="max-w-[85%] rounded-md border border-dashed border-brand-yellow bg-brand-yellow/20 px-3 py-2 text-sm">
                    <p className="mb-0.5 flex items-center gap-1 text-[11px] font-bold uppercase tracking-wide"><Lock className="h-3 w-3" aria-hidden /> Nota interna · o cliente não vê</p>
                    <p className="whitespace-pre-wrap break-words">{item.n.body}</p>
                    <p className="mt-1 text-right text-[11px] text-muted-foreground">{formatTime(item.n.created_at)}</p>
                  </div>
                </div>
              </div>
            )
          }
          const m = item.m
          return (
            <div key={m.id} data-msg-id={m.id} className={cn('rounded-lg transition-shadow', ocorrenciaAtual?.id === m.id && 'ring-2 ring-brand-yellow ring-offset-2 ring-offset-secondary')}>
              {dayEl}
              <MessageBubble
                m={m}
                todas={messages ?? []}
                reacoes={m.wa_message_id ? reacoes[m.wa_message_id] : undefined}
                podeReagir={canReply && !!m.wa_message_id}
                onResponder={(x) => setReplyTo(x)}
                onReagir={(x, emoji) => acaoMsg.mutate({ action: 'react', message_id: x.id, emoji })}
                onApagar={(x) => {
                  if (window.confirm('Apagar esta mensagem no CRM? O cliente continua vendo a dele (a API oficial do WhatsApp não apaga no celular do cliente). Dá para restaurar depois.')) acaoMsg.mutate({ action: 'delete', message_id: x.id })
                }}
                onRestaurar={(x) => acaoMsg.mutate({ action: 'restore', message_id: x.id })}
                onDados={setInfo}
                onIrPara={irPara}
                onReenviar={reenviar}
              />
            </div>
          )
        })}
        {!isLoading && timeline.length === 0 && <p className="py-10 text-center text-sm text-muted-foreground">Nenhuma mensagem ainda.</p>}
        <div ref={bottomRef} />
      </div>
      </DestaqueContext.Provider>

      <footer className="border-t bg-card px-3 pt-2 pb-[max(0.75rem,env(safe-area-inset-bottom))] md:p-3">
        {error && (
          <p role="alert" className="mb-2 rounded-md border border-destructive/30 bg-destructive/5 px-3 py-2 text-sm">
            {error}
          </p>
        )}

        <div className="mb-2 flex items-center gap-1.5 overflow-x-auto [scrollbar-width:none] md:flex-wrap [&>*]:shrink-0" role="tablist" aria-label="Tipo de envio">
          <button role="tab" aria-selected={mode === 'reply'} onClick={() => setMode('reply')} className={cn('min-h-11 rounded-full px-3.5 text-sm font-bold md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs', mode === 'reply' ? 'bg-ink text-white' : 'bg-secondary')}>
            Responder
          </button>
          <button role="tab" aria-selected={mode === 'note'} onClick={() => setMode('note')} className={cn('inline-flex min-h-11 items-center gap-1 rounded-full px-4 text-sm font-bold md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs', mode === 'note' ? 'bg-brand-yellow text-ink' : 'bg-secondary')}>
            <StickyNote className="h-3.5 w-3.5" aria-hidden /> <span className="md:hidden">Nota</span><span className="hidden md:inline">Nota interna</span>
          </button>
          {mode === 'reply' && canReply && (
            <>
              <button
                disabled={!orcAtivo}
                onClick={enviarOrcamentoPdf}
                title={orcAtivo ? 'Envia o PDF do orçamento no WhatsApp' : 'Este pedido não tem orçamento ativo. Crie ou abra o orçamento no pedido.'}
                className="inline-flex min-h-11 items-center gap-1 whitespace-nowrap rounded-full border px-3 text-sm font-semibold disabled:opacity-40 md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs"
              >
                <FileText className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden /> <span className="md:hidden">PDF</span><span className="hidden md:inline">Enviar PDF do orçamento</span>
              </button>
              <button
                disabled={!openOrder}
                title={openOrder ? 'Confere e renova o link antes de inserir' : 'Sem pedido aberto'}
                onClick={() => {
                  if (!openOrder) return
                  const total = openOrder.fin.total
                  renovarLinkPagar(openOrder.id)
                    .then((link) => setText(`Segue o link para pagamento (${formatBRL(total)}): ${link}`))
                    .catch((e) => toast('error', e instanceof Error ? e.message : 'Link indisponível.'))
                }}
                className="inline-flex min-h-11 items-center gap-1 whitespace-nowrap rounded-full border px-3 text-sm font-semibold disabled:opacity-40 md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs"
              >
                <Link2 className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden /> <span className="md:hidden">Link</span><span className="hidden md:inline">Link de pagamento</span>
              </button>
            </>
          )}
          {mode === 'reply' && <CatalogoBotao conversationId={conversation.id} janelaAberta={win.open} />}
          <FreteBotao conversationId={conversation.id} />
          <RetornoBotao conversationId={conversation.id} />
          {mode === 'reply' && openOrder && !['perdido', 'entregue', 'recompra'].includes(openOrder.stage) && (
            <PixDiretoAcoes order={openOrder} total={openOrder.fin.total} />
          )}
        </div>

        {mode === 'note' || canReply ? (
          <div>
            {mode === 'reply' && respostasAbertas && (
              <PainelRespostas
                respostas={quick ?? []}
                onFechar={() => setRespostasAbertas(false)}
                onEscolher={(r) => {
                  setText((atual) => inserirResposta(atual, r.body))
                  setRespostasAbertas(false)
                  taRef.current?.focus()
                }}
              />
            )}
            {suggestions.length > 0 && (
              <ul className="mb-2 overflow-hidden rounded-md border bg-background" role="listbox" aria-label="Respostas rápidas">
                {suggestions.map((s) => (
                  <li key={s.id}>
                    <button role="option" aria-selected="false" onClick={() => setText(s.body)} className="flex min-h-11 w-full items-start gap-2 px-3 py-1.5 text-left text-sm hover:bg-secondary md:min-h-9">
                      <code className="rounded-sm bg-secondary px-1 text-xs font-bold">/{s.shortcut}</code>
                      <span className="min-w-0 flex-1"><strong>{s.title}</strong> <span className="text-muted-foreground">{s.body.slice(0, 70)}</span></span>
                    </button>
                  </li>
                ))}
              </ul>
            )}
            {mode === 'reply' && replyTo && (
              <div className="mb-2 flex items-start gap-2 rounded-md border-l-4 border-brand-blue bg-background px-3 py-2 text-xs">
                <div className="min-w-0 flex-1">
                  <p className="font-bold text-brand-blue">Respondendo {replyTo.direction === 'out' ? 'a você' : 'ao cliente'}</p>
                  <p className="line-clamp-2 text-muted-foreground">{resumo(replyTo)}</p>
                </div>
                <button aria-label="Cancelar resposta" onClick={() => setReplyTo(null)} className="flex h-6 w-6 items-center justify-center rounded-full hover:bg-secondary"><X className="h-4 w-4" /></button>
              </div>
            )}
            {mode === 'reply' && arquivos.length > 0 && (
              <ul className="mb-2 flex flex-wrap gap-1.5" aria-label="Arquivos para enviar">
                {arquivos.map((f, i) => (
                  <li key={`${f.name}-${i}`} className="flex max-w-full items-center gap-1.5 rounded-md border bg-background px-2 py-1 text-xs">
                    {f.type.startsWith('image/') ? <img src={URL.createObjectURL(f)} alt="" className="h-8 w-8 rounded object-cover" /> : f.type.startsWith('audio/') ? <Mic className="h-4 w-4" aria-hidden /> : <FileText className="h-4 w-4" aria-hidden />}
                    <span className="max-w-40 truncate">{f.name}</span>
                    <button aria-label={`Remover ${f.name}`} onClick={() => setArquivos((a) => a.filter((_, j) => j !== i))} className="flex h-5 w-5 items-center justify-center rounded-full hover:bg-secondary"><X className="h-3.5 w-3.5" /></button>
                  </li>
                ))}
              </ul>
            )}
            <div className="flex flex-wrap items-end gap-2">
              {mode === 'reply' && (
                <div className="flex gap-2">
                  <input
                    ref={fileInput}
                    type="file"
                    multiple
                    className="hidden"
                    accept="image/jpeg,image/png,image/webp,video/mp4,video/3gpp,audio/*,application/pdf,.doc,.docx,.xls,.xlsx,.ppt,.pptx,.txt"
                    onChange={(e) => {
                      adicionarArquivos(e.target.files)
                      e.target.value = ''
                    }}
                  />
                  <Button type="button" variant="outline" size="icon" aria-label="Anexar arquivo" title="Anexar foto, vídeo, áudio ou documento (até 16 MB). Também dá para arrastar e soltar ou colar uma imagem." disabled={sendFile.isPending || !win.open} onClick={() => fileInput.current?.click()}>
                    <Paperclip className="h-4 w-4" />
                  </Button>
                  <Button type="button" variant={respostasAbertas ? 'default' : 'outline'} size="icon" aria-label="Respostas rápidas" aria-expanded={respostasAbertas} title="Respostas rápidas (ou digite / no campo)" onClick={() => setRespostasAbertas((v) => !v)}>
                    <IconeRaio className="h-4 w-4" />
                  </Button>
                  <Button type="button" variant="outline" size="icon" aria-label="Responder com IA" title="A IA lê a conversa e escreve uma sugestão de resposta no campo. Nada é enviado: revise e envie." disabled={!win.open || send.isPending || rascunhoIA.isPending} onClick={() => rascunhoIA.mutate()}>
                    {rascunhoIA.isPending ? <Loader2 className="h-4 w-4 animate-spin" /> : <Sparkles className="h-4 w-4" />}
                  </Button>
                  <Button type="button" variant="outline" size="icon" aria-label="Avisar que o produto está na máquina" title="Arte aprovada: coloca no campo o aviso de que o material já foi para a máquina. Confira e envie." disabled={!win.open || send.isPending} onClick={() => { setText(mensagemProdutoNaMaquina(conversation.contact.name)); taRef.current?.focus() }}>
                    <Printer className="h-4 w-4" aria-hidden />
                  </Button>
                  <Button type="button" variant="outline" size="icon" className="text-xs font-black" aria-label="Pedir aprovação da arte" title="Coloca no campo a mensagem de aprovação da arte. Anexe o arquivo da arte e envie." disabled={!win.open || send.isPending} onClick={() => { setText(mensagemAprovacaoArte(conversation.contact.name)); taRef.current?.focus() }}>
                    Arte
                  </Button>
                  <Button type="button" variant={gravando ? 'destructive' : 'outline'} size="icon" aria-label={gravando ? 'Parar gravação' : 'Gravar áudio'} title={gravando ? `Gravando ${segundos}s. Clique para parar.` : 'Gravar áudio'} disabled={sendFile.isPending || !win.open} onClick={() => void alternarGravacao()}>
                    {gravando ? <Square className="h-4 w-4" /> : <Mic className="h-4 w-4" />}
                  </Button>
                </div>
              )}
              <Textarea
                ref={taRef}
                value={text}
                onChange={(e) => setText(e.target.value)}
                onKeyDown={onKeyDown}
                onPaste={(e) => {
                  const imgs = Array.from(e.clipboardData.files)
                  if (imgs.length && mode === 'reply' && win.open) {
                    e.preventDefault()
                    adicionarArquivos(imgs)
                  }
                }}
                rows={text.includes('\n') ? 5 : 1}
                className={cn('min-h-11 min-w-[14rem] flex-1 basis-[14rem] resize-none py-2.5 md:min-h-[60px] md:py-2', mode === 'note' && 'border-brand-yellow bg-brand-yellow/10')}
                placeholder={mode === 'note' ? 'Nota só para você (o cliente não recebe)' : 'Digite uma mensagem ou / para respostas rápidas'}
                aria-label={mode === 'note' ? 'Nota interna' : 'Mensagem'}
              />
              <Button onClick={submit} disabled={(!text.trim() && !(mode === 'reply' && arquivos.length)) || send.isPending || sendFile.isPending || addNote.isPending} size="icon" aria-label={mode === 'note' ? 'Salvar nota' : 'Enviar'}>
                <Send className="h-4 w-4" />
              </Button>
            </div>
            {mode === 'reply' && (
              <p className="mt-1.5 text-[11px] text-muted-foreground">
                Janela de {win.kind} aberta{win.kind === '72h' ? ' (conversa veio de anúncio)' : ''}: restam <strong className="tabular">{win.remaining}</strong>.{' '}
                <button className="inline-flex min-h-6 items-center underline" onClick={() => setForceTemplate(true)}>
                  Enviar template
                </button>
              </p>
            )}
          </div>
        ) : ai ? (
          <div className="flex flex-wrap items-center justify-between gap-3 rounded-md border border-brand-blue/30 bg-brand-blue/5 p-3 text-sm">
            <p className="flex items-center gap-2"><Bot className="h-4 w-4 shrink-0" aria-hidden /> A IA está atendendo esta conversa. Assuma para responder você mesmo.</p>
            <Button size="sm" onClick={takeOver} disabled={updateConv.isPending}>Assumir conversa</Button>
          </div>
        ) : (
          <div className="space-y-3">
            <p className="flex items-start gap-2 text-sm text-muted-foreground">
              <Lock className="mt-0.5 h-4 w-4 shrink-0" />
              {win.open ? 'Enviando um template.' : 'A janela de atendimento está fechada. Para falar com este contato, envie um template aprovado.'}
              {win.open && (
                <button className="underline" onClick={() => setForceTemplate(false)}>
                  Voltar ao texto
                </button>
              )}
            </p>
            {!win.open && <ReabrirJanela nome={conversation.contact.name} pedido={orcAtivo?.numero ? orcamentoNumero(orcAtivo.numero) : openOrder ? pedidoNumero(openOrder) : undefined} sending={send.isPending} onSend={(body) => send.mutate(body)} />}
            <TemplatePicker sending={send.isPending} onSend={(t) => send.mutate({ template_name: t.name, language: t.language, variables: t.variables })} />
          </div>
        )}
        {badges(conversation)}
      </footer>
    </div>
  )
}

/** Janela de 24 h fechada: um botão dispara o template aprovado "atualizacao_pedido" (Lote 3) com o nome, o número SG e a mensagem digitada. */
function ReabrirJanela({ nome, pedido, sending, onSend }: { nome: string | null; pedido?: string; sending: boolean; onSend: (body: Record<string, unknown>) => void }) {
  const [detalhe, setDetalhe] = useState('')
  const variaveis = variaveisTemplate('aviso', nome, detalhe, pedido)
  return (
    <div className="space-y-2 rounded-md border border-brand-yellow/60 bg-brand-yellow/10 p-3">
      <p className="text-sm font-semibold">Reabrir a janela de 24 h</p>
      <Textarea aria-label="Mensagem sobre o pedido" rows={2} value={detalhe} onChange={(e) => setDetalhe(e.target.value)} placeholder="Ex.: seu pedido está pronto para retirada. Qual o melhor horário?" />
      <p className="text-[11px] text-muted-foreground">Sai como: "{previaTemplate('aviso', variaveis)}"</p>
      <Button size="sm" disabled={!variaveis[2] || sending} onClick={() => onSend({ template_name: TEMPLATE_POR_INTENCAO.aviso, language: 'pt_BR', variables: variaveis })}>
        Enviar aviso e reabrir a conversa
      </Button>
    </div>
  )
}

function badges(c: ConversationWithContact) {
  return c.summary ? (
    <p className="mt-2 border-t pt-2 text-xs text-muted-foreground">
      <Badge className="mr-1 bg-brand-blue/10 text-brand-blue">Resumo da IA</Badge>
      {c.summary}
    </p>
  ) : null
}
