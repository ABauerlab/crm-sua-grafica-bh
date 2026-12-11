import { CreditCard, QrCode, XCircle } from 'lucide-react'

/**
 * Lote 3 (11/12/2026): cartão recusado na hora ou depois da análise do Mercado Pago. Tela vermelha explícita,
 * com o motivo já traduzido pelo servidor (mensagemRecusa) e os dois caminhos: outro cartão (formulário novo,
 * limpo) ou Pix, que aprova na hora.
 */
export function RecusaCartao({ motivo, onOutroCartao, onPix }: { motivo: string; onOutroCartao: () => void; onPix: () => void }) {
  return (
    <div role="alert" aria-live="assertive" className="entra mt-3 rounded-xl border-2 border-red-600 bg-red-50 p-4 text-red-900">
      <p className="flex items-center gap-2 text-base font-black">
        <XCircle className="h-6 w-6 shrink-0 text-red-600" aria-hidden />
        Pagamento não aprovado
      </p>
      <p className="mt-2 text-sm font-semibold">{motivo}</p>
      <p className="mt-1 text-xs text-red-900/80">Nenhum valor foi cobrado neste cartão.</p>
      <div className="mt-4 grid gap-2 sm:grid-cols-2">
        <button type="button" onClick={onPix} className="inline-flex h-12 items-center justify-center gap-2 rounded-lg bg-[#0E8A3E] px-4 font-bold text-white hover:brightness-110">
          <QrCode className="h-5 w-5" aria-hidden /> Pagar agora no Pix
        </button>
        <button type="button" onClick={onOutroCartao} className="inline-flex h-12 items-center justify-center gap-2 rounded-lg border-2 border-tinta bg-white px-4 font-bold text-tinta hover:bg-papel">
          <CreditCard className="h-5 w-5" aria-hidden /> Tentar outro cartão
        </button>
      </div>
    </div>
  )
}
