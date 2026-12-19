import { BadgeCheck, Lock, MapPin, ShieldCheck, Star } from 'lucide-react'
import { SITE } from '@/lib/site'

/** Selo compacto de confiança visível logo antes das opções de pagamento (sem empurrar o botão para baixo). */
export function MicroSeloConfianca() {
  return (
    <p className="mt-1.5 flex flex-wrap items-center gap-x-3 gap-y-1 text-xs text-black/65">
      <span className="inline-flex items-center gap-1"><BadgeCheck className="h-3.5 w-3.5 text-[#0E8A3E]" aria-hidden />CNPJ ativo em BH</span>
      <span className="inline-flex items-center gap-1"><MapPin className="h-3.5 w-3.5 text-magenta" aria-hidden />Retirada na Praça Sete</span>
      <span className="inline-flex items-center gap-1"><ShieldCheck className="h-3.5 w-3.5 text-[#0E8A3E]" aria-hidden />Arte aprovada antes de imprimir</span>
    </p>
  )
}

/** Bloco de confiança colado ao botão de pagar (Lote 10): quem recebe, onde retirar, arte aprovada antes e pagamento seguro.
 *  O endereço é o ponto de RETIRADA agendada (decisão do dono, 09/11/2026), nunca como comércio aberto. */
export function Confianca() {
  const e = SITE.endereco
  return (
    <aside aria-label="Por que comprar com segurança" className="mt-4 rounded-xl border border-black/10 bg-papel p-3.5 text-[13px] leading-snug text-black/75">
      <ul className="space-y-2.5">
        <li className="flex gap-2.5">
          <BadgeCheck className="mt-0.5 h-4 w-4 shrink-0 text-[#0E8A3E]" aria-hidden />
          <span><b className="text-tinta">{SITE.nome}</b> · CNPJ {SITE.cnpj}<br /><span className="text-black/60">Razão social (nome no seu banco): <b data-razao-social>{SITE.razaoSocial}</b></span></span>
        </li>
        <li className="flex gap-2.5">
          <MapPin className="mt-0.5 h-4 w-4 shrink-0 text-magenta" aria-hidden />
          <span><b className="text-tinta">Ponto de retirada em BH:</b> {e.rua}, {e.predio}, Praça Sete, Centro, {e.cidade}</span>
        </li>
        <li className="flex gap-2.5">
          <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-[#0E8A3E]" aria-hidden />
          <span><b className="text-tinta">Arte aprovada por você antes de imprimir.</b> Nada vai para a impressão sem o seu ok.</span>
        </li>
        <li className="flex gap-2.5">
          <Lock className="mt-0.5 h-4 w-4 shrink-0 text-[#009EE3]" aria-hidden />
          <span><b className="text-tinta">Pagamento seguro via Mercado Pago.</b> Os dados do cartão vão direto ao Mercado Pago e nunca passam pelo nosso servidor.</span>
        </li>
        <li className="flex gap-2.5">
          <Star className="mt-0.5 h-4 w-4 shrink-0 fill-amarelo text-amarelo" aria-hidden />
          <span>
            <b className="text-tinta">Empresa real em Belo Horizonte.</b>{' '}
            <a href={SITE.avaliacaoGoogle} target="_blank" rel="noopener" className="font-semibold text-magenta underline">Confira nossas avaliações no Google</a>
          </span>
        </li>
      </ul>
    </aside>
  )
}
