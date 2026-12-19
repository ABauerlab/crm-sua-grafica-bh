import { ArrowRight } from 'lucide-react'
import { linkWhatsApp } from '@/lib/site'

/** Política "Cobrimos qualquer orçamento": a proposta vai pelo WhatsApp e a condição sai da trava do banco (nunca abaixo do piso). */
export function CobrimosBanner({ produto }: { produto?: string }) {
  const msg = produto
    ? `Olá! Tenho um orçamento menor da concorrência para ${produto} e queria que vocês cobrissem. Vou mandar a proposta aqui.`
    : 'Olá! Tenho um orçamento menor da concorrência e queria que vocês cobrissem. Vou mandar a proposta aqui.'
  return (
    <a
      href={linkWhatsApp(msg)}
      target="_blank"
      rel="noopener"
      data-evento="Lead"
      className="group flex flex-col justify-between gap-3 rounded-lg border border-black/15 border-l-4 border-l-tinta bg-white px-5 py-4 text-sm transition hover:border-l-magenta hover:shadow-sm sm:flex-row sm:items-center"
    >
      <div>
        <b className="block text-base font-black text-tinta">Tem um orçamento menor da concorrência? Nós cobrimos a oferta.</b>
        <span className="mt-0.5 block text-black/65">
          Envie a proposta no WhatsApp com a mesma especificação (papel, cores, quantidade e acabamento) que avaliamos na hora.
        </span>
      </div>
      <span className="inline-flex shrink-0 items-center gap-1.5 text-sm font-bold text-magenta group-hover:underline">
        Enviar proposta<ArrowRight className="h-4 w-4" aria-hidden />
      </span>
    </a>
  )
}
