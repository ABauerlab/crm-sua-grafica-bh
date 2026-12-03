import { MessageCircle, MessageCircleOff } from 'lucide-react'
import { useEffect, useState } from 'react'
import { windowInfo } from '@/lib/window'
import { cn } from '@/lib/utils'

type Conversa = { last_inbound_at: string | null; ad_window_until?: string | null } | null | undefined

/** Estado da janela do WhatsApp de um pedido: aberta (tempo restante, texto livre) ou fechada (precisa de template). */
export function janelaDoPedido(conversation: Conversa, now = Date.now()) {
  if (!conversation) return { estado: 'sem_conversa' as const, texto: 'Sem WhatsApp', titulo: 'Pedido sem conversa do WhatsApp ligada.' }
  const w = windowInfo(conversation, now)
  if (w.open) {
    return {
      estado: 'aberta' as const,
      texto: `Janela ${w.remaining}`,
      titulo: `Janela ${w.kind === '72h' ? 'de anúncio (72 h)' : 'de 24 h'} aberta: texto livre por mais ${w.remaining}.`,
    }
  }
  return { estado: 'fechada' as const, texto: 'Janela fechada', titulo: 'Janela de 24 h fechada: só sai template aprovado (ex.: aviso_operacional_pedido).' }
}

/** Badge da janela de 24 h (72 h quando veio de anúncio). Atualiza a cada minuto. */
export function JanelaBadge({ conversation, compact = false }: { conversation: Conversa; compact?: boolean }) {
  const [now, setNow] = useState(() => Date.now())
  useEffect(() => {
    const t = window.setInterval(() => setNow(Date.now()), 60_000)
    return () => window.clearInterval(t)
  }, [])
  const j = janelaDoPedido(conversation, now)
  if (j.estado === 'sem_conversa' && compact) return null
  const Icone = j.estado === 'aberta' ? MessageCircle : MessageCircleOff
  return (
    <span
      title={j.titulo}
      aria-label={j.titulo}
      className={cn(
        'inline-flex shrink-0 items-center gap-1 whitespace-nowrap rounded-sm px-1.5 py-0.5 text-[11px] font-bold tabular',
        j.estado === 'aberta' && 'bg-brand-green/15 text-brand-green',
        j.estado === 'fechada' && 'bg-brand-red/10 text-brand-red',
        j.estado === 'sem_conversa' && 'bg-secondary text-muted-foreground',
      )}
    >
      <Icone className="h-3 w-3" aria-hidden />
      {compact ? (j.estado === 'aberta' ? j.texto.replace('Janela ', '') : 'Template') : j.estado === 'fechada' ? 'Janela fechada · template' : j.texto}
    </span>
  )
}
