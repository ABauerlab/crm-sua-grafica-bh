import { contactLabel } from './format.ts'
import type { OrderCard } from './orders.ts'

type Pedido = Pick<OrderCard, 'number' | 'title' | 'stage' | 'payment_status' | 'payment_manual' | 'art_status' | 'supplier_order_no' | 'cancelado_em' | 'contact' | 'items'>

export const pedidoNumero = (o: Pick<OrderCard, 'number'>) => `SG-${String(o.number).padStart(4, '0')}`
const pago = (o: Pick<OrderCard, 'payment_status' | 'payment_manual'>) => o.payment_status === 'aprovado' || o.payment_manual

/** Hub de Pedidos (Lote 8): pago, arte aprovada e ainda sem o nº do pedido de produção no fornecedor. */
export function prontoParaRodar(o: Pedido): boolean {
  return pago(o) && o.art_status === 'aprovada' && !o.supplier_order_no?.trim() && !o.cancelado_em && ['pago', 'arte', 'prova', 'producao'].includes(o.stage)
}

/** Busca do Hub: SG-0000, número, nome, telefone, título, produto, SKU e nº do pedido no fornecedor (supplier_order_no). */
export function casaBusca(o: Pedido, termo: string): boolean {
  const q = termo.trim().toLowerCase()
  if (!q) return true
  const digitos = q.replace(/\D/g, '')
  return (
    contactLabel(o.contact).toLowerCase().includes(q) ||
    pedidoNumero(o).toLowerCase().includes(q) ||
    (digitos.length > 0 && digitos.length < 7 && String(o.number) === digitos) ||
    (digitos.length >= 4 && (o.contact.wa_id ?? '').includes(digitos)) ||
    (o.supplier_order_no ?? '').toLowerCase().includes(q) ||
    o.title.toLowerCase().includes(q) ||
    o.items.some((i) => (i.code ?? '').toLowerCase().includes(q) || i.description.toLowerCase().includes(q))
  )
}
