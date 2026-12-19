import { CreditCard, MessageCircle, QrCode, XCircle } from 'lucide-react'
import { linkWhatsApp } from '@/lib/site'

/**
 * Lote 3 (11/12/2026): cartão recusado na hora ou depois da análise do Mercado Pago. Tela vermelha explícita,
 * com o motivo já traduzido pelo servidor (mensagemRecusa) e os dois caminhos: outro cartão (formulário novo,
 * limpo) ou Pix, que aprova na hora.
 */
export function RecusaCartao({
  motivo,
  numeroPedido,
  onOutroCartao,
  onPix,
}: {
  motivo: string
  numeroPedido?: string
  onOutroCartao: () => void
  onPix: () => void
}) {
  const msgAjuda = numeroPedido
    ? `Olá! Meu cartão foi recusado ao tentar pagar o pedido ${numeroPedido}. Pode me ajudar?`
    : 'Olá! Meu cartão foi recusado no link de pagamento. Pode me ajudar?'
  return (
    <div role="alert" aria-live="assertive" className="entra mt-3 rounded-xl border-2 border-red-600 bg-red-50 p-4 text-red-900">
      <p className="flex items-center gap-2 text-base font-black">
        <XCircle className="h-6 w-6 shrink-0 text-red-600" aria-hidden />
        Pagamento não aprovado
      </p>
      <p className="mt-2 text-sm font-semibold">{motivo}</p>
      <p className="mt-1 text-xs text-red-900/80">
        Nenhum valor foi cobrado neste cartão. Dica: o cartão virtual temporário do app do seu banco costuma aprovar de primeira, ou você pode pagar no Pix com aprovação na hora.
      </p>
      <div className="mt-4 grid gap-2 sm:grid-cols-2">
        <button type="button" onClick={onPix} className="inline-flex min-h-12 items-center justify-center gap-2 rounded-lg bg-[#0E8A3E] px-4 py-2.5 font-bold text-white hover:brightness-110">
          <QrCode className="h-5 w-5 shrink-0" aria-hidden /> Pagar agora no Pix
        </button>
        <button type="button" onClick={onOutroCartao} className="inline-flex min-h-12 items-center justify-center gap-2 rounded-lg border-2 border-tinta bg-white px-4 py-2.5 font-bold text-tinta hover:bg-papel">
          <CreditCard className="h-5 w-5 shrink-0" aria-hidden /> Tentar outro cartão
        </button>
      </div>
      <p className="mt-3 text-center text-xs">
        <a href={linkWhatsApp(msgAjuda)} target="_blank" rel="noopener" className="inline-flex items-center gap-1 font-bold text-red-900 underline hover:text-tinta">
          <MessageCircle className="h-3.5 w-3.5 shrink-0 text-[#0E8A3E]" aria-hidden />Precisa de ajuda? Fale com a gente no WhatsApp
        </a>
      </p>
    </div>
  )
}
