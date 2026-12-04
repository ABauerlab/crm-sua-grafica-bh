import { useDraggable } from '@dnd-kit/core'
import { CSS } from '@dnd-kit/utilities'
import { AlertTriangle, Bot, Clock, Copy, FileUp, MessageSquare, MessagesSquare, MoreHorizontal, User } from 'lucide-react'
import { Link } from 'react-router-dom'
import { SkuBadge } from '@/components/SkuBadge'
import { resumoNfFaltando } from '@/lib/nota-fiscal'
import { StatusPedido } from './StatusPedido'
import { podeSubirArte } from './ArtePreviaCheckout'
import { JanelaBadge } from './JanelaBadge'
import { EntregaBadge, textoEnvio } from './Entrega'
import { Menu, MenuContent, MenuItem, MenuSeparator, MenuTrigger } from '@/components/ui/menu'
import { formatBRL, formatPct } from '@/lib/money'
import { ORCAMENTO_STATUS } from '@/lib/orcamentos'
import { contactLabel } from '@/lib/format'
import { ETAPAS_RECUPERACAO, formatDuration, hoursInStage, MOTIVO_TRAVA_LABEL, ORDER_STAGES, type KanbanSettings, type OrderCard, type OrderStage, origemPedidoLabel } from '@/lib/orders'
import { ARTE_CURTA, origemCurta, slaNivel } from '@/lib/kanban'
import { pedidoNumero } from '@/lib/pedidos-hub'
import { cn } from '@/lib/utils'

export interface CardActions {
  open: (o: OrderCard) => void
  /** Abre o pedido direto na aba da arte (subir o PDF no checkout) */
  openArte?: (o: OrderCard) => void
  move: (o: OrderCard, to: OrderStage) => void
  markPaid: (o: OrderCard) => void
  addNote: (o: OrderCard) => void
  copyPaymentLink: (o: OrderCard) => void
}

/** Etapas em que o status da arte ajuda a decidir o próximo passo. */
const ETAPAS_ARTE_CARD: OrderStage[] = ['arte_sem_pagamento', 'pago', 'arte', 'prova', 'producao']

const SLA_COR = {
  sem_limite: 'bg-secondary text-muted-foreground',
  ok: 'bg-brand-green/15 text-brand-green',
  atencao: 'bg-brand-yellow/30 text-ink',
  estourado: 'bg-brand-red text-white',
} as const

const ORIGEM_COR = {
  Anúncio: 'bg-brand-magenta/15 text-ink',
  Direto: 'bg-secondary text-ink',
  Site: 'bg-brand-cyan/20 text-ink',
} as const

function summary(o: OrderCard): string {
  if (!o.items.length) return o.title
  const first = o.items[0].qty > 1 ? `${o.items[0].qty}x ${o.items[0].description}` : o.items[0].description
  return o.items.length > 1 ? `${first} +${o.items.length - 1}` : first
}

export function OrderCardView({
  order,
  settings,
  actions,
  stalled,
  dragging = false,
  draggable = true,
}: {
  order: OrderCard
  settings: KanbanSettings
  actions: CardActions
  stalled: boolean
  dragging?: boolean
  draggable?: boolean
}) {
  const { attributes, listeners, setNodeRef, transform, isDragging } = useDraggable({ id: order.id, disabled: !draggable })
  const ai = order.conversation?.ai_handled
  const unread = order.conversation?.unread_count ?? 0
  const hours = hoursInStage(order)
  const limit = settings.stage_limit_hours[order.stage]
  const margin = order.fin.margin_pct
  const profitBad = order.fin.total > 0 && order.fin.net_profit < 0
  const sla = stalled ? 'estourado' : slaNivel(order, settings)
  const origem = origemCurta(order)

  return (
    <article
      ref={setNodeRef}
      style={{ transform: CSS.Translate.toString(transform) }}
      className={cn(
        'group relative rounded-md border bg-card p-3 text-sm shadow-[0_1px_0_rgba(0,0,0,0.04)] transition-shadow',
        (isDragging || dragging) && 'z-30 border-primary shadow-lg',
        isDragging && 'opacity-40',
        stalled && 'border-l-4 border-l-brand-red',
      )}
    >
      <div className="flex items-start justify-between gap-2">
        <button
          type="button"
          {...(draggable ? listeners : {})}
          {...(draggable ? attributes : {})}
          onClick={() => actions.open(order)}
          aria-label={`Pedido ${order.number}, ${contactLabel(order.contact)}. Enter para abrir, Espaço para mover.`}
          className="min-w-0 flex-1 cursor-grab touch-none text-left active:cursor-grabbing"
        >
          <p className="truncate font-bold leading-tight">{order.urgente && <span className="mr-1 rounded-sm bg-brand-red px-1 text-[10px] font-black text-white" title={order.urgente_motivo ?? 'Cliente com urgência'}>URGENTE</span>}{contactLabel(order.contact)}</p>
          <p className="mt-1 flex items-baseline justify-between gap-2">
            <span className="text-lg font-black leading-none tabular" title="Valor do pedido">{formatBRL(order.fin.total)}</span>
            <span className="shrink-0 text-[11px] font-semibold tabular text-muted-foreground">{pedidoNumero(order)}</span>
          </p>
          <p className="mt-1 truncate text-xs text-muted-foreground">{summary(order)}</p>
        </button>
        <div className="flex shrink-0 items-start">
          <Menu>
            <MenuTrigger aria-label="Ações do pedido" className="-mr-1 -mt-1 flex h-10 w-10 shrink-0 items-center justify-center rounded-md text-muted-foreground hover:bg-secondary md:h-8 md:w-8">
              <MoreHorizontal className="h-4 w-4" />
            </MenuTrigger>
            <MenuContent align="end">
              <MenuItem onSelect={() => actions.open(order)}>Abrir pedido</MenuItem>
              {order.conversation && (
                <MenuItem asChild>
                  <Link to={`/inbox/${order.conversation.id}`}>Abrir conversa</Link>
                </MenuItem>
              )}
              <MenuItem onSelect={() => actions.copyPaymentLink(order)}>Copiar link de pagamento</MenuItem>
              {order.payment_status !== 'aprovado' && <MenuItem onSelect={() => actions.markPaid(order)}>Marcar como pago…</MenuItem>}
              <MenuItem onSelect={() => actions.addNote(order)}>Adicionar nota</MenuItem>
              <MenuItem disabled>Criar tarefa (em breve)</MenuItem>
              <MenuSeparator />
              {ORDER_STAGES.filter((s) => s.value !== order.stage).map((s) => (
                <MenuItem key={s.value} onSelect={() => actions.move(order, s.value)}>
                  Mover para {s.label}
                </MenuItem>
              ))}
            </MenuContent>
          </Menu>
        </div>
      </div>

      <div className="mt-1.5">
        <EntregaBadge order={order} />
      </div>

      <div className="mt-1.5 flex flex-wrap items-center gap-1" aria-label="SKU principal, origem e arte">
        {order.items.length > 0 && <SkuBadge sku={order.items[0].code} />}
        {order.items.length > 1 && <span className="text-[11px] text-muted-foreground tabular" title={order.items.slice(1).map((i) => i.code ?? 'sem SKU').join(', ')}>+{order.items.length - 1}</span>}
        <span className={cn('rounded-sm px-1.5 py-0.5 text-[11px] font-bold', ORIGEM_COR[origem])} title={origemPedidoLabel(order)}>{origem}</span>
        {ETAPAS_ARTE_CARD.includes(order.stage) && (
          <span className={cn('rounded-sm px-1.5 py-0.5 text-[11px] font-bold', order.art_status === 'aprovada' ? 'bg-brand-green/15 text-brand-green' : order.art_status === 'ajuste' ? 'bg-brand-red/10 text-brand-red' : 'bg-ink/10 text-ink')} title="Status da arte">
            Arte: {ARTE_CURTA[order.art_status] ?? order.art_status}
          </span>
        )}
      </div>

      {ETAPAS_RECUPERACAO.includes(order.stage) && (order.motivo_trava || (order.recuperacao_toque ?? 0) > 0) && (
        <div className="mt-1.5 flex flex-wrap items-center gap-1">
          {order.motivo_trava && (
            <span className="rounded-sm bg-brand-red/10 px-1.5 py-0.5 text-[11px] font-bold text-brand-red" title="Onde o cliente travou, pela última resposta dele">
              Travou: {MOTIVO_TRAVA_LABEL[order.motivo_trava]}
            </span>
          )}
          {(order.recuperacao_toque ?? 0) > 0 && (
            <span className="rounded-sm bg-ink/10 px-1.5 py-0.5 text-[11px] font-bold tabular" title="Toques de recuperação já enviados (no máximo 3)">
              Toque {order.recuperacao_toque}/3
            </span>
          )}
        </div>
      )}

      {resumoNfFaltando(order.nf_faltantes) && (
        <p className="mt-1.5 rounded-sm bg-brand-yellow/20 px-1.5 py-0.5 text-[11px] font-bold" title={resumoNfFaltando(order.nf_faltantes)}>NF: faltam dados</p>
      )}

      <div className="mt-2 flex flex-wrap items-center justify-between gap-x-2 gap-y-1">
        <p className={cn('text-xs tabular', profitBad ? 'font-semibold text-brand-red' : 'text-muted-foreground')} title="Lucro líquido (depois de custo, impostos e taxa)">
          Lucro {formatBRL(order.fin.net_profit)} · {formatPct(margin)}
        </p>
        <div className="flex items-center gap-1">
          {order.orcamento_status && (
            <span className={cn('rounded-sm px-1.5 py-0.5 text-[11px] font-bold', ORCAMENTO_STATUS[order.orcamento_status].chip)} title="Status do orçamento">
              Orç. {ORCAMENTO_STATUS[order.orcamento_status].label.toLowerCase()}
            </span>
          )}
          {unread > 0 && (
            <span className="flex items-center gap-1 rounded-sm bg-brand-magenta px-1.5 py-0.5 text-[11px] font-bold text-white tabular" title={`${unread} mensagem(ns) não lida(s)`}>
              <MessageSquare className="h-3 w-3" aria-hidden /> {unread}
            </span>
          )}
          {order.conversation && (
            <span
              className={cn('flex items-center gap-1 rounded-sm px-1.5 py-0.5 text-[11px] font-bold', ai ? 'bg-brand-blue text-white' : 'bg-ink/10 text-ink')}
              title={ai ? 'Atendimento por IA' : 'Atendimento humano'}
            >
              {ai ? <Bot className="h-3 w-3" aria-hidden /> : <User className="h-3 w-3" aria-hidden />}
              {ai ? 'IA' : 'Humano'}
            </span>
          )}
        </div>
      </div>

      {order.stage === 'producao' && draggable && <StatusPedido order={order} compact />}

      {order.stage === 'pronto_envio' && (
        <button
          type="button"
          disabled={!order.delivery_address}
          onClick={() => { void navigator.clipboard?.writeText(textoEnvio(order)).catch(() => undefined) }}
          title={order.delivery_address ? 'Copia destinatário, telefone e endereço completo com CEP' : 'Endereço não informado: abra o pedido e salve na aba Entrega'}
          className="mt-2 flex min-h-11 w-full items-center justify-center gap-1.5 rounded-md border border-brand-magenta/50 bg-brand-magenta/5 px-2 text-xs font-bold hover:bg-brand-magenta/10 disabled:opacity-50 md:min-h-9"
        >
          <Copy className="h-3.5 w-3.5" aria-hidden /> {order.delivery_address ? 'Copiar endereço completo' : 'Sem endereço de envio'}
        </button>
      )}

      {actions.openArte && podeSubirArte(order) && (
        <button type="button" onClick={() => actions.openArte?.(order)} className="mt-2 flex min-h-11 w-full items-center justify-center gap-1.5 rounded-md border border-brand-magenta/50 md:min-h-9 bg-brand-magenta/5 px-2 text-xs font-bold hover:bg-brand-magenta/10">
          <FileUp className="h-3.5 w-3.5" aria-hidden /> Subir arte no checkout
        </button>
      )}

      <div className="mt-2 flex items-center justify-between gap-2 border-t pt-2 text-[11px] text-muted-foreground">
        <span className="flex min-w-0 items-center gap-1">
          <JanelaBadge conversation={order.conversation} compact />
          {order.conversation && (
            <Link
              to={`/inbox/${order.conversation.id}`}
              aria-label={`Abrir a conversa de ${contactLabel(order.contact)}`}
              title="Abrir a conversa"
              className="inline-flex h-10 items-center gap-1 rounded-md border px-2 font-bold text-foreground hover:bg-secondary md:h-7 md:px-1.5"
            >
              <MessagesSquare className="h-3.5 w-3.5" aria-hidden /> Chat
            </Link>
          )}
        </span>
        <span
          className={cn('flex shrink-0 items-center gap-1 rounded-sm px-1.5 py-0.5 font-bold tabular', SLA_COR[sla])}
          title={limit > 0 ? `Parado nesta etapa há ${formatDuration(hours)} (limite: ${limit} h)` : `Nesta etapa há ${formatDuration(hours)} (sem limite)`}
        >
          {sla === 'estourado' ? <AlertTriangle className="h-3 w-3" aria-hidden /> : <Clock className="h-3 w-3" aria-hidden />}
          {formatDuration(hours)}
        </span>
      </div>
    </article>
  )
}
