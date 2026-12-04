import { useMutation, useQueryClient } from '@tanstack/react-query'
import { Link2, Search } from 'lucide-react'
import { useState } from 'react'
import { SkuBadge } from '@/components/SkuBadge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { useToast } from '@/components/ui/toast'
import { ProductPicker } from '@/features/catalog/KitsTab'
import { formatBRL } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

export interface SimulacaoSku {
  ok: boolean
  erro?: string
  mensagem?: string
  sku: string
  produto: string
  custo: number
  preco_sugerido: number | null
  preco_aplicado: number
  usa_sugerido: boolean
  prazo_dias_uteis: number | null
  lucro_liquido: number
  margem_pct: number | null
  pago: boolean
  prejuizo: boolean
}

/**
 * Lote Extra 2: vincula um SKU do catálogo a um item do pedido (pedido manual rápido ou item fora do catálogo).
 * Busca pelo nome ou digita o SKU; o banco (pedido_item_vincular_sku) devolve produto, custo, preço sugerido
 * (planilha oficial via calcular_preco), prazo e margem antes de aplicar. Só o dono; fica no histórico e no log de valores.
 */
export function VincularSku({ itemId, precoAtual, orderId }: { itemId: string; precoAtual: number; orderId: string }) {
  const toast = useToast()
  const qc = useQueryClient()
  const [aberto, setAberto] = useState(false)
  const [sku, setSku] = useState('')
  const [sim, setSim] = useState<SimulacaoSku | null>(null)
  const [usarSugerido, setUsarSugerido] = useState(precoAtual <= 0)

  const simular = useMutation({
    mutationFn: async (args: { sku: string; usar: boolean }) => {
      const { data, error } = await supabase.rpc('pedido_item_vincular_sku', { p_item: itemId, p_sku: args.sku, p_usar_preco_sugerido: args.usar, p_simular: true })
      if (error) throw new Error(error.message)
      const r = data as SimulacaoSku
      if (!r.ok) throw new Error(r.mensagem ?? 'SKU não encontrado.')
      return r
    },
    onSuccess: (r) => setSim(r),
    onError: (e: Error) => { setSim(null); toast('error', e.message) },
  })
  const aplicar = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('pedido_item_vincular_sku', { p_item: itemId, p_sku: sim!.sku, p_usar_preco_sugerido: usarSugerido, p_simular: false })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; mensagem?: string }
      if (!r.ok) throw new Error(r.mensagem ?? 'Não foi possível vincular o SKU.')
    },
    onSuccess: () => {
      toast('ok', 'SKU vinculado ao item.')
      setAberto(false)
      setSim(null)
      void qc.invalidateQueries({ queryKey: ['order-items', orderId] })
      void qc.invalidateQueries({ queryKey: ['orders'] })
      void qc.invalidateQueries({ queryKey: ['order-events', orderId] })
    },
    onError: (e: Error) => toast('error', e.message),
  })
  const buscar = (codigo: string, usar = usarSugerido) => { if (codigo.trim()) simular.mutate({ sku: codigo.trim().toUpperCase(), usar }) }

  if (!aberto) {
    return (
      <Button type="button" size="sm" variant="outline" onClick={() => setAberto(true)}>
        <Link2 className="h-4 w-4" aria-hidden /> Vincular SKU
      </Button>
    )
  }
  return (
    <div className="mt-2 space-y-2 rounded-md border border-brand-blue/40 bg-brand-blue/5 p-2.5 text-sm" data-vincular-sku>
      <p className="text-xs font-bold uppercase tracking-wide">Vincular SKU do catálogo</p>
      <ProductPicker onPick={(p) => { if (p.sku) { setSku(p.sku); buscar(p.sku) } }} />
      <form className="flex gap-2" onSubmit={(e) => { e.preventDefault(); buscar(sku) }}>
        <Input aria-label="SKU" placeholder="Ou digite o SKU (ex.: CV4X41000C)" className="h-9 font-mono uppercase" value={sku} onChange={(e) => setSku(e.target.value)} />
        <Button type="submit" size="sm" variant="outline" disabled={simular.isPending}><Search className="h-4 w-4" aria-hidden /> Puxar</Button>
      </form>
      {sim && (
        <div className="space-y-2" aria-live="polite">
          <div className="flex flex-wrap items-center gap-2"><SkuBadge sku={sim.sku} /><span className="font-semibold">{sim.produto}</span></div>
          <dl className="grid grid-cols-2 gap-x-3 gap-y-1 text-xs sm:grid-cols-5">
            <div><dt className="text-muted-foreground">Custo (un.)</dt><dd className="tabular">{formatBRL(sim.custo)}</dd></div>
            <div><dt className="text-muted-foreground">Preço sugerido</dt><dd className="font-bold tabular">{sim.preco_sugerido != null ? formatBRL(sim.preco_sugerido) : 'sem preço'}</dd></div>
            <div><dt className="text-muted-foreground">Preço que fica</dt><dd className="font-bold tabular">{formatBRL(sim.preco_aplicado)}</dd></div>
            <div><dt className="text-muted-foreground">Prazo</dt><dd className="tabular">{sim.prazo_dias_uteis != null ? `${sim.prazo_dias_uteis} d.u.` : '-'}</dd></div>
            <div><dt className="text-muted-foreground">Lucro líquido</dt><dd className={cn('font-bold tabular', sim.prejuizo && 'text-brand-red')}>{formatBRL(sim.lucro_liquido)}{sim.margem_pct != null ? ` (${sim.margem_pct}%)` : ''}</dd></div>
          </dl>
          {!sim.pago && sim.preco_sugerido != null && (
            <label className="flex items-center gap-2 text-xs">
              <input type="checkbox" checked={usarSugerido} onChange={(e) => { setUsarSugerido(e.target.checked); buscar(sim.sku, e.target.checked) }} />
              Usar o preço sugerido (senão mantém {formatBRL(precoAtual)})
            </label>
          )}
          {sim.pago && <p className="text-xs text-muted-foreground">Pedido pago: o preço de venda não muda, só o custo e o produto.</p>}
          {sim.prejuizo && <p className="text-xs font-bold text-brand-red">Com esse custo o preço atual daria prejuízo. Use o preço sugerido.</p>}
          <div className="flex justify-end gap-2">
            <Button type="button" size="sm" variant="ghost" onClick={() => { setAberto(false); setSim(null) }}>Cancelar</Button>
            <Button type="button" size="sm" disabled={sim.prejuizo || aplicar.isPending} onClick={() => aplicar.mutate()}>{aplicar.isPending ? 'Vinculando…' : 'Vincular SKU'}</Button>
          </div>
        </div>
      )}
      {!sim && <div className="flex justify-end"><Button type="button" size="sm" variant="ghost" onClick={() => setAberto(false)}>Cancelar</Button></div>}
    </div>
  )
}
