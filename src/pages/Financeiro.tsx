import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { Pencil, Plus, Trash2, Wallet } from 'lucide-react'
import { useMemo, useState, type FormEvent } from 'react'
import { useSearchParams } from 'react-router-dom'
import { ContaFinanceira } from '@/features/financeiro/ContaFinanceira'
import { useAuth } from '@/auth/AuthProvider'
import Payments from '@/pages/Payments'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { Button } from '@/components/ui/button'
import { EmptyState } from '@/components/ui/empty-state'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Select } from '@/components/ui/select'
import { Skeleton } from '@/components/ui/skeleton'
import { Modal } from '@/components/ui/sheet'
import { useToast } from '@/components/ui/toast'
import { formatBRL, parseMoney } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

type Tipo = 'receita' | 'despesa' | 'retirada_socio'
type Resumo = {
  pedidos: { pedidos: number; faturamento: number; custo: number; impostos: number; taxas: number; lucro: number; sem_nota: number }
  manual: { receitas: number; despesas: number }
  categorias: { categoria: string; tipo: Tipo; total: number }[]
  meses: { mes: string; lucro_pedidos: number; receitas: number; despesas: number; retiradas: number }[]
  anuncios: { meta_real: number; manual_extra: number; lancamentos_ignorados: number; total: number }
  lucro_operacional: number
  retiradas: number
  resultado_apos_retiradas: number
  resultado: number
}
type Lancamento = { origem: string; id: string; tipo: Tipo; categoria: string; descricao: string | null; valor: number; data: string; competencia: string | null; pago: boolean }
type Base = 'competencia' | 'caixa'
const ROTULO_TIPO: Record<Tipo, string> = { receita: 'Receita', despesa: 'Despesa', retirada_socio: 'Retirada de sócio' }
const CATEGORIAS_RETIRADA = ['Pró-labore', 'Distribuição de lucros']

const ROTULO_ORIGEM: Record<string, string> = { pedido: 'automático', taxa: 'automático', estorno: 'automático', custo: 'custo pago', imposto: 'imposto pago', abertura: 'abertura' }
const CATEGORIAS_DESPESA = ['Fornecedor', 'Frete e entrega', 'Anúncios', 'Ferramentas e sistemas', 'Impostos', 'Aluguel e contas', 'Outros']
const CATEGORIAS_RECEITA = ['Venda no balcão', 'Serviço de arte', 'Marketplace', 'Outros']

const iso = (d: Date) => d.toISOString().slice(0, 10)
function periodo(chave: string): { de: string; ate: string } {
  const hoje = new Date()
  if (chave === 'mes_passado') return { de: iso(new Date(hoje.getFullYear(), hoje.getMonth() - 1, 1)), ate: iso(new Date(hoje.getFullYear(), hoje.getMonth(), 0)) }
  if (chave === '30d') return { de: iso(new Date(Date.now() - 29 * 86_400_000)), ate: iso(hoje) }
  if (chave === 'ano') return { de: iso(new Date(hoje.getFullYear(), 0, 1)), ate: iso(hoje) }
  return { de: iso(new Date(hoje.getFullYear(), hoje.getMonth(), 1)), ate: iso(hoje) }
}

function Tile({ label, value, tone, children }: { label: string; value: string; tone?: 'bom' | 'ruim'; children?: React.ReactNode }) {
  return (
    <div className="rounded-md border bg-card p-3">
      <p className="text-[11px] font-bold uppercase tracking-wide text-muted-foreground">{label}</p>
      <p className={cn('mt-1 text-xl font-black tabular', tone === 'bom' && 'text-brand-green', tone === 'ruim' && 'text-brand-red')}>{value}</p>
      {children}
    </div>
  )
}

function ResumoFinanceiro() {
  const toast = useToast()
  const qc = useQueryClient()
  const [chave, setChave] = useState('mes')
  const [base, setBase] = useState<Base>('competencia')
  const { de, ate } = useMemo(() => periodo(chave), [chave])
  const [form, setForm] = useState<{ id?: string; tipo: Tipo; categoria: string; descricao: string; valor: string; data: string; competencia: string } | null>(null)

  const resumo = useQuery({
    queryKey: ['financeiro', 'resumo', de, ate, base],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('financeiro_resumo', { p_de: de, p_ate: ate, p_base: base })
      if (error) throw new Error(error.message)
      return data as Resumo
    },
  })
  const lancamentos = useQuery({
    queryKey: ['financeiro', 'lancamentos', de, ate, base],
    queryFn: async () => {
      const campo = base === 'competencia' ? 'competencia' : 'data'
      const ini = base === 'competencia' ? `${de.slice(0, 7)}-01` : de
      const { data, error } = await supabase.from('financeiro_lancamentos').select('*').gte(campo, ini).lte(campo, ate).order('data', { ascending: false }).order('criado_em', { ascending: false })
      if (error) throw new Error(error.message)
      return (data ?? []) as Lancamento[]
    },
  })
  const refresh = () => qc.invalidateQueries({ queryKey: ['financeiro'] })

  const salvar = useMutation({
    mutationFn: async (f: NonNullable<typeof form>) => {
      const valor = parseMoney(f.valor)
      if (!(valor > 0)) throw new Error('Informe um valor maior que zero.')
      if (!f.categoria.trim()) throw new Error('Escolha ou escreva uma categoria.')
      const linha = { tipo: f.tipo, categoria: f.categoria.trim(), descricao: f.descricao.trim() || null, valor, data: f.data, competencia: f.competencia ? `${f.competencia}-01` : null }
      const { error } = f.id ? await supabase.from('financeiro_lancamentos').update(linha).eq('id', f.id) : await supabase.from('financeiro_lancamentos').insert(linha)
      if (error) throw new Error(error.message)
    },
    onSuccess: () => { setForm(null); refresh(); toast('ok', 'Lançamento salvo.') },
    onError: (e: Error) => toast('error', e.message),
  })
  const excluir = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.from('financeiro_lancamentos').delete().eq('id', id)
      if (error) throw new Error(error.message)
    },
    onSuccess: refresh,
    onError: (e: Error) => toast('error', e.message),
  })

  const r = resumo.data
  const novo = (tipo: Tipo) => setForm({ tipo, categoria: tipo === 'retirada_socio' ? 'Pró-labore' : '', descricao: '', valor: '', data: iso(new Date()), competencia: iso(new Date()).slice(0, 7) })
  const maxMes = Math.max(1, ...(r?.meses ?? []).map((m) => Math.max(Math.abs(m.lucro_pedidos + m.receitas - m.despesas - m.retiradas), m.despesas)))

  return (
    <div className="flex h-full flex-col">
      <header className="flex flex-wrap items-center justify-end gap-2 border-b px-4 py-3">
        <div className="flex flex-wrap items-center gap-2">
          <Select aria-label="Período" className="w-44" value={chave} onChange={(e) => setChave(e.target.value)}>
            <option value="mes">Este mês</option>
            <option value="mes_passado">Mês passado</option>
            <option value="30d">Últimos 30 dias</option>
            <option value="ano">Este ano</option>
          </Select>
          <Select aria-label="Base do resultado" className="w-44" value={base} onChange={(e) => setBase(e.target.value as Base)}>
            <option value="competencia">Por competência</option>
            <option value="caixa">Por caixa (data)</option>
          </Select>
          <Button size="sm" variant="outline" onClick={() => novo('receita')}><Plus className="h-4 w-4" /> Receita</Button>
          <Button size="sm" variant="outline" onClick={() => novo('retirada_socio')}><Plus className="h-4 w-4" /> Retirada</Button>
          <Button size="sm" onClick={() => novo('despesa')}><Plus className="h-4 w-4" /> Despesa</Button>
        </div>
      </header>

      <div className="min-h-0 flex-1 space-y-5 overflow-y-auto p-4">
        {resumo.isLoading ? (
          <div className="grid grid-cols-2 gap-3 lg:grid-cols-4">{[0, 1, 2, 3, 4, 5, 6, 7].map((i) => <Skeleton key={i} className="h-20" />)}</div>
        ) : resumo.error ? (
          <p className="text-sm text-brand-red">Não foi possível carregar o financeiro (só o dono tem acesso).</p>
        ) : r && (
          <>
            <section aria-label="Resumo" className="grid grid-cols-2 gap-3 lg:grid-cols-4">
              <Tile label="Faturamento (pedidos pagos)" value={formatBRL(r.pedidos.faturamento)}><p className="text-xs text-muted-foreground">{r.pedidos.pedidos} pedido(s)</p></Tile>
              <Tile label="Recebido líquido" value={formatBRL(r.pedidos.faturamento - r.pedidos.taxas)} tone="bom"><p className="text-xs text-muted-foreground">pedidos pagos menos a taxa do Mercado Pago ({formatBRL(r.pedidos.taxas)})</p></Tile>
              <Tile label="Custo dos pedidos" value={formatBRL(r.pedidos.custo)} />
              <Tile label="Impostos (só notas emitidas)" value={formatBRL(r.pedidos.impostos)}><p className="text-xs text-muted-foreground">{r.pedidos.sem_nota > 0 ? `${r.pedidos.sem_nota} pedido(s) sem nota ficam fora` : 'todos os pedidos têm nota'}</p></Tile>
              <Tile label="Lucro líquido dos pedidos" value={formatBRL(r.pedidos.lucro)} tone="bom" />
              <Tile label="Outras receitas" value={formatBRL(r.manual.receitas)} />
              <Tile label="Despesas operacionais" value={formatBRL(r.manual.despesas)} tone={r.manual.despesas > 0 ? 'ruim' : undefined} />
              <Tile label="Anúncios (gasto real da Meta)" value={formatBRL(r.anuncios.total)} tone={r.anuncios.total > 0 ? 'ruim' : undefined}>
                <p className="text-xs text-muted-foreground">{r.anuncios.lancamentos_ignorados > 0 ? `${formatBRL(r.anuncios.lancamentos_ignorados)} lançados à mão em "Anúncios" não entram de novo` : 'vem da conta de anúncios, sem lançamento manual'}</p>
              </Tile>
            </section>

            <section aria-label="Resultado em três linhas" className="grid grid-cols-1 gap-3 md:grid-cols-3">
              <Tile label="Lucro operacional" value={formatBRL(r.lucro_operacional)} tone={r.lucro_operacional >= 0 ? 'bom' : 'ruim'}>
                <p className="text-xs text-muted-foreground">lucro dos pedidos + receitas - despesas operacionais - anúncios</p>
              </Tile>
              <Tile label="Retiradas dos sócios" value={formatBRL(r.retiradas)}><p className="text-xs text-muted-foreground">pró-labore e distribuição, fora das despesas</p></Tile>
              <Tile label="Resultado após retiradas" value={formatBRL(r.resultado_apos_retiradas)} tone={r.resultado_apos_retiradas >= 0 ? 'bom' : 'ruim'}>
                <p className="text-xs text-muted-foreground">{base === 'competencia' ? 'lançamentos pelo mês de competência' : 'lançamentos pela data do pagamento'}</p>
              </Tile>
            </section>

            <ContaFinanceira />

            <section aria-label="Últimos meses" className="rounded-md border bg-card p-4">
              <h2 className="mb-3 text-base font-black">Resultado nos últimos 6 meses</h2>
              <ul className="space-y-2">
                {r.meses.map((m) => {
                  const res = m.lucro_pedidos + m.receitas - m.despesas - m.retiradas
                  return (
                    <li key={m.mes} className="grid grid-cols-[4.5rem_1fr_6.5rem] items-center gap-2 text-sm">
                      <span className="tabular text-muted-foreground">{m.mes.slice(5)}/{m.mes.slice(2, 4)}</span>
                      <span className="h-3 overflow-hidden rounded-sm bg-secondary" role="img" aria-label={`Resultado de ${m.mes}: ${formatBRL(res)}`}>
                        <span className={cn('block h-full rounded-sm', res >= 0 ? 'bg-brand-green' : 'bg-brand-red')} style={{ width: `${Math.max(2, (Math.abs(res) / maxMes) * 100)}%` }} />
                      </span>
                      <span className={cn('text-right font-bold tabular', res < 0 && 'text-brand-red')}>{formatBRL(res)}</span>
                    </li>
                  )
                })}
              </ul>
            </section>

            {r.categorias.length > 0 && (
              <section aria-label="Por categoria" className="rounded-md border bg-card p-4">
                <h2 className="mb-2 text-base font-black">Lançamentos manuais por categoria</h2>
                <ul className="divide-y text-sm">
                  {r.categorias.map((c) => (
                    <li key={`${c.tipo}-${c.categoria}`} className="flex items-center justify-between gap-2 py-1.5">
                      <span>{c.categoria} <span className="text-xs text-muted-foreground">({c.tipo === 'receita' ? 'receita' : c.tipo === 'retirada_socio' ? 'retirada' : 'despesa'})</span></span>
                      <span className={cn('font-bold tabular', c.tipo !== 'receita' && 'text-brand-red')}>{formatBRL(c.total)}</span>
                    </li>
                  ))}
                </ul>
              </section>
            )}
          </>
        )}

        <section aria-label="Lançamentos">
          <h2 className="mb-2 text-base font-black">Extrato do período (todas as entradas e saídas)</h2>
          {lancamentos.isLoading ? (
            <Skeleton className="h-24" />
          ) : (lancamentos.data ?? []).length === 0 ? (
            <EmptyState icon={Wallet} title="Nenhum lançamento neste período">Use os botões Receita e Despesa para registrar o que entra e sai além dos pedidos.</EmptyState>
          ) : (
            <ul className="divide-y rounded-md border">
              {lancamentos.data!.map((l) => (
                <li key={l.id} className="flex flex-wrap items-center justify-between gap-2 px-3 py-2 text-sm">
                  <div className="min-w-0">
                    <p className="font-semibold">{l.categoria}{l.descricao ? ` · ${l.descricao}` : ''}{l.origem !== 'manual' && <span className="ml-2 rounded-sm bg-secondary px-1.5 py-0.5 text-[10px] font-bold uppercase tracking-wide text-muted-foreground">{ROTULO_ORIGEM[l.origem] ?? l.origem}</span>}</p>
                    <p className="text-xs text-muted-foreground">{new Date(l.data + 'T12:00').toLocaleDateString('pt-BR')} · {ROTULO_TIPO[l.tipo]}{l.competencia && l.competencia.slice(0, 7) !== l.data.slice(0, 7) ? ` · competência ${l.competencia.slice(5, 7)}/${l.competencia.slice(0, 4)}` : ''}</p>
                  </div>
                  <div className="flex items-center gap-1">
                    <span className={cn('mr-2 font-bold tabular', l.tipo !== 'receita' && 'text-brand-red')}>{l.tipo === 'receita' ? '+' : '-'}{formatBRL(l.valor)}</span>
                    {l.origem === 'manual' && (
                      <>
                      <Button size="icon" variant="ghost" aria-label="Editar lançamento" onClick={() => setForm({ id: l.id, tipo: l.tipo, categoria: l.categoria, descricao: l.descricao ?? '', valor: String(l.valor).replace('.', ','), data: l.data, competencia: (l.competencia ?? l.data).slice(0, 7) })}><Pencil className="h-4 w-4" /></Button>
                      <Button size="icon" variant="ghost" aria-label="Excluir lançamento" onClick={() => { if (window.confirm('Excluir este lançamento?')) excluir.mutate(l.id) }}><Trash2 className="h-4 w-4" /></Button>
                                          </>
                    )}
                  </div>
                </li>
              ))}
            </ul>
          )}
        </section>
      </div>

      <Modal open={!!form} onOpenChange={(o) => !o && setForm(null)} title={form?.id ? 'Editar lançamento' : form?.tipo === 'receita' ? 'Nova receita' : form?.tipo === 'retirada_socio' ? 'Nova retirada de sócio' : 'Nova despesa'} description="O lucro dos pedidos pagos já entra sozinho. Aqui ficam só as outras entradas e saídas.">
        {form && (
          <form className="space-y-3" onSubmit={(e: FormEvent) => { e.preventDefault(); salvar.mutate(form) }}>
            <div className="space-y-1.5">
              <Label htmlFor="fin-tipo">Tipo</Label>
              <Select id="fin-tipo" value={form.tipo} onChange={(e) => setForm({ ...form, tipo: e.target.value as Tipo })}>
                <option value="despesa">Despesa (saída)</option>
                <option value="receita">Receita (entrada)</option>
                <option value="retirada_socio">Retirada de sócio (pró-labore, distribuição)</option>
              </Select>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="fin-cat">Categoria</Label>
              <Input id="fin-cat" list="fin-cats" required value={form.categoria} onChange={(e) => setForm({ ...form, categoria: e.target.value })} />
              <datalist id="fin-cats">{(form.tipo === 'despesa' ? CATEGORIAS_DESPESA : form.tipo === 'retirada_socio' ? CATEGORIAS_RETIRADA : CATEGORIAS_RECEITA).map((c) => <option key={c} value={c} />)}</datalist>
            </div>
            <div className="space-y-1.5"><Label htmlFor="fin-desc">Descrição (opcional)</Label><Input id="fin-desc" value={form.descricao} onChange={(e) => setForm({ ...form, descricao: e.target.value })} /></div>
            <div className="grid grid-cols-2 gap-2">
              <div className="space-y-1.5"><Label htmlFor="fin-valor">Valor (R$)</Label><Input id="fin-valor" inputMode="decimal" required value={form.valor} onChange={(e) => setForm({ ...form, valor: e.target.value })} /></div>
              <div className="space-y-1.5"><Label htmlFor="fin-data">Data do pagamento</Label><Input id="fin-data" type="date" required value={form.data} onChange={(e) => setForm({ ...form, data: e.target.value, competencia: form.competencia && form.competencia !== form.data.slice(0, 7) ? form.competencia : e.target.value.slice(0, 7) })} /></div>
            </div>
            <div className="space-y-1.5">
              <Label htmlFor="fin-comp">Mês de competência</Label>
              <Input id="fin-comp" type="month" required value={form.competencia} onChange={(e) => setForm({ ...form, competencia: e.target.value })} />
              <p className="text-xs text-muted-foreground">Mês a que o lançamento pertence (ex.: pró-labore de novembro pago em 02/12).</p>
            </div>
            <div className="flex justify-end gap-2">
              <Button type="button" variant="outline" onClick={() => setForm(null)}>Cancelar</Button>
              <Button type="submit" disabled={salvar.isPending}>{salvar.isPending ? 'Salvando…' : 'Salvar'}</Button>
            </div>
          </form>
        )}
      </Modal>
    </div>
  )
}

/** Financeiro: resumo dos pedidos pagos, conferência manual de saldo e Pagamentos (cobranças e alertas). */
export default function Financeiro() {
  const { profile } = useAuth()
  const admin = profile?.role === 'admin'
  const [params, setParams] = useSearchParams()
  const aba = admin ? (params.get('aba') === 'pagamentos' ? 'pagamentos' : 'resumo') : 'pagamentos'
  return (
    <div className="flex h-full flex-col">
      <header className="px-4 pt-3"><h1 className="text-xl font-black">Financeiro</h1></header>
      <Tabs value={aba} onValueChange={(v) => setParams(v === 'resumo' ? {} : { aba: v }, { replace: true })} className="flex min-h-0 flex-1 flex-col">
        <TabsList>
          {admin && <TabsTrigger value="resumo">Resumo e saldo</TabsTrigger>}
          <TabsTrigger value="pagamentos">Pagamentos</TabsTrigger>
        </TabsList>
        {admin && <TabsContent value="resumo" className="p-0"><ResumoFinanceiro /></TabsContent>}
        <TabsContent value="pagamentos" className="p-0"><Payments /></TabsContent>
      </Tabs>
    </div>
  )
}
