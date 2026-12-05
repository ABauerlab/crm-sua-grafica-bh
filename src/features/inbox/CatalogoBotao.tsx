import { useMutation, useQueryClient } from '@tanstack/react-query'
import { BookOpen, Check, Loader2, X } from 'lucide-react'
import { useEffect, useState } from 'react'
import { useToast } from '@/components/ui/toast'
import { invokeFunction } from '@/lib/api'
import { cn } from '@/lib/utils'

export const CATALOGO_TEXTOS = {
  botao: 'Enviar catálogo',
  botaoCurto: 'Catálogo',
  confirmar: 'Enviar o catálogo?',
  sim: 'Enviar',
  janelaFechada: 'Disponível apenas com janela aberta',
  titulo: 'Envia o catálogo oficial em PDF no WhatsApp, com uma legenda amigável',
  enviado: 'Catálogo enviado.',
} as const

const base =
  'inline-flex min-h-11 items-center gap-1 whitespace-nowrap rounded-full border px-3 text-sm font-semibold md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs'

/** Botão "Catálogo" da barra de ações da Inbox: um clique abre a confirmação, o segundo envia (whatsapp-send, modo catálogo). */
export function CatalogoBotao({ conversationId, janelaAberta }: { conversationId: string; janelaAberta: boolean }) {
  const qc = useQueryClient()
  const toast = useToast()
  const [confirmando, setConfirmando] = useState(false)

  // troca de conversa ou janela fechando: some a confirmação pendente
  useEffect(() => setConfirmando(false), [conversationId, janelaAberta])

  const enviar = useMutation({
    mutationFn: () => invokeFunction('whatsapp-send', { conversation_id: conversationId, catalogo: true }),
    onSuccess: () => {
      setConfirmando(false)
      toast('ok', CATALOGO_TEXTOS.enviado)
      qc.invalidateQueries({ queryKey: ['messages', conversationId] })
      qc.invalidateQueries({ queryKey: ['conversations'] })
    },
    onError: (e: Error) => {
      setConfirmando(false)
      toast('error', e.message)
    },
  })

  if (!janelaAberta) {
    // aria-disabled (e não disabled) para o toque no celular explicar o motivo, já que não há tooltip
    return (
      <button
        type="button"
        aria-disabled="true"
        title={CATALOGO_TEXTOS.janelaFechada}
        onClick={() => toast('error', CATALOGO_TEXTOS.janelaFechada)}
        className={cn(base, 'cursor-not-allowed opacity-40')}
      >
        <BookOpen className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden />
        <span className="md:hidden">{CATALOGO_TEXTOS.botaoCurto}</span>
        <span className="hidden md:inline">{CATALOGO_TEXTOS.botao}</span>
        <span className="sr-only">: {CATALOGO_TEXTOS.janelaFechada}</span>
      </button>
    )
  }

  if (confirmando || enviar.isPending) {
    return (
      <span role="group" aria-label={CATALOGO_TEXTOS.confirmar} className="inline-flex items-center gap-1 rounded-full border border-brand-cyan bg-brand-cyan/10 pl-3 md:rounded-sm md:pl-2">
        <span className="text-sm font-semibold md:text-xs">{CATALOGO_TEXTOS.confirmar}</span>
        <button
          type="button"
          autoFocus
          disabled={enviar.isPending}
          onClick={() => enviar.mutate()}
          className="inline-flex min-h-11 min-w-11 items-center justify-center gap-1 rounded-full bg-primary px-3 text-sm font-bold text-primary-foreground disabled:opacity-60 md:min-h-9 md:min-w-0 md:rounded-sm md:px-2 md:text-xs"
        >
          {enviar.isPending ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden /> : <Check className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden />}
          {CATALOGO_TEXTOS.sim}
        </button>
        <button
          type="button"
          aria-label="Cancelar envio do catálogo"
          disabled={enviar.isPending}
          onClick={() => setConfirmando(false)}
          className="inline-flex min-h-11 min-w-11 items-center justify-center rounded-full text-muted-foreground hover:bg-secondary disabled:opacity-40 md:min-h-9 md:min-w-9 md:rounded-sm"
        >
          <X className="h-4 w-4" aria-hidden />
        </button>
      </span>
    )
  }

  return (
    <button type="button" title={CATALOGO_TEXTOS.titulo} onClick={() => setConfirmando(true)} className={cn(base, 'hover:bg-secondary')}>
      <BookOpen className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden />
      <span className="md:hidden">{CATALOGO_TEXTOS.botaoCurto}</span>
      <span className="hidden md:inline">{CATALOGO_TEXTOS.botao}</span>
    </button>
  )
}
