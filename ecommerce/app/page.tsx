import Link from 'next/link'
import {
  ArrowRight,
  BadgeCheck,
  BadgePercent,
  Clock,
  CreditCard,
  FileSpreadsheet,
  FolderOpen,
  IdCard,
  Layers,
  MapPin,
  Megaphone,
  ShoppingBag,
  Star,
  Sticker,
  Truck,
} from 'lucide-react'
import { HeroSlider, type Slide } from '@/components/HeroSlider'
import { BarraLateral } from '@/components/BarraLateral'
import { ModeloCard } from '@/components/ModeloCard'
import { CobrimosBanner } from '@/components/CobrimosBanner'
import { ProdutoCard } from '@/components/ProdutoCard'
import { SelosSeguranca } from '@/components/SelosSeguranca'
import { IconeWhatsApp } from '@/components/IconeWhatsApp'
import { SITE, linkWhatsApp, MENSAGENS_WHATSAPP } from '@/lib/site'
import { arvore, ehColorido, ehPretoEBranco, modelosFiltrados, type Modelo } from '@/lib/vitrine'

export const revalidate = 3600

const VANTAGENS = [
  { icone: Clock, titulo: 'Produção no mesmo dia', texto: 'Pagou até 10h30 (dia útil), entra na produção hoje.' },
  { icone: CreditCard, titulo: 'Pix ou 2x sem juros', texto: 'Pix com aprovação na hora ou cartão pelo Mercado Pago.' },
  { icone: Truck, titulo: 'Frete grátis em BH', texto: 'Grátis nos 7 bairros centrais e envio para todo o Brasil.' },
  { icone: MapPin, titulo: 'Retirada na Praça Sete', texto: 'Retire sem custo no Centro de BH, com hora marcada.' },
]

/** Atalhos visuais dos 8 produtos campeões da gráfica (sem filtro técnico na Home). */
const ATALHOS_CAMPEOES = [
  { slug: 'cartoes-de-visita', nome: 'Cartões de Visita', detalhe: 'Couchê 300g, fosco e verniz', icone: CreditCard },
  { slug: 'panfletos-flyers-e-folhetos', nome: 'Panfletos e Flyers', detalhe: 'Divulgação rápida e acessível', icone: Megaphone },
  { slug: 'adesivos', nome: 'Adesivos e Rótulos', detalhe: 'Vinil, papel e corte especial', icone: Sticker },
  { slug: 'banners-faixas-lonas-e-tecidos', nome: 'Banners e Faixas', detalhe: 'Lona 440g com acabamento', icone: Layers },
  { slug: 'cracha', nome: 'Crachás e Cordões', detalhe: 'PVC, eventos e empresas', icone: IdCard },
  { slug: 'sacolas-e-sacos', nome: 'Sacolas e Embalagens', detalhe: 'Kraft e personalizadas', icone: ShoppingBag },
  { slug: 'pastas', nome: 'Pastas Corporativas', detalhe: 'Com bolsa ou orelha', icone: FolderOpen },
  { slug: 'blocos-comandas-receituarios-e-taloes', nome: 'Blocos e Papelaria', detalhe: 'Comandas, talões e timbrado', icone: FileSpreadsheet },
] as const

/** Categorias campeãs para "Mais vendidos" (1 card principal por família, sempre colorido quando houver opção). */
const GRUPOS_MAIS_VENDIDOS: string[][] = [
  ['cartoes-de-visita'],
  ['panfletos-flyers-e-folhetos'],
  ['adesivos'],
  ['banners-faixas-lonas-e-tecidos'],
  ['cracha', 'cordoes'],
  ['sacolas-e-sacos'],
  ['pastas'],
  ['blocos-comandas-receituarios-e-taloes', 'papel-timbrado', 'cardapios'],
]

/** Categorias reais da gráfica para a grade "Destaques" (nunca abridores/chaveiros no topo). */
const GRUPOS_DESTAQUE: string[][] = [
  ['cartoes-de-visita'],
  ['panfletos-flyers-e-folhetos'],
  ['adesivos', 'rotulos'],
  ['banners-faixas-lonas-e-tecidos'],
  ['cracha', 'cordoes'],
  ['sacolas-e-sacos'],
  ['pastas'],
  ['papel-timbrado', 'blocos-comandas-receituarios-e-taloes', 'cardapios'],
]

/** Pontuação comercial para destacar o melhor card de cada família (prioriza foto real + colorido 4x4/4x0; evita 1x0 P&B). */
function pontuarModelo(m: Modelo): number {
  let pts = 0
  if (m.foto) pts += 100
  if (m.sku_slug) pts += 20
  if (ehColorido(m.impressao)) pts += 45
  if ((m.impressao ?? '').toLowerCase().includes('frente e verso') && ehColorido(m.impressao)) pts += 15
  if (ehPretoEBranco(m.impressao)) pts -= 80
  if (m.quantidade && m.quantidade >= 100 && m.quantidade <= 1000) pts += 10
  return pts
}

function ordenarCampeoes(itens: Modelo[]): Modelo[] {
  const temColorido = itens.some((m) => ehColorido(m.impressao) && !!m.foto)
  const base = temColorido ? itens.filter((m) => !ehPretoEBranco(m.impressao)) : itens
  return [...base].sort((a, b) => pontuarModelo(b) - pontuarModelo(a) || a.a_partir_de - b.a_partir_de)
}

async function carregarVitrines(): Promise<{ vendidos: Modelo[]; destaque: Modelo[] }> {
  const lotes = await Promise.all(GRUPOS_DESTAQUE.map((cats) => modelosFiltrados(cats, { limite: 18 })))
  const filas = lotes.map((lote) => {
    const vistos = new Set<string>()
    return ordenarCampeoes(lote.modelos).filter((m) => {
      const chave = m.produto_slug || m.ref
      if (vistos.has(chave)) return false
      vistos.add(chave)
      return true
    })
  })

  // 1) Mais vendidos: 1 produto campeão por família (link direto para sku_slug, nunca 1x0 P&B como card principal)
  const vendidos: Modelo[] = []
  const refsVendidos = new Set<string>()
  for (let i = 0; i < GRUPOS_MAIS_VENDIDOS.length; i++) {
    const candidato = filas[i]?.[0]
    if (candidato) {
      vendidos.push(candidato)
      refsVendidos.add(candidato.ref)
    }
  }

  // 2) Destaques da gráfica: grade intercalada (round-robin) entre as 8 famílias campeãs, sem repetir os cards de Mais vendidos
  const destaque: Modelo[] = []
  const usados = new Set<string>(refsVendidos)
  const limite = 21
  for (let rodada = 0; rodada < 6 && destaque.length < limite; rodada++) {
    for (const fila of filas) {
      const item = fila.find((m) => !usados.has(m.ref))
      if (!item) continue
      usados.add(item.ref)
      destaque.push(item)
      if (destaque.length >= limite) break
    }
  }

  return { vendidos, destaque }
}

export default async function Home() {
  const [{ vendidos, destaque }, verticais] = await Promise.all([carregarVitrines(), arvore()])
  const slides: Slide[] = [
    { alt: 'Pagou até as 10h30? Produzimos hoje mesmo. Em dia útil, pedido pago até as 10h30 entra na produção no mesmo dia.', href: '/categoria/cartoes-de-visita', desktop: '/banners/mesmo-dia-desktop.jpg', celular: '/banners/mesmo-dia-celular.jpg' },
    { alt: 'Kit completo para a sua empresa: cartões, adesivos e embalagens com a sua marca. 2x sem juros no cartão.', href: '/categoria/sacolas-e-sacos', desktop: '/banners/kit-loja-desktop.jpg', celular: '/banners/kit-loja-celular.jpg' },
    { alt: 'Achou mais barato? Cobrimos qualquer orçamento comprovado da concorrência. Envie a proposta para o mesmo produto.', href: '/ajuda#orcamento', desktop: '/banners/cobrimos-desktop.jpg', celular: '/banners/cobrimos-celular.jpg' },
    { alt: 'Frete grátis na região central de Belo Horizonte e retirada agendada na Praça Sete. Condições do frete no carrinho.', href: '/categorias', desktop: '/banners/frete-retirada-desktop.jpg', celular: '/banners/frete-retirada-celular.jpg' },
  ]
  return (
    <>
      <div className="mx-auto max-w-[1440px] px-4 pt-4 md:pt-6 lg:flex lg:gap-5">
        <BarraLateral verticais={verticais} />
        <div className="min-w-0 flex-1">
          <HeroSlider slides={slides} compacto />

          {/* Atalhos visuais dos produtos campeões: compra rápida sem filtro técnico */}
          <section aria-labelledby="atalhos-titulo" className="mt-5">
            <div className="mb-3 flex items-end justify-between gap-3">
              <div>
                <h1 id="atalhos-titulo" className="text-lg font-black leading-tight md:text-xl">O que você precisa imprimir hoje?</h1>
                <p className="text-xs text-black/60 sm:text-sm">Escolha uma categoria campeã e veja preços na hora, sem cadastro.</p>
              </div>
              <Link href="/categorias" className="inline-flex shrink-0 items-center gap-1 text-xs font-bold text-magenta hover:underline sm:text-sm">
                Todas as categorias<ArrowRight className="h-3.5 w-3.5" aria-hidden />
              </Link>
            </div>
            <div className="-mx-4 flex gap-2.5 overflow-x-auto px-4 pb-1 [scrollbar-width:none] sm:mx-0 sm:grid sm:grid-cols-4 sm:overflow-visible sm:px-0">
              {ATALHOS_CAMPEOES.map(({ slug, nome, detalhe, icone: Icone }) => (
                <Link
                  key={slug}
                  href={`/categoria/${slug}`}
                  className="group flex w-40 shrink-0 flex-col gap-1.5 rounded-xl2 border border-black/5 bg-white p-3 shadow-sm transition hover:-translate-y-0.5 hover:border-magenta/40 hover:shadow-md sm:w-auto"
                >
                  <span className="flex h-9 w-9 items-center justify-center rounded-lg bg-magenta/10 text-magenta transition group-hover:bg-magenta group-hover:text-white">
                    <Icone className="h-5 w-5" aria-hidden />
                  </span>
                  <span className="text-sm font-black leading-tight text-tinta">{nome}</span>
                  <span className="line-clamp-1 text-[11px] text-black/60">{detalhe}</span>
                </Link>
              ))}
            </div>
          </section>

          {/* Barra de vantagens e confiança real em BH */}
          <section aria-label="Vantagens e confiança" className="mt-4">
            <ul className="grid grid-cols-2 gap-2 rounded-xl2 bg-white p-3 shadow-sm xl:grid-cols-4">
              {VANTAGENS.map(({ icone: I, titulo, texto }) => (
                <li key={titulo} className="flex gap-2 p-1.5">
                  <I className="mt-0.5 h-5 w-5 shrink-0 text-magenta" aria-hidden />
                  <span>
                    <b className="block text-[13px] leading-snug">{titulo}</b>
                    <span className="mt-0.5 block text-[11px] leading-snug text-black/60 sm:text-xs">{texto}</span>
                  </span>
                </li>
              ))}
            </ul>
          </section>

          {/* Mais vendidos (campeões reais com foto, coloridos e link direto para sku_slug) */}
          {vendidos.length > 0 && (
            <section className="pt-8">
              <div className="mb-4 flex items-end justify-between gap-4">
                <div>
                  <h2 className="text-xl font-black md:text-2xl">Mais vendidos em BH</h2>
                  <p className="text-sm text-black/60">Os impressos mais pedidos por empresas, comércios e eventos.</p>
                </div>
                <Link href="/categorias" className="shrink-0 text-sm font-semibold text-magenta hover:underline">Ver catálogo</Link>
              </div>
              <div className="grid grid-cols-2 gap-3 md:grid-cols-3 xl:grid-cols-4">
                {vendidos.map((p) => <ProdutoCard key={p.ref} p={p} />)}
              </div>
            </section>
          )}

          {/* Destaques curados (sem abridores/chaveiros dominando a vitrine) */}
          {destaque.length > 0 && (
            <section className="pt-10">
              <div className="mb-4 flex items-end justify-between gap-4">
                <div>
                  <h2 className="text-xl font-black md:text-2xl">Destaques da gráfica</h2>
                  <p className="text-sm text-black/60">Seleção pronta para pedir online ou tirar dúvida pelo WhatsApp.</p>
                </div>
                <Link href="/categorias" className="shrink-0 text-sm font-semibold text-magenta hover:underline">Ver todos os produtos</Link>
              </div>
              <div className="grid grid-cols-2 gap-2.5 sm:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5 2xl:grid-cols-6">
                {destaque.map((m) => <ModeloCard key={m.ref} m={m} />)}
              </div>
            </section>
          )}

          <section className="pt-8">
            <CobrimosBanner />
          </section>

          <section aria-label="Segurança e avaliações" className="mt-6 rounded-xl2 bg-white p-4 shadow-sm">
            <div className="flex flex-wrap items-center justify-between gap-3">
              <div className="flex items-center gap-2 text-sm font-bold text-tinta">
                <BadgeCheck className="h-5 w-5 shrink-0 text-[#0E8A3E]" aria-hidden />
                <span>Gráfica online em Belo Horizonte com ponto de retirada na Praça Sete</span>
              </div>
              <a
                href={SITE.avaliacaoGoogle}
                target="_blank"
                rel="noopener"
                className="inline-flex items-center gap-1.5 rounded-full bg-amarelo/25 px-3 py-1 text-xs font-bold text-tinta hover:bg-amarelo/45"
              >
                <Star className="h-3.5 w-3.5 fill-amarelo text-amarelo" aria-hidden />Ver avaliações no Google
              </a>
            </div>
            <div className="mt-3">
              <SelosSeguranca escuro={false} />
            </div>
          </section>
        </div>
      </div>

      <section className="mx-auto max-w-[1440px] px-4 pt-12">
        <div className="grid overflow-hidden rounded-xl2 bg-white shadow-sm md:grid-cols-2">
          <div className="p-6 md:p-10">
            <span className="inline-flex items-center gap-1.5 rounded-full bg-[#0E8A3E]/10 px-3 py-1 text-xs font-bold text-[#0E8A3E]">
              <BadgePercent className="h-3.5 w-3.5" aria-hidden />Retirada grátis · Centro de BH
            </span>
            <h2 className="mt-3 flex items-center gap-2 text-2xl font-black"><MapPin className="h-6 w-6 shrink-0 text-magenta" aria-hidden />Ponto de retirada na Praça Sete</h2>
            <p className="mt-3 text-sm text-black/70">{SITE.endereco.aviso}</p>
            <address className="mt-4 text-sm not-italic">{SITE.endereco.rua}, {SITE.endereco.predio}<br />{SITE.endereco.bairro}, {SITE.endereco.cidade} - {SITE.endereco.uf}</address>
            <ul className="mt-4 space-y-1 text-sm">{SITE.horarios.map((h) => <li key={h.dias}><b>{h.dias}:</b> {h.horas}</li>)}</ul>
            <a
              href={linkWhatsApp(MENSAGENS_WHATSAPP.home)}
              target="_blank"
              rel="noopener"
              data-evento="Lead"
              className="mt-5 inline-flex h-11 items-center gap-2 rounded-lg bg-[#25d366] px-5 text-sm font-bold text-white shadow-sm hover:brightness-105"
            >
              <IconeWhatsApp className="h-5 w-5" />Tirar dúvida no WhatsApp
            </a>
          </div>
          <iframe title="Mapa da Sua Gráfica BH" src={SITE.mapaEmbed} className="h-72 w-full border-0 md:h-full" loading="lazy" referrerPolicy="strict-origin-when-cross-origin" />
        </div>
      </section>
    </>
  )
}
