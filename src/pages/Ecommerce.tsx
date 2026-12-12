import { Store } from 'lucide-react'
import { useState } from 'react'
import { EmptyState, ErrorState } from '@/components/ui/empty-state'
import { Skeleton } from '@/components/ui/skeleton'
import { useResumoEcommerce } from '@/hooks/ecommerce'
import { formatBRL, formatNumber } from '@/lib/money'
import { cn } from '@/lib/utils'

const PERIODOS = [
  { dias: 1, label: 'Hoje' },
  { dias: 7, label: '7 dias' },
  { dias: 15, label: '15 dias' },
  { dias: 30, label: '30 dias' },
] as const

const pct = (parte: number, todo: number) => (todo > 0 ? `${((parte * 100) / todo).toLocaleString('pt-BR', { maximumFractionDigits: 1 })}%` : '—')
const quando = (iso: string) => new Date(iso).toLocaleString('pt-BR', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', timeZone: 'America/Sao_Paulo' })

function Tile({ label, value, hint, destaque }: { label: string; value: string; hint?: string; destaque?: boolean }) {
  return (
    <div className={cn('rounded-lg border bg-card p-4', destaque && 'border-brand-cyan/50 bg-brand-cyan/5')}>
      <p className="text-xs font-medium uppercase tracking-wide text-muted-foreground">{label}</p>
      <p className="mt-1 text-2xl font-black tabular-nums">{value}</p>
      {hint && <p className="mt-1 text-xs text-muted-foreground">{hint}</p>}
    </div>
  )
}

export default function Ecommerce() {
  const [dias, setDias] = useState<number>(7)
  const q = useResumoEcommerce(dias)
  const r = q.data

  return (
    <div className="mx-auto w-full max-w-6xl space-y-6 p-4 md:p-6">
      <header className="flex flex-wrap items-center justify-between gap-3">
        <div>
          <h1 className="flex items-center gap-2 text-xl font-black"><Store className="h-5 w-5 text-brand-cyan" />E-commerce</h1>
          <p className="text-sm text-muted-foreground">Funil do site suagraficabh.com.br. Visitas e carrinhos são sessões anônimas; compras de teste ficam de fora.</p>
        </div>
        <div className="flex gap-1 rounded-lg border bg-card p-1" role="group" aria-label="Período">
          {PERIODOS.map((p) => (
            <button key={p.dias} type="button" onClick={() => setDias(p.dias)} aria-pressed={dias === p.dias}
              className={cn('rounded-md px-3 py-1.5 text-sm font-medium', dias === p.dias ? 'bg-brand-cyan text-white' : 'text-muted-foreground hover:bg-muted')}>{p.label}</button>
          ))}
        </div>
      </header>

      {q.isError ? <ErrorState message="Não foi possível carregar o funil da loja." onRetry={() => void q.refetch()} /> : !r ? (
        <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">{Array.from({ length: 6 }).map((_, i) => <Skeleton key={i} className="h-24" />)}</div>
      ) : (
        <>
          <div className="grid gap-3 sm:grid-cols-2 lg:grid-cols-3">
            <Tile label="Visitas" value={formatNumber(r.visitas)} hint="sessões com página vista" />
            <Tile label="Carrinhos" value={formatNumber(r.carrinhos)} hint={`${pct(r.carrinhos, r.visitas)} das visitas`} />
            <Tile label="Checkouts" value={formatNumber(r.checkouts)} hint={`${pct(r.checkouts, r.carrinhos)} dos carrinhos`} />
            <Tile label="Pagos" value={formatNumber(r.pagos)} hint={`${pct(r.pagos, r.checkouts)} dos checkouts`} destaque />
            <Tile label="Taxa de conversão" value={r.visitas > 0 ? `${Number(r.conversao).toLocaleString('pt-BR', { maximumFractionDigits: 2 })}%` : '—'} hint="pagos ÷ visitas" destaque />
            <Tile label="Faturamento do site" value={formatBRL(Number(r.faturamento))} hint={`${formatNumber(r.pedidos_criados)} pedido(s) criado(s) no período`} />
          </div>

          <section className="space-y-3">
            <h2 className="text-sm font-semibold uppercase tracking-wide text-muted-foreground">Carrinhos abandonados ({formatNumber(r.abandonados_total)})</h2>
            {r.abandonados.length === 0 ? (
              <EmptyState icon={Store} title="Nenhum carrinho abandonado no período">Quando alguém informar o WhatsApp e não finalizar, aparece aqui.</EmptyState>
            ) : (
              <div className="overflow-x-auto rounded-lg border bg-card">
                <table className="tabela-cards w-full text-sm">
                  <thead className="bg-muted/50 text-left text-xs uppercase text-muted-foreground">
                    <tr><th className="p-3">Cliente</th><th className="p-3">WhatsApp</th><th className="p-3">Itens</th><th className="p-3">Total</th><th className="p-3">Última atividade</th><th className="p-3">Aviso</th></tr>
                  </thead>
                  <tbody>
                    {r.abandonados.map((c) => (
                      <tr key={c.id} className="border-t">
                        <td data-label="Cliente" className="p-3 font-medium">{c.nome || 'Sem nome'}</td>
                        <td data-label="WhatsApp" className="p-3">{c.whatsapp ? <a className="text-brand-cyan underline" href={`https://wa.me/${c.whatsapp.replace(/\D/g, '').replace(/^(\d{10,11})$/, '55$1')}`} target="_blank" rel="noreferrer">{c.whatsapp}</a> : '—'}</td>
                        <td data-label="Itens" className="p-3 tabular-nums">{c.qtd_itens}</td>
                        <td data-label="Total" className="p-3 tabular-nums">{c.total != null ? formatBRL(Number(c.total)) : '—'}</td>
                        <td data-label="Última atividade" className="p-3">{quando(c.atualizado_em)}</td>
                        <td data-label="Aviso" className="p-3">{c.avisado_em ? `Avisado em ${quando(c.avisado_em)}` : 'Ainda não avisado'}</td>
                      </tr>
                    ))}
                  </tbody>
                </table>
              </div>
            )}
          </section>
        </>
      )}
    </div>
  )
}
