import { useEffect, useState } from 'react'
import { useMutation, useQueryClient } from '@tanstack/react-query'
import { Button } from '@/components/ui/button'
import { Modal } from '@/components/ui/sheet'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { useOrcamentoNumeros } from '@/hooks/orders'
import { invokeFunction } from '@/lib/api'
import { intencaoPronto, montarAviso, previaTemplate, textoPedidoPronto } from '@/lib/aviso-operacional'
import { etiquetaEntrega, type OrderCard } from '@/lib/orders'

/**
 * Pedido foi para "Pronto": sugere o aviso ao cliente. Janela de 24 h aberta: texto livre (com as opções de entrega quando
 * o frete não está pago). Fechada: template aprovado de utilidade (pedido_pronto_retirada ou pedido_pronto) e o texto
 * completo fica para quando o cliente responder. Lote 3: usa o número SG do orçamento (o mesmo do PDF).
 */
export function AvisoCliente({ order, titulo, onClose }: { order: OrderCard | null; titulo: string; onClose: () => void }) {
  const toast = useToast()
  const qc = useQueryClient()
  const numeros = useOrcamentoNumeros(order ? [order.id] : [])
  const pedido = order ? numeros.data?.get(order.id) : undefined
  const entrega = order?.delivery_method ?? null
  const fretePago = order ? etiquetaEntrega(order).pago : false
  const sugestao = textoPedidoPronto(entrega, { fretePago, pedido })
  const [texto, setTexto] = useState(sugestao)
  useEffect(() => setTexto(sugestao), [sugestao, order?.id])
  const conv = order?.conversation ?? null
  const intencao = intencaoPronto(entrega)
  const plano = montarAviso(conv, order?.contact.name, texto, { intencao, pedido })
  const enviar = useMutation({
    mutationFn: () => invokeFunction('whatsapp-send', { conversation_id: order!.conversation_id, ...plano.body }),
    onSuccess: () => {
      toast('ok', plano.aberta ? 'Aviso enviado ao cliente.' : 'Template enviado. Quando o cliente responder, mande as opções de entrega.')
      if (!plano.aberta) void navigator.clipboard?.writeText(texto)
      void qc.invalidateQueries({ queryKey: ['messages'] })
      onClose()
    },
    onError: (e: Error) => toast('error', e.message),
  })
  return (
    <Modal open={!!order} onOpenChange={(o) => !o && onClose()} title={titulo}
      description={plano.aberta ? 'A janela de 24 h está aberta: vai como mensagem normal.' : `A janela de 24 h está fechada: vai pelo template aprovado "${plano.template}". O texto abaixo é copiado para você mandar quando o cliente responder.`}>
      <Textarea aria-label="Mensagem ao cliente" rows={6} value={texto} onChange={(e) => setTexto(e.target.value)} />
      {!plano.aberta && <p className="mt-2 text-xs text-muted-foreground">Chega assim: "{previaTemplate(intencao, (plano.body.variables as string[]) ?? [])}"</p>}
      <div className="mt-3 flex justify-end gap-2">
        <Button variant="outline" onClick={onClose}>Agora não</Button>
        <Button onClick={() => enviar.mutate()} disabled={!texto.trim() || !order?.conversation_id || enviar.isPending || (!plano.aberta && !pedido)}>Enviar aviso</Button>
      </div>
    </Modal>
  )
}
