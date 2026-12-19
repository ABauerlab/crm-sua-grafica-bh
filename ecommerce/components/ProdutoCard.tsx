import Link from 'next/link'
import { ImageOff } from 'lucide-react'
import { brl } from '@/lib/site'
import { fotoUrl, impressaoCurta, limparTitulo, type Modelo, type ProdutoResumo } from '@/lib/vitrine'

type ItemCard = ProdutoResumo | Modelo

export function ProdutoCard({ p }: { p: ItemCard }) {
  const foto = fotoUrl(p.foto)
  const href = `/produto/${p.sku_slug ?? p.produto_slug}`
  const titulo = limparTitulo(p.titulo)
  const impressao = impressaoCurta(p.impressao)
  const qtd = p.quantidade ?? null
  return (
    <Link href={href} className="group flex flex-col overflow-hidden rounded-xl2 border border-black/5 bg-white shadow-sm transition hover:-translate-y-0.5 hover:shadow-md focus-visible:outline focus-visible:outline-2 focus-visible:outline-magenta">
      <div className="relative aspect-[4/3] bg-papel">
        {foto ? (
          // eslint-disable-next-line @next/next/no-img-element
          <img src={foto} alt={titulo} loading="lazy" className="h-full w-full object-cover transition group-hover:scale-[1.03]" />
        ) : (
          <div className="flex h-full items-center justify-center text-black/25"><ImageOff className="h-10 w-10" aria-hidden /></div>
        )}
        {p.prazo_dias_uteis ? (
          <span className="absolute left-2 top-2 rounded-full bg-tinta/85 px-2 py-0.5 text-[10px] font-bold text-white backdrop-blur-sm">
            {p.prazo_dias_uteis} {p.prazo_dias_uteis === 1 ? 'dia útil' : 'dias úteis'}
          </span>
        ) : null}
      </div>
      <div className="flex flex-1 flex-col gap-1 p-3">
        <span className="text-[11px] font-semibold uppercase tracking-wide text-magenta">{p.categoria}</span>
        <span className="line-clamp-2 text-sm font-bold leading-snug text-tinta">{titulo}</span>
        {impressao && <span className="text-xs text-black/55">{impressao}</span>}
        <div className="mt-auto pt-2">
          <div className="flex flex-wrap items-baseline gap-x-1.5">
            {!qtd && <span className="text-[11px] text-black/55">a partir de</span>}
            <span className="text-lg font-black leading-none text-tinta">{brl(Number(p.a_partir_de))}</span>
            {qtd ? <span className="text-xs font-semibold text-black/60">/ {qtd.toLocaleString('pt-BR')} un.</span> : null}
          </div>
          <span className="mt-0.5 block text-[11px] text-black/55">ou 2x de {brl(Number(p.parcela_2x_a_partir_de))} sem juros</span>
          {p.sku && <span className="mt-1 block text-[10px] text-black/50">Ref. / SKU: <b className="font-mono text-tinta/80">{p.sku}</b></span>}
        </div>
      </div>
    </Link>
  )
}
