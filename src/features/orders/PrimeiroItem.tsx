import { useState } from 'react'
import { SkuBadge } from '@/components/SkuBadge'
import { Input } from '@/components/ui/input'
import { ProductPicker } from '@/features/catalog/KitsTab'
import { formatBRL } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import type { Product } from '@/lib/types'

/** Item com que o pedido manual nasce: SKU do catálogo, preço oficial (calcular_preco), custo, prazo e margem. */
export interface NovoItem {
  code: string
  description: string
  qty: number
  unit_cost: number
  unit_price: number
  lead_days: number | null
}

function descricaoDoProduto(p: Product) {
  const tamanho = p.size && !/^0\s*x\s*0$/i.test(p.size) ? p.size : ''
  return `${p.category ?? ''} ${p.description} ${p.colors ?? ''} ${tamanho} (${p.qty ?? 1} un)`.replace(/\s+/g, ' ').trim()
}

/**
 * Escolha obrigatória do produto ao criar um pedido manual: sem item o pedido não existe (fim dos cards de R$ 0).
 * O preço vem da planilha oficial pelo banco; edição de preço continua na aba Itens, com a trava do piso.
 */
export function PrimeiroItem({ value, onChange }: { value: NovoItem | null; onChange: (v: NovoItem | null) => void }) {
  const [produto, setProduto] = useState<Product | null>(null)
  const [carregando, setCarregando] = useState(false)
  const [erro, setErro] = useState<string | null>(null)

  async function precificar(p: Product, qty: number) {
    setCarregando(true)
    setErro(null)
    const { data, error } = await supabase.rpc('calcular_preco', { p_sku: p.sku, p_quantidade: qty, p_contexto: {} })
    setCarregando(false)
    const r = data as { ok: boolean; preco_unitario?: number; preco_total?: number; erro?: string } | null
    if (error || !r?.ok || r.preco_unitario == null) {
      onChange(null)
      setErro(r?.erro === 'item_nao_vendavel' ? 'Este item não está disponível para venda.' : 'Preço oficial indisponível para este SKU. Escolha outro ou crie o pedido pelo orçamento.')
      return
    }
    onChange({ code: p.sku ?? '', description: descricaoDoProduto(p), qty, unit_cost: Number(p.cost) || 0, unit_price: Number(r.preco_unitario), lead_days: p.lead_days })
  }

  const total = value ? value.unit_price * value.qty : 0
  const custo = value ? value.unit_cost * value.qty : 0
  const lucro = total - custo
  return (
    <fieldset className="space-y-2 rounded-md border bg-secondary/40 p-3">
      <legend className="px-1 text-xs font-bold uppercase tracking-wide">Produto do pedido (obrigatório)</legend>
      <ProductPicker onPick={(p) => { setProduto(p); void precificar(p, value?.qty ?? 1) }} />
      {carregando && <p className="text-xs text-muted-foreground">Buscando o preço oficial…</p>}
      {erro && <p className="text-xs font-semibold text-brand-red">{erro}</p>}
      {value && produto && (
        <div className="space-y-2 text-sm">
          <div className="flex flex-wrap items-center gap-2"><SkuBadge sku={value.code} /><span>{value.description}</span></div>
          <label className="flex items-center gap-2 text-xs">
            Pacotes iguais a esta opção
            <Input aria-label="Quantidade de pacotes" type="number" min="1" inputMode="numeric" className="h-8 w-20"
              value={value.qty} onChange={(e) => { const q = Math.max(1, Math.floor(Number(e.target.value) || 1)); void precificar(produto, q) }} />
          </label>
          <dl className="grid grid-cols-2 gap-x-3 gap-y-1 text-xs sm:grid-cols-4">
            <div><dt className="text-muted-foreground">Preço oficial</dt><dd className="font-bold tabular">{formatBRL(total)}</dd></div>
            <div><dt className="text-muted-foreground">Custo</dt><dd className="tabular">{formatBRL(custo)}</dd></div>
            <div><dt className="text-muted-foreground">Lucro bruto</dt><dd className="tabular">{formatBRL(lucro)} ({total > 0 ? Math.round((lucro / total) * 100) : 0}%)</dd></div>
            <div><dt className="text-muted-foreground">Prazo</dt><dd className="tabular">{value.lead_days != null ? `${value.lead_days} d.u.` : 'sem prazo'}</dd></div>
          </dl>
        </div>
      )}
    </fieldset>
  )
}
