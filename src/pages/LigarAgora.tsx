import { Check, Clock, MessageSquare, PhoneCall, X } from 'lucide-react'
import { useMemo, useState } from 'react'
import { Link } from 'react-router-dom'
import { Button } from '@/components/ui/button'
import { EmptyState } from '@/components/ui/empty-state'
import { Skeleton } from '@/components/ui/skeleton'
import { useToast } from '@/components/ui/toast'
import { useLigarAgora, useRegistrarLigacao } from '@/hooks/ligarAgora'
import {
  agruparPorCategoria, CATEGORIAS_LIGACAO, resumoLigacao, SNOOZE_OPCOES, telefoneBonito, telHref, tempoParado,
  type AcaoLigacao, type CategoriaLigacao, type LinhaLigacao,
} from '@/lib/ligarAgora'
import { contactLabel } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { cn } from '@/lib/utils'

const COR: Record<CategoriaLigacao, string> = {
  aguardando_pagamento: 'bg-brand-red/10 text-brand-red',
  parado_arte: 'bg-brand-yellow/30 text-ink',
  orcamento_quente: 'bg-brand-blue/10 text-brand-blue',
}

function CartaoLigacao({ l }: { l: LinhaLigacao }) {
  const toast = useToast()
  const registrar = useRegistrarLigacao()
  const [adiando, setAdiando] = useState(false)
  const cat = CATEGORIAS_LIGACAO.find((c) => c.value === l.categoria)!

  const agir = (acao: AcaoLigacao, horas?: number, ok?: string) =>
    registrar.mutate(
      { order_id: l.order_id, categoria: l.categoria, acao, horas },
      { onSuccess: () => { setAdiando(false); toast('ok', ok ?? 'Registrado.') }, onError: (e: Error) => toast('error', e.message) },
    )

  return (
    <li className="rounded-lg border bg-card p-4 shadow-sm">
      <div className="flex flex-wrap items-start justify-between gap-2">
        <div className="min-w-0">
          <p className="truncate text-base font-black">{contactLabel({ name: l.nome, wa_id: l.telefone })}</p>
          <a href={telHref(l.telefone)} className="inline-flex min-h-11 items-center gap-1.5 text-lg font-bold text-link md:min-h-0" aria-label={`Ligar para ${telefoneBonito(l.telefone)}`}>
            <PhoneCall className="h-4 w-4" aria-hidden /> {telefoneBonito(l.telefone)}
          </a>
        </div>
        <div className="flex flex-col items-end gap-1">
          <span className={cn('rounded-sm px-2 py-0.5 text-xs font-bold', COR[l.categoria])}>{cat.curto}</span>
          <span className="text-lg font-black tabular">{formatBRL(l.total)}</span>
        </div>
      </div>
      <p className="mt-2 text-sm">{resumoLigacao(l)}</p>
      <p className="mt-1 text-xs text-muted-foreground">
        {l.ultima_msg_cliente ? `Cliente falou ${tempoParado((Date.now() - new Date(l.ultima_msg_cliente).getTime()) / 3_600_000)}` : 'Cliente ainda não respondeu'}
        {l.numero_orcamento ? ` · Orçamento ${l.numero_orcamento}` : ''}
      </p>
      <div className="mt-3 flex flex-wrap gap-2">
        <Button asChild size="sm"><a href={telHref(l.telefone)}><PhoneCall className="h-4 w-4" /> Ligar</a></Button>
        <Button asChild variant="outline" size="sm"><Link to={`/inbox/${l.conversation_id}`}><MessageSquare className="h-4 w-4" /> Abrir conversa</Link></Button>
        <Button variant="outline" size="sm" disabled={registrar.isPending} onClick={() => setAdiando((v) => !v)} aria-expanded={adiando}>
          <Clock className="h-4 w-4" /> Liguei, retornar depois
        </Button>
        <Button variant="outline" size="sm" disabled={registrar.isPending} onClick={() => agir('reativado', undefined, 'Marcado como reativado. Some da fila por 48 h.')}>
          <Check className="h-4 w-4" /> Reativado
        </Button>
        <Button variant="ghost" size="sm" disabled={registrar.isPending} onClick={() => agir('descartado', undefined, 'Descartado da fila.')}>
          <X className="h-4 w-4" /> Descartar
        </Button>
      </div>
      {adiando && (
        <div className="mt-2 flex flex-wrap items-center gap-2 rounded-md bg-secondary p-2" role="group" aria-label="Quando voltar para a fila">
          <span className="text-xs font-semibold text-muted-foreground">Voltar para a fila:</span>
          {SNOOZE_OPCOES.map((o) => (
            <Button key={o.horas} size="sm" variant="outline" disabled={registrar.isPending} onClick={() => agir('ligou_retornar', o.horas, `Ok, volta à fila ${o.label.toLowerCase()}.`)}>
              {o.label}
            </Button>
          ))}
        </div>
      )}
    </li>
  )
}

export default function LigarAgora() {
  const { data, isLoading, error } = useLigarAgora()
  const [aba, setAba] = useState<CategoriaLigacao | 'todas'>('todas')
  const grupos = useMemo(() => agruparPorCategoria(data ?? []), [data])
  const lista = aba === 'todas' ? data ?? [] : grupos[aba]

  return (
    <div className="mx-auto max-w-3xl space-y-4 p-4 md:p-6">
      <header>
        <h1 className="flex items-center gap-2 text-2xl font-black"><PhoneCall className="h-6 w-6" aria-hidden /> Ligar agora</h1>
        <p className="mt-1 text-sm text-muted-foreground">
          Clientes quentes que travaram no funil e valem uma ligação. Ficam de fora pedido pago, perdido, quem pediu para parar, luto e quem a equipe já chamou nas últimas 4 h.
        </p>
      </header>

      <div className="flex flex-wrap gap-1.5 border-b pb-2" role="tablist" aria-label="Categorias da fila">
        {([['todas', 'Todas', data?.length ?? 0], ...CATEGORIAS_LIGACAO.map((c) => [c.value, c.label, grupos[c.value].length] as const)] as const).map(([v, label, n]) => (
          <button
            key={v}
            type="button"
            role="tab"
            aria-selected={aba === v}
            onClick={() => setAba(v as CategoriaLigacao | 'todas')}
            className={cn('min-h-11 rounded-sm px-3 text-sm font-semibold md:min-h-9', aba === v ? 'bg-primary text-primary-foreground' : 'bg-secondary text-muted-foreground hover:text-foreground')}
          >
            {label} ({n})
          </button>
        ))}
      </div>
      {aba !== 'todas' && <p className="text-xs text-muted-foreground">{CATEGORIAS_LIGACAO.find((c) => c.value === aba)?.dica}</p>}

      {isLoading && <div className="space-y-3"><Skeleton className="h-32" /><Skeleton className="h-32" /></div>}
      {error && <p role="alert" className="text-sm text-destructive">{(error as Error).message}</p>}
      {!isLoading && !error && lista.length === 0 && <EmptyState icon={PhoneCall} title="Fila vazia">Ninguém travado agora. Volte mais tarde.</EmptyState>}
      <ul className="space-y-3">{lista.map((l) => <CartaoLigacao key={l.order_id} l={l} />)}</ul>
    </div>
  )
}
