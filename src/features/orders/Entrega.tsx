import { useMutation, useQueryClient } from '@tanstack/react-query'
import { Copy, MapPin, PackageCheck, Truck } from 'lucide-react'
import { useEffect, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { useToast } from '@/components/ui/toast'
import { formatPhone } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { etiquetaEntrega, type OrderCard } from '@/lib/orders'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

type PedidoEntrega = Pick<OrderCard, 'delivery_method'> & { delivery_service?: string | null; delivery_fee?: number | null }

/**
 * Lote Extra 2: etiqueta bem destacada da entrega. "FRETE PAGO · SEDEX/PAC/CORREIOS" (magenta), "ENTREGA · MOTOBOY/APLICATIVO"
 * (azul) ou "RETIRADA PRAÇA SETE" (neutra). Aparece no card do Kanban, em /pedidos e no topo da gaveta do pedido.
 */
export function EntregaBadge({ order, grande = false, className }: { order: PedidoEntrega; grande?: boolean; className?: string }) {
  const e = etiquetaEntrega(order)
  const Icone = e.envio ? Truck : MapPin
  return (
    <span
      data-entrega={order.delivery_method ?? 'retirada'}
      className={cn(
        'inline-flex max-w-full items-center gap-1 rounded-sm font-black uppercase tracking-wide',
        grande ? 'px-2.5 py-1 text-xs' : 'px-1.5 py-0.5 text-[10px]',
        e.pago ? 'bg-brand-magenta text-white dark:text-ink' : e.envio ? 'bg-brand-blue text-white dark:bg-brand-cyan dark:text-ink' : 'border border-border bg-secondary text-foreground',
        className,
      )}
      title={e.envio ? 'Pedido sai por envio: não chamar para retirar na Praça Sete.' : 'Cliente retira no balcão da Praça Sete (ponto de retirada).'}
    >
      <Icone className={grande ? 'h-3.5 w-3.5 shrink-0' : 'h-3 w-3 shrink-0'} aria-hidden />
      <span className="truncate">{e.texto}</span>
    </span>
  )
}

/** Texto para colar na etiqueta dos Correios ou mandar ao motoboy: destinatário, telefone e endereço completo com CEP. */
export function textoEnvio(order: Pick<OrderCard, 'contact' | 'delivery_address'>): string {
  return [order.contact.name?.trim() || 'Cliente', formatPhone(order.contact.wa_id), order.delivery_address?.trim() || ''].filter(Boolean).join('\n')
}

/**
 * Bloco "Dados para Envio": serviço pago, valor do frete (já está no total), destinatário, telefone, endereço com CEP,
 * "Copiar endereço completo" em 1 clique e o código de rastreio (orders.delivery_tracking).
 */
export function DadosEnvio({ order, compacto = false }: { order: OrderCard; compacto?: boolean }) {
  const toast = useToast()
  const qc = useQueryClient()
  const [rastreio, setRastreio] = useState(order.delivery_tracking ?? '')
  useEffect(() => setRastreio(order.delivery_tracking ?? ''), [order.delivery_tracking, order.id])
  const salvar = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('pedido_definir_entrega', { p_order: order.id, p_metodo: null, p_servico: null, p_endereco: null, p_rastreio: rastreio.trim() })
      if (error) throw new Error(error.message)
      if ((data as { ok?: boolean; mensagem?: string })?.ok === false) throw new Error((data as { mensagem?: string }).mensagem ?? 'Não foi possível salvar.')
    },
    onSuccess: () => { toast('ok', 'Rastreio salvo.'); void qc.invalidateQueries({ queryKey: ['orders'] }); void qc.invalidateQueries({ queryKey: ['kanban'] }) },
    onError: (e: Error) => toast('error', e.message),
  })
  if (!order.delivery_method || order.delivery_method === 'retirada') return null
  const e = etiquetaEntrega(order)
  async function copiar() {
    try {
      await navigator.clipboard.writeText(textoEnvio(order))
      toast('ok', 'Endereço completo copiado.')
    } catch {
      toast('error', 'Não foi possível copiar. Selecione o texto e copie.')
    }
  }
  return (
    <section aria-label="Dados para Envio" className={cn('min-w-0 space-y-2 rounded-md border-2 border-brand-magenta/60 bg-brand-magenta/5 p-3', compacto && 'p-2')}>
      <div className="flex flex-wrap items-center justify-between gap-2">
        <p className="flex items-center gap-1.5 text-sm font-black"><PackageCheck className="h-4 w-4 text-brand-magenta" aria-hidden /> Dados para Envio</p>
        <EntregaBadge order={order} grande={!compacto} />
      </div>
      <dl className="grid min-w-0 gap-x-4 gap-y-1 text-sm sm:grid-cols-2">
        <div className="min-w-0"><dt className="text-xs text-muted-foreground">Serviço</dt><dd className="font-semibold">{order.delivery_service || (e.pago ? 'Correios' : '—')}</dd></div>
        <div><dt className="text-xs text-muted-foreground">Valor do frete</dt><dd className="font-semibold tabular">{order.delivery_fee ? `${formatBRL(order.delivery_fee)} (já no total)` : order.delivery_method === 'motoboy' ? 'Grátis' : 'Combinado na entrega'}</dd></div>
        <div><dt className="text-xs text-muted-foreground">Destinatário</dt><dd className="font-semibold">{order.contact.name || 'Cliente'}</dd></div>
        <div><dt className="text-xs text-muted-foreground">Telefone</dt><dd className="font-semibold tabular">{formatPhone(order.contact.wa_id)}</dd></div>
        <div className="sm:col-span-2">
          <dt className="text-xs text-muted-foreground">Endereço completo + CEP</dt>
          <dd className={cn('break-words font-semibold', !order.delivery_address && 'text-brand-red')}>{order.delivery_address || 'Endereço não informado. Peça ao cliente e salve na aba Entrega.'}</dd>
        </div>
      </dl>
      <div className="flex flex-wrap items-center gap-2">
        <Button type="button" size="sm" onClick={copiar} disabled={!order.delivery_address}><Copy className="h-4 w-4" aria-hidden /> Copiar endereço completo</Button>
      </div>
      <form className="flex min-w-0 flex-wrap items-center gap-2" onSubmit={(ev) => { ev.preventDefault(); salvar.mutate() }}>
        <label className="sr-only" htmlFor={`rastreio-${order.id}`}>Código de rastreio</label>
        <Input id={`rastreio-${order.id}`} className="h-10 min-w-[10rem] flex-1" placeholder="Código de rastreio (ex.: BR123456789)" value={rastreio} onChange={(ev) => setRastreio(ev.target.value)} />
        <Button type="submit" size="sm" variant="outline" disabled={salvar.isPending || rastreio.trim() === (order.delivery_tracking ?? '')}>{salvar.isPending ? 'Salvando…' : 'Salvar rastreio'}</Button>
      </form>
    </section>
  )
}
