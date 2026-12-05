import { Plus, Star, Trash2 } from 'lucide-react'
import { useState } from 'react'
import { SkuBadge } from '@/components/SkuBadge'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Sheet } from '@/components/ui/sheet'
import { useToast } from '@/components/ui/toast'
import { ProductPicker } from '@/features/catalog/KitsTab'
import { useCenarioPrevia, useSalvarComparativo, type OpcaoComparativoInput } from '@/hooks/orcamentos'
import { formatBRL } from '@/lib/money'
import { AVISO_COMPARATIVO, type OrcamentoCenario } from '@/lib/orcamentos'
import { cn } from '@/lib/utils'

interface TiragemEdit { sku: string; quantidade: number; rotulo: string }
interface OpcaoEdit { titulo: string; recomendada: boolean; tiragens: TiragemEdit[] }

/** "5 dias úteis" / "1 dia útil" */
export const prazoTexto = (d: number | null | undefined) => (d ? `${d} ${d > 1 ? 'dias úteis' : 'dia útil'}` : 'prazo a confirmar')

const MAX_OPCOES = 6
const MAX_TIRAGENS = 6

const MOTIVO: Record<string, string> = {
  sku_inexistente: 'SKU não existe',
  sku_nao_vendavel: 'fora de venda',
  abaixo_do_piso: 'abaixo do piso de lucro',
  quantidade_invalida: 'quantidade inválida',
}

/** Uma tiragem: preço oficial, prazo e lucro calculados no banco (nunca digitados). Vermelho = não passa no piso. */
function LinhaTiragem({ t, onQtd, onRemover }: { t: TiragemEdit; onQtd: (n: number) => void; onRemover: () => void }) {
  const { data: p, isLoading, error } = useCenarioPrevia(t.sku, t.quantidade)
  const ruim = !!p && !p.ok
  return (
    <li className={cn('rounded-md border p-2.5', ruim && 'border-brand-red/50 bg-brand-red/5')}>
      <div className="flex items-start justify-between gap-2">
        <div className="min-w-0">
          <p className="truncate text-sm font-semibold">{p?.descricao ?? t.rotulo}</p>
          <p className="truncate text-xs text-muted-foreground">{p?.especificacao ?? ''}</p>
          <SkuBadge sku={t.sku} />
        </div>
        <Button size="icon" variant="ghost" aria-label="Remover tiragem" onClick={onRemover}><Trash2 className="h-4 w-4" aria-hidden /></Button>
      </div>
      <div className="mt-2 grid grid-cols-[auto_1fr] items-center gap-x-3 gap-y-1 text-sm sm:grid-cols-[auto_1fr_1fr_1fr]">
        <label className="flex items-center gap-1.5 text-xs text-muted-foreground">Pacotes
          <Input type="number" inputMode="numeric" min={1} max={100} className="h-11 w-20 text-foreground md:h-9" value={t.quantidade}
            onChange={(e) => onQtd(Math.max(1, Math.min(100, Number(e.target.value) || 1)))} />
        </label>
        {isLoading && <span className="text-xs text-muted-foreground">Calculando…</span>}
        {error && <span className="text-xs text-brand-red">{(error as Error).message}</span>}
        {ruim && <span className="text-xs font-bold text-brand-red">Recusado: {MOTIVO[p!.motivo ?? ''] ?? 'sem preço oficial'}</span>}
        {p?.ok && (
          <>
            <span className="tabular"><b>{(p.unidades ?? 0).toLocaleString('pt-BR')} un.</b> · {formatBRL(p.preco_total ?? 0)}</span>
            <span className="tabular text-xs text-muted-foreground">{prazoTexto(p.prazo_dias)}</span>
            <span className="tabular text-xs" title="Só o dono vê">
              <span className="inline-flex items-center gap-1 rounded bg-brand-green/10 px-1.5 py-0.5 font-semibold text-brand-green">Acima do piso</span>{' '}
              lucro {formatBRL(p.lucro_bruto ?? 0)}
            </span>
          </>
        )}
      </div>
    </li>
  )
}

/** A partir dos cenários gravados, monta o estado do editor (para recalcular ou editar). */
export function opcoesDosCenarios(cenarios: OrcamentoCenario[]): OpcaoEdit[] {
  const mapa = new Map<number, OpcaoEdit>()
  for (const c of [...cenarios].sort((a, b) => a.grupo_opcao - b.grupo_opcao || a.ordem - b.ordem)) {
    const o = mapa.get(c.grupo_opcao) ?? { titulo: c.titulo_opcao, recomendada: c.recomendada, tiragens: [] }
    o.tiragens.push({ sku: c.sku, quantidade: c.quantidade, rotulo: c.descricao ?? c.sku })
    mapa.set(c.grupo_opcao, o)
  }
  return [...mapa.values()]
}

interface Props {
  open: boolean
  onOpenChange: (o: boolean) => void
  contactId: string
  /** editar/recalcular um comparativo que já existe */
  orcamentoId?: string | null
  inicial?: OpcaoEdit[]
}

/** Monta o orçamento comparativo: opções (ex.: Talão numerado x Folha avulsa) e, em cada uma, as tiragens com SKU real do catálogo. */
export function ComparativoEditor({ open, onOpenChange, contactId, orcamentoId, inicial }: Props) {
  const toast = useToast()
  const salvar = useSalvarComparativo()
  const [opcoes, setOpcoes] = useState<OpcaoEdit[]>(() => inicial?.length ? inicial : [{ titulo: 'Opção 1', recomendada: false, tiragens: [] }])
  const [erro, setErro] = useState<string | null>(null)

  const muda = (i: number, f: (o: OpcaoEdit) => OpcaoEdit) => setOpcoes((os) => os.map((o, k) => (k === i ? f(o) : o)))
  const totalTiragens = opcoes.reduce((n, o) => n + o.tiragens.length, 0)
  const valido = opcoes.length > 0 && opcoes.every((o) => o.tiragens.length > 0 && o.titulo.trim()) && totalTiragens <= 24

  function enviar() {
    setErro(null)
    const payload: OpcaoComparativoInput[] = opcoes.map((o) => ({ titulo: o.titulo.trim(), recomendada: o.recomendada, tiragens: o.tiragens.map((t) => ({ sku: t.sku, quantidade: t.quantidade })) }))
    salvar.mutate(
      { contactId, opcoes: payload, orcamentoId },
      {
        onSuccess: (r) => {
          toast('ok', `${r.numero}: comparativo ${orcamentoId ? 'recalculado' : 'criado'} com ${r.opcoes} ${r.opcoes === 1 ? 'opção' : 'opções'} e ${r.cenarios} tiragens.`)
          onOpenChange(false)
        },
        onError: (e) => setErro(e.message),
      },
    )
  }

  return (
    <Sheet open={open} onOpenChange={onOpenChange} title={orcamentoId ? 'Editar comparativo' : 'Novo orçamento comparativo'} description="Multi-opções / tiragens. Preço, prazo e lucro vêm da planilha oficial." className="sm:max-w-2xl">
      <div className="min-h-0 flex-1 space-y-4 overflow-y-auto p-4 text-sm">
        <p className="rounded-md border-l-4 border-brand-yellow bg-brand-yellow/15 p-2.5 text-xs">{AVISO_COMPARATIVO} O link de pagamento só sai depois que uma opção for escolhida.</p>
        {opcoes.map((o, i) => (
          <section key={i} className={cn('space-y-2 rounded-lg border p-3', o.recomendada && 'border-brand-cyan')}>
            <div className="flex flex-wrap items-center gap-2">
              <span className="text-xs font-bold uppercase text-muted-foreground">Opção {i + 1}</span>
              <Input aria-label={`Nome da opção ${i + 1}`} className="min-w-0 flex-1" maxLength={80} placeholder="Ex.: Talão numerado" value={o.titulo} onChange={(e) => muda(i, (x) => ({ ...x, titulo: e.target.value }))} />
              <Button size="sm" variant={o.recomendada ? 'default' : 'outline'} className="min-h-11 md:min-h-8" aria-pressed={o.recomendada}
                onClick={() => setOpcoes((os) => os.map((x, k) => ({ ...x, recomendada: k === i ? !x.recomendada : false })))}>
                <Star className="h-4 w-4" aria-hidden /> Recomendada
              </Button>
              {opcoes.length > 1 && (
                <Button size="icon" variant="ghost" aria-label={`Remover opção ${i + 1}`} onClick={() => setOpcoes((os) => os.filter((_, k) => k !== i))}><Trash2 className="h-4 w-4" aria-hidden /></Button>
              )}
            </div>
            <ul className="space-y-2">
              {o.tiragens.map((t, j) => (
                <LinhaTiragem key={`${t.sku}-${j}`} t={t}
                  onQtd={(n) => muda(i, (x) => ({ ...x, tiragens: x.tiragens.map((y, k) => (k === j ? { ...y, quantidade: n } : y)) }))}
                  onRemover={() => muda(i, (x) => ({ ...x, tiragens: x.tiragens.filter((_, k) => k !== j) }))} />
              ))}
            </ul>
            {o.tiragens.length < MAX_TIRAGENS ? (
              <div>
                <p className="mb-1 text-xs text-muted-foreground">Adicionar tiragem (cada quantidade é um SKU do catálogo)</p>
                <ProductPicker onPick={(p) => p.sku && muda(i, (x) => ({ ...x, tiragens: [...x.tiragens, { sku: p.sku!, quantidade: 1, rotulo: p.description }] }))} />
              </div>
            ) : <p className="text-xs text-muted-foreground">Máximo de {MAX_TIRAGENS} tiragens por opção.</p>}
          </section>
        ))}
        {opcoes.length < MAX_OPCOES && (
          <Button variant="outline" className="w-full" onClick={() => setOpcoes((os) => [...os, { titulo: `Opção ${os.length + 1}`, recomendada: false, tiragens: [] }])}>
            <Plus className="h-4 w-4" aria-hidden /> Adicionar opção
          </Button>
        )}
        {totalTiragens > 24 && <p className="text-xs font-bold text-brand-red">No máximo 24 tiragens por comparativo.</p>}
        {erro && <p role="alert" className="rounded-md bg-brand-red/10 p-2.5 text-sm text-brand-red">{erro}</p>}
      </div>
      <div className="flex flex-wrap justify-end gap-2 border-t p-4">
        <Button variant="ghost" onClick={() => onOpenChange(false)}>Cancelar</Button>
        <Button disabled={!valido || salvar.isPending} onClick={enviar}>{salvar.isPending ? 'Salvando…' : orcamentoId ? 'Salvar e recalcular' : 'Criar comparativo'}</Button>
      </div>
    </Sheet>
  )
}
