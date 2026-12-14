import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { AlertTriangle, Check, Copy, ExternalLink, FileUp, MessageSquare, Plus, Send, Trash2 } from 'lucide-react'
import { useEffect, useMemo, useRef, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import { SkuBadge } from '@/components/SkuBadge'
import { StatusPedido } from './StatusPedido'
import { DadosEnvio, EntregaBadge } from './Entrega'
import { VincularSku } from './VincularSku'
import { ExcluirPedido } from './ExcluirPedido'
import { ArtEtapas } from './ArtEtapas'
import { ArtePreviaCheckout, podeSubirArte } from './ArtePreviaCheckout'
import { PrazoCombinado } from './PrazoCombinado'
import { MetodoPagamentoField, type MetodoEscolhido } from './MetodoPagamentoField'
import { PixDiretoAcoes } from './PixDireto'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Modal, Sheet } from '@/components/ui/sheet'
import { Select } from '@/components/ui/select'
import { Skeleton } from '@/components/ui/skeleton'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { Switch } from '@/components/ui/switch'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import {
  useAddOrderEvent,
  useInvalidateOrders,
  useMoveOrder,
  useOrderEvents,
  useOrderFiles,
  useOrderItems,
  useOrderItemUnits,
  useOrders,
  useOrdersEncerrados,
  pedidoSomenteLeitura,
  useSettings,
  useUpdateOrder,
} from '@/hooks/orders'
import { CHECKOUT_EVENTO_LABEL, resumoConferencia, useCheckoutEventos, useConferir, useConfirmarManual, useCriarLink, useMpStatus } from '@/hooks/payments'
import { invokeFunction } from '@/lib/api'
import { useAuth } from '@/auth/AuthProvider'
import { contactLabel, formatPhone } from '@/lib/format'
import { formatBRL, formatPct, parseMoney } from '@/lib/money'
import { ART_LABELS, blockReason, formatDuration, hoursInStage, ORDER_STAGES, metodoValido, PAYMENT_LABELS, stageInfo, type ArtStatus, type OrderCard, type OrderItem, type OrderStage, type PaymentStatus, type MetodoEntrega, origemPedidoLabel, pedidoComEnvio, pedidoEcommerce } from '@/lib/orders'
import { ProductPicker } from '@/features/catalog/KitsTab'
import { OrcamentosTab } from '@/features/orders/OrcamentosTab'
import { SituacaoOrcamento } from '@/features/orders/SituacaoOrcamento'
import { NotaFiscalAviso } from '@/features/orders/NotaFiscalAviso'
import { PerderPedido } from '@/features/orders/PerderPedido'
import { MOTIVO_PERDA, type MotivoPerda } from '@/lib/orcamentos'
import { DEFAULT_PRICING, previewNetProfit, priceAlerts, unitFloor, type PriceAlert } from '@/lib/pricing'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

const dt = (iso: string | null) => (iso ? new Date(iso).toLocaleString('pt-BR', { dateStyle: 'short', timeStyle: 'short' }) : '—')

function Field({ label, children, hint }: { label: string; children: React.ReactNode; hint?: string }) {
  return (
    <div className="space-y-1.5">
      <Label>{label}</Label>
      {children}
      {hint && <p className="text-xs text-muted-foreground">{hint}</p>}
    </div>
  )
}

function Money({ label, value, strong, negative }: { label: string; value: number; strong?: boolean; negative?: boolean }) {
  return (
    <div className="flex items-baseline justify-between gap-3 py-1.5">
      <dt className="text-sm text-muted-foreground">{label}</dt>
      <dd className={cn('tabular', strong ? 'text-lg font-black' : 'text-sm font-semibold', negative && 'text-brand-red')}>{formatBRL(value)}</dd>
    </div>
  )
}

/** Pede justificativa quando algum limite de preço foi ultrapassado. */
function OverrideModal({ alerts, onCancel, onConfirm }: { alerts: PriceAlert[]; onCancel: () => void; onConfirm: (reason: string) => void }) {
  const [reason, setReason] = useState('')
  return (
    <Modal open onOpenChange={(o) => !o && onCancel()} title="Preço fora dos limites" description="Confirme só se for intencional. A justificativa fica registrada no histórico do pedido.">
      <ul className="mb-3 space-y-2" role="alert">
        {alerts.map((a) => (
          <li key={a.code + a.message} className="flex gap-2 rounded-md border border-brand-red/40 bg-brand-red/5 p-2.5 text-sm">
            <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-brand-red" aria-hidden />
            {a.message}
          </li>
        ))}
      </ul>
      <Label htmlFor="reason">Justificativa (obrigatória)</Label>
      <Textarea id="reason" rows={3} value={reason} onChange={(e) => setReason(e.target.value)} placeholder="Ex.: cliente recorrente, fechou 2.000 unidades" />
      <div className="mt-4 flex justify-end gap-2">
        <Button variant="outline" onClick={onCancel}>Voltar e corrigir</Button>
        <Button variant="destructive" disabled={reason.trim().length < 5} onClick={() => onConfirm(reason.trim())}>
          Confirmar mesmo assim
        </Button>
      </div>
    </Modal>
  )
}

/* ---------- Resumo ---------- */
function SummaryTab({ order }: { order: OrderCard }) {
  const toast = useToast()
  const update = useUpdateOrder()
  const move = useMoveOrder()
  const [notes, setNotes] = useState(order.notes ?? '')
  const [perdeAberto, setPerdeAberto] = useState(false)
  const [title, setTitle] = useState(order.title)
  const info = stageInfo(order.stage)
  const hours = hoursInStage(order)
  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center gap-2">
        <Badge className={cn('px-2 py-1 text-xs', info.chip)}>{info.label}</Badge>
        <span className="text-xs text-muted-foreground">há {formatDuration(hours)} nesta etapa</span>
        <span className="text-xs text-muted-foreground">· criado em {dt(order.created_at)}</span>
      </div>

      <div className="rounded-md border p-3">
        <p className="font-bold">{contactLabel(order.contact)}</p>
        <p className="text-sm text-muted-foreground">{formatPhone(order.contact.wa_id)}</p>
        <p className="mt-1 text-sm">{origemPedidoLabel(order)}</p>
        {!pedidoEcommerce(order) && order.origin_url && (
          <a href={order.origin_url} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 text-xs font-semibold text-link underline">
            Ver anúncio <ExternalLink className="h-3 w-3" />
          </a>
        )}
        {order.conversation && (
          <div className="mt-3">
            <Button asChild variant="outline" size="sm">
              <Link to={`/inbox/${order.conversation.id}`}><MessageSquare className="h-4 w-4" /> Abrir conversa</Link>
            </Button>
          </div>
        )}
      </div>

      <Field label="Etapa">
        <Select
          value={order.stage}
          onChange={(e) => {
            const to = e.target.value as OrderStage
            if (to === 'perdido') return setPerdeAberto(true)
            const reason = blockReason(order, to)
            if (reason) return toast('error', reason)
            move.mutate({ order, to }, { onError: (err) => toast('error', err.message) })
          }}
        >
          {ORDER_STAGES.map((s) => <option key={s.value} value={s.value}>{s.label}</option>)}
        </Select>
        {order.stage === 'perdido' && order.motivo_perda && (
          <p className="mt-1 text-xs text-muted-foreground">
            Motivo: {MOTIVO_PERDA[order.motivo_perda as MotivoPerda] ?? order.motivo_perda}{order.motivo_perda_obs ? ` · ${order.motivo_perda_obs}` : ''}
          </p>
        )}
      </Field>
      <PerderPedido order={perdeAberto ? order : null} onClose={() => setPerdeAberto(false)} />

      <Field label="Título do pedido">
        <Input value={title} onChange={(e) => setTitle(e.target.value)} onBlur={() => title.trim() && title !== order.title && update.mutate({ id: order.id, patch: { title: title.trim() } })} />
      </Field>

      <dl className="rounded-md border px-3 py-1 divide-y">
        <Money label="Total do pedido" value={order.fin.total} strong />
        <Money label="Custo" value={order.fin.cost} />
        <Money label={`Impostos (${order.tax_pct}%)`} value={order.fin.tax} />
        <Money label={`Taxa de pagamento (${order.payment_fee_pct}%)`} value={order.fin.fee} />
        <Money label={`Lucro líquido (${formatPct(order.fin.margin_pct, 1)})`} value={order.fin.net_profit} strong negative={order.fin.net_profit < 0} />
      </dl>

      <Field label="Notas">
        <Textarea rows={4} value={notes} onChange={(e) => setNotes(e.target.value)} onBlur={() => notes !== (order.notes ?? '') && update.mutate({ id: order.id, patch: { notes: notes.trim() || null } })} placeholder="Observações internas do pedido" />
      </Field>

      <label className="flex items-center gap-2 text-sm">
        <Switch checked={order.urgente} onCheckedChange={(v) => update.mutate({ id: order.id, patch: { urgente: v, urgente_em: v ? new Date().toISOString() : null } })} aria-label="Urgente" />
        Cliente com urgência (só põe o pedido na frente da fila; o prazo oficial não muda)
      </label>

      <ExcluirPedido order={order} onDone={() => window.history.back()} />
    </div>
  )
}

/* ---------- Itens ---------- */
const ERRO_PRECISA_CONFIRMAR = 'PRECISA_CONFIRMAR_PRECO'

function ItemsTab({ order }: { order: OrderCard }) {
  const toast = useToast()
  const { profile } = useAuth()
  const dono = profile?.role === 'admin'
  const invalidate = useInvalidateOrders()
  const update = useUpdateOrder()
  const criarLink = useCriarLink()
  const qc = useQueryClient()
  // O pedido é a fonte: copia os itens e o desconto para o orçamento ativo, para o PDF gerado depois refletir o pedido
  const sincronizarOrcamento = async () => {
    const { data, error } = await supabase.rpc('pedido_sincronizar_orcamento', { p_order: order.id })
    if (error) {
      toast('error', `O PDF não foi atualizado: ${error.message}`)
      return
    }
    if (data?.sincronizado) {
      qc.invalidateQueries({ queryKey: ['orcamentos'] })
      qc.invalidateQueries({ queryKey: ['orcamento-situacao', order.id] })
    }
  }
  // Pedido mudou de valor: o link antigo sai do ar e um novo é gerado com o total atual (mp-criar-link, forcar_novo)
  const atualizarLink = () => {
    if (!order.payment_link || order.payment_status === 'aprovado') return
    criarLink.mutate(
      { pedidoId: order.id, novo: true },
      {
        onSuccess: () => toast('ok', 'Link de pagamento atualizado com o novo valor.'),
        onError: (e: Error) => toast('error', `Pedido salvo, mas o link de pagamento não foi atualizado: ${e.message}`),
      },
    )
  }
  const addEvent = useAddOrderEvent()
  const { data: items, isLoading } = useOrderItems(order.id)
  const { data: unidades } = useOrderItemUnits(order.id)
  const { data: settings } = useSettings()
  const rules = settings?.pricing ?? DEFAULT_PRICING
  const [manual, setManual] = useState(false)
  const [draft, setDraft] = useState({ code: '', description: '', qty: '1', cost: '', price: '', total: '', lead: '', origem: '' })
  const [discount, setDiscount] = useState(String(order.discount_pct))
  const [tax, setTax] = useState(String(order.tax_pct))
  const [fee, setFee] = useState(String(order.payment_fee_pct))
  const [pending, setPending] = useState<{ alerts: PriceAlert[]; run: (reason?: string) => Promise<void> } | null>(null)

  const fmt = formatBRL

  /** Roda a ação; se algum limite for ultrapassado, pede justificativa antes. */
  function guarded(next: { items: OrderItem[]; discountPct: number; taxPct: number; feePct: number }, run: (reason?: string) => Promise<void>, onlyIfWorse = true) {
    const net = previewNetProfit(next.items, next.discountPct, next.taxPct, next.feePct)
    const alerts = priceAlerts({ items: next.items, discountPct: next.discountPct, netProfit: net }, rules, fmt)
    if (alerts.length === 0 || !onlyIfWorse) return run()
    setPending({
      alerts,
      run: async (reason) => {
        await run(reason)
        const msg = `Preço fora dos limites. Justificativa: ${reason}. (${alerts.map((a) => a.message).join(' ')})`
        await update.mutateAsync({ id: order.id, patch: { price_override_reason: reason } })
        await addEvent.mutateAsync({ orderId: order.id, kind: 'price', message: msg })
      },
    })
  }

  const sincronizarEAtualizar = async () => {
    await sincronizarOrcamento()
    atualizarLink()
  }

  const saveItem = useMutation({
    mutationFn: async (it: Partial<OrderItem> & { id?: string; confirmar?: boolean; motivo?: string }) => {
      const row = { order_id: order.id, code: it.code || null, fora_catalogo: !!it.fora_catalogo, description: it.description!, qty: it.qty!, unit_cost: it.unit_cost!, unit_price: it.unit_price!, lead_days: it.lead_days ?? null }
      if (!it.id) {
        // item novo já entra com o preço digitado; o banco confere o piso logo depois (piso duro bloqueia; se falhar, a linha é removida)
        const { data: novo, error } = await supabase.from('order_items').insert(row).select('id').single()
        if (error) throw new Error(error.message)
        const { data, error: erroPreco } = await supabase.rpc('definir_preco_item_pedido', { p_item: novo.id, p_preco: it.unit_price!, p_confirmar: !!it.confirmar, p_motivo: it.motivo ?? null, p_apenas_simular: false })
        if (!erroPreco && data?.ok !== false) return
        await supabase.from('order_items').delete().eq('id', novo.id)
        // entre o piso duro e o piso: não é erro, é pedido de justificativa (tratado em addItem)
        if (!erroPreco && data?.requer_confirmacao && data?.faixa === 'entre_pisos') throw new Error(ERRO_PRECISA_CONFIRMAR)
        throw new Error(erroPreco?.message ?? 'Bloqueado: abaixo do piso duro este item daria prejuízo. Use um valor maior.')
      }
      // O preço editado à mão passa por definir_preco_item_pedido: bloqueia abaixo do piso duro, pede confirmação do dono entre o piso duro e o piso e registra o motivo.
      const { unit_price: novoPreco, ...resto } = row
      const { error } = await supabase.from('order_items').update(resto).eq('id', it.id)
      if (error) throw new Error(error.message)
      const atual = (items ?? []).find((x) => x.id === it.id)
      if (atual && Math.abs(novoPreco - atual.unit_price) > 0.0001) {
        const { data, error: erroPreco } = await supabase.rpc('definir_preco_item_pedido', { p_item: it.id, p_preco: novoPreco, p_confirmar: !!it.confirmar, p_motivo: it.motivo ?? null, p_apenas_simular: false })
        if (erroPreco) throw new Error(erroPreco.message)
        if (data && data.ok === false && data.requer_confirmacao) throw new Error('Preço abaixo do piso: confirme e escreva o motivo para salvar.')
      }
    },
    onSuccess: () => void sincronizarEAtualizar(),
    onSettled: () => invalidate(order.id),
    onError: (e: Error) => toast('error', e.message),
  })

  const removeItem = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.from('order_items').delete().eq('id', id)
      if (error) throw new Error(error.message)
    },
    onSuccess: () => void sincronizarEAtualizar(),
    onSettled: () => invalidate(order.id),
    onError: (e: Error) => toast('error', e.message),
  })

  function addItem() {
    const qtd = Math.max(1, Math.floor(Number(draft.qty) || 1))
    const precoUnit = draft.total.trim() ? Math.round((parseMoney(draft.total) / qtd) * 100) / 100 : parseMoney(draft.price)
    const it = { description: draft.description.trim(), qty: qtd, unit_cost: parseMoney(draft.cost), unit_price: precoUnit, lead_days: draft.lead.trim() ? Math.max(0, Math.round(Number(draft.lead) || 0)) : null }
    if (!manual && !draft.code) return toast('error', 'Escolha o produto pela busca do catálogo ou marque "item fora do catálogo".')
    if (!it.description) return toast('error', 'Informe a descrição do item.')
    if (!(it.unit_price > 0)) return toast('error', 'Informe o valor unitário ou o total do item.')
    const next = [...(items ?? []), { ...it, id: 'novo', order_id: order.id, code: manual ? null : draft.code || null }]
    const novoItem = { ...it, code: manual ? '' : draft.code, fora_catalogo: manual }
    const limparRascunho = () => setDraft({ code: '', description: '', qty: '1', cost: '', price: '', total: '', lead: '', origem: '' })
    // Entre o piso duro e o piso: o banco pede confirmação e motivo. O motivo digitado aqui segue para o banco e fica em precos_manuais_log.
    const comJustificativa = (reason: string) => saveItem.mutateAsync({ ...novoItem, confirmar: true, motivo: reason }).then(limparRascunho)
    guarded({ items: next, discountPct: order.discount_pct, taxPct: order.tax_pct, feePct: order.payment_fee_pct }, async (reason) => {
      if (reason) return comJustificativa(reason)
      try {
        await saveItem.mutateAsync(novoItem)
        limparRascunho()
      } catch (e) {
        if ((e as Error).message !== ERRO_PRECISA_CONFIRMAR) throw e
        setPending({
          alerts: [{ code: 'below_floor', message: 'Preço abaixo do piso deste item (acima do piso duro, sem prejuízo). Escreva o motivo para seguir.' }],
          run: async (r) => { await comJustificativa(r!) },
        })
      }
    })
  }

  function saveParams() {
    const d = Math.min(100, Math.max(0, Number(discount) || 0))
    const t = Math.max(0, Number(tax) || 0)
    const f = Math.max(0, Number(fee) || 0)
    guarded({ items: items ?? [], discountPct: d, taxPct: t, feePct: f }, async () => {
      await update.mutateAsync({ id: order.id, patch: { discount_pct: d, tax_pct: t, payment_fee_pct: f } })
      toast('ok', 'Desconto e percentuais salvos.')
      await sincronizarEAtualizar()
    })
  }

  const belowFloor = (it: { unit_cost: number; unit_price: number }) => it.unit_cost > 0 && it.unit_price < unitFloor(it.unit_cost, rules)
  const current = priceAlerts({ items: items ?? [], discountPct: order.discount_pct, netProfit: order.fin.net_profit }, rules, fmt)

  return (
    <div className="space-y-5">
      {current.length > 0 && (
        <ul className="space-y-2" role="alert">
          {current.map((a) => (
            <li key={a.message} className="flex gap-2 rounded-md border border-brand-red/40 bg-brand-red/5 p-2.5 text-sm">
              <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0 text-brand-red" aria-hidden /> {a.message}
            </li>
          ))}
          {order.price_override_reason && <li className="text-xs text-muted-foreground">Justificativa registrada: {order.price_override_reason}</li>}
        </ul>
      )}

      <p className="text-xs text-muted-foreground">
        Regras: piso = custo x {rules.floor_multiplier} · desconto máximo sem consulta {rules.max_discount_pct}% · lucro líquido mínimo {fmt(rules.min_net_profit)}. Altere em Configurações.
      </p>

      {isLoading ? (
        <Skeleton className="h-24 w-full" />
      ) : (
        <ul className="space-y-2">
          {(items ?? []).map((it) => (
            <ItemRow key={it.id} item={it} orderId={order.id} dono={dono} descontoPct={order.discount_pct} deducaoPct={order.tax_pct + order.payment_fee_pct} unidades={unidades?.[it.id]} below={belowFloor(it)} floor={unitFloor(it.unit_cost, rules)} onRemove={() => removeItem.mutate(it.id)}
              onSave={(patch) => {
                // confirmação do dono entre o piso duro e o piso já tem motivo e registro próprios (definir_preco_item_pedido)
                if (patch.confirmar) return void saveItem.mutate({ ...it, ...patch })
                const nextItems = (items ?? []).map((x) => (x.id === it.id ? { ...x, ...patch } : x))
                guarded({ items: nextItems, discountPct: order.discount_pct, taxPct: order.tax_pct, feePct: order.payment_fee_pct }, async () => { await saveItem.mutateAsync({ ...it, ...patch }) })
              }}
            />
          ))}
          {(items ?? []).length === 0 && <li className="rounded-md border border-dashed p-4 text-center text-sm text-muted-foreground">Nenhum item ainda. Adicione o primeiro abaixo.</li>}
        </ul>
      )}

      <fieldset className="space-y-2 rounded-md border bg-secondary/40 p-3">
        <legend className="px-1 text-xs font-bold uppercase tracking-wide">Adicionar item</legend>
        <ProductPicker onPick={async (p) => {
          // o preço vem de calcular_preco (planilha oficial e trava de lucro); o custo vem do catálogo; a linha é UMA opção fechada de quantidade
          const { data, error } = await supabase.rpc('calcular_preco', { p_sku: p.sku, p_quantidade: 1, p_contexto: {} })
          const r = data as { ok: boolean; preco_total?: number; regra?: string; confianca?: string; erro?: string } | null
          if (r?.erro === 'item_nao_vendavel') return toast('error', 'Este item não está disponível para venda.')
          // sem preço automático não há bloqueio: SKU e custo ficam, e o operador digita o valor unitário ou o total
          const ok = !error && !!r?.ok
          if (!ok) toast('error', 'Preço automático indisponível. Digite o valor unitário ou o total do item.')
          setDraft({
            code: p.sku ?? '',
            description: `${p.category ?? ''} ${p.description} ${p.colors ?? ''} ${p.size && !/^0\s*x\s*0$/i.test(p.size) ? p.size : ''} (${p.qty ?? 1} un)`.replace(/\s+/g, ' ').trim(),
            qty: '1', cost: String(p.cost), price: ok && r?.preco_total != null ? String(r.preco_total) : '', total: '', lead: p.lead_days === null ? '' : String(p.lead_days),
            origem: ok ? `Preço de calcular_preco (${r?.regra}, confiança ${r?.confianca}).` : 'Preço manual: a busca automática não calculou este item.',
          })
        }} />
        <div className="grid grid-cols-2 gap-2 sm:grid-cols-6">
          <label className="col-span-2 flex items-center gap-2 text-sm sm:col-span-6"><input type="checkbox" checked={manual} onChange={(e) => setManual(e.target.checked)} /> Item fora do catálogo (manual, sem SKU)</label>
          <div className="col-span-2 flex items-center gap-2 sm:col-span-6"><span className="text-xs font-medium text-muted-foreground">SKU escolhido:</span><SkuBadge sku={draft.code || null} />{draft.origem && <span className="text-xs text-muted-foreground">{draft.origem}</span>}</div>
          <Input aria-label="Descrição" placeholder="Descrição do produto" className="col-span-2 sm:col-span-4" value={draft.description} onChange={(e) => setDraft({ ...draft, description: e.target.value })} />
          <Input aria-label="Quantidade de pacotes" type="number" min="1" inputMode="numeric" placeholder="Pacotes / Qtd" title="Quantidade de pacotes iguais a esta opção (normalmente 1)" value={draft.qty} onChange={(e) => setDraft({ ...draft, qty: e.target.value })} />
          <Input aria-label="Prazo do fornecedor em dias úteis" type="number" min="0" inputMode="numeric" placeholder="Prazo (d.u.)" value={draft.lead} onChange={(e) => setDraft({ ...draft, lead: e.target.value })} />
          <Input aria-label="Custo unitário" inputMode="decimal" placeholder="Custo un. (R$)" className="sm:col-span-2" value={draft.cost} onChange={(e) => setDraft({ ...draft, cost: e.target.value })} />
          <Input aria-label="Preço unitário" inputMode="decimal" placeholder="Preço un. (R$)" className="sm:col-span-2" value={draft.price} onChange={(e) => setDraft({ ...draft, price: e.target.value })} />
          <Input aria-label="Total do item" inputMode="decimal" placeholder="Total do item (R$), opcional" title="Se preenchido, vale no lugar do unitário (total ÷ quantidade)" className="sm:col-span-2" value={draft.total} onChange={(e) => setDraft({ ...draft, total: e.target.value })} />
          <Button className="col-span-2 sm:col-span-2" onClick={addItem} disabled={saveItem.isPending || (!manual && !draft.code)}><Plus className="h-4 w-4" /> Adicionar</Button>
        </div>
        {(() => {
          // margem do rascunho antes de gravar (o banco ainda confere o piso ao salvar)
          const q = Math.max(1, Number(draft.qty) || 1)
          const venda = draft.total ? parseMoney(draft.total) : parseMoney(draft.price) * q
          const custo = parseMoney(draft.cost) * q
          if (!(venda > 0)) return null
          const lucro = venda - custo
          return (
            <p className={cn('text-xs tabular', lucro < 0 ? 'font-bold text-brand-red' : 'text-muted-foreground')}>
              Item: venda {fmt(venda)} · custo {fmt(custo)} · lucro bruto {fmt(lucro)} ({Math.round((lucro / venda) * 100)}%)
            </p>
          )
        })()}
      </fieldset>

      <fieldset className="space-y-2 rounded-md border p-3">
        <legend className="px-1 text-xs font-bold uppercase tracking-wide">Desconto, impostos e taxa</legend>
        <div className="grid grid-cols-3 gap-2">
          <Field label="Desconto (%)"><Input type="number" step="0.5" min="0" max="100" inputMode="decimal" value={discount} onChange={(e) => setDiscount(e.target.value)} /></Field>
          <Field label="Impostos (%)"><Input type="number" step="0.1" min="0" inputMode="decimal" value={tax} onChange={(e) => setTax(e.target.value)} /></Field>
          <Field label="Taxa pgto (%)"><Input type="number" step="0.1" min="0" inputMode="decimal" value={fee} onChange={(e) => setFee(e.target.value)} /></Field>
        </div>
        <Button variant="outline" size="sm" onClick={saveParams}>Salvar percentuais</Button>
      </fieldset>

      <dl className="rounded-md border px-3 py-1 divide-y">
        {order.lead_days != null && <div className="flex justify-between py-2 text-sm"><dt className="text-muted-foreground">Prazo do fornecedor</dt><dd className="font-semibold tabular">{order.lead_days} dia(s)</dd></div>}
        <Money label="Subtotal" value={order.fin.gross} />
        <Money label="Total com desconto" value={order.fin.total} strong />
        <Money label="Custo total" value={order.fin.cost} />
        <Money label={`Impostos estimados (${order.tax_pct}%)`} value={order.fin.tax} />
        <Money label={`Taxa de pagamento (${order.payment_fee_pct}%)`} value={order.fin.fee} />
        <Money label={`Lucro líquido (${formatPct(order.fin.margin_pct, 1)})`} value={order.fin.net_profit} strong negative={order.fin.net_profit < 0} />
      </dl>

      {pending && (
        <OverrideModal
          alerts={pending.alerts}
          onCancel={() => setPending(null)}
          onConfirm={async (reason) => {
            const p = pending
            setPending(null)
            await p.run(reason)
          }}
        />
      )}
    </div>
  )
}

type SimulacaoPreco = { ok: boolean; faixa: 'ok' | 'entre_pisos' | 'abaixo_piso_duro'; lucro_liquido: number; piso: number; piso_duro: number; total_linha: number; requer_confirmacao: boolean }

function ItemRow({ item, orderId, dono, descontoPct, deducaoPct, unidades, below, floor, onSave, onRemove }: { item: OrderItem; orderId: string; dono: boolean; descontoPct: number; deducaoPct: number; unidades?: number; below: boolean; floor: number; onSave: (p: Partial<OrderItem> & { confirmar?: boolean; motivo?: string }) => void; onRemove: () => void }) {
  const [v, setV] = useState({ description: item.description, qty: String(item.qty), cost: String(item.unit_cost), price: String(item.unit_price) })
  const [confirma, setConfirma] = useState(false)
  const [motivo, setMotivo] = useState('')
  const preco = parseMoney(v.price)
  // Lote Extra 2: margem e lucro recalculados na hora enquanto o dono digita custo e venda (o banco confere ao salvar)
  const qtdViva = Math.max(1, Math.floor(Number(v.qty) || 1))
  const totalVivo = preco * qtdViva
  const lucroVivo = totalVivo * (1 - descontoPct / 100) * (1 - deducaoPct / 100) - parseMoney(v.cost) * qtdViva
  const margemViva = totalVivo > 0 ? (lucroVivo / totalVivo) * 100 : 0
  const mudouPreco = Math.abs(preco - item.unit_price) > 0.0001
  const dirty = v.description !== item.description || Number(v.qty) !== item.qty || parseMoney(v.cost) !== item.unit_cost || mudouPreco
  // lucro líquido e faixa do preço digitado, calculados pelo banco (piso duro bloqueia; entre o piso duro e o piso pede confirmação do dono)
  const simulacao = useQuery({
    queryKey: ['preco-item', item.id, preco],
    enabled: mudouPreco && preco > 0,
    staleTime: 30_000,
    queryFn: async () => {
      const { data, error } = await supabase.rpc('definir_preco_item_pedido', { p_item: item.id, p_preco: preco, p_confirmar: false, p_motivo: null, p_apenas_simular: true })
      if (error) throw new Error(error.message)
      return data as SimulacaoPreco
    },
  })
  const sim = mudouPreco ? simulacao.data : undefined
  const bloqueado = sim?.faixa === 'abaixo_piso_duro'
  const precisaConfirmar = sim?.faixa === 'entre_pisos'
  const podeSalvar = !bloqueado && (!precisaConfirmar || (confirma && motivo.trim().length >= 3))
  return (
    <li className={cn('rounded-md border p-2.5', (below || bloqueado) && 'border-brand-red')}>
      <div className="mb-2 flex flex-wrap items-center gap-2">{item.fora_catalogo ? <span className="text-xs font-bold text-muted-foreground">Item manual (fora do catálogo)</span> : <SkuBadge sku={item.code} />}{!item.code && !item.fora_catalogo && <span className="text-xs text-brand-red">Informe o SKU antes de mandar para Produção.</span>}{dono && (item.fora_catalogo || !item.code) && <span className="ml-auto"><VincularSku itemId={item.id} orderId={orderId} precoAtual={item.unit_price} /></span>}</div>
      <div className="grid grid-cols-6 gap-2">
        <label className="col-span-4 space-y-1 text-xs font-medium text-muted-foreground">
          Descrição
          <Input className="text-foreground" value={v.description} onChange={(e) => setV({ ...v, description: e.target.value })} />
        </label>
        <label className="col-span-2 space-y-1 text-xs font-medium text-muted-foreground">
          Pacotes / Qtd{unidades && unidades !== item.qty ? <span className="ml-1 font-bold text-foreground">= {unidades.toLocaleString('pt-BR')} un.</span> : null}
          <Input type="number" min="1" className="text-foreground" value={v.qty} onChange={(e) => setV({ ...v, qty: e.target.value })} />
        </label>
        <label className="col-span-3 space-y-1 text-xs font-medium text-muted-foreground">
          Custo unitário (R$)
          <Input inputMode="decimal" className="text-foreground" disabled={!dono} title={dono ? undefined : 'Só o dono edita custo e preço'} value={v.cost} onChange={(e) => setV({ ...v, cost: e.target.value })} />
        </label>
        <label className="col-span-3 space-y-1 text-xs font-medium text-muted-foreground">
          Preço unitário (R$)
          <Input inputMode="decimal" disabled={!dono} title={dono ? undefined : 'Só o dono edita custo e preço'} className={cn('text-foreground', (below || bloqueado) && 'border-brand-red')} value={v.price} onChange={(e) => { setV({ ...v, price: e.target.value }); setConfirma(false) }} />
        </label>
      </div>
      {dono && (
        <p className={cn('mt-1.5 text-xs tabular', lucroVivo < 0 ? 'font-bold text-brand-red' : 'text-muted-foreground')} data-margem-viva aria-live="polite">
          Ao vivo: linha {formatBRL(totalVivo)} · lucro líquido {formatBRL(lucroVivo)} · margem {formatPct(margemViva)}
        </p>
      )}
      {mudouPreco && (
        <div className="mt-2 space-y-1.5 rounded-md bg-secondary p-2 text-xs" aria-live="polite">
          {simulacao.isFetching && <p className="text-muted-foreground">Calculando o lucro líquido...</p>}
          {sim && (
            <p className={cn('tabular', sim.lucro_liquido < 0 ? 'font-bold text-brand-red' : 'text-muted-foreground')}>
              Lucro líquido neste preço: <strong>{formatBRL(sim.lucro_liquido)}</strong> · piso {formatBRL(sim.piso)} · piso duro {formatBRL(sim.piso_duro)} (por unidade)
            </p>
          )}
          {bloqueado && <p className="font-bold text-brand-red">Bloqueado: abaixo do piso duro este item daria prejuízo. Ninguém aprova esse preço.</p>}
          {precisaConfirmar && (
            <div className="space-y-1.5">
              <p className="font-bold text-brand-red">Abaixo do piso, acima do piso duro. Só o dono confirma, e fica registrado.</p>
              <Input aria-label="Motivo da exceção de preço" placeholder="Motivo (obrigatório)" value={motivo} onChange={(e) => setMotivo(e.target.value)} />
              <label className="flex items-center gap-2"><input type="checkbox" checked={confirma} onChange={(e) => setConfirma(e.target.checked)} /> Confirmo este preço abaixo do piso</label>
            </div>
          )}
        </div>
      )}
      <div className="mt-2 flex items-center justify-between gap-2 text-xs">
        <span className={cn('tabular', below ? 'font-bold text-brand-red' : 'text-muted-foreground')}>
          {below ? `Abaixo do piso de ${formatBRL(floor)}. ` : `Piso ${formatBRL(floor)}. `}
          Linha: {formatBRL(item.qty * item.unit_price)}{item.lead_days != null ? ` · prazo ${item.lead_days} d` : ''}
        </span>
        <span className="flex gap-1">
          {dirty && (
            <Button size="sm" disabled={!podeSalvar} onClick={() => onSave({ description: v.description.trim(), qty: Math.max(1, Math.floor(Number(v.qty) || 1)), unit_cost: parseMoney(v.cost), unit_price: preco, confirmar: confirma, motivo: motivo.trim() })}>
              <Check className="h-4 w-4" /> Salvar
            </Button>
          )}
          <Button size="sm" variant="ghost" onClick={onRemove} aria-label="Remover item"><Trash2 className="h-4 w-4" /></Button>
        </span>
      </div>
    </li>
  )
}

/* ---------- Pagamento ---------- */
function PaymentTab({ order }: { order: OrderCard }) {
  const toast = useToast()
  const update = useUpdateOrder()
  const [link, setLink] = useState(order.payment_link ?? '')
  const [method, setMethod] = useState(order.payment_method ?? '')
  const [confirm, setConfirm] = useState(false)
  const [manualMetodo, setManualMetodo] = useState<MetodoEscolhido>({ metodo: metodoValido(order.payment_method) ? order.payment_method : '', parcelas: order.parcelas ?? 1 })
  const [horas, setHoras] = useState('48')
  const [estorno, setEstorno] = useState<string | null>(null)
  const { profile } = useAuth()
  const qcPag = useQueryClient()
  const estornar = useMutation({
    mutationFn: async (motivo: string) => {
      const { error } = await supabase.rpc('pedido_marcar_estornado', { p_order: order.id, p_motivo: motivo })
      if (error) throw new Error(error.message)
    },
    onSuccess: () => {
      setEstorno(null)
      qcPag.invalidateQueries({ queryKey: ['orders'] })
      qcPag.invalidateQueries({ queryKey: ['financeiro'] })
      toast('ok', 'Estorno registrado: o pedido saiu do Kanban ativo e receita, taxa e custo a pagar foram zerados.')
    },
    onError: (e: Error) => toast('error', e.message),
  })
  const podeEstornar = profile?.role === 'admin' && order.payment_status !== 'estornado' && (order.payment_status === 'aprovado' || order.payment_manual || !!order.paid_at)
  const criar = useCriarLink()
  const confirmar = useConfirmarManual()
  const conferir = useConferir()
  const { data: mp } = useMpStatus()
  const { data: checkoutEventos } = useCheckoutEventos(order.id)
  const gerar = (novo: boolean) =>
    criar.mutate(
      { pedidoId: order.id, novo, horas: Number(horas) !== 48 ? Number(horas) : undefined },
      {
        onSuccess: (r) => {
          setLink(r.link)
          if (r.aviso) toast('error', r.aviso)
          else toast('ok', r.reutilizado ? 'Este pedido já tinha um link válido com o mesmo valor, então foi mantido. Para mudar a validade, use "Gerar novo link".' : 'Link do Mercado Pago gerado.')
        },
        onError: (e) => toast('error', e.message),
      },
    )

  const send = useMutation({
    mutationFn: () => invokeFunction('whatsapp-send', { conversation_id: order.conversation_id, text: `Segue o link para pagamento do seu pedido (${formatBRL(order.fin.total)}): ${link}` }),
    onSuccess: () => toast('ok', 'Link enviado ao cliente pelo WhatsApp.'),
    onError: (e: Error) => toast('error', e.message),
  })

  const tone: Record<PaymentStatus, string> = {
    pendente: 'bg-brand-yellow/30 text-ink',
    aprovado: 'bg-brand-green/10 text-brand-green',
    recusado: 'bg-brand-red/10 text-brand-red',
    expirado: 'bg-ink/10 text-ink',
    estornado: 'bg-brand-magenta/10 text-ink',
  }

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap items-center gap-3 rounded-md border p-3">
        <Badge className={cn('px-2 py-1 text-xs', tone[order.payment_status])}>{PAYMENT_LABELS[order.payment_status]}</Badge>
        <span className="text-lg font-black tabular">{formatBRL(order.fin.total)}</span>
        {order.payment_manual && <Badge className="bg-ink/10 text-ink">Confirmado manualmente</Badge>}
        {order.estornado_em && <span className="text-xs text-muted-foreground">Estornado em {dt(order.estornado_em)}{order.estornado_motivo ? `: ${order.estornado_motivo}` : ''}</span>}
        {podeEstornar && (
          <Button size="sm" variant="outline" className="ml-auto text-brand-red" onClick={() => setEstorno('')}>Marcar como estornado</Button>
        )}
      </div>
      <Modal open={estorno !== null} onOpenChange={(o) => !o && setEstorno(null)} title="Marcar pagamento como estornado"
        description="O pedido sai do Kanban ativo (vai para Perdido), a receita e a taxa são estornadas no Financeiro, o custo ao fornecedor deixa de ser conta a pagar e os lembretes param. Faça o reembolso no Mercado Pago antes, se ainda não fez.">
        <Field label="Motivo do estorno">
          <Input value={estorno ?? ''} onChange={(e) => setEstorno(e.target.value)} placeholder="Ex.: cliente desistiu e foi reembolsado" />
        </Field>
        <div className="mt-4 flex justify-end gap-2">
          <Button variant="outline" onClick={() => setEstorno(null)}>Cancelar</Button>
          <Button disabled={(estorno ?? '').trim().length < 5 || estornar.isPending} onClick={() => estornar.mutate((estorno ?? '').trim())}>
            {estornar.isPending ? 'Registrando…' : 'Confirmar estorno'}
          </Button>
        </div>
      </Modal>

      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Status do pagamento" hint="O Mercado Pago atualiza este campo sozinho quando o cliente paga.">
          <Select
            value={order.payment_status}
            onChange={(e) => {
              const s = e.target.value as PaymentStatus
              if (s === 'aprovado') return setConfirm(true)
              if (s === 'estornado') return podeEstornar ? setEstorno('') : toast('error', 'Só o dono marca estorno, e só em pedido com pagamento confirmado.')
              update.mutate({ id: order.id, patch: { payment_status: s } })
            }}
          >
            {(Object.keys(PAYMENT_LABELS) as PaymentStatus[]).map((s) => <option key={s} value={s}>{PAYMENT_LABELS[s]}</option>)}
          </Select>
        </Field>
        <Field label="Método" hint="Escolha explícita: a taxa é calculada só do método escolhido. Pagamentos do Mercado Pago gravam a taxa real.">
          <MetodoPagamentoField label="Método de pagamento" value={{ metodo: metodoValido(method) ? method : '', parcelas: order.parcelas ?? 1 }}
            onChange={(m) => { setMethod(m.metodo); update.mutate({ id: order.id, patch: { payment_method: m.metodo || null, parcelas: m.metodo === 'cartao_credito' ? m.parcelas : null } }) }} />
          {!metodoValido(method) && order.payment_status !== 'aprovado' && <p className="mt-1 text-xs text-muted-foreground">Sem método escolhido: o lucro usa a pior taxa possível ({formatPct(order.payment_fee_pct)}).</p>}
          {order.taxa_fonte === 'mercado_pago' && <p className="mt-1 text-xs font-bold text-brand-green">Taxa real do Mercado Pago: {formatBRL(order.taxa_pagamento_real_valor ?? 0)} ({formatPct(order.payment_fee_pct)}). Líquido recebido: {formatBRL(order.liquido_recebido ?? 0)}.</p>}
        </Field>
        <Field label="ID do pagamento"><Input value={order.payment_external_id ?? ''} readOnly placeholder="Preenchido pelo Mercado Pago" /></Field>
        <Field label="Confirmado em"><Input value={dt(order.payment_confirmed_at)} readOnly /></Field>
      </div>

      {order.payment_status !== 'aprovado' && !order.excluido_em && (
        <fieldset className="space-y-2 rounded-md border p-3">
          <legend className="px-1 text-xs font-bold uppercase tracking-wide">Pix pelo link do pedido</legend>
          <p className="text-xs text-muted-foreground">Envie o link de pagamento do pedido: o cliente gera o Pix Copia e Cola oficial e a baixa é automática. Nunca envie chave Pix solta (os bancos mostram alerta de golpe). Se o Pix já caiu direto na conta, confirme aqui (taxa R$ 0,00).</p>
          <div className="flex flex-wrap gap-2"><PixDiretoAcoes order={order} total={order.fin.total} /></div>
        </fieldset>
      )}
      {order.payment_method === 'pix_direto' && <p className="text-xs font-bold text-brand-green">Pago por Pix direto na chave: sem taxa de gateway.</p>}

      <fieldset className="space-y-3 rounded-md border p-3">
        <legend className="px-1 text-xs font-bold uppercase tracking-wide">Mercado Pago</legend>
        {mp?.modo === 'teste' && <p className="rounded-sm bg-brand-yellow/40 px-2 py-1 text-xs font-bold">MODO TESTE: nenhum pedido real é alterado.</p>}
        {mp && !mp.pronto && <p className="text-xs text-brand-red" role="alert">Mercado Pago ainda não configurado no servidor. Faltam: {mp.faltando.join(', ')}.</p>}
        <div className="flex flex-wrap items-end gap-2">
          <Field label="Validade (horas)"><Input type="number" min="0.1" max="168" step="any" className="w-28" value={horas} onChange={(e) => setHoras(e.target.value)} /></Field>
          <Button onClick={() => gerar(false)} disabled={criar.isPending || order.payment_status === 'aprovado' || !mp?.pronto}>
            {criar.isPending ? 'Gerando…' : order.payment_link ? 'Pegar link atual' : 'Gerar link de pagamento'}
          </Button>
          {order.payment_link && <Button variant="outline" onClick={() => gerar(true)} disabled={criar.isPending || order.payment_status === 'aprovado' || !mp?.pronto}>Gerar novo link</Button>}
        </div>
        <Button variant="outline" size="sm" disabled={conferir.isPending || !mp?.pronto || order.payment_status === 'aprovado'} onClick={() => conferir.mutate(order.id, { onSuccess: (r) => toast('ok', resumoConferencia(r)), onError: (e) => toast('error', e.message) })}>
          {conferir.isPending ? 'Conferindo…' : 'Conferir pagamento agora'}
        </Button>
        <label className="flex items-center gap-2 text-sm">
          <Switch checked={order.teste} onCheckedChange={(v) => update.mutate({ id: order.id, patch: { teste: v } })} aria-label="Pedido de teste" />
          Pedido de teste (só ele muda de etapa em modo teste)
        </label>
      </fieldset>

      {checkoutEventos && checkoutEventos.length > 0 && (
        <fieldset className="space-y-2 rounded-md border p-3">
          <legend className="px-1 text-xs font-bold uppercase tracking-wide">Atividade do cliente no checkout</legend>
          <ul className="space-y-1.5 text-sm">
            {checkoutEventos.map((e) => {
              const d = e.detalhe ?? {}
              const extra = e.tipo === 'arte_definida' ? ` (${({ pronta: 'arte pronta', conferencia: 'conferir o arquivo', criacao: 'criar a arte' } as Record<string, string>)[String(d.arte)] ?? String(d.arte ?? '')})`
                : e.tipo.startsWith('cartao_') && d.parcelas ? ` (${String(d.parcelas)}x)` : e.tipo === 'cartao_recusado' && d.detalhe ? ` (${String(d.detalhe)})` : ''
              const ruim = e.tipo === 'cartao_recusado' || e.tipo === 'erro_tecnico'
              return (
                <li key={e.id} className="flex items-baseline justify-between gap-3">
                  <span className={cn(ruim && 'font-bold text-brand-red', e.tipo === 'cartao_aprovado' && 'font-bold text-brand-green')}>{CHECKOUT_EVENTO_LABEL[e.tipo] ?? e.tipo}{extra}</span>
                  <span className="shrink-0 text-xs text-muted-foreground tabular">{dt(e.criado_em)}</span>
                </li>
              )
            })}
          </ul>
        </fieldset>
      )}

      <Field label="Link de pagamento">
        <div className="flex gap-2">
          <Input value={link} onChange={(e) => setLink(e.target.value)} onBlur={() => link !== (order.payment_link ?? '') && update.mutate({ id: order.id, patch: { payment_link: link.trim() || null } })} placeholder="https://..." />
          <Button variant="outline" size="icon" aria-label="Copiar link" disabled={!link} onClick={async () => { await navigator.clipboard.writeText(link); toast('ok', 'Link copiado.') }}><Copy className="h-4 w-4" /></Button>
        </div>
      </Field>
      <Button variant="outline" disabled={!link || !order.conversation_id || send.isPending} onClick={() => send.mutate()}>
        <Send className="h-4 w-4" /> {send.isPending ? 'Enviando…' : 'Reenviar link ao cliente'}
      </Button>

      <Modal open={confirm} onOpenChange={setConfirm} title="Confirmar pagamento manualmente?" description="Use só se você já recebeu o valor. Escolha como o cliente pagou. Fica registrado no histórico.">
        <div className="mb-4"><MetodoPagamentoField value={manualMetodo} onChange={setManualMetodo} /></div>
        <div className="flex justify-end gap-2">
          <Button variant="outline" onClick={() => setConfirm(false)}>Cancelar</Button>
          <Button disabled={!manualMetodo.metodo || confirmar.isPending} onClick={() => { confirmar.mutate({ orderId: order.id, metodo: manualMetodo.metodo, parcelas: manualMetodo.parcelas }, { onError: (e) => toast('error', e.message) }); setConfirm(false) }}>Sim, já recebi</Button>
        </div>
      </Modal>
    </div>
  )
}

/* ---------- Arte e prova ---------- */
const CHECKLIST = [
  ['alta_resolucao', 'Arquivo em alta resolução (300 dpi)'],
  ['medidas', 'Medidas e sangria conferidas'],
  ['cores', 'Cores e modo CMYK conferidos'],
  ['textos', 'Textos revisados e aprovados pelo cliente'],
  ['acabamento', 'Quantidade, papel e acabamento conferidos'],
] as const

function ArtTab({ order }: { order: OrderCard }) {
  const toast = useToast()
  const update = useUpdateOrder()
  const invalidate = useInvalidateOrders()
  const { data: files } = useOrderFiles(order.id)
  const input = useRef<HTMLInputElement>(null)
  const [kind, setKind] = useState<'arte' | 'prova'>('arte')

  const upload = useMutation({
    mutationFn: async (file: File) => {
      const safe = file.name.replace(/[^\w.-]+/g, '_')
      const path = `${order.id}/${Date.now()}-${safe}`
      const { error: upErr } = await supabase.storage.from('order-files').upload(path, file, { contentType: file.type || undefined })
      if (upErr) throw new Error(upErr.message)
      const version = (files ?? []).filter((f) => f.kind === kind).length + 1
      const { error } = await supabase.from('order_files').insert({ order_id: order.id, kind, version, path, filename: file.name, status: kind === 'prova' ? 'enviada' : null })
      if (error) throw new Error(error.message)
    },
    onSuccess: () => toast('ok', 'Arquivo enviado.'),
    onError: (e: Error) => toast('error', e.message),
    onSettled: () => invalidate(order.id),
  })

  async function openFile(path: string) {
    const { data, error } = await supabase.storage.from('order-files').createSignedUrl(path, 300)
    if (error || !data) return toast('error', 'Não foi possível abrir o arquivo.')
    window.open(data.signedUrl, '_blank', 'noopener')
  }

  const setFileStatus = useMutation({
    mutationFn: async ({ id, status }: { id: string; status: 'enviada' | 'aprovada' | 'ajuste' }) => {
      const { error } = await supabase.from('order_files').update({ status }).eq('id', id)
      if (error) throw new Error(error.message)
    },
    onSettled: () => invalidate(order.id),
  })

  const checked = order.art_checklist ?? {}
  const allChecked = CHECKLIST.every(([k]) => checked[k])
  const ready = allChecked && order.art_status === 'aprovada'

  return (
    <div className="space-y-5">
      <ArtePreviaCheckout order={order} />
      <ArtEtapas order={order} />
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Quem faz a arte">
          <Select value={order.art_mode ?? ''} onChange={(e) => update.mutate({ id: order.id, patch: { art_mode: (e.target.value || null) as OrderCard['art_mode'] } })}>
            <option value="">Não definido</option>
            <option value="cliente">Cliente envia a arte</option>
            <option value="criamos">Nós criamos a arte</option>
          </Select>
        </Field>
        <Field label="Status da arte">
          <Select value={order.art_status} onChange={(e) => update.mutate({ id: order.id, patch: { art_status: e.target.value as ArtStatus } })}>
            {(Object.keys(ART_LABELS) as ArtStatus[]).map((s) => <option key={s} value={s}>{ART_LABELS[s]}</option>)}
          </Select>
        </Field>
      </div>

      <div className="rounded-md border p-3">
        <div className="flex flex-wrap items-center justify-between gap-2">
          <div>
            <p className="text-sm font-bold">Aprovação do cliente</p>
            <p className="text-xs text-muted-foreground">{order.art_approved_at ? `Aprovada em ${dt(order.art_approved_at)}` : 'Ainda não aprovada'}</p>
          </div>
          <Button size="sm" disabled={order.art_status === 'aprovada'} onClick={() => update.mutate({ id: order.id, patch: { art_status: 'aprovada' } }, { onSuccess: () => toast('ok', 'Aprovação registrada.') })}>
            <Check className="h-4 w-4" /> Registrar aprovação
          </Button>
        </div>
      </div>

      <section>
        <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
          <h3 className="text-sm font-bold">Arquivos e versões da prova</h3>
          <div className="flex items-center gap-2">
            <Select aria-label="Tipo de arquivo" className="w-32" value={kind} onChange={(e) => setKind(e.target.value as 'arte' | 'prova')}>
              <option value="arte">Arte</option>
              <option value="prova">Prova</option>
            </Select>
            <input ref={input} type="file" className="sr-only" aria-label="Escolher arquivo" onChange={(e) => { const f = e.target.files?.[0]; if (f) upload.mutate(f); e.target.value = '' }} />
            <Button size="sm" variant="outline" onClick={() => input.current?.click()} disabled={upload.isPending}><FileUp className="h-4 w-4" /> {upload.isPending ? 'Enviando…' : 'Enviar'}</Button>
          </div>
        </div>
        <ul className="space-y-2">
          {(files ?? []).map((f) => (
            <li key={f.id} className="flex flex-wrap items-center justify-between gap-2 rounded-md border p-2.5 text-sm">
              <button onClick={() => openFile(f.path)} className="min-w-0 truncate text-left font-semibold text-link underline">
                {f.kind === 'prova' ? `Prova v${f.version}` : `Arte v${f.version}`} · {f.filename}
              </button>
              <span className="flex items-center gap-2">
                <span className="text-xs text-muted-foreground">{dt(f.created_at)}</span>
                {f.kind === 'prova' && (
                  <Select aria-label="Status da prova" className="h-9 w-40 md:h-8" value={f.status ?? 'enviada'} onChange={(e) => setFileStatus.mutate({ id: f.id, status: e.target.value as 'enviada' | 'aprovada' | 'ajuste' })}>
                    <option value="enviada">Enviada ao cliente</option>
                    <option value="aprovada">Aprovada</option>
                    <option value="ajuste">Ajuste solicitado</option>
                  </Select>
                )}
              </span>
            </li>
          ))}
          {(files ?? []).length === 0 && <li className="rounded-md border border-dashed p-4 text-center text-sm text-muted-foreground">Nenhum arquivo enviado ainda.</li>}
        </ul>
      </section>

      <fieldset className="rounded-md border p-3">
        <legend className="px-1 text-xs font-bold uppercase tracking-wide">Conferência antes de enviar ao fornecedor</legend>
        <ul className="space-y-1">
          {CHECKLIST.map(([k, label]) => (
            <li key={k}>
              <label className="flex min-h-11 cursor-pointer items-center gap-2 text-sm md:min-h-8">
                <input type="checkbox" className="h-5 w-5 accent-[var(--brand-blue)] md:h-4 md:w-4" checked={!!checked[k]} onChange={(e) => update.mutate({ id: order.id, patch: { art_checklist: { ...checked, [k]: e.target.checked } } })} />
                {label}
              </label>
            </li>
          ))}
        </ul>
        <p className={cn('mt-2 text-sm font-semibold', ready ? 'text-brand-green' : 'text-muted-foreground')}>
          {ready ? 'Tudo conferido. Pode enviar ao fornecedor.' : 'Complete a conferência e a aprovação da arte para liberar o envio ao fornecedor.'}
        </p>
      </fieldset>
    </div>
  )
}

/* ---------- Entrega ---------- */
function DeliveryTab({ order }: { order: OrderCard }) {
  const toast = useToast()
  const qc = useQueryClient()
  const update = useUpdateOrder()
  const [f, setF] = useState({
    supplier: order.supplier_order_no ?? '',
    method: order.delivery_method ?? 'retirada',
    service: order.delivery_service ?? '',
    address: order.delivery_address ?? '',
    tracking: order.delivery_tracking ?? '',
  })
  const envio = f.method !== 'retirada'
  const salvar = useMutation({
    mutationFn: async () => {
      // Lote Extra 2: a entrega é gravada pelo banco (pedido_definir_entrega), que sincroniza a etapa Pronto p/ Envio
      // e registra no histórico. O frete NUNCA é digitado aqui: ele é um item do pedido e já está no total.
      const { data, error } = await supabase.rpc('pedido_definir_entrega', {
        p_order: order.id,
        p_metodo: f.method,
        p_servico: envio ? f.service.trim() : '',
        p_endereco: envio ? f.address.trim() : null,
        p_rastreio: f.tracking.trim(),
      })
      if (error) throw new Error(error.message)
      const r = data as { ok?: boolean; mensagem?: string }
      if (r?.ok === false) throw new Error(r.mensagem ?? 'Não foi possível salvar a entrega.')
      if ((f.supplier.trim() || null) !== (order.supplier_order_no ?? null)) {
        await update.mutateAsync({ id: order.id, patch: { supplier_order_no: f.supplier.trim() || null } })
      }
    },
    onSuccess: () => { toast('ok', 'Entrega salva.'); void qc.invalidateQueries({ queryKey: ['orders'] }) },
    onError: (err: Error) => toast('error', err.message),
  })
  return (
    <form className="space-y-4" onSubmit={(e) => { e.preventDefault(); salvar.mutate() }}>
      <div className="sm:col-span-2"><StatusPedido order={order} /></div>
      <div className="grid gap-4 sm:grid-cols-2">
        <Field label="Nº do pedido no fornecedor"><Input value={f.supplier} onChange={(e) => setF({ ...f, supplier: e.target.value })} /></Field>
        <PrazoCombinado order={order} />
        <Field label="Forma de entrega">
          <Select value={f.method} onChange={(e) => setF({ ...f, method: e.target.value as MetodoEntrega })}>
            <option value="retirada">Retirada no balcão (Praça Sete)</option>
            <option value="correios">Correios / transportadora (frete pago)</option>
            <option value="motoboy">Motoboy (entrega grátis na região central)</option>
            <option value="uber">Aplicativo (frete por conta do cliente)</option>
          </Select>
        </Field>
        <Field label="Frete no pedido" hint="O frete é um item do pedido e já está no total. Para mudar o valor, edite o item na aba Itens.">
          <p className="flex h-10 items-center rounded-md border bg-secondary/40 px-3 text-sm font-semibold tabular">{order.delivery_fee ? formatBRL(order.delivery_fee) : 'Sem frete cobrado'}</p>
        </Field>
        {envio && <Field label="Serviço" hint="Ex.: SEDEX, PAC, Jadlog, Motoboy"><Input value={f.service} maxLength={60} onChange={(e) => setF({ ...f, service: e.target.value })} /></Field>}
      </div>
      {envio && <Field label="Endereço completo + CEP" hint="Deixe em branco para usar o endereço do cadastro do cliente."><Textarea rows={2} value={f.address} onChange={(e) => setF({ ...f, address: e.target.value })} /></Field>}
      <Field label="Código ou link de rastreio"><Input value={f.tracking} onChange={(e) => setF({ ...f, tracking: e.target.value })} placeholder="BR123456789 ou https://..." /></Field>
      <p className="text-sm text-muted-foreground">Entregue em: <strong>{dt(order.delivered_at)}</strong> (preenchido ao mover o pedido para Entregue)</p>
      <Button type="submit" disabled={salvar.isPending}>{salvar.isPending ? 'Salvando…' : 'Salvar entrega'}</Button>
    </form>
  )
}

/* ---------- Histórico ---------- */
function HistoryTab({ order }: { order: OrderCard }) {
  const { data: events, isLoading } = useOrderEvents(order.id)
  const KIND: Record<string, string> = { create: 'Criação', stage: 'Etapa', payment: 'Pagamento', note: 'Nota', price: 'Preço', art: 'Arte', delivery: 'Entrega' }
  if (isLoading) return <Skeleton className="h-32 w-full" />
  return (
    <ol className="relative space-y-4 border-l-2 border-brand-cyan/50 pl-4">
      {(events ?? []).map((e) => (
        <li key={e.id} className="relative">
          <span className="absolute -left-[22px] top-1 h-3 w-3 rounded-full border-2 border-background bg-brand-cyan" aria-hidden />
          <p className="text-xs text-muted-foreground tabular">{dt(e.created_at)} · {KIND[e.kind] ?? e.kind}</p>
          <p className="text-sm">
            {e.kind === 'stage' && e.to_stage ? `${e.from_stage ? stageInfo(e.from_stage).label : '—'} → ${stageInfo(e.to_stage).label}` : e.message}
          </p>
        </li>
      ))}
      {(events ?? []).length === 0 && <li className="text-sm text-muted-foreground">Sem eventos.</li>}
    </ol>
  )
}

/* ---------- Pedido para a fábrica ---------- */
interface Fabrica {
  ok: boolean
  pedido: string
  pronto_ate: string | null
  pago: boolean
  entrega: string | null
  cliente: { nome: string | null; whatsapp: string | null; bairro: string | null }
  itens: { sku: string | null; quantidade_pedida: number; descricao: string; especificacao: string; prazo_dias_uteis: number | null }[]
  arquivos_arte_aprovada: { arquivo: string; path: string; versao: number }[]
  itens_sem_sku: number
}

/** Tudo o que se manda ao fornecedor depois que o pedido foi pago: SKUs, quantidades, especificação, prazo, arte aprovada e dados do cliente. Uso interno. */
function FactoryTab({ order }: { order: OrderCard }) {
  const toast = useToast()
  const { data, isLoading, error } = useQuery({
    queryKey: ['pedido-fabrica', order.id, order.updated_at],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('pedido_para_fabrica', { p_order: order.id })
      if (error) throw error
      return data as Fabrica
    },
  })
  if (isLoading) return <Skeleton className="h-40 w-full" />
  if (error || !data?.ok) return <p className="text-sm text-brand-red">Não foi possível montar o pedido para a fábrica.</p>

  const resumo = [
    `Pedido ${data.pedido}`,
    ...data.itens.map((i) => `${i.sku ?? 'SEM SKU'} x ${i.quantidade_pedida} | ${i.especificacao || i.descricao}${i.prazo_dias_uteis != null ? ` | prazo ${i.prazo_dias_uteis} dias úteis` : ''}`),
    data.arquivos_arte_aprovada.length ? `Arte aprovada: ${data.arquivos_arte_aprovada.map((a) => a.arquivo).join(', ')}` : 'Arte aprovada: ainda não enviada',
    `Cliente: ${data.cliente.nome ?? 'sem nome'} | ${data.cliente.whatsapp ?? ''}${data.cliente.bairro ? ` | ${data.cliente.bairro}` : ''}`,
    `Entrega: ${data.entrega ?? 'a definir'}${data.pronto_ate ? ` | previsto ${new Date(data.pronto_ate + 'T12:00:00').toLocaleDateString('pt-BR')}` : ''}`,
  ].join('\n')

  async function copiar() {
    try {
      await navigator.clipboard.writeText(resumo)
      toast('ok', 'Resumo copiado.')
    } catch {
      toast('error', 'Não foi possível copiar. Selecione o texto abaixo e copie à mão.')
    }
  }

  return (
    <div className="space-y-4">
      {!data.pago && <p role="alert" className="rounded-md border border-brand-yellow bg-brand-yellow/10 p-2.5 text-sm">Este pedido ainda não foi pago. Só peça ao fornecedor depois da confirmação do pagamento.</p>}
      {data.itens_sem_sku > 0 && <p role="alert" className="rounded-md border border-brand-red/40 bg-brand-red/5 p-2.5 text-sm font-semibold">{data.itens_sem_sku} item(ns) sem SKU. Informe o código na aba Itens antes de produzir.</p>}
      <ul className="space-y-2">
        {data.itens.map((i, n) => (
          <li key={n} className="rounded-md border p-3">
            <div className="flex flex-wrap items-center justify-between gap-2"><SkuBadge sku={i.sku} /><span className="text-sm font-black tabular">x {i.quantidade_pedida}</span></div>
            <p className="mt-1 text-sm font-semibold">{i.descricao}</p>
            {i.especificacao && <p className="text-xs text-muted-foreground">{i.especificacao}</p>}
            {i.prazo_dias_uteis != null && <p className="text-xs text-muted-foreground">Prazo do fornecedor: {i.prazo_dias_uteis} dias úteis (conta com pagamento e arte até 12h)</p>}
          </li>
        ))}
      </ul>
      <div className="rounded-md border p-3 text-sm">
        <h3 className="mb-1 text-xs font-bold uppercase tracking-wide">Arte aprovada</h3>
        {data.arquivos_arte_aprovada.length === 0 ? <p className="text-muted-foreground">Nenhum arquivo aprovado ainda.</p> : <ul className="list-disc pl-5">{data.arquivos_arte_aprovada.map((a) => <li key={a.path}>{a.arquivo} (versão {a.versao})</li>)}</ul>}
      </div>
      <div className="rounded-md border p-3 text-sm">
        <h3 className="mb-1 text-xs font-bold uppercase tracking-wide">Cliente e entrega</h3>
        <p>{data.cliente.nome ?? 'Sem nome'}{data.cliente.whatsapp ? ` · ${formatPhone(data.cliente.whatsapp)}` : ''}{data.cliente.bairro ? ` · ${data.cliente.bairro}` : ''}</p>
        <p className="text-muted-foreground">Entrega: {data.entrega ?? 'a definir'}{data.pronto_ate ? ` · previsto ${new Date(data.pronto_ate + 'T12:00:00').toLocaleDateString('pt-BR')}` : ''}</p>
      </div>
      <pre className="whitespace-pre-wrap rounded-md border bg-secondary/40 p-3 text-xs">{resumo}</pre>
      <Button onClick={copiar}><Copy className="h-4 w-4" /> Copiar resumo</Button>
    </div>
  )
}

/* ---------- Gaveta ---------- */
export default function OrderDrawer({ orderId, onClose }: { orderId: string; onClose: () => void }) {
  const { data: orders, isSuccess: ativosOk } = useOrders()
  const qc = useQueryClient()
  const ativo = useMemo(() => orders?.find((o) => o.id === orderId), [orders, orderId])
  // Lote 3: pedido cancelado/excluído/arquivado não está na lista ativa; abre em modo leitura
  const { data: encerrados } = useOrdersEncerrados(ativosOk && !ativo)
  const order = ativo ?? encerrados?.find((o) => o.id === orderId)
  const somenteLeitura = !!order && pedidoSomenteLeitura(order)
  const [params, setParams] = useSearchParams()
  const [aba, setAba] = useState(params.get('aba') === 'arte' ? 'arte' : 'resumo')
  useEffect(() => {
    if (params.has('aba')) setParams((p) => { p.delete('aba'); return p }, { replace: true })
  // eslint-disable-next-line react-hooks/exhaustive-deps
  }, [])
  useEffect(() => {
    qc.invalidateQueries({ queryKey: ['order-events', orderId] })
  }, [orderId, qc])

  return (
    <Sheet
      open
      onOpenChange={(o) => !o && onClose()}
      title={order ? `Pedido #${order.number} · ${contactLabel(order.contact)}` : 'Pedido'}
      description={order ? `${formatBRL(order.fin.total)} · lucro líquido ${formatBRL(order.fin.net_profit)}` : undefined}
    >
      {!order ? (
        <div className="space-y-3 p-4"><Skeleton className="h-8 w-1/2" /><Skeleton className="h-48 w-full" /></div>
      ) : (
        <>
        <div className="space-y-2 px-4 pt-3" aria-label="Entrega do pedido">
          {/* com envio, o bloco Dados para Envio já traz a etiqueta FRETE PAGO no topo */}
          {pedidoComEnvio(order) ? <DadosEnvio order={order} /> : <EntregaBadge order={order} grande />}
        </div>
        <SituacaoOrcamento order={order} />
        <div className="px-4 pt-2 empty:hidden"><NotaFiscalAviso order={order} /></div>
        {podeSubirArte(order) && (
          <div className="mx-4 mt-2 flex flex-wrap items-center justify-between gap-2 rounded-md border-2 border-brand-magenta/40 bg-brand-magenta/5 p-3">
            <div>
              <p className="text-sm font-black">Arte do cliente no checkout</p>
              <p className="text-xs text-muted-foreground">Suba o PDF da arte: o cliente confere no mesmo link de pagamento e aprova ali.</p>
            </div>
            <Button size="sm" onClick={() => setAba('arte')}><FileUp className="h-4 w-4" /> Subir arte no checkout</Button>
          </div>
        )}
        {somenteLeitura && (
          <p data-somente-leitura className="mx-4 mt-2 rounded-md border border-ink/20 bg-muted p-2 text-xs">
            Pedido {order.cancelado_em ? 'cancelado' : order.arquivado_em ? 'arquivado' : 'excluído'}
            {order.cancelado_motivo || order.excluido_motivo ? `: ${order.cancelado_motivo ?? order.excluido_motivo}` : ''}. Modo leitura: nada pode ser alterado aqui.
          </p>
        )}
        <Tabs value={aba} onValueChange={setAba} className="flex min-h-0 flex-1 flex-col">
          <TabsList>
            <TabsTrigger value="resumo">Resumo</TabsTrigger>
            <TabsTrigger value="itens">Itens</TabsTrigger>
            <TabsTrigger value="orcamentos">Orçamentos</TabsTrigger>
            <TabsTrigger value="pagamento">Pagamento</TabsTrigger>
            <TabsTrigger value="arte">Arte e prova</TabsTrigger>
            <TabsTrigger value="entrega">Entrega</TabsTrigger>
            {(order.payment_status === 'aprovado' || order.payment_manual) && <TabsTrigger value="fabrica">Pedido para a fábrica</TabsTrigger>}
            <TabsTrigger value="historico">Histórico</TabsTrigger>
          </TabsList>
          <TabsContent value="resumo"><fieldset disabled={somenteLeitura} className="contents"><SummaryTab key={order.id} order={order} /></fieldset></TabsContent>
          <TabsContent value="itens"><fieldset disabled={somenteLeitura} className="contents"><ItemsTab key={order.id} order={order} /></fieldset></TabsContent>
          <TabsContent value="orcamentos"><fieldset disabled={somenteLeitura} className="contents"><OrcamentosTab key={order.id} order={order} /></fieldset></TabsContent>
          <TabsContent value="pagamento"><fieldset disabled={somenteLeitura} className="contents"><PaymentTab key={order.id} order={order} /></fieldset></TabsContent>
          <TabsContent value="arte"><fieldset disabled={somenteLeitura} className="contents"><ArtTab key={order.id} order={order} /></fieldset></TabsContent>
          <TabsContent value="entrega"><fieldset disabled={somenteLeitura} className="contents"><DeliveryTab key={order.id} order={order} /></fieldset></TabsContent>
          {(order.payment_status === 'aprovado' || order.payment_manual) && <TabsContent value="fabrica"><fieldset disabled={somenteLeitura} className="contents"><FactoryTab key={order.id} order={order} /></fieldset></TabsContent>}
          <TabsContent value="historico"><fieldset disabled={somenteLeitura} className="contents"><HistoryTab order={order} /></fieldset></TabsContent>
        </Tabs>
        </>
      )}
    </Sheet>
  )
}
