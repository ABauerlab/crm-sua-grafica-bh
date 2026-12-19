'use client'
import { useEffect, useRef, useState } from 'react'
import { initMercadoPago, Payment } from '@mercadopago/sdk-react'
import { chamar, carregarSeguranca, lerDeviceId } from '@/lib/pagar'
import { brl } from '@/lib/site'

let iniciado: string | null = null

/** Quadro do desafio 3DS do banco (o cliente confirma no app do banco; a tela confere o pagamento sozinha a cada 4 s). */
function Desafio3ds({ url, creq, onFechar }: { url: string; creq: string; onFechar: () => void }) {
  const form = useRef<HTMLFormElement>(null)
  useEffect(() => { form.current?.submit() }, [])
  return (
    <div role="dialog" aria-modal="true" aria-label="Confirmação do banco" className="fixed inset-0 z-50 flex items-center justify-center bg-black/60 p-3">
      <div className="w-full max-w-md overflow-hidden rounded-xl bg-white">
        <div className="flex items-center justify-between border-b border-black/10 px-4 py-2">
          <b className="text-sm">Confirme com o seu banco</b>
          <button type="button" onClick={onFechar} className="text-sm font-bold text-magenta">Fechar</button>
        </div>
        <iframe name="mp-3ds" title="Confirmação do banco" className="h-[28rem] w-full border-0" />
        <form ref={form} method="post" target="mp-3ds" action={url}><input type="hidden" name="creq" value={creq} /></form>
      </div>
    </div>
  )
}

interface Props { token: string; total: number; email: string | null; chavePublica: string; maxParcelas: number; semJuros: number; onAprovado: () => void; onAnalise: () => void; onErro: (m: string | null) => void; onRecusado: (motivo: string) => void }

/** Payment Brick oficial só com cartão de crédito (o Pix é nosso, acima). Parcelas limitadas a 2x; valor e cobrança são do servidor. */
export default function PagamentoCartao({ token, total, email, chavePublica, maxParcelas, semJuros, onAprovado, onAnalise, onErro, onRecusado }: Props) {
  const [pronto, setPronto] = useState(false)
  const [desafio, setDesafio] = useState<{ url: string; creq: string } | null>(null)
  const montado = useRef(true)
  useEffect(() => {
    montado.current = true
    if (iniciado !== chavePublica) { initMercadoPago(chavePublica, { locale: 'pt-BR' }); iniciado = chavePublica }
    carregarSeguranca() // device_id que o antifraude usa para aprovar o cartão
    return () => { montado.current = false }
  }, [chavePublica])

  return (
    <div>
      {desafio && <Desafio3ds url={desafio.url} creq={desafio.creq} onFechar={() => setDesafio(null)} />}
      <p className="mb-3 rounded-lg bg-papel px-3 py-2 text-center text-xs text-black/75">
        À vista {brl(total)} ou <b>{semJuros}x de {brl(Math.round((total / semJuros) * 100) / 100)} sem juros</b>. De 3x a {maxParcelas}x o Mercado Pago mostra o total com juros antes de pagar.
      </p>
      {!pronto && (
        <div aria-live="polite" className="min-h-[360px] space-y-3 rounded-xl border border-black/10 bg-papel/60 p-4">
          <div className="h-11 animate-pulse rounded-lg bg-black/10" />
          <div className="grid grid-cols-2 gap-3">
            <div className="h-11 animate-pulse rounded-lg bg-black/10" />
            <div className="h-11 animate-pulse rounded-lg bg-black/10" />
          </div>
          <div className="h-11 animate-pulse rounded-lg bg-black/10" />
          <div className="h-11 animate-pulse rounded-lg bg-black/10" />
          <div className="h-12 animate-pulse rounded-lg bg-magenta/20" />
          <p className="pt-1 text-center text-xs font-semibold text-black/60">Carregando o formulário seguro do cartão...</p>
        </div>
      )}
      {/* o Brick refaz o formulário quando o total muda (arte ou item acrescentado) */}
      <Payment
        key={Math.round(total * 100)}
        initialization={{ amount: total, payer: email ? { email } : undefined }}
        customization={{
          paymentMethods: { creditCard: 'all', maxInstallments: maxParcelas },
          visual: { hideFormTitle: true, style: { theme: 'default', customVariables: { baseColor: '#E6007E', formBackgroundColor: '#ffffff', borderRadiusMedium: '10px', borderRadiusLarge: '12px' } } },
        }}
        onReady={() => setPronto(true)}
        onError={() => onErro('Não conseguimos carregar o formulário do cartão. Atualize a página ou pague no Pix.')}
        onSubmit={async ({ formData }) => {
          onErro(null)
          const r = await chamar<{ ok?: boolean; status?: string; mensagem?: string; desafio_3ds?: { url: string; creq: string } }>('processar', { token, form: formData, device_id: await lerDeviceId() })
          if (!r.dados.ok) { onErro(r.dados.mensagem ?? 'Não foi possível processar o cartão. Tente de novo.'); throw new Error('falhou') }
          if (r.dados.status === 'approved') { onAprovado(); return }
          if (r.dados.desafio_3ds) setDesafio(r.dados.desafio_3ds)
          if (r.dados.status === 'in_process') { onAnalise(); return }
          // Lote 3: recusa vira a tela vermelha do pai, que desmonta este formulário (o próximo cartão abre limpo)
          onRecusado(r.dados.mensagem ?? 'O banco não aprovou este cartão. Tente outro cartão ou pague no Pix.')
        }}
      />
      <p className="mt-3 text-center text-xs text-black/60">À vista {brl(total)} ou <b>{semJuros}x de {brl(Math.round((total / semJuros) * 100) / 100)} sem juros</b>. Em 3x ou mais (até {maxParcelas}x) o Mercado Pago aplica juros, e você vê o total certinho antes de pagar.</p>
    </div>
  )
}
