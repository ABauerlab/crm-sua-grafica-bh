import { Download, FileDown, PackageCheck, Rocket, Search, Truck } from 'lucide-react'
import { useMemo, useState } from 'react'
import { Link, useSearchParams } from 'react-router-dom'
import ArteQueue from '@/pages/ArteQueue'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { SkuBadge } from '@/components/SkuBadge'
import { Button } from '@/components/ui/button'
import { ErrorState } from '@/components/ui/empty-state'
import { Input } from '@/components/ui/input'
import { Select } from '@/components/ui/select'
import { Skeleton } from '@/components/ui/skeleton'
import { useToast } from '@/components/ui/toast'
import { useAuth } from '@/auth/AuthProvider'
import { AVISO_LABEL, AVISO_STATUS, useDefinirSubestatus, useFornecedorLista, useMarcarEntregue, useMarcarFabrica, usePedidoAvisos, type PedidoAviso } from '@/hooks/etapa7'
import { useOrders, useUpdateOrder } from '@/hooks/orders'
import { JanelaBadge } from '@/features/orders/JanelaBadge'
import { DadosEnvio, EntregaBadge } from '@/features/orders/Entrega'
import { casaBusca, prontoParaRodar } from '@/lib/pedidos-hub'
import { supabase } from '@/lib/supabase'
import { downloadCsv } from '@/lib/csv'
import { contactLabel } from '@/lib/format'
import { formatBRL } from '@/lib/money'
import { etiquetaEntrega, pedidoAtrasado, pedidoComEnvio, stageInfo, SUBESTATUS_LABEL, type OrderCard, origemPedidoLabel } from '@/lib/orders'
import { cn } from '@/lib/utils'

type Aba = 'rodar' | 'arte' | 'producao' | 'prontos' | 'envio' | 'entregas' | 'atrasados' | 'hoje' | 'todos'
const ABAS: { v: Aba; label: string }[] = [
  { v: 'rodar', label: 'Pronto para rodar' },
  { v: 'arte', label: 'Aguardando arte' },
  { v: 'producao', label: 'Em produção' },
  { v: 'prontos', label: 'Prontos para retirada' },
  { v: 'envio', label: 'Pronto p/ Envio' },
  { v: 'entregas', label: 'Entregas do dia' },
  { v: 'atrasados', label: 'Atrasados' },
  { v: 'hoje', label: 'Pagos hoje' },
  { v: 'todos', label: 'Todos' },
]

const hojeStr = () => new Date().toLocaleDateString('sv-SE')
const dia = (iso: string | null) => (iso ? new Date(iso).toLocaleDateString('sv-SE') : '')
const isPaid = (o: OrderCard) => o.payment_status === 'aprovado' || o.payment_manual
const emAndamento = (o: OrderCard) => ['pago', 'arte', 'prova', 'producao'].includes(o.stage)
const fmtData = (d: string | null) => (d ? d.split('-').reverse().slice(0, 2).join('/') : '-')
const pedidoNum = (o: OrderCard) => `SG-${String(o.number).padStart(4, '0')}`

function pertence(o: OrderCard, aba: Aba, hoje: string): boolean {
  switch (aba) {
    case 'rodar': return prontoParaRodar(o)
    case 'arte': return isPaid(o) && ['pago', 'arte', 'prova'].includes(o.stage) && o.art_status !== 'aprovada'
    case 'producao': return o.stage === 'producao'
    case 'prontos': return !pedidoComEnvio(o) && (o.stage === 'pronto' || (o.stage === 'producao' && o.subestatus_pedido === 'pronto_retirada'))
    case 'envio': return o.stage === 'pronto_envio'
    case 'entregas': return (o.stage === 'producao' || o.stage === 'pronto_envio') && (o.subestatus_pedido === 'saiu_entrega' || (pedidoComEnvio(o) && o.due_date === hoje))
    case 'atrasados': return pedidoAtrasado(o, hoje) // só em produção e fora do prazo útil
    case 'hoje': return isPaid(o) && dia(o.paid_at) === hoje
    default: return true
  }
}

function resumoItens(o: OrderCard) {
  if (!o.items.length) return o.title
  const a = `${o.items[0].qty}x ${o.items[0].description}`
  return o.items.length > 1 ? `${a} +${o.items.length - 1}` : a
}

function AvisoChip({ avisos }: { avisos: PedidoAviso[] | undefined }) {
  if (!avisos?.length) return null
  const ultimo = new Map<string, PedidoAviso>()
  for (const a of avisos) if (!ultimo.has(a.tipo)) ultimo.set(a.tipo, a)
  return (
    <span className="flex flex-wrap gap-1">
      {[...ultimo.values()].map((a) => (
        <span key={a.id} className={cn('rounded-sm px-1.5 py-0.5 text-[11px] font-bold', AVISO_STATUS[a.status].chip)} title={a.erro ?? undefined}>
          {AVISO_LABEL[a.tipo]}: {AVISO_STATUS[a.status].label}
        </span>
      ))}
    </span>
  )
}

function Resumo({ label, value, hint, alerta }: { label: string; value: string; hint?: string; alerta?: boolean }) {
  return (
    <div className={cn('min-w-0 border-l-4 pl-3', alerta ? 'border-brand-red' : 'border-brand-cyan')}>
      <p className="text-[11px] font-medium uppercase tracking-[0.12em] text-muted-foreground">{label}</p>
      <p className={cn('truncate text-xl font-black leading-tight tabular', alerta && 'text-brand-red')}>{value}</p>
      {hint && <p className="truncate text-xs text-muted-foreground">{hint}</p>}
    </div>
  )
}

function ListaFornecedor({ onClose }: { onClose: () => void }) {
  const toast = useToast()
  const { data, isLoading } = useFornecedorLista()
  const marcar = useMarcarFabrica()
  const texto = (data?.itens ?? []).map((i) => `${i.sku} x ${i.quantidade}`).join('\n')
  async function copiar() {
    try {
      await navigator.clipboard.writeText(texto)
      toast('ok', 'Lista copiada.')
    } catch {
      toast('error', 'Não foi possível copiar. Selecione o texto e copie à mão.')
    }
  }
  return (
    <section className="rounded-md border bg-card p-4" aria-label="Lista para o fornecedor">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <h2 className="font-black">Lista para o fornecedor</h2>
          <p className="text-xs text-muted-foreground">SKUs de todos os pedidos pagos ainda não enviados à fábrica. Uso interno.</p>
        </div>
        <Button variant="ghost" size="sm" onClick={onClose}>Fechar</Button>
      </div>
      {isLoading ? <Skeleton className="mt-3 h-24" /> : !data?.itens.length ? (
        <p className="mt-3 text-sm text-muted-foreground">Nenhum pedido pago esperando envio à fábrica.</p>
      ) : (
        <>
          <ul className="mt-3 divide-y text-sm">
            {data.itens.map((i) => (
              <li key={i.sku} className="flex flex-wrap items-center gap-2 py-1.5">
                <SkuBadge sku={i.sku === 'SEM SKU' ? null : i.sku} />
                <span className="font-black tabular">x {i.quantidade}</span>
                <span className="min-w-0 flex-1 truncate text-muted-foreground">{i.descricao}</span>
                <span className="text-xs text-muted-foreground">{i.pedidos.join(', ')}</span>
              </li>
            ))}
          </ul>
          <div className="mt-3 flex flex-wrap gap-2">
            <Button variant="outline" onClick={copiar}>Copiar lista</Button>
            <Button
              disabled={marcar.isPending}
              onClick={() => {
                if (!window.confirm(`Marcar ${data.pedidos.length} pedido(s) como enviados à fábrica?`)) return
                marcar.mutate(data.pedidos.map((p) => p.id), {
                  onSuccess: () => toast('ok', 'Pedidos marcados como enviados à fábrica.'),
                  onError: (e) => toast('error', (e as Error).message),
                })
              }}
            >
              Marcar como enviado à fábrica
            </Button>
          </div>
        </>
      )}
    </section>
  )
}

/** Baixa o PDF da arte do pedido (o aprovado pelo cliente quando houver; senão a versão mais recente). */
async function baixarArteAprovada(o: OrderCard): Promise<string | null> {
  const { data } = await supabase.from('order_files').select('path, status, version').eq('order_id', o.id).eq('kind', 'arte').order('version', { ascending: false }).limit(20)
  const arquivos = (data ?? []) as { path: string; status: string | null; version: number }[]
  const f = arquivos.find((a) => a.status === 'aprovada') ?? arquivos[0]
  if (!f) return 'Nenhum PDF de arte salvo neste pedido.'
  const { data: url, error } = await supabase.storage.from('order-files').createSignedUrl(f.path, 300, { download: true })
  if (error || !url) return 'Não foi possível baixar o PDF da arte.'
  window.open(url.signedUrl, '_blank', 'noopener')
  return null
}

/** Campo do nº do pedido de produção no fornecedor, direto na visão "Pronto para rodar". */
function NumeroFornecedor({ order }: { order: OrderCard }) {
  const toast = useToast()
  const update = useUpdateOrder()
  const [valor, setValor] = useState('')
  return (
    <form
      className="flex min-w-[220px] items-center gap-1"
      onSubmit={(e) => {
        e.preventDefault()
        const v = valor.trim()
        if (!v) return toast('error', 'Digite o nº do pedido no fornecedor.')
        update.mutate({ id: order.id, patch: { supplier_order_no: v } }, {
          onSuccess: () => { toast('ok', `${pedidoNum(order)}: nº ${v} salvo. Saiu de "Pronto para rodar".`); setValor('') },
          onError: (err) => toast('error', (err as Error).message),
        })
      }}
    >
      <Input value={valor} onChange={(e) => setValor(e.target.value)} placeholder="Nº no fornecedor" aria-label={`Nº do pedido no fornecedor para ${pedidoNum(order)}`} className="h-8 text-xs" />
      <Button size="sm" type="submit" disabled={update.isPending}>Salvar</Button>
      <Button size="sm" type="button" variant="outline" title="Baixar o PDF da arte aprovada" aria-label="Baixar o PDF da arte aprovada" onClick={async () => { const erro = await baixarArteAprovada(order); if (erro) toast('error', erro) }}>
        <FileDown className="h-4 w-4" aria-hidden />
      </Button>
    </form>
  )
}

function PedidosLista() {
  const toast = useToast()
  const { profile } = useAuth()
  const dono = profile?.role === 'admin'
  const { data: orders, isLoading, error, refetch } = useOrders()
  const { data: avisos } = usePedidoAvisos()
  const sub = useDefinirSubestatus()
  const entregue = useMarcarEntregue()
  const [aba, setAba] = useState<Aba>('rodar')
  const [busca, setBusca] = useState('')
  const [etapa, setEtapa] = useState('')
  const [subf, setSubf] = useState('')
  const [pago, setPago] = useState('')
  const [entrega, setEntrega] = useState('')
  const [periodo, setPeriodo] = useState('')
  const [sel, setSel] = useState<Set<string>>(new Set())
  const [fornecedor, setFornecedor] = useState(false)
  const [trabalhando, setTrabalhando] = useState(false)
  const hoje = hojeStr()

  const base = useMemo(() => (orders ?? []).filter((o) => !o.teste), [orders])
  const contagem = useMemo(() => Object.fromEntries(ABAS.map((a) => [a.v, base.filter((o) => pertence(o, a.v, hoje)).length])) as Record<Aba, number>, [base, hoje])

  const resumo = useMemo(() => {
    const semana = Date.now() - 7 * 86_400_000
    const pagos = base.filter(isPaid)
    const pagosHoje = pagos.filter((o) => dia(o.paid_at) === hoje)
    const pagosSemana = pagos.filter((o) => o.paid_at && new Date(o.paid_at).getTime() >= semana)
    return {
      hojeQtd: pagosHoje.length,
      hojeValor: pagosHoje.reduce((n, o) => n + o.fin.total, 0),
      semQtd: pagosSemana.length,
      semValor: pagosSemana.reduce((n, o) => n + o.fin.total, 0),
      lucroSem: pagosSemana.reduce((n, o) => n + o.fin.net_profit, 0),
      produzir: base.filter((o) => emAndamento(o) && isPaid(o)).reduce((n, o) => n + o.items.reduce((m, i) => m + i.qty, 0), 0),
      atrasados: contagem.atrasados,
      prontos: contagem.prontos,
      envio: contagem.envio,
    }
  }, [base, contagem, hoje])

  const linhas = useMemo(() => {
    const limite = periodo ? Date.now() - Number(periodo) * 86_400_000 : 0
    return base
      .filter((o) => pertence(o, aba, hoje))
      .filter((o) => !etapa || o.stage === etapa)
      .filter((o) => !subf || (subf === 'nenhum' ? !o.subestatus_pedido : o.subestatus_pedido === subf))
      .filter((o) => !pago || (pago === 'sim' ? isPaid(o) : !isPaid(o)))
      .filter((o) => !entrega || (entrega === 'envio' ? pedidoComEnvio(o) : !pedidoComEnvio(o)))
      .filter((o) => !limite || new Date(o.created_at).getTime() >= limite)
      .filter((o) => casaBusca(o, busca))
      .sort((a, b) => Number(b.urgente) - Number(a.urgente) || (a.due_date ?? '9999').localeCompare(b.due_date ?? '9999') || a.number - b.number)
  }, [base, aba, busca, etapa, subf, pago, entrega, periodo, hoje])

  const marcados = linhas.filter((o) => sel.has(o.id))
  const alternar = (id: string) => setSel((s) => { const n = new Set(s); if (n.has(id)) n.delete(id); else n.add(id); return n })

  async function lote(nome: string, fn: (o: OrderCard) => Promise<unknown>) {
    if (!marcados.length) return toast('error', 'Marque pelo menos um pedido.')
    if (!window.confirm(`${nome}: ${marcados.length} pedido(s)?`)) return
    setTrabalhando(true)
    const falhas: string[] = []
    for (const o of marcados) {
      try { await fn(o) } catch (e) { falhas.push(`${pedidoNum(o)}: ${(e as Error).message}`) }
    }
    setTrabalhando(false)
    setSel(new Set())
    if (falhas.length) toast('error', `${falhas.length} pedido(s) não mudaram. ${falhas.slice(0, 2).join(' | ')}`)
    else toast('ok', `${marcados.length} pedido(s) atualizados.`)
  }

  function exportar() {
    const rows = (marcados.length ? marcados : linhas).map((o) => [
      pedidoNum(o), contactLabel(o.contact), resumoItens(o), o.fin.total.toFixed(2).replace('.', ','), o.payment_method ?? '',
      dono ? o.fin.net_profit.toFixed(2).replace('.', ',') : '', stageInfo(o.stage).label, o.subestatus_pedido ? SUBESTATUS_LABEL[o.subestatus_pedido] : '',
      fmtData(o.due_date), etiquetaEntrega(o).texto, origemPedidoLabel(o), o.items.map((i) => i.code ?? '').filter(Boolean).join(' '), o.supplier_order_no ?? '',
    ])
    downloadCsv(`pedidos-${hoje}.csv`, ['Pedido', 'Cliente', 'Itens', 'Valor', 'Pagamento', dono ? 'Lucro líquido' : 'Lucro', 'Etapa', 'Subestatus', 'Previsão', 'Entrega', 'Origem', 'SKUs', 'Nº fornecedor'], rows)
  }

  if (error) return <ErrorState message="Não foi possível carregar os pedidos." onRetry={() => refetch()} />

  return (
    <div className="flex h-full flex-col">
      <header className="flex flex-wrap items-center justify-between gap-2 border-b px-4 py-3">
        <h2 className="text-base font-black">Lista de pedidos</h2>
        <div className="flex flex-wrap gap-2">
          <Button variant="outline" onClick={() => setFornecedor((v) => !v)}><PackageCheck className="mr-1 h-4 w-4" aria-hidden /> Lista para o fornecedor</Button>
          <Button variant="outline" onClick={exportar}><Download className="mr-1 h-4 w-4" aria-hidden /> Exportar CSV</Button>
          <Button asChild variant="ghost"><Link to="/kanban">Ver como Kanban</Link></Button>
        </div>
      </header>

      <div className="grid grid-cols-2 gap-3 px-4 py-3 md:grid-cols-4 xl:grid-cols-8">
        <Resumo label="Pagos hoje" value={String(resumo.hojeQtd)} hint={formatBRL(resumo.hojeValor)} />
        <Resumo label="Pagos na semana" value={String(resumo.semQtd)} hint={formatBRL(resumo.semValor)} />
        {dono && <Resumo label="Lucro líquido (semana)" value={formatBRL(resumo.lucroSem)} />}
        <Resumo label="Itens a produzir" value={String(resumo.produzir)} hint="unidades em pedidos pagos" />
        <Resumo label="Pronto para rodar" value={String(contagem.rodar)} hint="pago + arte aprovada, sem nº do fornecedor" alerta={contagem.rodar > 0} />
        <Resumo label="Atrasados" value={String(resumo.atrasados)} alerta={resumo.atrasados > 0} />
        <Resumo label="Prontos esperando retirada" value={String(resumo.prontos)} />
        <Resumo label="Prontos p/ envio" value={String(resumo.envio)} hint="frete pago ou entrega" alerta={resumo.envio > 0} />
      </div>

      {fornecedor && <div className="px-4 pb-3"><ListaFornecedor onClose={() => setFornecedor(false)} /></div>}

      <nav className="flex gap-1 overflow-x-auto border-b px-2" aria-label="Visões dos pedidos">
        {ABAS.map((a) => (
          <button
            key={a.v}
            type="button"
            onClick={() => setAba(a.v)}
            aria-pressed={aba === a.v}
            className={cn('flex min-h-11 shrink-0 items-center gap-1.5 border-b-2 px-3 py-2.5 text-sm font-semibold', aba === a.v ? 'border-primary text-foreground' : 'border-transparent text-muted-foreground hover:text-foreground',
              a.v === 'atrasados' && contagem.atrasados > 0 && 'text-brand-red')}
          >
            {a.v === 'rodar' && <Rocket className="h-3.5 w-3.5" aria-hidden />}
            {a.label}
            <span className={cn('rounded-sm px-1.5 text-xs tabular', (a.v === 'atrasados' && contagem.atrasados > 0) || (a.v === 'rodar' && contagem.rodar > 0) ? 'bg-brand-red text-white' : 'bg-secondary')}>{contagem[a.v]}</span>
          </button>
        ))}
      </nav>

      <div className="grid gap-2 border-b px-4 py-3 sm:grid-cols-2 lg:grid-cols-6">
        <div className="relative lg:col-span-2">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted-foreground" aria-hidden />
          <Input value={busca} onChange={(e) => setBusca(e.target.value)} placeholder="SG-0000, cliente, telefone, produto, SKU ou nº do fornecedor" aria-label="Buscar pedido" className="pl-9" />
        </div>
        <Select value={periodo} onChange={(e) => setPeriodo(e.target.value)} aria-label="Período">
          <option value="">Todo o período</option><option value="7">Últimos 7 dias</option><option value="30">Últimos 30 dias</option><option value="90">Últimos 90 dias</option>
        </Select>
        <Select value={etapa} onChange={(e) => setEtapa(e.target.value)} aria-label="Etapa do kanban">
          <option value="">Todas as etapas</option>
          {['novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'pago', 'arte', 'prova', 'producao', 'entregue', 'perdido'].map((s) => <option key={s} value={s}>{stageInfo(s as OrderCard['stage']).label}</option>)}
        </Select>
        <Select value={subf} onChange={(e) => setSubf(e.target.value)} aria-label="Subestatus">
          <option value="">Qualquer subestatus</option><option value="nenhum">Sem subestatus</option>
          {Object.entries(SUBESTATUS_LABEL).map(([k, v]) => <option key={k} value={k}>{v}</option>)}
        </Select>
        <div className="grid grid-cols-2 gap-2">
          <Select value={pago} onChange={(e) => setPago(e.target.value)} aria-label="Pagamento"><option value="">Pago ou não</option><option value="sim">Pago</option><option value="nao">Não pago</option></Select>
          <Select value={entrega} onChange={(e) => setEntrega(e.target.value)} aria-label="Retirada ou entrega"><option value="">Retirada/entrega</option><option value="retirada">Retirada Praça Sete</option><option value="envio">Envio (frete/entrega)</option></Select>
        </div>
      </div>

      {marcados.length > 0 && (
        <div className="flex flex-wrap items-center gap-2 border-b bg-accent px-4 py-2 text-sm" role="region" aria-label="Ações em lote">
          <span className="font-bold">{marcados.length} marcado(s)</span>
          <Button size="sm" disabled={trabalhando} onClick={() => lote('Marcar como pronto para retirada', (o) => sub.mutateAsync({ order_id: o.id, sub: 'pronto_retirada' }))}><PackageCheck className="mr-1 h-4 w-4" aria-hidden /> Pronto</Button>
          <Button size="sm" disabled={trabalhando} onClick={() => lote('Marcar como saiu para entrega', (o) => sub.mutateAsync({ order_id: o.id, sub: 'saiu_entrega' }))}><Truck className="mr-1 h-4 w-4" aria-hidden /> Saiu para entrega</Button>
          <Button size="sm" disabled={trabalhando} onClick={() => lote('Marcar como entregue', (o) => entregue.mutateAsync(o.id))}>Entregue</Button>
          <Button size="sm" variant="outline" onClick={exportar}>Exportar marcados</Button>
          <Button size="sm" variant="ghost" onClick={() => setSel(new Set())}>Limpar</Button>
        </div>
      )}

      {/* celular: a lista cresce com o conteúdo e a página rola (antes ficava com altura 0 abaixo de 768 px) */}
      <div className="shrink-0 overflow-auto md:min-h-0 md:flex-1 md:shrink">
        {isLoading ? (
          <div className="space-y-2 p-4">{[0, 1, 2, 3, 4].map((i) => <Skeleton key={i} className="h-14" />)}</div>
        ) : aba === 'envio' && linhas.length > 0 ? (
          <div className="grid gap-3 p-4 lg:grid-cols-2" aria-label="Pedidos prontos para envio">
            {linhas.map((o) => (
              <div key={o.id} className="min-w-0 space-y-1">
                <p className="flex min-w-0 items-center justify-between gap-2 text-sm"><Link className="shrink-0 whitespace-nowrap font-bold underline-offset-2 hover:underline" to={`/kanban?pedido=${o.id}`}>{pedidoNum(o)}</Link><span className="min-w-0 truncate text-muted-foreground">{resumoItens(o)}</span><span className="shrink-0 font-bold tabular">{formatBRL(o.fin.total)}</span></p>
                <DadosEnvio order={o} compacto />
              </div>
            ))}
          </div>
        ) : linhas.length === 0 ? (
          <p className="p-8 text-center text-sm text-muted-foreground">Nenhum pedido nesta visão.</p>
        ) : (
          <table className="tabela-cards w-full text-sm md:min-w-[1320px]">
            <thead className="sticky top-0 z-10 bg-background text-left text-xs uppercase tracking-wide text-muted-foreground">
              <tr className="border-b">
                <th className="w-8 px-3 py-2"><input type="checkbox" aria-label="Marcar todos" checked={marcados.length === linhas.length} onChange={(e) => setSel(e.target.checked ? new Set(linhas.map((o) => o.id)) : new Set())} /></th>
                <th className="px-2 py-2">Pedido</th><th className="px-2 py-2">Cliente</th><th className="px-2 py-2">Itens</th><th className="px-2 py-2 text-right">Valor</th>
                <th className="px-2 py-2">Pagamento</th>{dono && <th className="px-2 py-2 text-right">Lucro</th>}<th className="px-2 py-2">Etapa</th><th className="px-2 py-2">Subestatus</th>
                <th className="px-2 py-2">Previsão</th><th className="px-2 py-2">Entrega</th><th className="px-2 py-2">WhatsApp</th><th className="px-2 py-2">Nº fornecedor</th><th className="px-2 py-2">Origem</th><th className="px-2 py-2">SKUs</th>
              </tr>
            </thead>
            <tbody>
              {linhas.map((o) => {
                const atrasado = pertence(o, 'atrasados', hoje)
                return (
                  <tr key={o.id} className={cn('border-b align-top hover:bg-secondary/50', atrasado && 'bg-brand-red/5')}>
                    <td className="px-3 py-2"><input type="checkbox" aria-label={`Marcar ${pedidoNum(o)}`} checked={sel.has(o.id)} onChange={() => alternar(o.id)} /></td>
                    <td data-rotulo="Pedido" className="whitespace-nowrap px-2 py-2 font-bold"><Link className="underline-offset-2 hover:underline" to={`/kanban?pedido=${o.id}`}>{pedidoNum(o)}</Link></td>
                    <td data-rotulo="Cliente" className="px-2 py-2">{contactLabel(o.contact)}</td>
                    <td data-rotulo="Itens" className="max-w-[220px] px-2 py-2"><span className="line-clamp-2">{resumoItens(o)}</span></td>
                    <td data-rotulo="Valor" className="px-2 py-2 text-right font-bold tabular">{formatBRL(o.fin.total)}</td>
                    <td data-rotulo="Pagamento" className="px-2 py-2">{o.urgente && <span className="mr-1 rounded-sm bg-brand-red px-1 text-[10px] font-black text-white" title={o.urgente_motivo ?? 'Cliente com urgência'}>URGENTE</span>}{isPaid(o) ? <span className="text-brand-green">{o.payment_method ?? 'pago'}</span> : <span className="text-muted-foreground">pendente</span>}</td>
                    {dono && <td data-rotulo="Lucro" className={cn('px-2 py-2 text-right tabular', o.fin.net_profit < 0 && 'font-bold text-brand-red')}>{formatBRL(o.fin.net_profit)}</td>}
                    <td data-rotulo="Etapa" className="px-2 py-2"><span className={cn('rounded-sm px-1.5 py-0.5 text-[11px] font-bold', stageInfo(o.stage).chip)}>{stageInfo(o.stage).short}</span></td>
                    <td data-rotulo="Subestatus" className="px-2 py-2"><div className="flex flex-col gap-1">{o.subestatus_pedido && <span className="text-xs font-semibold">{SUBESTATUS_LABEL[o.subestatus_pedido]}</span>}<AvisoChip avisos={avisos?.get(o.id)} /></div></td>
                    <td data-rotulo="Previsão" className={cn('px-2 py-2 tabular', atrasado && 'font-black text-brand-red')}>{fmtData(o.due_date)}{atrasado && ' · atrasado'}</td>
                    <td data-rotulo="Entrega" className="px-2 py-2"><EntregaBadge order={o} /></td>
                    <td data-rotulo="WhatsApp" className="px-2 py-2"><JanelaBadge conversation={o.conversation} /></td>
                    <td data-rotulo="Nº fornecedor" className="px-2 py-2">{aba === 'rodar' ? <NumeroFornecedor order={o} /> : <span className="font-mono text-xs">{o.supplier_order_no || '-'}</span>}</td>
                    <td data-rotulo="Origem" className="max-w-[140px] px-2 py-2"><span className="line-clamp-2 text-xs text-muted-foreground">{origemPedidoLabel(o)}</span></td>
                    <td data-rotulo="SKUs" className="px-2 py-2"><div className="flex flex-wrap gap-1">{o.items.slice(0, 3).map((i, n) => <SkuBadge key={`${i.code}-${n}`} sku={i.code} />)}</div></td>
                  </tr>
                )
              })}
            </tbody>
          </table>
        )}
      </div>
    </div>
  )
}

/** Pedidos: lista de pedidos e, na outra aba, a fila da arte (pedidos pagos esperando a arte). */
export default function Orders() {
  const [params, setParams] = useSearchParams()
  const aba = params.get('aba') === 'arte' ? 'arte' : 'pedidos'
  return (
    <div className="flex h-full flex-col">
      <header className="px-4 pt-3"><h1 className="text-xl font-black">Pedidos</h1></header>
      <Tabs value={aba} onValueChange={(v) => setParams(v === 'pedidos' ? {} : { aba: v }, { replace: true })} className="flex min-h-0 flex-1 flex-col">
        <TabsList>
          <TabsTrigger value="pedidos">Pedidos</TabsTrigger>
          <TabsTrigger value="arte">Fila da arte</TabsTrigger>
        </TabsList>
        <TabsContent value="pedidos" className="p-0"><PedidosLista /></TabsContent>
        <TabsContent value="arte" className="p-0"><ArteQueue /></TabsContent>
      </Tabs>
    </div>
  )
}
