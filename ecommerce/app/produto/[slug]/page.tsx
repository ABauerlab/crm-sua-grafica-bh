import type { Metadata } from 'next'
import Link from 'next/link'
import { notFound, permanentRedirect } from 'next/navigation'
import { ChevronRight, ImageOff } from 'lucide-react'
import { Abas } from '@/components/Abas'
import { CobrimosBanner } from '@/components/CobrimosBanner'
import { Configurador } from '@/components/Configurador'
import { SelosSeguranca } from '@/components/SelosSeguranca'
import { ViewContent } from '@/components/ViewContent'
import { SITE, brl } from '@/lib/site'
import { CompreJunto } from '@/components/CompreJunto'
import {
  acabamentoLegivel,
  campanhaLoja,
  ehColorido,
  ehPretoEBranco,
  fotoUrl,
  impressaoComCodigo,
  impressaoCurta,
  materialLegivel,
  modelos,
  skuDoProdutoAntigo,
  skuProduto,
  REF_DA_URL,
  type Modelo,
} from '@/lib/vitrine'

// Combinações de venda cruzada por categoria (primeira que casar). Padrão: cartões de visita.
const PARES: [RegExp, string][] = [
  [/cartoes|cartao/, 'adesivos'],
  [/panfleto|filipeta|folhas|folder/, 'cartoes-de-visita'],
  [/adesivo|rotulo|tag/, 'sacolas-e-sacos'],
  [/banner|lona|faixa|wind|roll-up/, 'panfletos-flyers-e-folhetos'],
  [/cracha/, 'cordoes'],
  [/cordoes/, 'cracha'],
  [/pasta/, 'cartoes-de-visita'],
  [/sacola|caixa|embalagem/, 'adesivos'],
  [/cardapio|delivery/, 'adesivos'],
  [/bloco|timbrado|envelope/, 'cartoes-de-visita'],
  [/convite|festa/, 'adesivos'],
]

const GARANTIAS_PRODUTO = [
  { rotulo: 'Produção hoje', texto: 'Pedido pago até 10h30 (dia útil) entra na produção no mesmo dia.' },
  { rotulo: 'Retirada e envio', texto: 'Retirada grátis na Praça Sete ou envio para todo o Brasil.' },
  { rotulo: 'Prova da arte', texto: 'Você confere e aprova a arte antes de ir para a impressão.' },
  { rotulo: 'Pagamento seguro', texto: 'Pix na hora ou 2x sem juros via Mercado Pago.' },
] as const

export const revalidate = 900

function escolherCompreJunto(candidatos: Modelo[], produtoSlugAtual: string, precoAtual: number): Modelo[] {
  const unicos: Modelo[] = []
  const vistos = new Set<string>([produtoSlugAtual])
  for (const m of candidatos) {
    if (!m.ref || vistos.has(m.produto_slug)) continue
    vistos.add(m.produto_slug)
    unicos.push(m)
  }
  const temColorido = unicos.some((m) => ehColorido(m.impressao) && !!m.foto)
  const filtrados = temColorido ? unicos.filter((m) => !ehPretoEBranco(m.impressao)) : unicos
  const minTicket = Math.max(25, precoAtual * 0.25)
  const maxTicket = Math.max(precoAtual * 2.5, 280)
  const pontuar = (m: Modelo) => {
    let pts = 0
    if (m.foto) pts += 100
    if (m.sku_slug) pts += 15
    if (ehColorido(m.impressao)) pts += 30
    if (ehPretoEBranco(m.impressao)) pts -= 60
    if (m.a_partir_de >= minTicket && m.a_partir_de <= maxTicket) pts += 40
    return pts
  }
  return [...filtrados]
    .sort((a, b) => pontuar(b) - pontuar(a) || Math.abs(a.a_partir_de - precoAtual) - Math.abs(b.a_partir_de - precoAtual))
    .slice(0, 2)
}

export async function generateMetadata({ params }: { params: Promise<{ slug: string }> }): Promise<Metadata> {
  const { slug } = await params
  const p = await skuProduto(slug)
  if (!p) return { title: 'Produto não encontrado' }
  const nome = nomeDoSku(p)
  const descLimpa = `${nome} (${p.categoria}). ${p.impressao ?? ''} ${p.formato ?? ''}, ${(p.quantidade ?? 1).toLocaleString('pt-BR')} unidades por ${brl(p.preco)} no Pix ou 2x sem juros. Produção rápida em Belo Horizonte e envio para todo o Brasil.`
    .replace(/\s+/g, ' ')
    .trim()
  const foto = fotoUrl(p.fotos[0])
  return {
    title: nome,
    description: descLimpa,
    alternates: { canonical: `/produto/${p.sku_slug}` },
    openGraph: { title: nome, description: descLimpa, images: foto ? [foto] : [] },
  }
}

/** Nome do produto = título + quantidade (+ opção, quando o mesmo produto tem versões sem descrição própria). */
function nomeDoSku(p: { titulo: string; quantidade: number | null; variante: string | null }) {
  return `${p.titulo} · ${(p.quantidade ?? 1).toLocaleString('pt-BR')} un.${p.variante ? ` · ${p.variante}` : ''}`
}

export default async function PaginaProduto({ params }: { params: Promise<{ slug: string }> }) {
  const { slug } = await params
  // link antigo (produto agrupado): vai para o SKU mais barato do grupo
  if (!REF_DA_URL.test(slug)) {
    const novo = await skuDoProdutoAntigo(slug)
    if (novo) permanentRedirect(`/produto/${novo}`)
    notFound()
  }
  const [p, campanha] = await Promise.all([skuProduto(slug), campanhaLoja()])
  if (!p) notFound()
  if (p.sku_slug !== slug) permanentRedirect(`/produto/${p.sku_slug}`)
  const nome = nomeDoSku(p)
  const foto = fotoUrl(p.fotos[0])
  const par = PARES.find(([re]) => re.test(p.categoria_slug))?.[1] ?? 'cartoes-de-visita'
  const candidatos = (await modelos([par], { limite: 12 })).modelos
  const sugestoes = escolherCompreJunto(candidatos, p.produto_slug, p.preco)
  const f = p.ficha ?? {}
  const acabamentos = [...new Set([...(f.acabamentos_catalogo ?? []).map(acabamentoLegivel), ...(p.acabamentos ?? []), ...(f.acabamento ? [f.acabamento] : [])].filter(Boolean))]
  const linhasFicha: [string, string | null | undefined][] = [
    ['Papel / material', materialLegivel(f.material ?? f.material_catalogo)],
    ['Gramatura', f.gramatura_g ? `${Number(f.gramatura_g).toLocaleString('pt-BR')} g` : null],
    ['Espessura', f.espessura], ['Impressão / cores', impressaoComCodigo(f.impressao ?? p.impressao, f.codigo_cores)],
    ['Tamanho final', f.tamanho_final ?? p.formato], ['Arte com sangria (3 mm)', f.arte_com_sangria],
    ['Acabamentos', acabamentos.length ? acabamentos.join(', ') : null],
    ['Prazo de produção', p.prazo_dias_uteis ? `${p.prazo_dias_uteis} dias úteis após pagamento e arte liberada` : null],
  ]
  const jsonLd = {
    '@context': 'https://schema.org', '@type': 'Product', name: nome, sku: p.sku ?? undefined, category: p.categoria, image: foto ? [foto] : undefined,
    description: p.especificacao ?? undefined, brand: { '@type': 'Brand', name: SITE.nome },
    offers: { '@type': 'Offer', priceCurrency: 'BRL', price: p.preco, url: `${SITE.url}/produto/${p.sku_slug}`,
      availability: 'https://schema.org/InStock', seller: { '@type': 'Organization', name: SITE.nome } },
  }
  return (
    <div className="mx-auto max-w-[1440px] px-4 pb-24 pt-4 md:py-6 lg:pb-8">
      <nav aria-label="Caminho" className="mb-3 flex flex-wrap items-center gap-1 text-xs text-black/55 md:mb-4">
        <Link href="/" className="hover:text-magenta">Início</Link><ChevronRight className="h-3 w-3" aria-hidden />
        <Link href={`/categoria/${p.categoria_slug}`} className="hover:text-magenta">{p.categoria}</Link><ChevronRight className="h-3 w-3" aria-hidden />
        <span className="text-tinta">{nome}</span>
      </nav>
      <div className="grid gap-6 lg:grid-cols-[minmax(0,440px)_1fr]">
        <div className="space-y-4">
          <div className="overflow-hidden rounded-lg border border-black/10 bg-white">
            {foto
              // eslint-disable-next-line @next/next/no-img-element
              ? <img src={foto} alt={nome} className="aspect-[4/3] w-full object-cover lg:aspect-square" />
              : <div className="flex aspect-square items-center justify-center text-black/25"><ImageOff className="h-16 w-16" aria-hidden /></div>}
          </div>
          <ul className="hidden divide-y divide-black/10 rounded-lg border border-black/10 bg-white text-xs lg:block">
            {GARANTIAS_PRODUTO.map(({ rotulo, texto }) => (
              <li key={rotulo} className="px-3.5 py-2.5 leading-snug text-black/70">
                <b className="text-tinta">{rotulo}:</b> {texto}
              </li>
            ))}
          </ul>
        </div>
        <div className="space-y-5">
          <div>
            <span className="text-xs font-semibold uppercase tracking-wide text-black/55">{p.categoria}</span>
            <h1 className="mt-1 text-xl font-black leading-tight tracking-tight md:text-2xl">{nome}</h1>
            <p className="mt-1.5 text-sm text-black/65">{[impressaoCurta(p.impressao), p.formato, p.prazo_dias_uteis ? `Produção: ${p.prazo_dias_uteis} ${p.prazo_dias_uteis === 1 ? 'dia útil' : 'dias úteis'}` : null].filter(Boolean).join(' · ')}</p>
            {p.sku && <p className="mt-1.5 text-xs text-black/60">Ref. / SKU: <span className="rounded border border-black/10 bg-white px-1.5 py-0.5 font-mono font-semibold text-tinta">{p.sku}</span></p>}
          </div>
          <Configurador
            slug={p.produto_slug}
            skuSlug={p.sku_slug}
            refAtual={p.ref}
            sku={p.sku}
            titulo={nome}
            foto={p.fotos[0] ?? null}
            opcoes={p.quantidades}
            irmaos={p.irmaos}
            formato={p.formato}
            campanha={campanha}
          />
          <ul className="divide-y divide-black/10 rounded-lg border border-black/10 bg-white text-xs lg:hidden">
            {GARANTIAS_PRODUTO.map(({ rotulo, texto }) => (
              <li key={rotulo} className="px-3.5 py-2.5 leading-snug text-black/70">
                <b className="text-tinta">{rotulo}:</b> {texto}
              </li>
            ))}
          </ul>
          <CobrimosBanner produto={nome} />
          <SelosSeguranca escuro={false} />
        </div>
      </div>

      <div className="mt-10 rounded-lg border border-black/10 bg-white px-5">
        <Abas abas={[
          { id: 'descricao', titulo: 'Descrição', conteudo: (
            <div className="space-y-2">
              <p>{p.especificacao ? `${p.titulo}: ${p.especificacao}.` : p.titulo}</p>
              {(f.observacoes ?? []).map((o) => <p key={o}>{o}</p>)}
            </div>) },
          { id: 'ficha', titulo: 'Ficha técnica', conteudo: (
            <dl className="grid gap-x-6 gap-y-2 sm:grid-cols-[200px_1fr]">
              {linhasFicha.filter(([, v]) => v).map(([k, v]) => <div key={k} className="contents"><dt className="font-semibold">{k}</dt><dd>{v}</dd></div>)}
            </dl>) },
          { id: 'arquivo', titulo: 'Arquivo e arte', conteudo: (
            <div className="space-y-2">
              <p>Aceitamos PDF em alta qualidade (de preferência PDF/X-1a): 300 DPI, sangria de 3 mm, textos convertidos em curva e cores em CMYK.</p>
              {f.arte_com_sangria && <p>Monte a arte em <b>{f.arte_com_sangria}</b> (com 3 mm de sangria) para o tamanho final de <b>{f.tamanho_final ?? p.formato}</b>, e mantenha textos a pelo menos 3 mm da borda.</p>}
              <p>Você pode anexar o PDF direto na finalização do pedido ou enviar pelo WhatsApp após o pagamento. Antes de imprimir, nossa equipe sempre confere o arquivo e envia a prova para a sua aprovação.</p>
              <p>
                Precisa de ajuste técnico? Escolha <b>Conferência e ajuste técnico</b> acima. Sem arte pronta?{' '}
                {campanha.ativa
                  ? <>Aproveite a <b>Criação completa da arte grátis na campanha atual</b> (selecionando a opção acima).</>
                  : <>Escolha <b>Criação completa da arte</b> acima para nossa equipe desenvolver do zero para você.</>}
              </p>
            </div>) },
          { id: 'entrega', titulo: 'Prazo e entrega', conteudo: (
            <div className="space-y-2">
              <p>Pedidos pagos até <b>10h30 de dia útil</b> (com arte aprovada) começam a ser produzidos no mesmo dia. Depois disso, entram na fila do próximo dia útil.</p>
              <p><b>Retirada grátis e agendada na Praça Sete:</b> {SITE.endereco.rua}, {SITE.endereco.predio} ({SITE.endereco.bairro}, {SITE.endereco.cidade}/{SITE.endereco.uf}).</p>
              <p><b>Frete grátis nos 7 bairros centrais de BH</b> (consulte seu CEP acima) e envio pelos Correios/transportadora para todo o Brasil.</p>
            </div>) },
        ]} />
      </div>

      <CompreJunto sugestoes={sugestoes} />

      {p.variacoes.length > 0 && (
        <section className="mt-10">
          <h2 className="mb-4 text-xl font-black tracking-tight">Outras opções de {p.categoria}</h2>
          <div className="grid grid-cols-2 gap-3 sm:grid-cols-3 lg:grid-cols-6">
            {p.variacoes.map((v) => {
              const fv = fotoUrl(v.foto)
              return (
                <Link key={v.produto_slug} href={`/produto/${v.sku_slug}`} className="group overflow-hidden rounded-lg border border-black/10 bg-white text-sm transition hover:border-black/25 hover:shadow-md">
                  {fv
                    // eslint-disable-next-line @next/next/no-img-element
                    ? <img src={fv} alt="" loading="lazy" className="aspect-square w-full object-cover transition duration-300 group-hover:scale-[1.03]" />
                    : <div className="aspect-square bg-papel" />}
                  <div className="p-2.5"><b className="line-clamp-2 leading-snug text-tinta group-hover:text-magenta">{v.titulo}</b>
                    <span className="block text-xs text-black/55">{v.impressao}</span>
                    <span className="text-xs">a partir de <b>{brl(Number(v.a_partir_de))}</b></span></div>
                </Link>)
            })}
          </div>
        </section>
      )}
      <ViewContent nome={nome} categoria={p.categoria} valor={p.preco} produtoRef={p.ref} />
      <script type="application/ld+json" dangerouslySetInnerHTML={{ __html: JSON.stringify(jsonLd) }} />
    </div>
  )
}
