import { useMutation, useQueryClient } from '@tanstack/react-query'
import { Plus } from 'lucide-react'
import { useMemo, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { useAuth } from '@/auth/AuthProvider'
import { ContactProfile } from '@/features/contacts/ContactProfile'
import { Button } from '@/components/ui/button'
import { Modal } from '@/components/ui/sheet'
import { MetodoPagamentoField, type MetodoEscolhido } from '@/features/orders/MetodoPagamentoField'
import { useToast } from '@/components/ui/toast'
import { useCreateOrder, useOrders } from '@/hooks/orders'
import { PrimeiroItem, type NovoItem } from '@/features/orders/PrimeiroItem'
import { PedidoRapidoCampos, rapidoValido, type PedidoRapidoInput } from '@/features/orders/PedidoRapido'
import { ArtEtapas } from '@/features/orders/ArtEtapas'
import { PerderContato } from '@/features/inbox/PerderContato'
import { PrazoCombinado } from '@/features/orders/PrazoCombinado'
import { formatPhone } from '@/lib/format'
import { supabase } from '@/lib/supabase'
import type { ConversationWithContact } from '@/lib/types'

const MOTIVOS_PERDA: Record<string, string> = {
  preco: 'achou o preço alto',
  quantidade_minima: 'quantidade mínima maior que a necessária',
  prazo: 'prazo não atende',
  concorrente: 'fechou com outra gráfica',
  sumiu: 'sumiu e não respondeu mais',
  decidiu_depois: 'decidiu deixar para depois',
  abandonou_checkout: 'abandonou o checkout',
  sem_resposta_ciclo: 'não respondeu aos 3 toques de recuperação',
  outro: 'outro motivo',
  sem_motivo: 'não informou o motivo',
}

export function ContactPanel({ conversation }: { conversation: ConversationWithContact }) {
  const qc = useQueryClient()
  const navigate = useNavigate()
  const toast = useToast()
  const { profile } = useAuth()
  const create = useCreateOrder()
  const { data: orders } = useOrders()
  const [novoPedido, setNovoPedido] = useState(false)
  const [perdidoAberto, setPerdidoAberto] = useState(false)
  const [metodoNovo, setMetodoNovo] = useState<MetodoEscolhido>({ metodo: '', parcelas: 1 })
  const [itemNovo, setItemNovo] = useState<NovoItem | null>(null)
  const [rapidoNovo, setRapidoNovo] = useState<PedidoRapidoInput | null>(null)
  const { contact } = conversation
  // pedido em aberto do contato (o mesmo critério do chat): o que não foi entregue ou, na falta, o último
  const pedido = useMemo(() => {
    const linked = (orders ?? []).filter((o) => o.contact_id === contact.id)
    return linked.find((o) => !['entregue', 'recompra'].includes(o.stage)) ?? linked[0]
  }, [orders, contact.id])
  // pedido ainda não pago e não perdido: criar outro costuma duplicar o card
  const pedidoAberto = useMemo(
    () => (orders ?? []).find((o) => o.contact_id === contact.id && !['entregue', 'recompra', 'perdido'].includes(o.stage) && o.payment_status !== 'aprovado' && !o.payment_manual),
    [orders, contact.id],
  )

  const deleteContact = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('excluir_contato', { p_contact: contact.id, p_motivo: 'Exclusão pelo painel do contato' })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; erro?: string } | null
      if (!r?.ok) {
        if (r?.erro === 'tem_pedido_pago') throw new Error('Este contato tem pedido pago. Pedido pago nunca é apagado. Nada foi apagado.')
        throw new Error('Não foi possível excluir o contato.')
      }
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['conversations'] })
      qc.invalidateQueries({ queryKey: ['contacts'] })
      navigate('/inbox')
    },
    onError: (e: Error) => toast('error', e.message),
  })

  function onDelete() {
    const who = contact.name || formatPhone(contact.wa_id)
    if (window.confirm(`Excluir ${who}, as conversas, orçamentos e pedidos não pagos dele? Pedido pago nunca é apagado. Isso não pode ser desfeito.`)) deleteContact.mutate()
  }

  return (
    <div className="h-full space-y-5 overflow-y-auto p-4">
      {contact.status_lead === 'perdido' && (
        <div className="rounded-md border border-brand-yellow bg-brand-yellow/15 px-3 py-2 text-sm">
          <strong>Lead perdido:</strong> {MOTIVOS_PERDA[contact.motivo_perda ?? ''] ?? 'não informou o motivo'}.
        </div>
      )}
      <Button
        className="w-full"
        disabled={create.isPending}
        onClick={() => setNovoPedido(true)}
      >
        <Plus className="h-4 w-4" /> Criar pedido
      </Button>
      {contact.status_lead !== 'perdido' && (
        <Button className="w-full" variant="outline" onClick={() => setPerdidoAberto(true)}>Marcar cliente como perdido</Button>
      )}
      <PerderContato open={perdidoAberto} onOpenChange={setPerdidoAberto} contactId={contact.id} nome={contact.name || formatPhone(contact.wa_id)} />
      <Modal open={novoPedido} onOpenChange={setNovoPedido} title="Novo pedido" description="Escolha o produto e como o cliente vai pagar. O preço oficial, o custo e o prazo vêm do catálogo.">
        {pedidoAberto && (
          <p role="status" className="mb-3 rounded-md border border-brand-yellow bg-brand-yellow/15 p-2 text-xs">
            Este cliente já tem o pedido #{pedidoAberto.number} em aberto. Se o orçamento é o mesmo, use esse pedido para não duplicar o card.{' '}
            <button type="button" className="font-semibold text-link underline" onClick={() => navigate(`/kanban?pedido=${pedidoAberto.id}`)}>Abrir pedido #{pedidoAberto.number}</button>
          </p>
        )}
        <PedidoRapidoCampos dono={profile?.role === 'admin'} value={rapidoNovo} onChange={setRapidoNovo} />
        <div className="mt-3" />
        {!rapidoNovo && <PrimeiroItem value={itemNovo} onChange={setItemNovo} />}
        <div className="mt-3" />
        <MetodoPagamentoField label="Como o cliente vai pagar" value={metodoNovo} onChange={setMetodoNovo} />
        <div className="mt-4 flex justify-end gap-2">
          <Button variant="outline" onClick={() => setNovoPedido(false)}>Cancelar</Button>
          <Button
            disabled={!metodoNovo.metodo || (rapidoNovo ? !rapidoValido(rapidoNovo) : !itemNovo) || create.isPending}
            onClick={() =>
              create.mutate(
                { contactId: contact.id, title: '', metodo: metodoNovo.metodo, parcelas: metodoNovo.parcelas, item: itemNovo, rapido: rapidoNovo },
                { onSuccess: (id) => { setItemNovo(null); setRapidoNovo(null); setNovoPedido(false); navigate(`/kanban?pedido=${id}`) }, onError: (e) => toast('error', e.message) },
              )
            }
          >
            Criar pedido
          </Button>
        </div>
      </Modal>

      {pedido && (
        <section className="space-y-4 border-t pt-4">
          <p className="text-xs font-bold uppercase tracking-wide text-muted-foreground">Pedido #{pedido.number}</p>
          <PrazoCombinado order={pedido} />
          <ArtEtapas order={pedido} />
        </section>
      )}

      <ContactProfile contact={contact} lastContactAt={conversation.last_message_at} />

      {profile?.role === 'admin' && (
        <section className="space-y-1.5 border-t pt-4">
          <p className="text-xs text-muted-foreground">
            Pedido de exclusão de dados (LGPD): apaga o contato, as conversas e as mensagens. Se ele tinha pedido para parar as promoções, só o telefone fica guardado para respeitar esse pedido.
          </p>
          <Button size="sm" variant="outline" className="text-destructive" onClick={onDelete} disabled={deleteContact.isPending}>
            {deleteContact.isPending ? 'Excluindo…' : 'Excluir contato e dados'}
          </Button>
        </section>
      )}
    </div>
  )
}
