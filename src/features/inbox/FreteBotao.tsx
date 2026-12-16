import { useMutation } from '@tanstack/react-query'
import { Check, Copy, Loader2, MapPin, Truck } from 'lucide-react'
import { useEffect, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Label } from '@/components/ui/label'
import { Modal } from '@/components/ui/sheet'
import { useToast } from '@/components/ui/toast'
import { invokeFunction } from '@/lib/api'
import { cepFormatado, cepSoDigitos, cepValido, MOTIVO_CORREIOS, prazoOpcao, resumoFrete, valorOpcao, type ResultadoFrete } from '@/lib/freteManual'
import { formatBRL, parseMoney } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

type Contexto = {
  contato: { nome: string | null; cep: string | null }
  pedido: { numero: number; valor: number; pago: boolean; itens: { sku: string; quantidade: number }[] } | null
  pacotes: { peso_kg: number; altura_cm: number; largura_cm: number; comprimento_cm: number }[] | null
  pacotes_ok: boolean
}

const base =
  'inline-flex min-h-11 items-center gap-1 whitespace-nowrap rounded-full border px-3 text-sm font-semibold md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs'

/** Botão "Calcular frete" da barra de ações da conversa: CEP -> bairro/cidade, grátis no centro, entrega local e Correios. */
export function FreteBotao({ conversationId }: { conversationId: string }) {
  const toast = useToast()
  const [open, setOpen] = useState(false)
  const [ctx, setCtx] = useState<Contexto | null>(null)
  const [cep, setCep] = useState('')
  const [valor, setValor] = useState('')
  const [peso, setPeso] = useState('500')
  const [res, setRes] = useState<ResultadoFrete | null>(null)
  const [copiado, setCopiado] = useState(false)

  // abre: puxa CEP do contato e valor/itens do orçamento ou pedido ativo da conversa
  useEffect(() => {
    if (!open) return
    setRes(null)
    setCopiado(false)
    supabase.rpc('frete_manual_contexto', { p_conversation: conversationId }).then(({ data }) => {
      const c = data as Contexto | null
      setCtx(c)
      setCep(cepFormatado(c?.contato?.cep ?? ''))
      setValor(c?.pedido?.valor ? String(c.pedido.valor).replace('.', ',') : '')
    })
  }, [open, conversationId])

  const calcular = useMutation({
    mutationFn: () => {
      const usaPedido = !!ctx?.pedido && ctx.pacotes_ok
      return invokeFunction<ResultadoFrete>('frete-manual', {
        conversation_id: conversationId,
        cep: cepSoDigitos(cep),
        valor: valor.trim() ? parseMoney(valor) : null,
        itens: ctx?.pedido?.itens ?? [],
        pacotes: usaPedido ? ctx!.pacotes : undefined,
        peso_g: usaPedido ? undefined : Number(peso.replace(',', '.')) || undefined,
      })
    },
    onSuccess: (r) => { setRes(r); setCopiado(false) },
    onError: (e: Error) => toast('error', e.message),
  })

  const copiar = async () => {
    if (!res) return
    try { await navigator.clipboard.writeText(resumoFrete(res)); setCopiado(true); toast('ok', 'Resumo copiado. É só colar no chat.') }
    catch { toast('error', 'Não foi possível copiar. Selecione o texto do card.') }
  }

  return (
    <>
      <button type="button" onClick={() => setOpen(true)} className={base} title="Calcula o frete pelo CEP do cliente">
        <Truck className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden /> <span className="md:hidden">Frete</span><span className="hidden md:inline">Calcular frete</span>
      </button>
      <Modal open={open} onOpenChange={setOpen} title="Calcular frete" description="Informe o CEP. O valor e os itens vêm do orçamento da conversa quando existe.">
        <form onSubmit={(e) => { e.preventDefault(); if (cepValido(cep)) calcular.mutate() }} className="space-y-3">
          <div>
            <Label htmlFor="frete-cep">CEP do cliente</Label>
            <Input id="frete-cep" inputMode="numeric" autoComplete="postal-code" placeholder="00000-000" value={cep} onChange={(e) => setCep(cepFormatado(e.target.value))} />
          </div>
          <div className="grid grid-cols-2 gap-3">
            <div>
              <Label htmlFor="frete-valor">Valor do pedido (R$)</Label>
              <Input id="frete-valor" inputMode="decimal" placeholder="ex.: 331,06" value={valor} onChange={(e) => setValor(e.target.value)} />
            </div>
            {!(ctx?.pedido && ctx.pacotes_ok) && (
              <div>
                <Label htmlFor="frete-peso">Peso aprox. (g)</Label>
                <Input id="frete-peso" inputMode="numeric" value={peso} onChange={(e) => setPeso(e.target.value.replace(/[^\d,.]/g, ''))} />
              </div>
            )}
          </div>
          <p className="text-xs text-muted-foreground">
            {ctx?.pedido
              ? `Usando o orçamento ${ctx.pedido.numero} (${formatBRL(ctx.pedido.valor)})${ctx.pacotes_ok ? ' e a embalagem real dos itens' : '; sem medidas cadastradas, vale o peso informado'}.`
              : 'Sem orçamento nesta conversa: informe o valor e o peso aproximado (padrão 500 g).'}
          </p>
          <div className="flex justify-end">
            <Button type="submit" disabled={!cepValido(cep) || calcular.isPending}>
              {calcular.isPending ? <Loader2 className="h-4 w-4 animate-spin" /> : <Truck className="h-4 w-4" />} Calcular
            </Button>
          </div>
        </form>

        {res && (
          <section aria-label="Resultado do frete" className="mt-4 overflow-hidden rounded-lg border bg-white text-ink shadow-sm">
            <div className="flex items-center justify-between bg-ink px-4 py-2.5 text-white">
              <span className="text-sm font-black tracking-wide">SUA GRÁFICA BH</span>
              <span className="text-xs font-semibold opacity-80">Frete</span>
            </div>
            <div className="space-y-3 p-4">
              <div className="flex items-start gap-2">
                <MapPin className="mt-0.5 h-4 w-4 shrink-0 text-brand-red" aria-hidden />
                <div>
                  <p className="text-sm font-black">CEP {cepFormatado(res.endereco.cep)}</p>
                  <p className="text-sm">{[res.endereco.bairro, [res.endereco.cidade, res.endereco.uf].filter(Boolean).join('/')].filter(Boolean).join(' · ')}</p>
                </div>
              </div>
              <ul className="divide-y rounded-md border">
                {res.opcoes.map((o) => (
                  <li key={o.tipo} className="flex items-center justify-between gap-3 px-3 py-2.5">
                    <div className="min-w-0">
                      <p className="text-sm font-semibold">{o.nome}</p>
                      {(prazoOpcao(o) || o.obs) && <p className="text-xs text-neutral-600">{[prazoOpcao(o), o.obs].filter(Boolean).join(' · ')}</p>}
                    </div>
                    <span className={cn('shrink-0 text-base font-black tabular', o.gratis ? 'text-brand-green' : '')}>{valorOpcao(o)}</span>
                  </li>
                ))}
              </ul>
              {!res.correios.disponivel && res.correios.motivo && <p className="text-xs text-neutral-600">{MOTIVO_CORREIOS[res.correios.motivo]}</p>}
              {!res.frete_gratis && !!res.falta_para_frete_gratis && res.falta_para_frete_gratis > 0 && (
                <p className="rounded-sm bg-brand-yellow/30 px-2 py-1 text-xs font-semibold">Faltam {formatBRL(res.falta_para_frete_gratis)} para o frete grátis.</p>
              )}
            </div>
          </section>
        )}
        {res && (
          <div className="mt-3 flex justify-end">
            <Button variant="outline" onClick={copiar}>{copiado ? <Check className="h-4 w-4" /> : <Copy className="h-4 w-4" />} Copiar resumo</Button>
          </div>
        )}
      </Modal>
    </>
  )
}
