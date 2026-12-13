import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { CalendarDays, CheckCircle2, Globe, AtSign, MapPin, MessageCircle, PhoneCall, Plus, Radar, RefreshCw, Search, UserPlus } from 'lucide-react'
import { useMemo, useState } from 'react'
import { useNavigate } from 'react-router-dom'
import { Badge } from '@/components/ui/badge'
import { Button } from '@/components/ui/button'
import { EmptyState, ErrorState } from '@/components/ui/empty-state'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Select } from '@/components/ui/select'
import { Switch } from '@/components/ui/switch'
import { Modal, Sheet } from '@/components/ui/sheet'
import { Skeleton } from '@/components/ui/skeleton'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { invokeFunction } from '@/lib/api'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

type Filtro = 'pendentes_hoje' | 'retentativas' | 'ja_clientes' | 'bh_rmbh' | 'interior'
type Resultado = 'nao_atendeu' | 'pediu_whatsapp' | 'ja_fechou' | 'sem_interesse' | 'numero_invalido'

interface ItemFila {
  id: string
  evento_id: string
  nome_empresa: string
  segmento: string | null
  telefone_principal: string | null
  telefone_normalizado: string | null
  site: string | null
  instagram: string | null
  gancho_abertura: string | null
  ja_cliente: boolean
  status: 'fila' | 'retentar'
  tentativas: number
  evento_nome: string
  evento_cidade: string
  regiao_mg: 'bh_rmbh' | 'interior'
  data_inicio: string
  dias_ate_evento: number
  outros_eventos_ligados: number
  bloqueio_disparo: string | null
  bloqueio_texto: string | null
}

interface Evento {
  id: string
  nome: string
  cidade: string
  regiao_mg: 'bh_rmbh' | 'interior'
  local: string | null
  data_inicio: string
  data_fim: string | null
  url_oficial: string | null
  url_expositores: string | null
  fonte: string
  porte_estimado: string | null
  ultimo_erro: string | null
  status: 'novo' | 'aprovado' | 'extraindo' | 'pronto' | 'ignorado'
  qtd_expositores: number
  qtd_fila: number
  dias_ate_evento: number
}

interface Funil {
  eventos_novos: number
  eventos_aprovados: number
  expositores_fila: number
  ligacoes_semana: number
  whatsapp_abertos: number
  taxa_conversao_whatsapp: number
  pedidos_pagos_prospeccao: number
  disparos_total: number
  disparos_hoje: number
  limite_diario: number
  respostas_disparo: number
}

interface LigacaoRecente {
  id: string
  resultado: string
  observacao: string | null
  ligado_em: string
  prospeccao_expositores: { nome_empresa: string; prospeccao_eventos: { nome: string } | null } | null
}

const FILTROS: { id: Filtro; label: string }[] = [
  { id: 'pendentes_hoje', label: 'Pendentes hoje' },
  { id: 'retentativas', label: 'Retentativas' },
  { id: 'ja_clientes', label: 'Já clientes' },
  { id: 'bh_rmbh', label: 'BH/RMBH' },
  { id: 'interior', label: 'Interior MG' },
]

const RESULTADO_LABEL: Record<string, string> = {
  nao_atendeu: 'Não atendeu',
  pediu_whatsapp: 'Pediu WhatsApp',
  ja_fechou: 'Já fechou',
  sem_interesse: 'Sem interesse',
  numero_invalido: 'Número inválido',
  reagendado: 'Reagendado',
}

const STATUS_EVENTO: Record<string, { label: string; chip: string }> = {
  novo: { label: 'Novo', chip: 'bg-brand-cyan/20 text-foreground' },
  aprovado: { label: 'Aprovado', chip: 'bg-brand-yellow/30 text-foreground' },
  extraindo: { label: 'Buscando expositores', chip: 'bg-brand-magenta/15 text-foreground' },
  pronto: { label: 'Pronto', chip: 'bg-brand-green/15 text-foreground' },
}

const dataCurta = (iso: string) => iso.slice(8, 10) + '/' + iso.slice(5, 7)

function telBonito(norm: string | null, bruto: string | null): string {
  const d = (norm ?? '').replace(/^55/, '')
  if (d.length === 11) return `(${d.slice(0, 2)}) ${d.slice(2, 7)}-${d.slice(7)}`
  if (d.length === 10) return `(${d.slice(0, 2)}) ${d.slice(2, 6)}-${d.slice(6)}`
  return bruto ?? ''
}

function urgencia(dias: number): { texto: string; chip: string } {
  const texto = dias <= 0 ? 'Começa hoje' : dias === 1 ? 'Falta 1 dia' : `Faltam ${dias} dias`
  return { texto, chip: dias <= 7 ? 'bg-brand-red/15 text-brand-red' : dias <= 21 ? 'bg-brand-yellow/30 text-foreground' : 'bg-secondary text-foreground' }
}

const urlSegura = (u: string | null, base?: string) => {
  if (!u) return null
  const t = u.trim()
  if (/^https?:\/\//i.test(t)) return t
  return base ? base + t.replace(/^@/, '') : 'https://' + t
}

// ---------------------------------------------------------------------------------------------------------------------
// Aba 1: fila de ligações
// ---------------------------------------------------------------------------------------------------------------------
const TEMPLATE_PROSPECCAO = 'prospeccao_evento_b2b'

function CartaoLigacao({ item, onDone, onProspectar, templateStatus }: {
  item: ItemFila
  onDone: (r: Resultado, obs: string) => void | Promise<void>
  onProspectar: (item: ItemFila) => void | Promise<void>
  templateStatus: string | null
}) {
  const [obs, setObs] = useState('')
  const [ocupado, setOcupado] = useState(false)
  const u = urgencia(item.dias_ate_evento)
  const site = urlSegura(item.site)
  const insta = urlSegura(item.instagram, 'https://instagram.com/')
  const tel = item.telefone_normalizado

  const aprovado = templateStatus === 'APPROVED'
  // o botão só libera com template aprovado, telefone e nenhuma trava do banco (já prospectado, opt-out, conversa recente, limite diário)
  const aviso = item.bloqueio_texto
    ? item.bloqueio_texto
    : !aprovado
      ? `Template de prospecção ${templateStatus === 'PENDING' || !templateStatus ? 'aguardando aprovação da Meta' : `com status ${templateStatus}`}. Libera sozinho quando for aprovado (sincronize em Templates).`
      : null

  async function prospectar() {
    setOcupado(true)
    try {
      await onProspectar(item)
    } finally {
      setOcupado(false)
    }
  }

  async function registrar(r: Resultado) {
    setOcupado(true)
    try {
      await onDone(r, obs)
    } finally {
      setOcupado(false)
    }
  }

  return (
    <article className="min-w-0 space-y-3 rounded-lg border bg-card p-4">
      <header className="space-y-1.5">
        <div className="flex flex-wrap items-start justify-between gap-2">
          <h3 className="min-w-0 break-words text-lg font-black leading-tight">{item.nome_empresa}</h3>
          <Badge className={cn('shrink-0', u.chip)}>{u.texto}</Badge>
        </div>
        <div className="flex flex-wrap gap-1.5">
          {item.ja_cliente && <Badge className="bg-brand-green/15 text-foreground">Já é cliente</Badge>}
          <Badge className="bg-secondary text-foreground">{item.regiao_mg === 'bh_rmbh' ? 'BH/RMBH · retirada Praça Sete' : 'Interior MG · envio SEDEX/PAC'}</Badge>
          {item.status === 'retentar' && <Badge className="bg-brand-yellow/30 text-foreground">Retentativa</Badge>}
        </div>
        <p className="flex min-w-0 items-start gap-1.5 text-sm text-muted-foreground">
          <CalendarDays className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
          <span className="min-w-0 break-words">{item.evento_nome} · {item.evento_cidade} · {dataCurta(item.data_inicio)}</span>
        </p>
        {(item.tentativas > 0 || item.outros_eventos_ligados > 0) && (
          <p className="text-xs text-muted-foreground">
            {item.tentativas > 0 && `${item.tentativas} ${item.tentativas === 1 ? 'tentativa' : 'tentativas'} neste evento. `}
            {item.outros_eventos_ligados > 0 && `Já ligamos em ${item.outros_eventos_ligados} ${item.outros_eventos_ligados === 1 ? 'outro evento' : 'outros eventos'}.`}
          </p>
        )}
      </header>

      {item.gancho_abertura && <p className="rounded-md bg-secondary/70 p-3 text-sm leading-relaxed text-foreground/90">{item.gancho_abertura}</p>}

      <div className="flex flex-wrap gap-2">
        {tel ? (
          <Button asChild className="h-12 w-full min-w-0 basis-full text-base md:h-10 md:w-auto md:basis-0 md:flex-1">
            <a href={`tel:+${tel}`}><PhoneCall className="h-5 w-5" aria-hidden /> Ligar {telBonito(tel, item.telefone_principal)}</a>
          </Button>
        ) : (
          <p className="flex min-h-11 flex-1 items-center rounded-md border border-dashed px-3 text-sm text-muted-foreground">Sem telefone público. Confira o site ou o Instagram.</p>
        )}
        {insta && <Button asChild variant="outline" className="flex-1 md:flex-none"><a href={insta} target="_blank" rel="noopener noreferrer"><AtSign className="h-4 w-4" aria-hidden /> Instagram</a></Button>}
        {site && <Button asChild variant="outline" className="flex-1 md:flex-none"><a href={site} target="_blank" rel="noopener noreferrer"><Globe className="h-4 w-4" aria-hidden /> Site</a></Button>}
      </div>

      <div className="space-y-1.5">
        <Button className="h-12 w-full text-base md:h-10" variant="outline" disabled={ocupado || !tel || !!aviso} onClick={prospectar}>
          <MessageCircle className="h-5 w-5" aria-hidden /> Prospectar no WhatsApp (1 clique)
        </Button>
        {tel && aviso && <p className={cn('text-xs', item.bloqueio_disparo ? 'font-semibold text-brand-red' : 'text-muted-foreground')} role="note">{aviso}</p>}
      </div>

      <Input value={obs} onChange={(e) => setObs(e.target.value)} placeholder="Observação (opcional)" aria-label="Observação da ligação" maxLength={300} />

      <div className="grid grid-cols-2 gap-2">
        <Button variant="outline" disabled={ocupado} onClick={() => registrar('nao_atendeu')}>Não atendeu</Button>
        <Button disabled={ocupado || !tel} onClick={() => registrar('pediu_whatsapp')}>Pediu WhatsApp</Button>
        <Button variant="outline" disabled={ocupado} onClick={() => registrar('sem_interesse')}>Sem interesse</Button>
        <Button variant="outline" disabled={ocupado} onClick={() => registrar('ja_fechou')}>Já fechou</Button>
        <Button variant="ghost" className="col-span-2 text-muted-foreground" disabled={ocupado} onClick={() => registrar('numero_invalido')}>Número inválido</Button>
      </div>
    </article>
  )
}

function AbaFila({ eventos }: { eventos: Evento[] }) {
  const qc = useQueryClient()
  const toast = useToast()
  const navigate = useNavigate()
  const [filtro, setFiltro] = useState<Filtro>('pendentes_hoje')
  const [eventoId, setEventoId] = useState('')
  const [busca, setBusca] = useState('')

  const fila = useQuery({
    queryKey: ['prospeccao', 'fila', filtro, eventoId, busca],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('prospeccao_fila_listar', { p_filtro: filtro, p_evento_id: eventoId || null, p_busca: busca.trim() || null, p_limite: 60 })
      if (error) throw new Error(error.message)
      return (data ?? []) as ItemFila[]
    },
  })

  async function desfecho(item: ItemFila, resultado: Resultado, observacao: string) {
    const { data, error } = await supabase.rpc('prospeccao_registrar_ligacao', { p_expositor_id: item.id, p_resultado: resultado, p_observacao: observacao || null })
    if (error) {
      toast('error', error.message)
      return
    }
    const r = data as { conversation_id?: string; aviso?: string }
    qc.invalidateQueries({ queryKey: ['prospeccao'] })
    if (resultado === 'pediu_whatsapp' && r.conversation_id) {
      toast('ok', r.aviso ?? 'WhatsApp liberado. Abrindo a conversa.')
      navigate(`/inbox/${r.conversation_id}`)
    } else {
      toast('ok', resultado === 'nao_atendeu' ? 'Anotado. Volta para a fila em 2 dias úteis.' : 'Ligação registrada.')
    }
  }

  const tplStatus = useQuery({
    queryKey: ['prospeccao', 'template'],
    queryFn: async () => {
      const { data } = await supabase.from('templates_cache').select('status').eq('name', TEMPLATE_PROSPECCAO).eq('language', 'pt_BR').maybeSingle()
      return (data?.status as string | undefined) ?? null
    },
  })

  async function prospectar(item: ItemFila) {
    try {
      const r = await invokeFunction<{ mensagem?: string; aviso?: string }>('prospeccao-disparar', { acao: 'prospectar_whatsapp', expositor_id: item.id })
      toast('ok', r.aviso ?? r.mensagem ?? 'Prospecção enviada.')
    } catch (e) {
      toast('error', e instanceof Error ? e.message : 'Não foi possível enviar.')
    } finally {
      qc.invalidateQueries({ queryKey: ['prospeccao'] })
    }
  }

  const opcoesEvento = eventos.filter((e) => ['aprovado', 'pronto', 'extraindo'].includes(e.status) && e.qtd_expositores > 0)

  return (
    <div className="space-y-3">
      <div className="-mx-4 flex gap-2 overflow-x-auto px-4 pb-1 [scrollbar-width:none]" role="group" aria-label="Filtros da fila">
        {FILTROS.map((f) => (
          <button
            key={f.id}
            aria-pressed={filtro === f.id}
            onClick={() => setFiltro(f.id)}
            className={cn('min-h-11 shrink-0 rounded-full px-4 text-sm font-bold', filtro === f.id ? 'bg-ink text-white' : 'bg-secondary')}
          >
            {f.label}
          </button>
        ))}
      </div>
      <div className="grid gap-2 sm:grid-cols-2">
        <Select value={eventoId} onChange={(e) => setEventoId(e.target.value)} aria-label="Filtrar por evento">
          <option value="">Todos os eventos</option>
          {opcoesEvento.map((e) => <option key={e.id} value={e.id}>{e.nome} ({dataCurta(e.data_inicio)})</option>)}
        </Select>
        <div className="relative">
          <Search className="pointer-events-none absolute left-3 top-1/2 h-4 w-4 -translate-y-1/2 text-muted-foreground" aria-hidden />
          <Input className="pl-9" value={busca} onChange={(e) => setBusca(e.target.value)} placeholder="Buscar empresa ou telefone" aria-label="Buscar" />
        </div>
      </div>

      {fila.isLoading ? (
        <div className="space-y-3">{[0, 1].map((i) => <Skeleton key={i} className="h-72 w-full" />)}</div>
      ) : fila.error ? (
        <ErrorState message={(fila.error as Error).message} onRetry={() => fila.refetch()} />
      ) : !fila.data?.length ? (
        <EmptyState icon={PhoneCall} title="Nada para ligar agora">
          Aprove um evento na aba Eventos para buscar os expositores, ou ajuste os filtros.
        </EmptyState>
      ) : (
        <div className="grid gap-3 lg:grid-cols-2">
          {fila.data.map((item) => <CartaoLigacao key={item.id} item={item} onDone={(r, obs) => desfecho(item, r, obs)} onProspectar={prospectar} templateStatus={tplStatus.data ?? null} />)}
        </div>
      )}
    </div>
  )
}

// ---------------------------------------------------------------------------------------------------------------------
// Aba 2: eventos
// ---------------------------------------------------------------------------------------------------------------------
function NovoEvento({ open, onClose }: { open: boolean; onClose: () => void }) {
  const qc = useQueryClient()
  const toast = useToast()
  const vazio = { nome: '', cidade: '', data_inicio: '', data_fim: '', local: '', url_oficial: '', url_expositores: '' }
  const [f, setF] = useState(vazio)
  const salvar = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('prospeccao_evento_salvar', { p_evento: { ...f, fonte: 'manual' } })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; erro?: string }
      if (!r.ok) throw new Error(r.erro ?? 'Não foi possível salvar o evento.')
    },
    onSuccess: () => {
      qc.invalidateQueries({ queryKey: ['prospeccao'] })
      toast('ok', 'Evento cadastrado. Aprove para buscar os expositores.')
      setF(vazio)
      onClose()
    },
    onError: (e: Error) => toast('error', e.message),
  })
  const set = (k: keyof typeof vazio) => (e: { target: { value: string } }) => setF((p) => ({ ...p, [k]: e.target.value }))
  return (
    <Modal open={open} onOpenChange={(o) => !o && onClose()} title="Novo evento" description="Qualquer feira ou congresso de Minas Gerais.">
      <form className="space-y-3" onSubmit={(e) => { e.preventDefault(); salvar.mutate() }}>
        <div><Label htmlFor="ev-nome">Nome do evento</Label><Input id="ev-nome" required value={f.nome} onChange={set('nome')} /></div>
        <div><Label htmlFor="ev-cidade">Cidade (MG)</Label><Input id="ev-cidade" required value={f.cidade} onChange={set('cidade')} /></div>
        <div className="grid grid-cols-2 gap-2">
          <div><Label htmlFor="ev-ini">Início</Label><Input id="ev-ini" type="date" required value={f.data_inicio} onChange={set('data_inicio')} /></div>
          <div><Label htmlFor="ev-fim">Fim</Label><Input id="ev-fim" type="date" value={f.data_fim} onChange={set('data_fim')} /></div>
        </div>
        <div><Label htmlFor="ev-local">Local</Label><Input id="ev-local" value={f.local} onChange={set('local')} /></div>
        <div><Label htmlFor="ev-url">Site oficial</Label><Input id="ev-url" inputMode="url" value={f.url_oficial} onChange={set('url_oficial')} placeholder="https://" /></div>
        <div><Label htmlFor="ev-exp">Página de expositores</Label><Input id="ev-exp" inputMode="url" value={f.url_expositores} onChange={set('url_expositores')} placeholder="https://" /></div>
        <div className="flex justify-end gap-2 pt-1">
          <Button type="button" variant="outline" onClick={onClose}>Cancelar</Button>
          <Button type="submit" disabled={salvar.isPending}>Salvar evento</Button>
        </div>
      </form>
    </Modal>
  )
}

/** Cada linha: Empresa; telefone; site; instagram (separador ; ou tab ou |). Só dados comerciais públicos. */
function parseLista(texto: string) {
  return texto
    .split('\n')
    .map((l) => l.trim())
    .filter(Boolean)
    .map((l) => {
      const [nome, tel, site, insta] = l.split(/[;\t|]/).map((p) => p.trim())
      return { nome_empresa: nome, telefone_principal: tel || null, site: site || null, instagram: insta || null }
    })
    .filter((i) => i.nome_empresa)
}

function AdicionarExpositores({ evento, onClose }: { evento: Evento | null; onClose: () => void }) {
  const qc = useQueryClient()
  const toast = useToast()
  const [modo, setModo] = useState<'um' | 'lista'>('um')
  const [um, setUm] = useState({ nome_empresa: '', telefone_principal: '', site: '', instagram: '', segmento: '' })
  const [lista, setLista] = useState('')
  const itens = modo === 'um' ? (um.nome_empresa.trim() ? [{ ...um }] : []) : parseLista(lista)
  const importar = useMutation({
    mutationFn: async () => {
      const { data, error } = await supabase.rpc('prospeccao_expositores_importar_lote', { p_evento_id: evento!.id, p_itens: itens })
      if (error) throw new Error(error.message)
      return data as { recebidos: number; novos: number }
    },
    onSuccess: (r) => {
      qc.invalidateQueries({ queryKey: ['prospeccao'] })
      toast('ok', `${r.novos} ${r.novos === 1 ? 'expositor novo' : 'expositores novos'} na fila.`)
      setUm({ nome_empresa: '', telefone_principal: '', site: '', instagram: '', segmento: '' })
      setLista('')
      onClose()
    },
    onError: (e: Error) => toast('error', e.message),
  })
  return (
    <Sheet open={!!evento} onOpenChange={(o) => !o && onClose()} title="Adicionar expositores" description={evento ? `${evento.nome} · ${evento.cidade}` : undefined}>
      <div className="min-h-0 flex-1 space-y-3 overflow-y-auto p-4">
        <div className="flex gap-1" role="group" aria-label="Modo de cadastro">
          {(['um', 'lista'] as const).map((m) => (
            <button key={m} aria-pressed={modo === m} onClick={() => setModo(m)} className={cn('min-h-11 flex-1 rounded-sm px-3 text-sm font-bold', modo === m ? 'bg-ink text-white' : 'bg-secondary')}>
              {m === 'um' ? 'Um expositor' : 'Colar lista'}
            </button>
          ))}
        </div>
        {modo === 'um' ? (
          <div className="space-y-3">
            <div><Label htmlFor="ex-nome">Empresa</Label><Input id="ex-nome" value={um.nome_empresa} onChange={(e) => setUm({ ...um, nome_empresa: e.target.value })} /></div>
            <div><Label htmlFor="ex-tel">Telefone comercial</Label><Input id="ex-tel" inputMode="tel" value={um.telefone_principal} onChange={(e) => setUm({ ...um, telefone_principal: e.target.value })} /></div>
            <div><Label htmlFor="ex-seg">Segmento</Label><Input id="ex-seg" value={um.segmento} onChange={(e) => setUm({ ...um, segmento: e.target.value })} /></div>
            <div><Label htmlFor="ex-site">Site</Label><Input id="ex-site" inputMode="url" value={um.site} onChange={(e) => setUm({ ...um, site: e.target.value })} /></div>
            <div><Label htmlFor="ex-ig">Instagram comercial</Label><Input id="ex-ig" value={um.instagram} onChange={(e) => setUm({ ...um, instagram: e.target.value })} placeholder="@empresa" /></div>
          </div>
        ) : (
          <div className="space-y-2">
            <Label htmlFor="ex-lista">Uma empresa por linha: nome; telefone; site; instagram</Label>
            <Textarea id="ex-lista" rows={10} value={lista} onChange={(e) => setLista(e.target.value)} placeholder={'Padaria Exemplo; (31) 3333-4444; padaria.com.br; @padaria\nMóveis Teste; 31 98888-7777'} />
            <p className="text-xs text-muted-foreground">Só dados comerciais públicos divulgados pela própria empresa. Máximo de 200 por vez.</p>
          </div>
        )}
      </div>
      <footer className="flex shrink-0 items-center justify-between gap-2 border-t bg-card p-3">
        <span className="text-sm text-muted-foreground">{itens.length} {itens.length === 1 ? 'empresa' : 'empresas'}</span>
        <Button disabled={!itens.length || importar.isPending} onClick={() => importar.mutate()}><UserPlus className="h-4 w-4" aria-hidden /> Colocar na fila</Button>
      </footer>
    </Sheet>
  )
}

type ConfigAuto = {
  auto_aprovar: boolean
  max_extracoes_dia: number
  extracoes_hoje: number
  disparo_automatico: boolean
  limite_disparos_dia: number
  disparos_hoje: number
  estoque_celulares: number
  template_status: string
  circuito_motivo: string | null
}

function PainelAutomacao() {
  const qc = useQueryClient()
  const toast = useToast()
  const cfg = useQuery({
    queryKey: ['prospeccao', 'config'],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('prospeccao_config_ler')
      if (error) throw new Error(error.message)
      return data as ConfigAuto
    },
  })
  const salvar = useMutation({
    mutationFn: async (v: { auto: boolean; max: number; disparo: boolean; limite: number }) => {
      const { error } = await supabase.rpc('prospeccao_config_salvar', {
        p_auto_aprovar: v.auto,
        p_max_extracoes_dia: v.max,
        p_disparo_automatico: v.disparo,
        p_limite_disparos_dia: v.limite,
      })
      if (error) throw new Error(error.message)
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: ['prospeccao', 'config'] }),
    onError: (e: Error) => toast('error', e.message),
  })
  const c = cfg.data
  if (!c) return null
  const base = { auto: c.auto_aprovar, max: c.max_extracoes_dia, disparo: c.disparo_automatico, limite: c.limite_disparos_dia }
  const aprovado = c.template_status === 'APPROVED'
  return (
    <section className="space-y-3 rounded-lg border bg-card p-4" aria-label="Automação da prospecção">
      <div className="flex flex-wrap items-center gap-x-6 gap-y-3">
        <label className="flex min-w-0 items-center gap-3 text-sm font-bold">
          <Switch checked={c.auto_aprovar} onCheckedChange={(v) => salvar.mutate({ ...base, auto: v })} aria-label="Buscar expositores automaticamente" />
          Buscar expositores automaticamente
        </label>
        <label className="flex min-w-0 items-center gap-2 text-sm">
          <span className="text-muted-foreground">Eventos por dia</span>
          <Select className="w-24" value={String(c.max_extracoes_dia)} onChange={(e) => salvar.mutate({ ...base, max: Number(e.target.value) })} aria-label="Limite de eventos por dia">
            {[1, 2, 4, 6, 10, 20].map((n) => <option key={n} value={n}>{n}</option>)}
          </Select>
        </label>
        <p className="min-w-0 text-sm text-muted-foreground">Hoje: {c.extracoes_hoje} de {c.max_extracoes_dia}. O radar roda todo dia às 6h; pula o dia se a fila já tiver 40 celulares (hoje: {c.estoque_celulares}).</p>
      </div>
      <div className="flex flex-wrap items-center gap-x-6 gap-y-3 border-t pt-3">
        <label className="flex min-w-0 items-center gap-3 text-sm font-bold">
          <Switch checked={c.disparo_automatico} onCheckedChange={(v) => salvar.mutate({ ...base, disparo: v })} aria-label="Disparo automático" />
          Disparo automático
        </label>
        <label className="flex min-w-0 items-center gap-2 text-sm">
          <span className="text-muted-foreground">Limite de disparos por dia</span>
          <Input
            type="number"
            min={1}
            max={20}
            className="w-20"
            defaultValue={c.limite_disparos_dia}
            key={c.limite_disparos_dia}
            aria-label="Limite de disparos por dia"
            onBlur={(e) => {
              const n = Math.min(20, Math.max(1, Number(e.target.value) || 1))
              if (n !== c.limite_disparos_dia) salvar.mutate({ ...base, limite: n })
            }}
          />
        </label>
        <p className="min-w-0 text-sm text-muted-foreground">
          Hoje: {c.disparos_hoje} de {c.limite_disparos_dia}. Segunda a sexta, das 9h às 17h30, um expositor a cada 25 minutos, só celular.
        </p>
      </div>
      {!aprovado && (
        <p className="text-sm text-muted-foreground">O modelo de mensagem ainda não foi aprovado pela Meta ({c.template_status}). O disparo automático só começa depois da aprovação.</p>
      )}
      {c.circuito_motivo && (
        <p className="text-sm font-bold text-destructive" role="alert">Disparo automático pausado: {c.circuito_motivo}</p>
      )}
    </section>
  )
}

function AbaEventos({ eventos, carregando }: { eventos: Evento[]; carregando: boolean }) {
  const qc = useQueryClient()
  const toast = useToast()
  const [novo, setNovo] = useState(false)
  const [adicionar, setAdicionar] = useState<Evento | null>(null)
  const refresh = () => qc.invalidateQueries({ queryKey: ['prospeccao'] })

  const radar = useMutation({
    mutationFn: () => invokeFunction<{ mensagem?: string }>('prospeccao-disparar', { acao: 'rodar_radar' }),
    onSuccess: (r) => toast('ok', r.mensagem ?? 'Radar iniciado.'),
    onError: (e: Error) => toast('error', e.message),
  })
  const extrair = useMutation({
    mutationFn: (id: string) => invokeFunction('prospeccao-disparar', { acao: 'extrair_expositores', evento_id: id }),
    onSuccess: () => toast('ok', 'Buscando os expositores. Aparecem na fila em alguns minutos.'),
    onError: (e: Error) => toast('error', e.message),
    onSettled: refresh,
  })
  const decidir = useMutation({
    mutationFn: async ({ id, decisao }: { id: string; decisao: 'aprovar' | 'ignorar' }) => {
      const { error } = await supabase.rpc('prospeccao_evento_decidir', { p_evento_id: id, p_decisao: decisao })
      if (error) throw new Error(error.message)
      if (decisao === 'aprovar') await extrair.mutateAsync(id).catch(() => undefined)
    },
    onSettled: refresh,
    onError: (e: Error) => toast('error', e.message),
  })

  const novos = eventos.filter((e) => e.status === 'novo')
  const andamento = eventos.filter((e) => ['aprovado', 'extraindo', 'pronto'].includes(e.status))

  const linhaInfo = (e: Evento) => (
    <p className="flex min-w-0 items-start gap-1.5 text-sm text-muted-foreground">
      <MapPin className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
      <span className="min-w-0 break-words">
        {e.cidade}{e.local ? ` · ${e.local}` : ''} · {dataCurta(e.data_inicio)}{e.data_fim && e.data_fim !== e.data_inicio ? ` a ${dataCurta(e.data_fim)}` : ''}
      </span>
    </p>
  )

  return (
    <div className="space-y-5">
      <div className="flex flex-wrap gap-2">
        <Button onClick={() => radar.mutate()} disabled={radar.isPending}><Radar className="h-4 w-4" aria-hidden /> Rodar radar agora</Button>
        <Button variant="outline" onClick={() => setNovo(true)}><Plus className="h-4 w-4" aria-hidden /> Novo evento</Button>
      </div>

      <PainelAutomacao />

      {carregando ? <Skeleton className="h-40 w-full" /> : (
        <>
          <section className="space-y-2" aria-labelledby="sec-curadoria">
            <h2 id="sec-curadoria" className="text-sm font-black uppercase tracking-wide text-muted-foreground">Novos, aguardando a busca ({novos.length})</h2>
            {!novos.length ? <p className="rounded-md border border-dashed p-4 text-sm text-muted-foreground">Nenhum evento novo. O radar roda todo dia às 6h e os eventos são aprovados sozinhos até o limite diário.</p> : (
              <div className="grid gap-3 lg:grid-cols-2">
                {novos.map((e) => (
                  <article key={e.id} className="min-w-0 space-y-2 rounded-lg border bg-card p-4">
                    <h3 className="break-words text-base font-black leading-snug">{e.nome}</h3>
                    {linhaInfo(e)}
                    <div className="flex flex-wrap gap-1.5">
                      <Badge className="bg-secondary text-foreground">{e.regiao_mg === 'bh_rmbh' ? 'BH/RMBH' : 'Interior MG'}</Badge>
                      <Badge className="bg-secondary text-foreground">Fonte: {e.fonte}</Badge>
                      {e.porte_estimado && <Badge className="bg-secondary text-foreground">Porte {e.porte_estimado}</Badge>}
                    </div>
                    {e.url_oficial && <a href={urlSegura(e.url_oficial) ?? '#'} target="_blank" rel="noopener noreferrer" className="inline-flex min-h-11 items-center text-sm font-semibold text-link underline-offset-4 hover:underline">Ver página oficial</a>}
                    <div className="grid grid-cols-2 gap-2">
                      <Button className="col-span-2 sm:col-span-1" disabled={decidir.isPending} onClick={() => decidir.mutate({ id: e.id, decisao: 'aprovar' })}><CheckCircle2 className="h-4 w-4" aria-hidden /> Aprovar e buscar expositores</Button>
                      <Button variant="outline" className="col-span-2 sm:col-span-1" disabled={decidir.isPending} onClick={() => decidir.mutate({ id: e.id, decisao: 'ignorar' })}>Ignorar</Button>
                    </div>
                  </article>
                ))}
              </div>
            )}
          </section>

          <section className="space-y-2" aria-labelledby="sec-andamento">
            <h2 id="sec-andamento" className="text-sm font-black uppercase tracking-wide text-muted-foreground">Em andamento e prontos ({andamento.length})</h2>
            {!andamento.length ? <p className="rounded-md border border-dashed p-4 text-sm text-muted-foreground">Aprove um evento acima para começar.</p> : (
              <div className="grid gap-3 lg:grid-cols-2">
                {andamento.map((e) => {
                  const st = STATUS_EVENTO[e.status]
                  return (
                    <article key={e.id} className="min-w-0 space-y-2 rounded-lg border bg-card p-4">
                      <div className="flex flex-wrap items-start justify-between gap-2">
                        <h3 className="min-w-0 break-words text-base font-black leading-snug">{e.nome}</h3>
                        <Badge className={cn('shrink-0', st.chip)}>{st.label}</Badge>
                      </div>
                      {linhaInfo(e)}
                      <p className="text-sm"><b className="tabular">{e.qtd_expositores}</b> expositores · <b className="tabular">{e.qtd_fila}</b> na fila</p>
                      {e.ultimo_erro && <p role="alert" className="rounded-md bg-brand-red/10 p-2 text-sm text-foreground">{e.ultimo_erro}</p>}
                      <div className="grid grid-cols-2 gap-2">
                        {(e.status === 'aprovado' || e.status === 'pronto') && (
                          <Button variant="outline" disabled={extrair.isPending} onClick={() => extrair.mutate(e.id)}><RefreshCw className="h-4 w-4" aria-hidden /> {e.ultimo_erro ? 'Tentar extração novamente' : 'Buscar de novo'}</Button>
                        )}
                        <Button variant="outline" onClick={() => setAdicionar(e)}><Plus className="h-4 w-4" aria-hidden /> Adicionar expositores</Button>
                      </div>
                    </article>
                  )
                })}
              </div>
            )}
          </section>
        </>
      )}
      <NovoEvento open={novo} onClose={() => setNovo(false)} />
      <AdicionarExpositores evento={adicionar} onClose={() => setAdicionar(null)} />
    </div>
  )
}

// ---------------------------------------------------------------------------------------------------------------------
// Aba 3: resultado
// ---------------------------------------------------------------------------------------------------------------------
function AbaResultado() {
  const funil = useQuery({
    queryKey: ['prospeccao', 'funil'],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('prospeccao_resumo_funil')
      if (error) throw new Error(error.message)
      return data as Funil
    },
  })
  const recentes = useQuery({
    queryKey: ['prospeccao', 'ligacoes'],
    queryFn: async () => {
      const { data, error } = await supabase
        .from('prospeccao_ligacoes')
        .select('id, resultado, observacao, ligado_em, prospeccao_expositores(nome_empresa, prospeccao_eventos(nome))')
        .order('ligado_em', { ascending: false })
        .limit(30)
      if (error) throw new Error(error.message)
      return (data ?? []) as unknown as LigacaoRecente[]
    },
  })
  const f = funil.data
  const cards: [string, string | number][] = f
    ? [
        ['Eventos aprovados', f.eventos_aprovados],
        ['Expositores na fila', f.expositores_fila],
        ['Ligações na semana', f.ligacoes_semana],
        ['WhatsApp aberto', f.whatsapp_abertos],
        ['Taxa de conversão', `${String(f.taxa_conversao_whatsapp).replace('.', ',')}%`],
        ['Pedidos pagos', f.pedidos_pagos_prospeccao],
        ['Disparos de 1 clique', f.disparos_total],
        ['Disparos hoje', `${f.disparos_hoje} de ${f.limite_diario}`],
        ['Responderam ao disparo', f.respostas_disparo],
      ]
    : []
  return (
    <div className="space-y-5">
      {funil.error ? <ErrorState message={(funil.error as Error).message} onRetry={() => funil.refetch()} /> : (
        <div className="grid grid-cols-2 gap-3 md:grid-cols-3">
          {funil.isLoading ? [0, 1, 2, 3, 4, 5, 6, 7, 8].map((i) => <Skeleton key={i} className="h-24" />) : cards.map(([rotulo, valor]) => (
            <div key={rotulo} className="min-w-0 rounded-lg border bg-card p-4">
              <p className="tabular text-3xl font-black">{valor}</p>
              <p className="text-sm text-muted-foreground">{rotulo}</p>
            </div>
          ))}
        </div>
      )}
      <section className="space-y-2" aria-labelledby="sec-ligacoes">
        <h2 id="sec-ligacoes" className="text-sm font-black uppercase tracking-wide text-muted-foreground">Últimas ligações</h2>
        {recentes.isLoading ? <Skeleton className="h-32 w-full" /> : !recentes.data?.length ? (
          <p className="rounded-md border border-dashed p-4 text-sm text-muted-foreground">Nenhuma ligação registrada ainda.</p>
        ) : (
          <ul className="divide-y rounded-lg border bg-card">
            {recentes.data.map((l) => (
              <li key={l.id} className="min-w-0 space-y-0.5 p-3">
                <div className="flex flex-wrap items-center justify-between gap-2">
                  <span className="min-w-0 break-words font-semibold">{l.prospeccao_expositores?.nome_empresa ?? 'Empresa'}</span>
                  <Badge className="bg-secondary text-foreground">{RESULTADO_LABEL[l.resultado] ?? l.resultado}</Badge>
                </div>
                <p className="text-xs text-muted-foreground">
                  {l.prospeccao_expositores?.prospeccao_eventos?.nome} · {new Date(l.ligado_em).toLocaleString('pt-BR', { day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit' })}
                </p>
                {l.observacao && <p className="break-words text-sm">{l.observacao}</p>}
              </li>
            ))}
          </ul>
        )}
      </section>
    </div>
  )
}

export default function Prospeccao() {
  const eventos = useQuery({
    queryKey: ['prospeccao', 'eventos'],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('prospeccao_eventos_listar')
      if (error) throw new Error(error.message)
      return (data ?? []) as Evento[]
    },
  })
  const lista = useMemo(() => eventos.data ?? [], [eventos.data])
  const novos = lista.filter((e) => e.status === 'novo').length
  return (
    <div className="flex h-full flex-col">
      <header className="border-b px-4 py-3">
        <h1 className="text-xl font-black">Prospecção</h1>
        <p className="text-sm text-muted-foreground">Feiras e eventos de Minas: ligue para os expositores ou prospecte com 1 clique; quem responder cai na Laura.</p>
      </header>
      <Tabs defaultValue="fila" className="flex min-h-0 flex-1 flex-col">
        <TabsList>
          <TabsTrigger value="fila">Fila de ligações</TabsTrigger>
          <TabsTrigger value="eventos">Eventos{novos ? ` (${novos})` : ''}</TabsTrigger>
          <TabsTrigger value="resultado">Resultado</TabsTrigger>
        </TabsList>
        <TabsContent value="fila"><AbaFila eventos={lista} /></TabsContent>
        <TabsContent value="eventos"><AbaEventos eventos={lista} carregando={eventos.isLoading} /></TabsContent>
        <TabsContent value="resultado"><AbaResultado /></TabsContent>
      </Tabs>
    </div>
  )
}
