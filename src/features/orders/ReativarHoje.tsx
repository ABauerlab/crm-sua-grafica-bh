import { useState } from 'react'
import { CheckCircle2, Inbox, XCircle } from 'lucide-react'
import { useQueryClient } from '@tanstack/react-query'
import { Button } from '@/components/ui/button'
import { EmptyState } from '@/components/ui/empty-state'
import { Skeleton } from '@/components/ui/skeleton'
import { useToast } from '@/components/ui/toast'
import { useOrcamentoNumeros, useReativarHoje, type ReativarHoje } from '@/hooks/orders'
import { invokeFunction } from '@/lib/api'
import { renovarLinkPagar } from '@/lib/linkPagar'
import { formatPhone } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { cn } from '@/lib/utils'

const ROTULO: Record<NonNullable<ReativarHoje['stage']>, string> = {
  cotando: 'Orçamento enviado',
  arte_sem_pagamento: 'Arte em andamento',
  aguardando_pagamento: 'Aguardando pagamento',
}

function primeiroNome(nome: string | null): string {
  return (nome ?? '').trim().split(/\s+/)[0] ?? ''
}

/** Texto personalizado por conversa. Só usa nome, produto, valor e link que já estão no pedido (valor vem do banco).
 * Quem só conversou, sem pedido, recebe um convite aberto, sem preço nem prazo. */
export function mensagemReativarHoje(p: ReativarHoje, variante: number): string {
  const nome = primeiroNome(p.contact_name)
  const oi = nome ? `Oi, ${nome}!` : 'Oi!'
  const produto = p.title?.trim() || 'seu pedido'
  const valor = p.total > 0 ? ` (${formatBRL(p.total)})` : ''
  if (p.stage === 'aguardando_pagamento' && p.payment_link) {
    const abre = ['Passando pra lembrar', 'Só passando pra avisar'][variante % 2]
    return `${oi} ${abre} que o link do seu pedido de ${produto}${valor} segue ativo: ${p.payment_link}\nFicou alguma dúvida ou posso te ajudar a finalizar agora?`
  }
  if (p.stage === 'arte_sem_pagamento') {
    return `${oi} Sobre a arte do seu pedido de ${produto}, conseguiu dar uma olhada? Se quiser algum ajuste, me fala que a gente resolve agora. Posso seguir com você?`
  }
  if (p.stage === 'cotando') {
    const abre = ['Conseguiu ver', 'Deu pra ver'][variante % 2]
    return `${oi} ${abre} o orçamento de ${produto}${valor}? Se quiser ajustar quantidade ou acabamento, é só me falar que eu ajeito. Posso fechar pra você?`
  }
  const abre = ['Conversamos hoje', 'A gente conversou hoje'][variante % 2]
  return `${oi} ${abre} e quis passar pra saber se ficou alguma dúvida. Posso te ajudar a montar o orçamento agora, ainda hoje?`
}

function horaBrasilia(iso: string): string {
  const fmt = (d: Date) => d.toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' })
  const hora = new Date(iso).toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit', timeZone: 'America/Sao_Paulo' })
  return fmt(new Date(iso)) === fmt(new Date()) ? `às ${hora}` : `ontem às ${hora}`
}

type Resultado = 'enviando' | 'ok' | 'erro'

/** Aba "Janela aberta" da reativação: mensagem livre personalizada para quem conversou hoje (com ou sem pedido). A lista já
 * vem filtrada pelo banco (sem perdido, opt-out, quem já pagou nem quem recebeu proativa hoje) e o servidor
 * confere de novo antes de cada envio (reativacao_reservar). */
export function PainelJanelaAberta({ onFechar }: { onFechar: () => void }) {
  const toast = useToast()
  const qc = useQueryClient()
  const { data: itens, isLoading } = useReativarHoje()
  const { data: numeros } = useOrcamentoNumeros((itens ?? []).flatMap((p) => (p.order_id ? [p.order_id] : [])))
  const [sel, setSel] = useState<Set<string>>(new Set())
  const [res, setRes] = useState<Map<string, Resultado>>(new Map())
  const [motivos, setMotivos] = useState<Map<string, string>>(new Map())
  const [enviando, setEnviando] = useState(false)

  function toggle(id: string) {
    setSel((s) => {
      const n = new Set(s)
      if (n.has(id)) n.delete(id)
      else n.add(id)
      return n
    })
  }

  async function disparar() {
    const alvos = (itens ?? []).map((p, i) => ({ p, i })).filter(({ p }) => sel.has(p.conversation_id))
    setEnviando(true)
    let ok = 0
    let falhas = 0
    for (const { p, i } of alvos) {
      setRes((r) => new Map(r).set(p.conversation_id, 'enviando'))
      try {
        // o link /pagar é validado e renovado no banco ANTES de enviar (nunca sai link vencido)
        const pedido = p.order_id && p.stage === 'aguardando_pagamento' ? { ...p, payment_link: await renovarLinkPagar(p.order_id) } : p
        await invokeFunction('whatsapp-send', {
          conversation_id: p.conversation_id,
          text: mensagemReativarHoje(pedido, i),
          proativo: {},
        })
        setRes((r) => new Map(r).set(p.conversation_id, 'ok'))
        ok++
      } catch (e) {
        setMotivos((m) => new Map(m).set(p.conversation_id, e instanceof Error ? e.message : 'Não foi possível enviar.'))
        setRes((r) => new Map(r).set(p.conversation_id, 'erro'))
        falhas++
      }
    }
    setEnviando(false)
    void qc.invalidateQueries({ queryKey: ['reativar_hoje'] })
    void qc.invalidateQueries({ queryKey: ['pagamentos_pendentes_reativar'] })
    toast(falhas ? 'error' : 'ok', falhas ? `${ok} enviado(s), ${falhas} bloqueado(s) ou com erro.` : `${ok} mensagem(ns) enviada(s).`)
  }

  return (
    <>
      <p className="mb-2 text-xs text-muted-foreground">
        Todos os clientes que escreveram ou foram chamados hoje (desde a meia-noite, horário de Brasília), com a janela de 24 h aberta, com ou sem pedido. Você escolhe quem recebe. Ficam de fora: perdidos, quem pediu para parar, quem já pagou algum pedido quem você já reativou hoje. Quem já recebeu follow-up da Laura hoje aparece, mas não pode ser marcado (máximo 1 mensagem proativa por dia).
      </p>
        {isLoading && <Skeleton className="h-32" />}
        {!isLoading && !itens?.length && <EmptyState icon={Inbox} title="Nenhuma conversa de hoje para reativar." />}
        {!isLoading && !!itens?.length && (
          <>
            <div className="mb-1.5 flex justify-end gap-3 text-xs">
              <button type="button" className="font-semibold text-primary hover:underline" onClick={() => setSel(new Set(itens.filter((p) => !p.laura_hoje).map((p) => p.conversation_id)))}>Marcar todos</button>
              <button type="button" className="font-semibold text-muted-foreground hover:underline" onClick={() => setSel(new Set())}>Desmarcar todos</button>
            </div>
            <ul className="max-h-96 space-y-2 overflow-y-auto">
              {itens.map((p, i) => {
                const r = res.get(p.conversation_id)
                return (
                  <li key={p.conversation_id} className={cn('flex items-start gap-2 rounded-md border p-2.5 text-sm', r === 'erro' && 'border-destructive/50 bg-destructive/5')}>
                    <input type="checkbox" className="mt-1 h-4 w-4 accent-[var(--brand-blue)]" checked={sel.has(p.conversation_id)} disabled={enviando || p.laura_hoje} onChange={() => toggle(p.conversation_id)} />
                    <div className="min-w-0 flex-1">
                      <p className="truncate font-semibold">{p.contact_name?.trim() || formatPhone(p.wa_id)}{p.order_id && ` · ${numeros?.get(p.order_id) ?? `#${p.number}`}`}</p>
                      <p className="truncate text-xs text-muted-foreground">
                        {p.stage ? ROTULO[p.stage] : 'Só conversou, sem pedido'} · {formatPhone(p.wa_id)}
                        {p.last_inbound_at && ` · cliente escreveu ${horaBrasilia(p.last_inbound_at)}`}
                      </p>
                      <p className="mt-0.5 line-clamp-2 text-xs">{p.perfil}</p>
                      {r === 'erro' && <p className="text-xs font-semibold text-destructive">{motivos.get(p.conversation_id)}</p>}
                      {p.laura_hoje && <p className="text-xs font-semibold text-muted-foreground">A Laura já mandou follow-up hoje. Só 1 mensagem proativa por dia: fica para amanhã.</p>}
                      <p className="mt-1 whitespace-pre-line rounded bg-secondary/60 p-1.5 text-xs">{mensagemReativarHoje(p, i)}</p>
                    </div>
                    {r === 'enviando' && <span className="text-xs text-muted-foreground">enviando…</span>}
                    {r === 'ok' && <CheckCircle2 className="h-4 w-4 text-brand-green" />}
                    {r === 'erro' && <XCircle className="h-4 w-4 text-destructive" />}
                  </li>
                )
              })}
            </ul>
            <div className="mt-3 flex justify-end gap-2">
              <Button variant="outline" onClick={onFechar} disabled={enviando}>Fechar</Button>
              <Button onClick={disparar} disabled={enviando || sel.size === 0}>{enviando ? 'Enviando…' : `Enviar para ${sel.size}`}</Button>
            </div>
          </>
        )}
    </>
  )
}
