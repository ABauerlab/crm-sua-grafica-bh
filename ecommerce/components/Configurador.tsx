'use client'
import { useEffect, useMemo, useRef, useState } from 'react'
import Link from 'next/link'
import { useRouter } from 'next/navigation'
import { CalendarCheck, Check, Loader2, MapPin, ShoppingCart, Rocket, Store, Truck } from 'lucide-react'
import { brl, carrinho, type Arte } from '@/lib/carrinho'
import { rastrear } from '@/lib/meta'
import { linkWhatsApp } from '@/lib/site'
import { IconeWhatsApp } from './IconeWhatsApp'
import type { CampanhaLoja, Opcao } from '@/lib/vitrine'

interface Cotacao {
  ok: boolean; preco: number; total: number; arte: { tipo: Arte; valor: number; texto: string }
  pagamento: { parcela_sem_juros: number; texto: string }
  prazo?: { ok: boolean; data_pronto_texto: string; frase: string }
  frete?: { ok: boolean; frete_gratis: boolean; regiao_central: boolean; falta_para_frete_gratis: number | null; opcoes: { tipo: string; texto: string; valor: number | null }[] } | null
}

const ARTES_BASE: { id: Arte; titulo: string; texto: string }[] = [
  { id: 'pronta', titulo: 'Já tenho a arte pronta', texto: 'Você envia o PDF em alta qualidade na finalização ou pelo WhatsApp após o pagamento.' },
  { id: 'conferencia', titulo: 'Conferência e ajuste técnico', texto: 'Nossa equipe confere sangria de 3 mm, margem de segurança, cores e resolução antes de imprimir.' },
  { id: 'criacao', titulo: 'Criação completa da arte', texto: 'Nossa equipe cria do zero com as suas informações e você aprova antes de imprimir. Acrescenta 1 dia útil ao prazo.' },
]

export interface Irmao { produto_slug: string; impressao: string | null; formato: string | null; a_partir_de: number; ref?: string; sku_slug?: string; quantidade?: number | null }

/** Encontra a tiragem de melhor custo-benefício (economia real por unidade frente à menor tiragem). */
function acharMelhorCustoBeneficio(opcoes: Opcao[]): { ref: string; economiaPct: number } | null {
  if (opcoes.length < 3) return null
  const validas = opcoes.filter((o) => (o.quantidade ?? 0) > 1 && Number(o.preco) > 0)
  if (validas.length < 3) return null
  const menor = validas[0]
  const unitMenor = Number(menor.preco) / (menor.quantidade ?? 1)
  if (unitMenor <= 0) return null
  // Busca o ponto ideal nas tiragens intermediárias/populares (a partir da 2ª opção) com pelo menos 25% de economia por unidade
  const candidatas = validas.slice(1, Math.min(validas.length, 5)).map((o) => {
    const unit = Number(o.preco) / (o.quantidade ?? 1)
    const economiaPct = Math.round((1 - unit / unitMenor) * 100)
    return { ref: o.ref, qtd: o.quantidade ?? 1, economiaPct }
  }).filter((c) => c.economiaPct >= 25)
  if (!candidatas.length) return null
  // Prefere tiragens comerciais padrão (ex.: 500 ou 1.000 un.) quando disponíveis; senão a de maior economia no miolo
  const padrao = candidatas.find((c) => c.qtd === 1000) ?? candidatas.find((c) => c.qtd === 500) ?? candidatas[candidatas.length - 1]
  return { ref: padrao.ref, economiaPct: padrao.economiaPct }
}

/** Página de UM SKU: `refAtual` é o produto da página; as outras quantidades e impressões são links para outros SKUs (cada um com sua URL). */
export function Configurador({
  slug,
  skuSlug,
  refAtual,
  sku = null,
  titulo,
  foto,
  opcoes,
  irmaos = [],
  formato = null,
  campanha,
}: {
  slug: string
  skuSlug: string
  refAtual: string
  sku?: string | null
  titulo: string
  foto: string | null
  opcoes: Opcao[]
  irmaos?: Irmao[]
  formato?: string | null
  campanha?: CampanhaLoja
}) {
  const mesmoTamanho = irmaos.filter((i) => i.formato === formato)
  const router = useRouter()
  const ref = refAtual
  const [arte, setArte] = useState<Arte>('pronta')
  const [cep, setCep] = useState('')
  const [cot, setCot] = useState<Cotacao | null>(null)
  const [carregando, setCarregando] = useState(false)
  const [adicionado, setAdicionado] = useState(false)
  const [ctaVisivel, setCtaVisivel] = useState(false)
  const ctaRef = useRef<HTMLDivElement>(null)
  const opcao = opcoes.find((o) => o.ref === ref)
  const melhor = useMemo(() => acharMelhorCustoBeneficio(opcoes), [opcoes])

  useEffect(() => { setArte(carrinho.arte()) }, [])
  useEffect(() => {
    if (!ref) return
    const c = cep.replace(/\D/g, '')
    if (c && c.length !== 8) return
    const ctl = new AbortController()
    setCarregando(true)
    fetch(`/api/v1/products/${ref}/quote?arte=${arte}${c ? `&cep=${c}` : ''}`, { signal: ctl.signal })
      .then((r) => r.json()).then((d: Cotacao) => setCot(d.ok ? d : null)).catch(() => {}).finally(() => setCarregando(false))
    return () => ctl.abort()
  }, [ref, arte, cep])

  useEffect(() => {
    const el = ctaRef.current
    if (!el || typeof IntersectionObserver === 'undefined') return
    const obs = new IntersectionObserver(([entry]) => setCtaVisivel(entry.isIntersecting), { threshold: 0.15 })
    obs.observe(el)
    return () => obs.disconnect()
  }, [])

  function concluir(destino: 'carrinho' | 'comprar') {
    if (!opcao) return
    carrinho.salvarArte(arte)
    carrinho.adicionar({ ref: opcao.ref, quantidade: 1, titulo, unidades: opcao.quantidade, preco: Number(opcao.preco), foto, slug: skuSlug })
    setAdicionado(true)
    void rastrear('AddToCart', { content_ids: [opcao.ref], content_name: titulo, content_type: 'product', value: Number(cot?.total ?? opcao.preco), currency: 'BRL' })
    if (destino === 'comprar') router.push('/carrinho')
  }

  function valorArteLabel(id: Arte): { texto: string; destaque?: boolean } {
    if (id === 'pronta') return { texto: 'Grátis' }
    if (cot?.arte.tipo === id) {
      const v = Number(cot.arte.valor)
      if (v <= 0) return { texto: id === 'criacao' && campanha?.ativa ? 'Grátis na campanha' : 'Grátis', destaque: true }
      return { texto: `+ ${brl(v)}` }
    }
    if (id === 'conferencia') return { texto: '+ R$ 14,90' }
    if (campanha?.ativa) return { texto: 'Grátis na campanha', destaque: true }
    return { texto: '+ R$ 39,90' }
  }

  const totalAtual = Number(cot?.total ?? opcao?.preco ?? 0)
  const parcela2x = Number(cot?.pagamento.parcela_sem_juros ?? opcao?.parcela_2x ?? totalAtual / 2)
  const skuAtual = sku ?? opcao?.sku ?? null
  const qtdTexto = opcao?.quantidade ? `${opcao.quantidade.toLocaleString('pt-BR')} un.` : '1 un.'
  const msgWhatsApp = `Olá! Quero orçar este item do site: ${titulo} (${qtdTexto}${skuAtual ? ` · Ref. ${skuAtual}` : ''}). Valor no site: ${brl(totalAtual)}.`

  return (
    <div className="space-y-6">
      {mesmoTamanho.length > 1 && (
        <section>
          <h2 className="mb-2 text-sm font-black uppercase tracking-wide">Impressão</h2>
          <div className="flex flex-wrap gap-2">
            {mesmoTamanho.map((i) => (
              <Link key={i.produto_slug} href={`/produto/${i.sku_slug ?? i.produto_slug}`} scroll={false} aria-current={i.produto_slug === slug ? 'page' : undefined}
                className={`rounded-lg border-2 px-3 py-2 text-sm ${i.produto_slug === slug ? 'border-magenta bg-magenta/5 font-bold' : 'border-black/10 hover:border-black/30'}`}>
                {i.impressao}<span className="block text-xs font-normal text-black/55">a partir de {brl(Number(i.a_partir_de))}</span>
              </Link>
            ))}
          </div>
        </section>
      )}

      <section>
        <h2 className="mb-2 text-sm font-black uppercase tracking-wide">1. Escolha a quantidade</h2>
        <nav aria-label="Quantidades deste produto" className="overflow-hidden rounded-lg border border-black/10 bg-white">
          {opcoes.map((o) => {
            const un = o.quantidade ?? 1
            const atual = o.ref === ref
            const ehMelhor = melhor?.ref === o.ref
            return (
              <Link key={o.ref} href={`/produto/${o.sku_slug ?? ''}`} scroll={false} aria-current={atual ? 'page' : undefined}
                className={`flex min-h-12 w-full flex-wrap items-center justify-between gap-x-3 gap-y-1 border-b border-black/5 px-3 py-2 text-left text-sm last:border-b-0 ${atual ? 'bg-magenta/5 font-bold ring-2 ring-inset ring-magenta' : 'hover:bg-papel'}`}>
                <span className="flex flex-wrap items-center gap-1.5">
                  <span>{o.quantidade ? `${o.quantidade.toLocaleString('pt-BR')} un.` : '1 un.'}</span>
                  {o.variante ? <em className="rounded bg-amarelo/60 px-1.5 py-0.5 text-[10px] font-semibold not-italic">{o.variante}</em> : null}
                  {ehMelhor ? (
                    <span className="rounded-full bg-amarelo px-2 py-0.5 text-[10px] font-black text-tinta">
                      Melhor custo-benefício (-{melhor.economiaPct}%/un.)
                    </span>
                  ) : null}
                </span>
                <span className="ml-auto flex items-center gap-3">
                  <span className="text-xs text-black/60">{brl(Number(o.preco) / un)}/un.</span>
                  {o.prazo_dias_uteis ? <span className="hidden text-[11px] text-black/55 sm:inline">{o.prazo_dias_uteis} {o.prazo_dias_uteis === 1 ? 'dia útil' : 'dias úteis'}</span> : null}
                  <span className="font-black text-tinta">{brl(Number(o.preco))}</span>
                </span>
              </Link>
            )
          })}
        </nav>
        {skuAtual && <p className="mt-2 text-xs text-black/60">Ref. / SKU: <b className="font-mono text-tinta">{skuAtual}</b></p>}
      </section>

      <section>
        <div className="mb-2 flex flex-wrap items-center justify-between gap-2">
          <h2 className="text-sm font-black uppercase tracking-wide">2. Sua arte</h2>
          {campanha?.ativa && (
            <span className="rounded-full bg-[#0E8A3E]/10 px-2.5 py-0.5 text-[11px] font-black text-[#0E8A3E]">
              Campanha ativa: criação de arte grátis
            </span>
          )}
        </div>
        <div className="space-y-2">
          {ARTES_BASE.map((a) => {
            const precoArte = valorArteLabel(a.id)
            return (
              <label key={a.id} className={`flex cursor-pointer gap-3 rounded-lg border-2 bg-white p-3 text-sm transition ${arte === a.id ? 'border-magenta bg-magenta/5' : 'border-black/10 hover:border-black/30'}`}>
                <input type="radio" name="arte" value={a.id} checked={arte === a.id} onChange={() => setArte(a.id)} className="mt-1 accent-magenta" />
                <span className="flex-1">
                  <b className="flex flex-wrap items-center justify-between gap-2">
                    <span>{a.titulo}</span>
                    <span className={`whitespace-nowrap ${precoArte.destaque ? 'rounded-full bg-[#0E8A3E]/10 px-2 py-0.5 text-xs font-black text-[#0E8A3E]' : ''}`}>
                      {precoArte.texto}
                    </span>
                  </b>
                  <span className="mt-0.5 block text-xs text-black/60">{a.texto}</span>
                </span>
              </label>
            )
          })}
        </div>
      </section>

      <section>
        <h2 className="mb-2 text-sm font-black uppercase tracking-wide">3. Entrega e retirada</h2>
        <div className="mb-2.5 grid gap-2 sm:grid-cols-2">
          <p className="flex items-start gap-2 rounded-lg border border-[#0E8A3E]/25 bg-[#0E8A3E]/5 px-3 py-2 text-xs text-tinta">
            <Store className="mt-0.5 h-4 w-4 shrink-0 text-[#0E8A3E]" aria-hidden />
            <span><b>Retirada grátis na Praça Sete</b> (Centro de BH, agendada quando ficar pronto).</span>
          </p>
          <p className="flex items-start gap-2 rounded-lg border border-black/10 bg-white px-3 py-2 text-xs text-tinta">
            <Truck className="mt-0.5 h-4 w-4 shrink-0 text-magenta" aria-hidden />
            <span><b>Frete grátis nos 7 bairros centrais de BH</b> e envio para todo o Brasil.</span>
          </p>
        </div>
        <label className="flex items-center gap-2 rounded-lg border border-black/15 bg-white px-3">
          <MapPin className="h-4 w-4 text-black/40" aria-hidden />
          <input inputMode="numeric" value={cep} onChange={(e) => setCep(e.target.value.replace(/\D/g, '').slice(0, 8).replace(/^(\d{5})(\d)/, '$1-$2'))}
            placeholder="Simular frete pelo CEP (opcional)" aria-label="CEP" className="h-11 flex-1 bg-transparent outline-none" />
        </label>
        {cot?.frete?.opcoes && (
          <ul className="mt-2 space-y-1 text-sm">
            {cot.frete.opcoes.map((o) => (
              <li key={o.tipo} className="flex items-start gap-2"><Check className="mt-0.5 h-4 w-4 shrink-0 text-[#0E8A3E]" aria-hidden />
                <span>{o.texto}{o.valor === 0 ? ' · grátis' : ''}</span></li>
            ))}
            {cot.frete.regiao_central && !cot.frete.frete_gratis && cot.frete.falta_para_frete_gratis
              ? <li className="text-xs text-black/60">Faltam {brl(Number(cot.frete.falta_para_frete_gratis))} para a entrega grátis na região central.</li> : null}
          </ul>
        )}
      </section>

      <div ref={ctaRef} className="rounded-xl2 bg-tinta p-5 text-white">
        <div className="flex items-end justify-between gap-3">
          <div>
            <span className="text-xs text-white/65">Total no Pix</span>
            <div className="text-3xl font-black">{totalAtual > 0 ? brl(totalAtual) : '...'}</div>
            <div className="text-xs text-white/75">{totalAtual > 0 ? `ou 2x de ${brl(parcela2x)} sem juros no cartão` : ' '}</div>
          </div>
          {carregando && <Loader2 className="h-5 w-5 animate-spin text-white/60" aria-label="Calculando" />}
        </div>
        {cot?.prazo?.ok && (
          <p className="mt-3 flex items-start gap-2 text-sm text-white/85"><CalendarCheck className="mt-0.5 h-4 w-4 shrink-0 text-amarelo" aria-hidden />
            <span>Fica pronto <b>{cot.prazo.data_pronto_texto}</b> se o pagamento for confirmado até 10h30 de hoje (dia útil).</span></p>
        )}
        <div className="mt-4 grid gap-2 sm:grid-cols-2">
          <button type="button" onClick={() => concluir('comprar')} className="flex h-12 items-center justify-center gap-2 rounded-lg bg-amarelo font-black text-tinta hover:bg-amarelo-escuro">
            <Rocket className="h-4 w-4" aria-hidden />Comprar agora
          </button>
          <button type="button" onClick={() => concluir('carrinho')} data-evento="AddToCart" className="flex h-12 items-center justify-center gap-2 rounded-lg border border-white/30 font-semibold hover:border-white">
            <ShoppingCart className="h-4 w-4" aria-hidden />{adicionado ? 'Adicionado ao carrinho!' : 'Adicionar ao carrinho'}
          </button>
        </div>
        <a
          href={linkWhatsApp(msgWhatsApp)}
          target="_blank"
          rel="noopener"
          data-evento="Lead"
          className="mt-2.5 flex min-h-11 w-full items-center justify-center gap-2 rounded-lg bg-[#25d366]/15 px-4 py-2 text-sm font-bold text-[#7ef2a9] ring-1 ring-[#25d366]/40 transition hover:bg-[#25d366] hover:text-white"
        >
          <IconeWhatsApp className="h-4 w-4 shrink-0" />Orçar este item no WhatsApp
        </a>
        {adicionado && <Link href="/carrinho" className="mt-2.5 block text-center text-sm font-bold text-amarelo underline">Ver carrinho e finalizar</Link>}
      </div>

      {/* Barra sticky limpa no mobile: só aparece quando o bloco principal de compra está fora da tela */}
      {!ctaVisivel && totalAtual > 0 && (
        <div className="fixed inset-x-0 bottom-0 z-30 border-t border-black/10 bg-white/95 px-4 pb-[max(0.65rem,env(safe-area-inset-bottom))] pt-2.5 shadow-lg backdrop-blur lg:hidden">
          <div className="mx-auto flex max-w-[1440px] items-center justify-between gap-3">
            <div className="min-w-0">
              <p className="text-lg font-black leading-tight text-tinta">{brl(totalAtual)}</p>
              <p className="truncate text-[11px] text-black/60">ou 2x de {brl(parcela2x)} sem juros</p>
            </div>
            <button
              type="button"
              onClick={() => concluir('comprar')}
              className="inline-flex h-11 shrink-0 items-center justify-center gap-1.5 rounded-lg bg-amarelo px-4 text-sm font-black text-tinta shadow-sm hover:bg-amarelo-escuro"
            >
              <Rocket className="h-4 w-4" aria-hidden />Comprar agora
            </button>
          </div>
        </div>
      )}
    </div>
  )
}
