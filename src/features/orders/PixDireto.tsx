import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { Check, Copy, QrCode, RefreshCw, X } from 'lucide-react'
import { useEffect, useState } from 'react'
import { Link } from 'react-router-dom'
import { useAuth } from '@/auth/AuthProvider'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Modal } from '@/components/ui/sheet'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { invokeFunction } from '@/lib/api'
import { formatBRL, parseMoney } from '@/lib/money'
import { supabase } from '@/lib/supabase'

/** Pedido mínimo que os botões de Pix direto precisam conhecer. */
export interface PixPedido {
  id: string
  number: number
  payment_status: string
  conversation_id: string | null
  excluido_em?: string | null
}

interface PixMensagem {
  order_id: string
  conversation_id: string | null
  referencia: string
  valor: number
  link: string
  texto: string
  janela_aberta: boolean
  janela_ate: string | null
  ultimo_envio: string | null
}

export interface PixSugestao {
  mp_payment_id: string
  data: string
  valor: number
  descricao: string | null
  unico: boolean
  candidatos: { order_id: string; numero: number; referencia: string; cliente: string; wa_id: string | null; etapa: string; chave_enviada_em: string | null }[]
}

const dt = (iso: string | null) => (iso ? new Date(iso).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' }) : '')

async function rpc<T>(fn: string, args: Record<string, unknown>): Promise<T> {
  const { data, error } = await supabase.rpc(fn, args)
  if (error) throw new Error(error.message)
  return data as T
}

function useInvalidarPix() {
  const qc = useQueryClient()
  return () => {
    void qc.invalidateQueries({ queryKey: ['orders'] })
    void qc.invalidateQueries({ queryKey: ['pagamentos'] })
    void qc.invalidateQueries({ queryKey: ['financeiro'] })
    void qc.invalidateQueries({ queryKey: ['pix-sugestoes'] })
    void qc.invalidateQueries({ queryKey: ['messages'] })
  }
}

/** Sugestões de conciliação (Pix recebido no extrato x pedido aguardando com o mesmo valor). Só o dono vê. */
export function usePixSugestoes(enabled: boolean, orderId?: string) {
  return useQuery({
    queryKey: ['pix-sugestoes', orderId ?? 'todas'],
    enabled,
    queryFn: () => rpc<PixSugestao[]>('pix_direto_sugestoes', { p_order: orderId ?? null }),
    staleTime: 60_000,
  })
}

export function useConfirmarPix() {
  const invalidar = useInvalidarPix()
  return useMutation({
    mutationFn: (v: { orderId: string; valor?: number | null; referencia?: string | null; mpPaymentId?: string | null }) =>
      rpc<{ ok: boolean; motivo?: string; followups_cancelados?: number; divergencia?: string | null }>('pix_direto_confirmar', {
        p_order: v.orderId, p_valor: v.valor ?? null, p_referencia: v.referencia?.trim() || null, p_mp_payment_id: v.mpPaymentId ?? null,
      }),
    onSettled: invalidar,
  })
}

/**
 * "Enviar link do Pix": prévia da mensagem montada no banco (valor, número do orçamento e o link /pagar do pedido), envio em 1 clique e registro.
 * Nunca envia a chave Pix solta: bancos como o Santander mostram "Alerta de golpe!" para chave colada; o Pix Copia e Cola gerado no /pagar não tem alerta.
 */
export function EnviarLinkPix({ order, open, onOpenChange }: { order: PixPedido; open: boolean; onOpenChange: (o: boolean) => void }) {
  const toast = useToast()
  const invalidar = useInvalidarPix()
  const msg = useQuery({
    queryKey: ['pix-mensagem', order.id],
    enabled: open,
    queryFn: () => rpc<PixMensagem>('pix_direto_mensagem', { p_order: order.id }),
    staleTime: 0,
  })
  const [texto, setTexto] = useState('')
  useEffect(() => { if (msg.data) setTexto(msg.data.texto) }, [msg.data])
  const enviar = useMutation({
    mutationFn: async () => {
      const r = await invokeFunction<{ ok: boolean; wa_message_id: string | null }>('whatsapp-send', { conversation_id: order.conversation_id, text: texto.trim() })
      await rpc('pix_direto_registrar_envio', { p_order: order.id, p_wa_message_id: r?.wa_message_id ?? null })
    },
    onSuccess: () => { toast('ok', 'Link de pagamento enviado ao cliente.'); invalidar(); onOpenChange(false) },
    onError: (e: Error) => toast('error', e.message),
  })
  const m = msg.data
  // trava de segurança: a mensagem precisa levar o link do pedido e nunca a chave manual
  const semLink = !!m && !texto.includes(m.link)
  const comChave = /pagamento@suagraficabh|chave\s+pix/i.test(texto)
  return (
    <Modal open={open} onOpenChange={onOpenChange} title={`Enviar link do Pix do pedido #${order.number}`}
      description="Mensagem pronta com o valor do pedido e o link de pagamento, onde o cliente gera o Pix Copia e Cola oficial (confirmação automática). Não enviamos chave Pix solta: os bancos mostram alerta de golpe.">
      {msg.isLoading && <p className="text-sm text-muted-foreground">Montando a mensagem…</p>}
      {msg.error && <p role="alert" className="text-sm text-brand-red">{(msg.error as Error).message}</p>}
      {m && (
        <div className="space-y-3">
          <div className="flex flex-wrap items-center gap-2 text-sm">
            <Badge className="bg-ink/10 text-ink">{m.referencia}</Badge>
            <span className="font-black tabular">{formatBRL(m.valor)}</span>
            <span className="break-all text-muted-foreground">Link: {m.link.replace('https://', '')}</span>
            <Button size="sm" variant="ghost" aria-label="Copiar link de pagamento" onClick={async () => { await navigator.clipboard.writeText(m.link); toast('ok', 'Link copiado.') }}><Copy className="h-4 w-4" /></Button>
          </div>
          {m.ultimo_envio && <p className="text-xs text-muted-foreground">O link já foi enviado para este pedido em {dt(m.ultimo_envio)}.</p>}
          <Textarea aria-label="Mensagem do Pix" rows={10} value={texto} onChange={(e) => setTexto(e.target.value)} />
          {!m.janela_aberta && (
            <p role="alert" className="rounded-md border border-brand-yellow bg-brand-yellow/15 p-2 text-xs">
              A janela de 24 h está fechada: o WhatsApp não aceita mensagem livre agora. Reabra a conversa pelo template aprovado "atualizacao_pedido" (no chat: "Enviar aviso e reabrir a conversa") e envie o link quando o cliente responder.
            </p>
          )}
          {semLink && <p role="alert" className="text-xs text-brand-red">A mensagem precisa conter o link de pagamento do pedido.</p>}
          {comChave && <p role="alert" className="text-xs text-brand-red">Não envie chave Pix solta: os bancos mostram alerta de golpe. Use só o link de pagamento.</p>}
          {!order.conversation_id && <p role="alert" className="text-xs text-brand-red">Este pedido não tem conversa no WhatsApp.</p>}
        </div>
      )}
      <div className="mt-4 flex flex-wrap justify-end gap-2">
        {m && <Button variant="outline" onClick={async () => { await navigator.clipboard.writeText(texto); toast('ok', 'Mensagem copiada.') }}><Copy className="h-4 w-4" /> Copiar texto</Button>}
        <Button variant="outline" onClick={() => onOpenChange(false)}>Cancelar</Button>
        <Button disabled={!m || !m.janela_aberta || !order.conversation_id || !texto.trim() || semLink || comChave || enviar.isPending} onClick={() => enviar.mutate()}>
          {enviar.isPending ? 'Enviando…' : 'Enviar ao cliente'}
        </Button>
      </div>
    </Modal>
  )
}

/** "Confirmar Pix recebido" (só o dono): taxa 0, follow-ups cancelados, mesmo caminho do Mercado Pago depois. */
export function ConfirmarPix({ order, total, open, onOpenChange, mpPaymentId }: {
  order: PixPedido; total: number; open: boolean; onOpenChange: (o: boolean) => void; mpPaymentId?: string | null
}) {
  const toast = useToast()
  const confirmar = useConfirmarPix()
  const sug = usePixSugestoes(open && !mpPaymentId, order.id)
  const [valor, setValor] = useState('')
  const [ref, setRef] = useState('')
  const [mp, setMp] = useState<string | null>(mpPaymentId ?? null)
  useEffect(() => { if (open) { setValor(total.toFixed(2).replace('.', ',')); setRef(''); setMp(mpPaymentId ?? null) } }, [open, total, mpPaymentId])
  const valorNum = parseMoney(valor)
  const diferente = valorNum != null && Math.abs(valorNum - total) >= 0.01
  const doExtrato = (sug.data ?? []).filter((s) => s.candidatos.some((c) => c.order_id === order.id))
  return (
    <Modal open={open} onOpenChange={onOpenChange} title={`Confirmar Pix recebido no pedido #${order.number}?`}
      description="Use só se o Pix já caiu na conta. O pedido vai para Pago com método Pix direto e taxa R$ 0,00, os lembretes de pagamento param na hora, o cliente recebe a confirmação de pagamento e a compra vai para a Meta. Fica registrado quem confirmou.">
      <div className="space-y-3">
        {doExtrato.length > 0 && (
          <div className="rounded-md border border-brand-green/50 bg-brand-green/5 p-2 text-sm">
            <p className="font-bold">Pix compatível no extrato do Mercado Pago</p>
            {doExtrato.map((s) => (
              <label key={s.mp_payment_id} className="mt-1 flex items-center gap-2">
                <input type="radio" name="pix-extrato" checked={mp === s.mp_payment_id} onChange={() => { setMp(s.mp_payment_id); setValor(s.valor.toFixed(2).replace('.', ',')) }} />
                {formatBRL(s.valor)} em {dt(s.data)} (pagamento {s.mp_payment_id})
              </label>
            ))}
            <label className="mt-1 flex items-center gap-2"><input type="radio" name="pix-extrato" checked={!mp} onChange={() => setMp(null)} /> Não ligar ao extrato</label>
          </div>
        )}
        {mpPaymentId && <p className="text-xs text-muted-foreground">Ligado ao Pix {mpPaymentId} do extrato.</p>}
        <label className="block text-sm font-bold">Valor recebido
          <Input inputMode="decimal" value={valor} onChange={(e) => setValor(e.target.value)} disabled={!!mp} />
        </label>
        {diferente && <p role="alert" className="text-xs text-brand-red">O valor é diferente do total do pedido ({formatBRL(total)}). Vai ficar registrado como divergência.</p>}
        <label className="block text-sm font-bold">Referência ou comprovante (opcional)
          <Input value={ref} maxLength={300} onChange={(e) => setRef(e.target.value)} placeholder="Ex.: E2E do Pix, nome do pagador, horário do comprovante" />
        </label>
      </div>
      <div className="mt-4 flex justify-end gap-2">
        <Button variant="outline" onClick={() => onOpenChange(false)}>Cancelar</Button>
        <Button disabled={valorNum == null || valorNum <= 0 || confirmar.isPending}
          onClick={() => confirmar.mutate({ orderId: order.id, valor: mp ? null : valorNum, referencia: ref, mpPaymentId: mp }, {
            onSuccess: (r) => {
              if (!r.ok) toast('error', r.motivo === 'ja_pago' ? 'Este pedido já estava pago. Nada foi alterado.' : 'Não foi possível confirmar.')
              else toast('ok', `Pix confirmado. ${r.followups_cancelados ?? 0} lembrete(s) cancelado(s).`)
              onOpenChange(false)
            },
            onError: (e) => toast('error', e.message),
          })}>
          {confirmar.isPending ? 'Confirmando…' : 'Sim, o Pix caiu'}
        </Button>
      </div>
    </Modal>
  )
}

/** Os dois botões do Pix (link do pedido e confirmação), prontos para o card do pedido e para a Inbox. */
export function PixDiretoAcoes({ order, total, size = 'sm' }: { order: PixPedido; total: number; size?: 'sm' | 'default' }) {
  const { profile } = useAuth()
  const [enviar, setEnviar] = useState(false)
  const [confirmar, setConfirmar] = useState(false)
  if (order.payment_status === 'aprovado' || order.excluido_em) return null
  return (
    <>
      <Button size={size} variant="outline" disabled={!order.conversation_id} onClick={() => setEnviar(true)}><QrCode className="h-4 w-4" /> Enviar link do Pix</Button>
      {profile?.role === 'admin' && <Button size={size} variant="outline" onClick={() => setConfirmar(true)}><Check className="h-4 w-4" /> Confirmar Pix recebido</Button>}
      <EnviarLinkPix order={order} open={enviar} onOpenChange={setEnviar} />
      {profile?.role === 'admin' && <ConfirmarPix order={order} total={total} open={confirmar} onOpenChange={setConfirmar} />}
    </>
  )
}

/** Painel de conciliação assistida: nunca baixa sozinho, o dono confirma cada sugestão. */
export function PixConciliacao() {
  const { profile } = useAuth()
  const admin = profile?.role === 'admin'
  const toast = useToast()
  const qc = useQueryClient()
  const { data, isLoading, error } = usePixSugestoes(admin)
  const confirmar = useConfirmarPix()
  const [alvo, setAlvo] = useState<{ s: PixSugestao; c: PixSugestao['candidatos'][number] } | null>(null)
  const atualizar = useMutation({
    mutationFn: () => invokeFunction('mp-extrato', { dias: 10 }),
    onSuccess: () => { toast('ok', 'Extrato do Mercado Pago atualizado.'); void qc.invalidateQueries({ queryKey: ['pix-sugestoes'] }) },
    onError: (e: Error) => toast('error', e.message),
  })
  const descartar = useMutation({
    mutationFn: (mp: string) => rpc('pix_direto_sugestao_descartar', { p_mp_payment_id: mp, p_motivo: 'não é de pedido' }),
    onSuccess: () => void qc.invalidateQueries({ queryKey: ['pix-sugestoes'] }),
    onError: (e: Error) => toast('error', e.message),
  })
  if (!admin) return null
  return (
    <section className="space-y-3 border-b px-4 py-3" aria-labelledby="pix-conc">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <h2 id="pix-conc" className="text-base font-black">Pix recebidos para conciliar</h2>
        <Button size="sm" variant="outline" disabled={atualizar.isPending} onClick={() => atualizar.mutate()}><RefreshCw className="h-4 w-4" /> {atualizar.isPending ? 'Atualizando…' : 'Atualizar extrato'}</Button>
      </div>
      <p className="text-xs text-muted-foreground">Pix que caiu direto na conta, sem pedido ligado, com o mesmo valor de um pedido aguardando pagamento. Nada é baixado sozinho: confira e confirme.</p>
      {isLoading && <p className="text-sm text-muted-foreground">Carregando…</p>}
      {error && <p role="alert" className="text-sm text-brand-red">{(error as Error).message}</p>}
      {data && data.length === 0 && <p className="text-sm text-muted-foreground">Nenhuma sugestão agora.</p>}
      <ul className="space-y-2">
        {(data ?? []).map((s) => (
          <li key={s.mp_payment_id} className="rounded-md border p-3 text-sm">
            <div className="flex flex-wrap items-center gap-2">
              <span className="font-black tabular">{formatBRL(s.valor)}</span>
              <span className="text-muted-foreground">recebido em {dt(s.data)}{s.descricao ? ` · ${s.descricao}` : ''}</span>
              {!s.unico && <Badge className="bg-brand-yellow/40 text-ink">{s.candidatos.length} pedidos com o mesmo valor: confira o cliente</Badge>}
              <Button size="sm" variant="ghost" className="ml-auto" disabled={descartar.isPending} onClick={() => descartar.mutate(s.mp_payment_id)}><X className="h-4 w-4" /> Não é de pedido</Button>
            </div>
            <ul className="mt-2 space-y-1">
              {s.candidatos.map((c) => (
                <li key={c.order_id} className="flex flex-wrap items-center gap-2">
                  <Link to={`/kanban?pedido=${c.order_id}`} className="text-link underline">#{c.numero} ({c.referencia})</Link>
                  <span>{c.cliente}</span>
                  {c.chave_enviada_em && <Badge className="bg-brand-green/10 text-brand-green">link enviado {dt(c.chave_enviada_em)}</Badge>}
                  <Button size="sm" className="ml-auto" onClick={() => setAlvo({ s, c })}>Confirmar Pix deste pedido</Button>
                </li>
              ))}
            </ul>
          </li>
        ))}
      </ul>
      <Modal open={!!alvo} onOpenChange={(o) => !o && setAlvo(null)} title={alvo ? `Confirmar o Pix de ${formatBRL(alvo.s.valor)} no pedido #${alvo.c.numero}?` : ''}
        description="O pedido vai para Pago com Pix direto (taxa R$ 0,00), o Pix do extrato fica ligado a ele, os lembretes param e o cliente recebe a confirmação.">
        <div className="mt-2 flex justify-end gap-2">
          <Button variant="outline" onClick={() => setAlvo(null)}>Cancelar</Button>
          <Button disabled={confirmar.isPending} onClick={() => alvo && confirmar.mutate({ orderId: alvo.c.order_id, mpPaymentId: alvo.s.mp_payment_id, referencia: 'conciliação pelo extrato' }, {
            onSuccess: (r) => { toast(r.ok ? 'ok' : 'error', r.ok ? `Pix confirmado no pedido #${alvo.c.numero}.` : 'Este pedido já estava pago. Nada foi alterado.'); setAlvo(null) },
            onError: (e) => toast('error', e.message),
          })}>{confirmar.isPending ? 'Confirmando…' : 'Sim, confirmar'}</Button>
        </div>
      </Modal>
    </section>
  )
}
