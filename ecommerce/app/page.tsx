import Link from 'next/link'
import { ArrowRight, ImageOff } from 'lucide-react'
import { HeroSlider, type Slide } from '@/components/HeroSlider'
import { BarraLateral } from '@/components/BarraLateral'
import { ModeloCard } from '@/components/ModeloCard'
import { CobrimosBanner } from '@/components/CobrimosBanner'
import { ProdutoCard } from '@/components/ProdutoCard'
import { SelosSeguranca } from '@/components/SelosSeguranca'
import { IconeWhatsApp } from '@/components/IconeWhatsApp'
import { SITE, linkWhatsApp, MENSAGENS_WHATSAPP } from '@/lib/site'
import { arvore, ehColorido, ehPretoEBranco, fotoUrl, modelosFiltrados, type Modelo } from '@/lib/vitrine'

export const revalidate = 3600

const VANTAGENS = [
  { destaque: 'Até 10h30', titulo: 'Produção no mesmo dia', texto: 'Pedido pago em dia útil entra na produção hoje.' },
  { destaque: 'Pix ou 2x', titulo: 'Sem juros no cartão', texto: 'Aprovação na hora via Mercado Pago.' },
  { destaque: '7 bairros', titulo: 'Frete grátis em BH', texto: 'Região central grátis e envio para todo o Brasil.' },
  { destaque: 'Praça Sete', titulo: 'Retirada sem custo', texto: 'Retire no Centro de BH, com hora marcada.' },
] as const

/** Atalhos visuais dos 8 produtos campeões da gráfica com foto real do catálogo (sem ícones decorativos). */
const ATALHOS_CAMPEOES = [
  { slug: 'cartoes-de-visita', grupos: ['cartoes-de-visita'], nome: 'Cartões de Visita', detalhe: 'Couchê 300g, fosco e verniz' },
  { slug: 'panfletos-flyers-e-folhetos', grupos: ['panfletos-flyers-e-folhetos'], nome: 'Panfletos e Flyers', detalhe: 'Divulgação rápida e acessível' },
  { slug: 'adesivos', grupos: ['adesivos', 'rotulos'], nome: 'Adesivos e Rótulos', detalhe: 'Vinil, papel e corte especial' },
  { slug: 'banners-faixas-lonas-e-tecidos', grupos: ['banners-faixas-lonas-e-tecidos'], nome: 'Banners e Faixas', detalhe: 'Lona 440g com acabamento' },
  { slug: 'cracha', grupos: ['cracha', 'cordoes'], nome: 'Crachás e Cordões', detalhe: 'PVC, eventos e empresas' },
  { slug: 'sacolas-e-sacos', grupos: ['sacolas-e-sacos'], nome: 'Sacolas e Embalagens', detalhe: 'Kraft e personalizadas' },
  { slug: 'pastas', grupos: ['pastas'], nome: 'Pastas Corporativas', detalhe: 'Com bolsa ou orelha' },
  { slug: 'blocos-comandas-receituarios-e-taloes', grupos: ['blocos-comandas-receituarios-e-taloes', 'papel-timbrado', 'cardapios'], nome: 'Blocos e Papelaria', detalhe: 'Comandas, talões e timbrado' },
] as const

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

async function carregarVitrines(): Promise<{
  vendidos: Modelo[]
  destaque: Modelo[]
  fotosCategorias: Record<string, string | null>
}> {
  const lotes = await Promise.all(ATALHOS_CAMPEOES.map((a) => modelosFiltrados([...a.grupos], { limite: 18 })))
  const filas = lotes.map((lote) => {
    const vistos = new Set<string>()
    return ordenarCampeoes(lote.modelos).filter((m) => {
      const chave = m.produto_slug || m.ref
      if (vistos.has(chave)) return false
      vistos.add(chave)
      return true
    })
  })

  // 1) Mais vendidos + foto real de capa para cada uma das 8 categorias campeãs (sempre colorido com foto quando houver)
  const vendidos: Modelo[] = []
  const refsVendidos = new Set<string>()
  const fotosCategorias: Record<string, string | null> = {}

  for (let i = 0; i < ATALHOS_CAMPEOES.length; i++) {
    const atalho = ATALHOS_CAMPEOES[i]
    const fila = filas[i] ?? []
    const principal = fila[0]
    if (principal) {
      vendidos.push(principal)
      refsVendidos.add(principal.ref)
    }
    const ptsBase = principal ? pontuarModelo(principal) : 0
    const alternativaMesmaCat = fila.find(
      (m) => m.foto && m.foto !== principal?.foto && m.categoria_slug === atalho.slug && pontuarModelo(m) >= ptsBase - 15,
    )
    const mesmaCat = fila.find((m) => m.foto && m.categoria_slug === atalho.slug)
    const qualquerFoto = fila.find((m) => m.foto)
    fotosCategorias[atalho.slug] = alternativaMesmaCat?.foto ?? mesmaCat?.foto ?? qualquerFoto?.foto ?? null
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

  return { vendidos, destaque, fotosCategorias }
}

export default async function Home() {
  const [{ vendidos, destaque, fotosCategorias }, verticais] = await Promise.all([carregarVitrines(), arvore()])

  // Fallback seguro usando a foto da própria árvore de categorias se algum lote vier vazio
  const fotosArvore = new Map<string, string | null>()
  for (const v of verticais) {
    for (const c of v.categorias) {
      const f = c.foto ?? c.subcategorias.find((s) => s.foto)?.foto ?? null
      if (f) fotosArvore.set(c.slug, f)
    }
  }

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

          {/* Atalhos das 8 categorias campeãs com foto real de produto */}
          <section aria-labelledby="atalhos-titulo" className="mt-6">
            <div className="mb-3.5 flex items-end justify-between gap-3">
              <div>
                <h1 id="atalhos-titulo" className="text-xl font-black tracking-tight text-tinta md:text-2xl">O que você precisa imprimir hoje?</h1>
                <p className="mt-0.5 text-xs text-black/60 sm:text-sm">Escolha uma categoria e veja preços na hora, sem cadastro.</p>
              </div>
              <Link href="/categorias" className="inline-flex shrink-0 items-center gap-1 text-xs font-bold text-magenta hover:underline sm:text-sm">
                Todas as categorias<ArrowRight className="h-3.5 w-3.5" aria-hidden />
              </Link>
            </div>
            <div className="-mx-4 flex snap-x snap-mandatory gap-3 overflow-x-auto px-4 pb-1 [scrollbar-width:none] sm:mx-0 sm:grid sm:grid-cols-4 sm:overflow-visible sm:px-0">
              {ATALHOS_CAMPEOES.map(({ slug, nome, detalhe }) => {
                const foto = fotoUrl(fotosCategorias[slug] ?? fotosArvore.get(slug))
                return (
                  <Link
                    key={slug}
                    href={`/categoria/${slug}`}
                    className="group flex w-44 shrink-0 snap-start flex-col overflow-hidden rounded-lg border border-black/10 bg-white transition hover:border-black/30 hover:shadow-md focus-visible:outline focus-visible:outline-2 focus-visible:outline-magenta sm:w-auto"
                  >
                    <div className="aspect-[16/10] w-full overflow-hidden bg-papel">
                      {foto ? (
                        // eslint-disable-next-line @next/next/no-img-element
                        <img
                          src={foto}
                          alt={nome}
                          loading="eager"
                          className="h-full w-full object-cover transition duration-300 group-hover:scale-[1.04]"
                        />
                      ) : (
                        <div className="flex h-full items-center justify-center text-black/20">
                          <ImageOff className="h-7 w-7" aria-hidden />
                        </div>
                      )}
                    </div>
                    <div className="flex flex-1 flex-col justify-center px-3 py-2.5">
                      <span className="text-sm font-black leading-snug text-tinta transition-colors group-hover:text-magenta">{nome}</span>
                      <span className="mt-0.5 line-clamp-1 text-xs text-black/55">{detalhe}</span>
                    </div>
                  </Link>
                )
              })}
            </div>
          </section>

          {/* Barra editorial limpa de vantagens e entrega em BH */}
          <section aria-label="Vantagens e confiança" className="mt-5">
            <ul className="grid grid-cols-2 gap-px overflow-hidden rounded-lg border border-black/10 bg-black/10 xl:grid-cols-4">
              {VANTAGENS.map(({ destaque: selo, titulo, texto }) => (
                <li key={titulo} className="bg-white px-4 py-3.5">
                  <span className="block text-[11px] font-bold uppercase tracking-wider text-black/45">{selo}</span>
                  <b className="mt-0.5 block text-[13px] font-black leading-snug text-tinta">{titulo}</b>
                  <span className="mt-0.5 block text-xs leading-snug text-black/60">{texto}</span>
                </li>
              ))}
            </ul>
          </section>

          {/* Mais vendidos (campeões reais com foto, coloridos e link direto para sku_slug) */}
          {vendidos.length > 0 && (
            <section className="pt-9">
              <div className="mb-4 flex items-end justify-between gap-4">
                <div>
                  <h2 className="text-xl font-black tracking-tight md:text-2xl">Mais vendidos em BH</h2>
                  <p className="text-sm text-black/60">Os impressos mais pedidos por empresas, comércios e eventos.</p>
                </div>
                <Link href="/categorias" className="shrink-0 text-sm font-bold text-magenta hover:underline">Ver catálogo</Link>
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
                  <h2 className="text-xl font-black tracking-tight md:text-2xl">Destaques da gráfica</h2>
                  <p className="text-sm text-black/60">Seleção pronta para pedir online ou tirar dúvida pelo WhatsApp.</p>
                </div>
                <Link href="/categorias" className="shrink-0 text-sm font-bold text-magenta hover:underline">Ver todos os produtos</Link>
              </div>
              <div className="grid grid-cols-2 gap-2.5 sm:grid-cols-3 lg:grid-cols-4 xl:grid-cols-5 2xl:grid-cols-6">
                {destaque.map((m) => <ModeloCard key={m.ref} m={m} />)}
              </div>
            </section>
          )}

          <section className="pt-8">
            <CobrimosBanner />
          </section>

          <section aria-label="Segurança e avaliações" className="mt-6 rounded-lg border border-black/10 bg-white px-5 py-4">
            <div className="flex flex-wrap items-center justify-between gap-3 border-b border-black/10 pb-3">
              <p className="text-sm font-bold text-tinta">Gráfica online em Belo Horizonte com ponto de retirada na Praça Sete</p>
              <a
                href={SITE.avaliacaoGoogle}
                target="_blank"
                rel="noopener"
                className="inline-flex items-center gap-1 text-xs font-bold text-magenta hover:underline"
              >
                Ver avaliações no Google<ArrowRight className="h-3.5 w-3.5" aria-hidden />
              </a>
            </div>
            <div className="pt-3">
              <SelosSeguranca escuro={false} />
            </div>
          </section>
        </div>
      </div>

      <section className="mx-auto max-w-[1440px] px-4 pt-10">
        <div className="grid overflow-hidden rounded-lg border border-black/10 bg-white md:grid-cols-2">
          <div className="p-6 md:p-10">
            <p className="text-xs font-bold uppercase tracking-wider text-black/50">Retirada grátis · Centro de BH</p>
            <h2 className="mt-2 text-2xl font-black tracking-tight text-tinta">Ponto de retirada na Praça Sete</h2>
            <p className="mt-3 text-sm leading-relaxed text-black/70">{SITE.endereco.aviso}</p>
            <address className="mt-4 text-sm not-italic leading-relaxed text-tinta">{SITE.endereco.rua}, {SITE.endereco.predio}<br />{SITE.endereco.bairro}, {SITE.endereco.cidade} - {SITE.endereco.uf}</address>
            <ul className="mt-4 space-y-1 text-sm text-black/75">{SITE.horarios.map((h) => <li key={h.dias}><b className="text-tinta">{h.dias}:</b> {h.horas}</li>)}</ul>
            <a
              href={linkWhatsApp(MENSAGENS_WHATSAPP.home)}
              target="_blank"
              rel="noopener"
              data-evento="Lead"
              className="mt-6 inline-flex h-11 items-center gap-2 rounded-lg bg-[#25d366] px-5 text-sm font-bold text-white transition hover:brightness-105"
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
