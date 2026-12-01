import { useMutation, useQueryClient } from '@tanstack/react-query'
import { useState } from 'react'
import { Button } from '@/components/ui/button'
import { Label } from '@/components/ui/label'
import { Select } from '@/components/ui/select'
import { Modal } from '@/components/ui/sheet'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { MOTIVO_PERDA, type MotivoPerda } from '@/lib/orcamentos'
import { supabase } from '@/lib/supabase'

const ERROS: Record<string, string> = {
  motivo_invalido: 'Escolha um motivo da lista.',
  obs_obrigatoria: 'Quando o motivo é Outro, escreva a observação.',
  tem_pedido_pago: 'Este cliente tem pedido pago. Cliente que já comprou não pode ser marcado como perdido.',
  nao_encontrado: 'Contato não encontrado.',
}

/** Marca o cliente como perdido pela conversa: pedidos e orçamentos em aberto vão para Perdidos e os follow-ups pendentes são cancelados. */
export function PerderContato({ open, onOpenChange, contactId, nome }: { open: boolean; onOpenChange: (o: boolean) => void; contactId: string; nome: string }) {
  return (
    <Modal open={open} onOpenChange={onOpenChange} title="Marcar cliente como perdido" description={`${nome}: não recebe mais follow-up e os pedidos e orçamentos em aberto vão para Perdidos. Se ele voltar a escrever, o status sai de perdido sozinho.`}>
      {open && <Formulario contactId={contactId} onClose={() => onOpenChange(false)} />}
    </Modal>
  )
}

function Formulario({ contactId, onClose }: { contactId: string; onClose: () => void }) {
  const toast = useToast()
  const qc = useQueryClient()
  const [motivo, setMotivo] = useState<MotivoPerda | ''>('')
  const [obs, setObs] = useState('')
  const precisaObs = motivo === 'outro'
  const perder = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('contato_marcar_perdido', { p_contact: contactId, p_motivo: motivo, p_obs: obs.trim() || null })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; motivo?: string; pedidos?: number; orcamentos?: number; followups_cancelados?: number }
      if (!r.ok) throw new Error(ERROS[r.motivo ?? ''] ?? 'Não foi possível marcar como perdido.')
      return r
    },
    onSuccess: (r) => {
      for (const k of ['orders', 'orcamentos', 'orcamentos-perdidos', 'conversations', 'contacts']) qc.invalidateQueries({ queryKey: [k] })
      toast('ok', `Cliente marcado como perdido. ${r.followups_cancelados ?? 0} follow-up(s) cancelado(s).`)
      onClose()
    },
    onError: (e: Error) => toast('error', e.message),
  })
  return (
    <div className="space-y-3 p-1">
      <div className="space-y-1.5">
        <Label htmlFor="perda-contato">Motivo (obrigatório)</Label>
        <Select id="perda-contato" value={motivo} onChange={(e) => setMotivo(e.target.value as MotivoPerda | '')}>
          <option value="">Escolha o motivo</option>
          {(Object.keys(MOTIVO_PERDA) as MotivoPerda[]).map((m) => <option key={m} value={m}>{MOTIVO_PERDA[m]}</option>)}
        </Select>
      </div>
      <div className="space-y-1.5">
        <Label htmlFor="perda-contato-obs">{precisaObs ? 'Observação (obrigatória)' : 'Observação (opcional)'}</Label>
        <Textarea id="perda-contato-obs" rows={3} maxLength={500} value={obs} onChange={(e) => setObs(e.target.value)} />
      </div>
      <div className="flex justify-end gap-2">
        <Button variant="ghost" onClick={onClose}>Cancelar</Button>
        <Button variant="destructive" disabled={!motivo || (precisaObs && !obs.trim()) || perder.isPending} onClick={() => perder.mutate()}>
          {perder.isPending ? 'Salvando…' : 'Marcar como perdido'}
        </Button>
      </div>
    </div>
  )
}
