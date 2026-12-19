'use client'
import { useEffect, useState } from 'react'
import { Check, ChevronDown, Copy, Loader2, QrCode, ShieldCheck } from 'lucide-react'
import { brl, SITE } from '@/lib/site'
import { chamar, dataHora } from '@/lib/pagar'

interface PixPronto { copia_e_cola: string; qr_base64: string | null; expira_em: string | null }

/** Pix dentro do nosso site: copia e cola primeiro no celular (favorecido MEI acima do botão verde) e QR Code ao lado no desktop. */
export function PagamentoPix({
  token,
  total,
  onErro,
  onPixGerado,
}: {
  token: string
  total: number
  onErro: (m: string) => void
  onPixGerado?: (gerado: boolean) => void
}) {
  const [pix, setPix] = useState<PixPronto | null>(null)
  const [gerando, setGerando] = useState(false)
  const [copiado, setCopiado] = useState(false)
  const [jaCopiou, setJaCopiou] = useState(false)

  useEffect(() => {
    onPixGerado?.(!!pix)
  }, [pix, onPixGerado])

  async function gerar() {
    setGerando(true)
    const r = await chamar<{ ok?: boolean; mensagem?: string; pix?: PixPronto }>('processar', { token, form: { payment_method_id: 'pix' } })
    setGerando(false)
    if (r.dados.ok && r.dados.pix) setPix(r.dados.pix)
    else onErro(r.dados.mensagem ?? 'Não conseguimos gerar o Pix agora. Tente de novo ou pague no cartão.')
  }

  async function copiar() {
    if (!pix) return
    try {
      await navigator.clipboard.writeText(pix.copia_e_cola)
    } catch {
      const t = document.getElementById('pix-codigo') as HTMLTextAreaElement | null
      t?.select()
      document.execCommand('copy')
    }
    setCopiado(true)
    setJaCopiou(true)
    setTimeout(() => setCopiado(false), 8000)
  }

  // Lote 10: o Pix sai sem pedir e-mail nem CPF antes (os dados da nota vêm depois do pagamento)
  if (!pix) {
    return (
      <div className="text-center">
        <button type="button" onClick={gerar} disabled={gerando} className="inline-flex min-h-14 w-full items-center justify-center gap-2 rounded-xl bg-[#0E8A3E] px-4 py-3 text-lg font-black text-white shadow-md transition hover:brightness-110 disabled:opacity-70">
          {gerando ? <><Loader2 className="h-5 w-5 animate-spin" aria-hidden />Gerando o Pix...</> : <><QrCode className="h-5 w-5 shrink-0" aria-hidden />Gerar Pix agora: {brl(total)}</>}
        </button>
        <p className="mt-2 text-xs text-black/60">Aprovação na hora, todos os dias. Sem cadastro: o código Pix sai em 1 toque.</p>
      </div>
    )
  }

  return (
    <div className="entra">
      <div className="mb-3 flex flex-wrap items-center justify-between gap-2">
        <p className="text-base font-black text-tinta">Pague {brl(total)} no Pix</p>
        <span className="rounded-full bg-[#0E8A3E]/10 px-2.5 py-0.5 text-xs font-bold text-[#0E8A3E]">Baixa automática</span>
      </div>

      <div className={pix.qr_base64 ? 'grid gap-4 md:grid-cols-[minmax(0,1fr)_210px] md:items-start' : 'space-y-3'}>
        <div className="min-w-0 space-y-3 text-left">
          {/* Caixa de segurança do favorecido MEI SEMPRE ACIMA do botão de copiar no celular */}
          <p data-favorecido className="flex items-start gap-2 rounded-xl border border-[#0E8A3E]/35 bg-[#0E8A3E]/5 p-3 text-xs leading-snug text-black/80">
            <ShieldCheck className="mt-0.5 h-4 w-4 shrink-0 text-[#0E8A3E]" aria-hidden />
            <span>
              Ao confirmar no app do banco, confira o favorecido: <b className="text-tinta">{SITE.razaoSocial}</b> · CNPJ {SITE.cnpj} ({SITE.nome}). É o nosso CNPJ oficial, com baixa automática do pedido.
            </span>
          </p>

          <button
            type="button"
            onClick={copiar}
            className={`inline-flex min-h-14 w-full items-center justify-center gap-2 rounded-xl px-5 py-3 text-base font-black text-white shadow-md transition ${
              copiado ? 'bg-[#096b2f]' : 'bg-[#0E8A3E] hover:brightness-110'
            }`}
          >
            {copiado ? <><Check className="h-5 w-5 shrink-0" aria-hidden />Código copiado! Abra o app do banco</> : <><Copy className="h-5 w-5 shrink-0" aria-hidden />Copiar código Pix</>}
          </button>

          {jaCopiou && (
            <p role="status" aria-live="polite" className="rounded-lg border border-[#0E8A3E]/30 bg-[#0E8A3E]/10 px-3 py-2 text-xs font-bold text-[#0b6c30]">
              Código copiado! Abra o app do banco → Pix → Pix Copia e Cola → cole e confirme.
            </p>
          )}

          <div>
            <label htmlFor="pix-codigo" className="mb-1 block text-[11px] font-semibold uppercase tracking-wide text-black/55">
              Código Pix Copia e Cola
            </label>
            <textarea
              id="pix-codigo"
              readOnly
              value={pix.copia_e_cola}
              rows={4}
              onFocus={(e) => e.currentTarget.select()}
              className="w-full resize-none break-all rounded-lg border border-black/15 bg-papel px-3 py-2 font-mono text-[11px] leading-4 text-black/75 outline-none focus:border-magenta"
              aria-label="Código Pix copia e cola"
            />
          </div>

          <ol className="space-y-1 text-xs leading-relaxed text-black/70 sm:text-sm">
            <li><b>1.</b> Toque em <b>Copiar código Pix</b> acima.</li>
            <li><b>2.</b> No app do seu banco, escolha <b>Pix → Copia e Cola</b> e confira o favorecido.</li>
            <li><b>3.</b> Confirme. Esta tela atualiza sozinha assim que o pagamento cair.</li>
          </ol>

          {/* QR Code recolhido por padrão no celular (quem vem do WhatsApp usa o mesmo aparelho) */}
          {pix.qr_base64 && (
            <details className="group rounded-xl border border-black/10 bg-papel/60 p-3 md:hidden">
              <summary className="flex cursor-pointer list-none items-center justify-between gap-2 text-xs font-bold text-tinta">
                <span className="flex items-center gap-1.5"><QrCode className="h-4 w-4 text-[#0E8A3E]" aria-hidden />Prefere ler o QR Code em outro aparelho?</span>
                <ChevronDown className="h-4 w-4 shrink-0 text-black/55 transition-transform group-open:rotate-180" aria-hidden />
              </summary>
              <div className="mt-3 text-center">
                {/* eslint-disable-next-line @next/next/no-img-element */}
                <img src={`data:image/png;base64,${pix.qr_base64}`} alt="QR Code do Pix" className="mx-auto aspect-square w-full max-w-[13rem] rounded-lg border border-black/10 bg-white p-2" />
              </div>
            </details>
          )}
        </div>

        {/* QR Code visível ao lado no desktop */}
        {pix.qr_base64 && (
          <div className="hidden rounded-xl border border-black/10 bg-papel/50 p-3 text-center md:block">
            {/* eslint-disable-next-line @next/next/no-img-element */}
            <img src={`data:image/png;base64,${pix.qr_base64}`} alt="QR Code do Pix" className="mx-auto aspect-square w-full max-w-[184px] rounded-lg border border-black/10 bg-white p-2" />
            <p className="mt-2 text-xs font-semibold text-black/65">Ou aponte a câmera do celular para o QR Code</p>
          </div>
        )}
      </div>

      <p className="mt-4 flex items-center justify-center gap-2 rounded-lg bg-papel px-3 py-2 text-xs font-semibold text-black/75 sm:text-sm">
        <Loader2 className="h-4 w-4 shrink-0 animate-spin text-[#0E8A3E]" aria-hidden />
        <span>Aguardando o pagamento{pix.expira_em ? ` (vale até ${dataHora(pix.expira_em)})` : ''}</span>
      </p>
    </div>
  )
}
