import { useMemo, useState } from 'react'
import { Inbox } from 'lucide-react'
import { useQueryClient } from '@tanstack/react-query'
import { Button } from '@/components/ui/button'
import { EmptyState } from '@/components/ui/empty-state'
import { Skeleton } from '@/components/ui/skeleton'
import { useToast } from '@/components/ui/toast'
import { usePagamentosPendentes, type PagamentoPendente } from '@/hooks/orders'
import { useTemplates } from '@/hooks/queries'
import { invokeFunction } from '@/lib/api'
import { formatPhone } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

type Resultado = 'enviando' | 'ok' | 'erro'

interface Preparo {
  ok: boolean
  motivo?: string
  mensagem?: string
  via?: 'livre' | 'template'
  texto?: string | null
  template?: string | null
  variaveis?: string[] | null
  desconto_aplicado?: boolean
  ja_aplicado?: boolean
}

const MOTIVOS: Record<string, string> = {
  abaixo_do_piso: 'Os 3% deixariam o pedido abaixo do piso. Nada foi aplicado.',
  pedido_ja_tem_desconto: 'O pedido já tem desconto. Não acumulamos.',
  ja_reativado_hoje: 'Já recebeu uma reativação hoje.',
  trava_diaria: 'Já recebeu uma mensagem proativa hoje. Só 1 por dia.',
  limite_reativacoes: 'Já recebeu 2 reativações deste pedido.',
  opted_out: 'Este contato pediu para não receber mensagens.',
  ja_pago: 'O pedido já está pago.',
  ja_pagou: 'Este contato já pagou.',
  sem_link: 'O pedido não tem link de pagamento ativo.',
  sem_custo_para_conferir: 'Sem custo cadastrado para conferir o piso.',
  template_indisponivel: 'Template não aprovado ou categoria incorreta.',
}

/** Aba "Pagamentos em aguardo (3%)": pedidos em Aguardando pagamento. O banco decide tudo (`reativa3_preparar`):
 * aplica a condição única de 3% (travada pelo piso), mantém o mesmo link /pagar com o valor novo e devolve a via certa.
 * Janela aberta: texto livre com os 3%. Janela fechada: `pagamento_pendente` (utilidade, sem desconto) ou, só com opt-in,
 * `condicao_especial_orcamento`. Clicar de novo nunca gera um segundo desconto. */
export function PainelAguardoTres({ onFechar }: { onFechar: () => void }) {
  const toast = useToast()
  const qc = useQueryClient()
  const { data: todos, isLoading } = usePagamentosPendentes()
  const { data: templates } = useTemplates()
  const [selecionados, setSelecionados] = useState<Set<string>>(new Set())
  const [resultados, setResultados] = useState<Map<string, Resultado>>(new Map())
  const [motivos, setMotivos] = useState<Map<string, string>>(new Map())
  const [enviando, setEnviando] = useState(false)

  const lista = useMemo(() => (todos ?? []).filter((p) => p.stage === 'aguardando_pagamento'), [todos])
  const idioma = useMemo(() => new Map((templates ?? []).filter((t) => t.status === 'APPROVED').map((t) => [t.name, t.language])), [templates])

  function bloqueio(p: PagamentoPendente): string | null {
    if (p.marketing_consent === 'opted_out') return 'Este contato pediu para não receber mensagens.'
    if (p.proativa_hoje) return 'Já recebeu uma mensagem proativa hoje. Só 1 por dia.'
    if (p.total_reativacoes >= 2) return 'Já recebeu 2 reativações deste pedido.'
    return null
  }

  function toggle(id: string) {
    setSelecionados((s) => {
      const n = new Set(s)
      if (n.has(id)) n.delete(id)
      else n.add(id)
      return n
    })
  }

  async function disparar() {
    const alvos = lista.filter((p) => selecionados.has(p.order_id) && !bloqueio(p))
    setEnviando(true)
    let ok = 0
    let falhas = 0
    for (const p of alvos) {
      setResultados((r) => new Map(r).set(p.order_id, 'enviando'))
      try {
        const { data, error } = await supabase.rpc('reativa3_preparar', { p_order: p.order_id })
        if (error) throw new Error(error.message)
        const prep = data as Preparo
        if (!prep.ok) throw new Error(prep.mensagem || MOTIVOS[prep.motivo ?? ''] || 'Não foi possível preparar a reativação.')
        const proativo = { order_id: p.order_id }
        if (prep.via === 'livre' && prep.texto) {
          await invokeFunction('whatsapp-send', { conversation_id: p.conversation_id, text: prep.texto, proativo })
        } else if (prep.via === 'template' && prep.template) {
          const language = idioma.get(prep.template)
          if (!language) throw new Error(`Template "${prep.template}" não aprovado/sincronizado.`)
          await invokeFunction('whatsapp-send', { conversation_id: p.conversation_id, template_name: prep.template, language, variables: prep.variaveis ?? [], proativo })
        } else {
          throw new Error('Resposta inesperada do servidor.')
        }
        setResultados((r) => new Map(r).set(p.order_id, 'ok'))
        ok++
      } catch (e) {
        setMotivos((m) => new Map(m).set(p.order_id, e instanceof Error ? e.message : 'Não foi possível enviar.'))
        setResultados((r) => new Map(r).set(p.order_id, 'erro'))
        falhas++
      }
    }
    setEnviando(false)
    void qc.invalidateQueries({ queryKey: ['pagamentos_pendentes_reativar'] })
    void qc.invalidateQueries({ queryKey: ['reativar_hoje'] })
    void qc.invalidateQueries({ queryKey: ['orders'] })
    toast(falhas ? 'error' : 'ok', falhas ? `${ok} enviado(s), ${falhas} bloqueado(s) ou com erro.` : `${ok} mensagem(ns) enviada(s).`)
  }

  return (
    <>
      <p className="mb-2 text-xs text-muted-foreground">
        Pedidos esperando o pagamento. Condição única de 3% (nunca acumula, nunca abaixo do piso), no mesmo link de pagamento com o valor novo. Janela aberta: mensagem livre com os 3%. Janela fechada: aviso de pagamento pendente sem citar desconto (os 3% só com opt-in de promoção, ou quando o cliente responder). Sem resposta em 3 dias o pedido vai para Perdido.
      </p>

      {isLoading && <Skeleton className="h-32" />}
      {!isLoading && !lista.length && <EmptyState icon={Inbox} title="Nenhum pagamento em aguardo para reativar." />}

      {!!lista.length && (
        <>
          <ul className="space-y-2">
            {lista.map((p) => {
              const b = bloqueio(p)
              const r = resultados.get(p.order_id)
              return (
                <li key={p.order_id} className={cn('flex items-start gap-3 rounded-md border bg-card p-3', b && 'opacity-60')}>
                  <input type="checkbox" className="mt-1" disabled={!!b || enviando} checked={selecionados.has(p.order_id)} onChange={() => toggle(p.order_id)} aria-label={`Selecionar pedido ${p.number}`} />
                  <div className="min-w-0 flex-1 text-sm">
                    <div className="flex flex-wrap items-center gap-x-2">
                      <span className="font-semibold">{p.contact_name?.trim() || formatPhone(p.wa_id)}</span>
                      <span className="text-muted-foreground">#{p.number}</span>
                      <span className="tabular">{formatBRL(p.total)}</span>
                      <span className={cn('rounded-sm px-1.5 py-0.5 text-[11px]', p.janela_aberta ? 'bg-secondary' : 'bg-muted text-muted-foreground')}>{p.janela_aberta ? 'Janela aberta' : 'Janela fechada'}</span>
                    </div>
                    {p.title && <p className="truncate text-xs text-muted-foreground">{p.title}</p>}
                    {b && <p className="text-xs text-destructive">{b}</p>}
                    {r === 'ok' && <p className="text-xs text-primary">Enviado.</p>}
                    {r === 'enviando' && <p className="text-xs text-muted-foreground">Enviando...</p>}
                    {r === 'erro' && <p className="text-xs text-destructive">{motivos.get(p.order_id)}</p>}
                  </div>
                </li>
              )
            })}
          </ul>
          <div className="mt-3 flex items-center justify-end gap-2">
            <Button variant="outline" size="sm" onClick={onFechar} disabled={enviando}>Fechar</Button>
            <Button size="sm" onClick={disparar} disabled={enviando || selecionados.size === 0}>
              {enviando ? 'Enviando...' : `Enviar (${selecionados.size})`}
            </Button>
          </div>
        </>
      )}
    </>
  )
}
