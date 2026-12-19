import { Lock, ShieldCheck } from 'lucide-react'
import { SITE } from '@/lib/site'

/** Selos do rodapé, carrinho e checkout. Só afirma o que é verdade (HTTPS, Mercado Pago, CNPJ, avaliações públicas). */
export function SelosSeguranca({ escuro = true }: { escuro?: boolean }) {
  const texto = escuro ? 'text-white/75' : 'text-black/65'
  const divisor = escuro ? 'text-white/25' : 'text-black/25'
  const link = escuro ? 'font-semibold text-white underline hover:text-amarelo' : 'font-semibold text-tinta underline hover:text-magenta'
  return (
    <ul className={`flex flex-wrap items-center gap-x-4 gap-y-2 text-xs ${texto}`} aria-label="Segurança da compra">
      <li className="inline-flex items-center gap-1.5">
        <Lock className="h-3.5 w-3.5 shrink-0 opacity-75" aria-hidden />
        <span>Site seguro (HTTPS)</span>
      </li>
      <li aria-hidden className={`hidden sm:inline ${divisor}`}>·</li>
      <li className="inline-flex items-center gap-1.5">
        <ShieldCheck className="h-3.5 w-3.5 shrink-0 opacity-75" aria-hidden />
        <span>Pagamento pelo Mercado Pago</span>
      </li>
      <li aria-hidden className={`hidden sm:inline ${divisor}`}>·</li>
      <li>Compra protegida</li>
      <li aria-hidden className={`hidden sm:inline ${divisor}`}>·</li>
      <li>CNPJ {SITE.cnpj}</li>
      <li aria-hidden className={`hidden sm:inline ${divisor}`}>·</li>
      <li>
        <a href={SITE.avaliacaoGoogle} target="_blank" rel="noopener" className={link}>
          Avaliações no Google
        </a>
      </li>
    </ul>
  )
}
