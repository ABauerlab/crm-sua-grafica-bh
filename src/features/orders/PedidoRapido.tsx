import { Switch } from '@/components/ui/switch'
import { Input } from '@/components/ui/input'
import { formatBRL, parseMoney } from '@/lib/money'

/** Lote Extra 2: pedido manual rápido, sem SKU. Cliente + o que é o pedido e/ou o valor combinado. */
export interface PedidoRapidoInput {
  titulo: string
  valor: string
  custo: string
}

export const RAPIDO_VAZIO: PedidoRapidoInput = { titulo: '', valor: '', custo: '' }

/** Válido quando há o que é o pedido (3+ letras) ou um valor maior que zero. Custo só conta para o dono. */
export function rapidoValido(r: PedidoRapidoInput | null): boolean {
  if (!r) return false
  return r.titulo.trim().length >= 3 || parseMoney(r.valor) > 0
}

/**
 * Interruptor "Pedido rápido (sem SKU)". Ligado, troca a escolha do produto por título, valor e (só dono) custo.
 * O SKU é vinculado depois, na aba Itens do pedido. Valor R$ 0 não passa de Novo/Cotando (trava no banco).
 */
export function PedidoRapidoCampos({ value, onChange, dono }: { value: PedidoRapidoInput | null; onChange: (v: PedidoRapidoInput | null) => void; dono: boolean }) {
  const valor = value ? parseMoney(value.valor) : 0
  const custo = value ? parseMoney(value.custo) : 0
  return (
    <div className="space-y-2 rounded-md border border-dashed p-3" data-pedido-rapido>
      <label className="flex items-center justify-between gap-3 text-sm font-semibold">
        <span>Pedido rápido (sem SKU)<span className="block text-xs font-normal text-muted-foreground">Desligue para o pedido completo, com produto do catálogo</span></span>
        <Switch aria-label="Pedido rápido sem SKU" checked={!!value} onCheckedChange={(on) => onChange(on ? RAPIDO_VAZIO : null)} />
      </label>
      {value && (
        <div className="space-y-2">
          <Input aria-label="O que é o pedido" placeholder="O que é o pedido (ex.: 1.000 cartões 4x4 verniz)" maxLength={120} value={value.titulo} onChange={(e) => onChange({ ...value, titulo: e.target.value })} />
          <div className="grid gap-2 sm:grid-cols-2">
            <Input aria-label="Valor combinado" inputMode="decimal" placeholder="Valor combinado (R$, opcional)" value={value.valor} onChange={(e) => onChange({ ...value, valor: e.target.value })} />
            {dono && <Input aria-label="Custo" inputMode="decimal" placeholder="Custo (R$, opcional)" value={value.custo} onChange={(e) => onChange({ ...value, custo: e.target.value })} />}
          </div>
          {dono && valor > 0 && custo > 0 && (
            <p className="text-xs tabular text-muted-foreground">Lucro bruto {formatBRL(valor - custo)} ({Math.round(((valor - custo) / valor) * 100)}%). O banco recusa prejuízo.</p>
          )}
          <p className="text-xs text-muted-foreground">Depois de criar, vincule o SKU na aba Itens para puxar produto, custo, preço sugerido e prazo. Sem valor o pedido não avança para Aguardando pagamento.</p>
        </div>
      )}
    </div>
  )
}
