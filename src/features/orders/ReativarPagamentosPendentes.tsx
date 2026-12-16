import { useMemo, useState } from 'react'
import { CheckCircle2, Inbox, XCircle } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { EmptyState } from '@/components/ui/empty-state'
import { Skeleton } from '@/components/ui/skeleton'
import { useToast } from '@/components/ui/toast'
import { useQueryClient } from '@tanstack/react-query'
import { useOrcamentoNumeros, usePagamentosPendentes, type PagamentoPendente } from '@/hooks/orders'
import { useTemplates } from '@/hooks/queries'
import { invokeFunction } from '@/lib/api'
import { renovarLinkPagar } from '@/lib/linkPagar'
import { formatPhone } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { MOTIVO_PERDA, type MotivoPerda } from '@/lib/orcamentos'
import { cn } from '@/lib/utils'

const COOLDOWN_DIAS = 7
/** Máximo de reativações por pedido (o servidor confere de novo). */
const MAX_REATIVACOES = 2
/** Acima disso o orçamento já não é "recém-pronto": template de utilidade (orcamento_pronto) fica proibido. */
const ORCAMENTO_RECENTE_HORAS = 24
const DIA_MS = 86_400_000

const ROTULO_ETAPA: Record<PagamentoPendente['stage'], string> = {
  cotando: 'Cotando (orçamento enviado)',
  aguardando_pagamento: 'Aguardando pagamento',
  perdido: 'Perdido',
}

type Acao = { tipo: 'template'; nome: string; linguagem: string; variaveis: string[]; rotulo: string } | { tipo: 'livre'; texto: string }

function textoLivrePerdido(nome: string, produto: string): string {
  return `Oi, ${nome}! Vi aqui que ficamos sem retomar o seu pedido de ${produto}. Ainda tem interesse? Posso ver isso com você agora.`
}

function diasDesde(iso: string): number {
  return Math.floor((Date.now() - new Date(iso).getTime()) / DIA_MS)
}

type Resultado = 'enviando' | 'ok' | 'erro'
type FiltroEtapa = 'todos' | PagamentoPendente['stage']

/** Aba "Janela fechada": lista quem está "cotando", "aguardando pagamento" ou "perdido", não orçado hoje e sem
 * reativação recente, e dispara a ação certa por card: template de utilidade, mensagem livre (perdido com
 * janela aberta) ou template de marketing (perdido com opt-in), selecionando quais quer.
 * Primeiro toque: pagamento_pendente ou orcamento_pronto. SEGUNDO toque (7 dias depois): orcamento_lembrete_pedido
 * (utilidade, com produto, quantidade, valor e validade), só com o orçamento ainda válido. Nunca mais de 2 por pedido.
 * `excluirConversas` tira quem já aparece na aba "Janela aberta" para ninguém receber duas vezes.
 * A trava anti-spam é do servidor (whatsapp-send + reativacao_reservar). A tela só espelha as regras para avisar antes. */
export function PainelJanelaFechada({ onFechar, excluirConversas }: { onFechar: () => void; excluirConversas: Set<string> }) {
  const toast = useToast()
  const { data: todos, isLoading } = usePagamentosPendentes()
  const { data: templates } = useTemplates()
  const qc = useQueryClient()
  const [filtro, setFiltro] = useState<FiltroEtapa>('todos')
  const [selecionados, setSelecionados] = useState<Set<string>>(new Set())
  const [resultados, setResultados] = useState<Map<string, Resultado>>(new Map())
  const [motivos, setMotivos] = useState<Map<string, string>>(new Map())
  const [enviando, setEnviando] = useState(false)

  const pendentes = useMemo(() => (todos ?? []).filter((p) => !excluirConversas.has(p.conversation_id)), [todos, excluirConversas])
  // Número do ORÇAMENTO (o que o cliente viu no PDF), nunca o número do pedido (caso Rodrigo: recebeu "SG-0478").
  const { data: numeros } = useOrcamentoNumeros(pendentes.map((p) => p.order_id))
  const tplPorNome = useMemo(() => new Map((templates ?? []).filter((t) => t.status === 'APPROVED').map((t) => [t.name, t])), [templates])

  function acaoPara(p: PagamentoPendente): { acao?: Acao; bloqueado?: string } {
    const nome = p.contact_name?.trim() || formatPhone(p.wa_id)
    const numero = numeros?.get(p.order_id)
    if (!numero) return { bloqueado: 'Carregando o número do orçamento...' }
    if (p.marketing_consent === 'opted_out') return { bloqueado: 'Este contato pediu para não receber mensagens.' }
    if (p.proativa_hoje) return { bloqueado: 'Já recebeu uma mensagem proativa hoje. Só 1 por dia.' }
    if (p.total_reativacoes >= MAX_REATIVACOES) return { bloqueado: `Já recebeu ${MAX_REATIVACOES} reativações deste pedido. Não enviamos uma terceira.` }

    // SEGUNDO toque: nunca repete o primeiro template. Lembrete de orçamento (utilidade) só com orçamento válido.
    if (p.total_reativacoes >= 1 && p.stage !== 'perdido') {
      const tpl = tplPorNome.get('orcamento_lembrete_pedido')
      if (!p.lembrete_params) return { bloqueado: 'Segundo toque: o orçamento venceu e não há template de utilidade para esse caso. Chame manualmente.' }
      if (!tpl) return { bloqueado: 'Template "orcamento_lembrete_pedido" não aprovado/sincronizado.' }
      return { acao: { tipo: 'template', nome: tpl.name, linguagem: tpl.language, variaveis: p.lembrete_params, rotulo: '2º toque: lembrete do orçamento' } }
    }

    if (p.stage === 'aguardando_pagamento') {
      const tpl = tplPorNome.get('pagamento_pendente')
      if (!tpl) return { bloqueado: 'Template "pagamento_pendente" não aprovado/sincronizado.' }
      return { acao: { tipo: 'template', nome: tpl.name, linguagem: tpl.language, variaveis: [nome, numero, p.payment_link ?? ''], rotulo: '1º toque: aviso de pagamento' } }
    }
    if (p.stage === 'cotando') {
      // até 24 h: orcamento_pronto (utilidade). Acima disso, orçamento válido usa o lembrete (utilidade); senão só marketing com opt-in.
      if (p.idade_horas <= ORCAMENTO_RECENTE_HORAS) {
        const tpl = tplPorNome.get('orcamento_pronto')
        if (!tpl) return { bloqueado: 'Template "orcamento_pronto" não aprovado/sincronizado.' }
        return { acao: { tipo: 'template', nome: tpl.name, linguagem: tpl.language, variaveis: [nome, p.title?.trim() || numero, formatBRL(p.total)], rotulo: '1º toque: orçamento pronto' } }
      }
      const lembrete = tplPorNome.get('orcamento_lembrete_pedido')
      if (p.lembrete_params && lembrete) {
        return { acao: { tipo: 'template', nome: lembrete.name, linguagem: lembrete.language, variaveis: p.lembrete_params, rotulo: 'Lembrete do orçamento (utilidade)' } }
      }
      if (p.marketing_consent !== 'opted_in') return { bloqueado: 'Orçamento vencido: só por template de marketing, e este contato não tem opt-in.' }
      const tpl = tplPorNome.get('retomar_orcamento')
      if (!tpl) return { bloqueado: 'Template "retomar_orcamento" não aprovado/sincronizado.' }
      return { acao: { tipo: 'template', nome: tpl.name, linguagem: tpl.language, variaveis: [nome, p.title?.trim() || numero], rotulo: 'Marketing (com opt-in)' } }
    }
    // perdido: janela aberta manda texto livre (não depende de opt-in); fechada, só com opt-in de promoção
    const produto = p.title?.trim() || numero
    if (p.janela_aberta) return { acao: { tipo: 'livre', texto: textoLivrePerdido(nome, produto) } }
    if (p.marketing_consent === 'opted_in') {
      const tpl = tplPorNome.get('retomar_orcamento')
      if (!tpl) return { bloqueado: 'Template "retomar_orcamento" não aprovado/sincronizado.' }
      return { acao: { tipo: 'template', nome: tpl.name, linguagem: tpl.language, variaveis: [nome, produto], rotulo: 'Marketing (com opt-in)' } }
    }
    return { bloqueado: 'Janela de 24h fechada e sem opt-in de promoção: não dá para reativar sem falar com a pessoa.' }
  }

  function cooldownAtivo(p: PagamentoPendente): number | null {
    if (!p.ultima_reativacao_em) return null
    const dias = diasDesde(p.ultima_reativacao_em)
    return dias < COOLDOWN_DIAS ? dias : null
  }

  const visiveis = useMemo(() => pendentes.filter((p) => filtro === 'todos' || p.stage === filtro), [pendentes, filtro])
  const contagem = {
    cotando: pendentes.filter((p) => p.stage === 'cotando').length,
    aguardando_pagamento: pendentes.filter((p) => p.stage === 'aguardando_pagamento').length,
    perdido: pendentes.filter((p) => p.stage === 'perdido').length,
  }

  function podeMarcar(p: PagamentoPendente): boolean {
    return !acaoPara(p).bloqueado && cooldownAtivo(p) === null
  }

  function toggle(id: string) {
    setSelecionados((s) => {
      const next = new Set(s)
      if (next.has(id)) next.delete(id)
      else next.add(id)
      return next
    })
  }

  function marcarVisiveis(marcar: boolean) {
    setSelecionados((s) => {
      const next = new Set(s)
      for (const p of visiveis) {
        if (!podeMarcar(p)) continue
        if (marcar) next.add(p.order_id)
        else next.delete(p.order_id)
      }
      return next
    })
  }

  async function disparar() {
    const alvos = pendentes.filter((p) => selecionados.has(p.order_id) && podeMarcar(p))
    setEnviando(true)
    let ok = 0
    let falhas = 0
    for (const p of alvos) {
      let acao = acaoPara(p).acao!
      setResultados((r) => new Map(r).set(p.order_id, 'enviando'))
      try {
        // o link /pagar é validado e renovado no banco ANTES de enviar (nunca sai link vencido)
        if (acao.tipo === 'template' && p.stage === 'aguardando_pagamento' && acao.nome === 'pagamento_pendente') {
          const link = await renovarLinkPagar(p.order_id)
          acao = { ...acao, variaveis: [acao.variaveis[0], acao.variaveis[1], link] }
        }
        // o servidor confere a trava (1 por dia, opt-out, máximo de 2, lembrete só com orçamento válido) e registra o envio
        const proativo = { order_id: p.order_id }
        await invokeFunction(
          'whatsapp-send',
          acao.tipo === 'template'
            ? { conversation_id: p.conversation_id, template_name: acao.nome, language: acao.linguagem, variables: acao.variaveis, proativo }
            : { conversation_id: p.conversation_id, text: acao.texto, proativo },
        )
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
    toast(falhas ? 'error' : 'ok', falhas ? `${ok} enviado(s), ${falhas} bloqueado(s) ou com erro.` : `${ok} mensagem(ns) enviada(s).`)
  }

  return (
    <>
      <p className="mb-2 text-xs text-muted-foreground">
        Quem tem pedido ou orçamento parado e não aparece na aba de janela aberta. Cada card recebe o template de utilidade certo (nunca opt-out, no máximo 1 mensagem por dia e 2 por pedido). O segundo toque, 7 dias depois, usa o lembrete do orçamento, só com o orçamento válido.
      </p>

      {isLoading && <Skeleton className="h-32" />}

      {!isLoading && !pendentes.length && <EmptyState icon={Inbox} title="Nenhum pedido parado para reativar." />}

      {!isLoading && !!pendentes.length && (
        <>
          <div className="mb-2 flex flex-wrap gap-1.5">
            {([
              ['todos', `Todos (${pendentes.length})`],
              ['cotando', `Cotando (${contagem.cotando})`],
              ['aguardando_pagamento', `Aguardando pagamento (${contagem.aguardando_pagamento})`],
              ['perdido', `Perdido (${contagem.perdido})`],
            ] as [FiltroEtapa, string][]).map(([v, label]) => (
              <button
                key={v}
                type="button"
                onClick={() => setFiltro(v)}
                className={cn('rounded-sm px-2.5 py-1 text-xs font-semibold', filtro === v ? 'bg-primary text-primary-foreground' : 'bg-secondary text-muted-foreground hover:text-foreground')}
              >
                {label}
              </button>
            ))}
          </div>

          <div className="mb-1.5 flex justify-end gap-3 text-xs">
            <button type="button" className="font-semibold text-primary hover:underline" onClick={() => marcarVisiveis(true)}>Marcar visíveis</button>
            <button type="button" className="font-semibold text-muted-foreground hover:underline" onClick={() => marcarVisiveis(false)}>Desmarcar visíveis</button>
          </div>

          <ul className="max-h-96 space-y-2 overflow-y-auto">
            {visiveis.map((p: PagamentoPendente) => {
              const r = resultados.get(p.order_id)
              const { acao, bloqueado } = acaoPara(p)
              const diasCooldown = cooldownAtivo(p)
              const motivo = bloqueado ?? (diasCooldown !== null ? `Já reativado há ${diasCooldown} dia(s); espera ${COOLDOWN_DIAS - diasCooldown} dia(s) para reenviar.` : null)
              return (
                <li key={p.order_id} className={cn('flex items-center gap-2 rounded-md border p-2.5 text-sm', !!motivo && 'opacity-60', r === 'erro' && 'border-destructive/50 bg-destructive/5')}>
                  <input
                    type="checkbox"
                    className="h-4 w-4 accent-[var(--brand-blue)]"
                    checked={selecionados.has(p.order_id)}
                    disabled={enviando || !!motivo}
                    onChange={() => toggle(p.order_id)}
                  />
                  <div className="min-w-0 flex-1">
                    <p className="truncate font-semibold">{p.contact_name?.trim() || formatPhone(p.wa_id)} · {numeros?.get(p.order_id) ?? `#${p.number}`}</p>
                    <p className="truncate text-xs text-muted-foreground">
                      {ROTULO_ETAPA[p.stage]} · {formatPhone(p.wa_id)} · parado há {p.dias_aberto} dia(s)
                      {p.stage === 'cotando' && ` · ${formatBRL(p.total)}`}
                      {p.stage === 'perdido' && p.motivo_perda && ` · ${MOTIVO_PERDA[p.motivo_perda as MotivoPerda] ?? p.motivo_perda}`}
                    </p>
                    {motivo && <p className="text-xs font-semibold text-muted-foreground">{motivo}</p>}
                    {!motivo && acao?.tipo === 'template' && <p className="truncate text-xs text-muted-foreground">{acao.rotulo}</p>}
                    {!motivo && acao?.tipo === 'livre' && <p className="truncate text-xs text-muted-foreground">Mensagem livre (janela de 24h aberta)</p>}
                    {r === 'erro' && <p className="text-xs font-semibold text-destructive">{motivos.get(p.order_id)}</p>}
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
            <Button onClick={disparar} disabled={enviando || selecionados.size === 0}>
              {enviando ? 'Enviando…' : `Disparar para ${selecionados.size}`}
            </Button>
          </div>
        </>
      )}
    </>
  )
}
