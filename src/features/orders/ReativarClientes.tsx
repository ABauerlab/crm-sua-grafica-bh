import { useMemo, useState } from 'react'
import { BellRing } from 'lucide-react'
import { Button } from '@/components/ui/button'
import { Modal } from '@/components/ui/sheet'
import { useReativarHoje, usePagamentosPendentes } from '@/hooks/orders'
import { cn } from '@/lib/utils'
import { PainelJanelaAberta } from './ReativarHoje'
import { PainelJanelaFechada } from './ReativarPagamentosPendentes'
import { PainelAguardoTres } from './ReativarAguardoTres'

type Aba = 'aberta' | 'fechada' | 'aguardo'

/** Botão único do Kanban para reativar clientes, com duas abas:
 * - Janela aberta: conversou hoje, mensagem livre personalizada (sem custo de template).
 * - Janela fechada: pedido ou orçamento parado, template de utilidade (1º toque e lembrete do 2º toque).
 * Quem aparece na aba de janela aberta não repete na outra, e o servidor barra qualquer duplicidade. */
export function ReativarClientes() {
  const [open, setOpen] = useState(false)
  const [aba, setAba] = useState<Aba>('aberta')
  const { data: hoje } = useReativarHoje()
  const { data: parados } = usePagamentosPendentes()

  const idsHoje = useMemo(() => new Set((hoje ?? []).map((h) => h.conversation_id)), [hoje])
  const qtdAberta = hoje?.length ?? 0
  const qtdFechada = (parados ?? []).filter((p) => !idsHoje.has(p.conversation_id)).length

  const qtdAguardo = (parados ?? []).filter((p) => p.stage === 'aguardando_pagamento').length

  const abas: [Aba, string, number][] = [
    ['aberta', 'Janela aberta (hoje)', qtdAberta],
    ['fechada', 'Janela fechada (template)', qtdFechada],
    ['aguardo', 'Pagamentos em aguardo (3%)', qtdAguardo],
  ]

  return (
    <>
      <Button variant="outline" size="sm" onClick={() => setOpen(true)}>
        <BellRing className="h-4 w-4" /> Reativar clientes
        {qtdAberta + qtdFechada > 0 && <span className="rounded-sm bg-secondary px-1.5 py-0.5 text-[11px] tabular">{qtdAberta + qtdFechada}</span>}
      </Button>

      <Modal open={open} onOpenChange={setOpen} title="Reativar clientes" description="Não deixe o lead esfriar. Você escolhe quem recebe e vê a mensagem antes de enviar.">
        <div className="mb-3 flex flex-wrap gap-1.5 border-b pb-2">
          {abas.map(([v, label, n]) => (
            <button
              key={v}
              type="button"
              onClick={() => setAba(v)}
              className={cn('rounded-sm px-3 py-1.5 text-sm font-semibold', aba === v ? 'bg-primary text-primary-foreground' : 'bg-secondary text-muted-foreground hover:text-foreground')}
            >
              {label} ({n})
            </button>
          ))}
        </div>
        {aba === 'aberta' && <PainelJanelaAberta onFechar={() => setOpen(false)} />}
        {aba === 'fechada' && <PainelJanelaFechada onFechar={() => setOpen(false)} excluirConversas={idsHoje} />}
        {aba === 'aguardo' && <PainelAguardoTres onFechar={() => setOpen(false)} />}
      </Modal>
    </>
  )
}
