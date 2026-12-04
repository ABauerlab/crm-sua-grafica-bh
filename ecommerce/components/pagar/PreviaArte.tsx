'use client'
import { useState } from 'react'
import { CheckCircle2, MessageCircle, X, ZoomIn } from 'lucide-react'
import { chamar, type Previa } from '@/lib/pagar'
import { linkWhatsApp } from '@/lib/site'

/** Prévia da arte: só imagens leves com marca d'água. Sem download, sem menu de contexto e sem arrastar.
 * Lote Extra 2: com várias artes no pedido, cada uma aparece num bloco próprio ("Arte 1 de 2 · Cartão de Visita") e é aprovada separada,
 * sempre no mesmo link. Só a última aprovação leva ao pagamento. */
export function PreviaArte({ token, numero, previa, onAprovada, indice, ultimaPendente = true }: { token: string; numero: string; previa: Previa; onAprovada: () => void; indice?: { atual: number; total: number }; ultimaPendente?: boolean }) {
  const [zoom, setZoom] = useState<Previa['paginas'][number] | null>(null)
  const [ocupado, setOcupado] = useState(false)
  const [erro, setErro] = useState<string | null>(null)
  const bloquear = (e: React.SyntheticEvent) => e.preventDefault()

  async function aprovar() {
    setOcupado(true); setErro(null)
    const r = await chamar('dados', { acao: 'aprovar_arte', token, versao: previa.versao })
    if (!r.dados.ok) setErro(String(r.dados.mensagem ?? 'Não foi possível registrar a aprovação. Tente de novo.'))
    else onAprovada()
    setOcupado(false)
    if (r.dados.ok && (r.dados as { todas_aprovadas?: boolean }).todas_aprovadas !== false) document.getElementById('pagamento')?.scrollIntoView({ behavior: 'smooth', block: 'start' })
  }

  const img = (p: Previa['paginas'][number], cls: string) => (
    // eslint-disable-next-line @next/next/no-img-element
    <img src={p.url} alt={`${p.rotulo} da arte, com marca d'água`} draggable={false} onContextMenu={bloquear} onDragStart={bloquear} className={`${cls} pointer-events-none select-none`} style={{ WebkitTouchCallout: 'none', userSelect: 'none' }} />
  )

  const idT = `previa-t-${previa.grupo ?? 1}`
  const nomeArte = previa.rotulo ? `"${previa.rotulo}"` : indice ? `${indice.atual}` : ''
  return (
    <section aria-labelledby={idT} className="mt-4 rounded-xl2 bg-white p-4 shadow-sm sm:p-5" onContextMenu={bloquear}>
      {indice && <p className="text-xs font-black uppercase tracking-wide text-magenta">Arte {indice.atual} de {indice.total}{previa.rotulo ? ` · ${previa.rotulo}` : ''}</p>}
      <h2 id={idT} className="text-lg font-black">{indice || previa.rotulo ? `Confira a arte ${previa.rotulo ?? ''}`.trim() : 'Confira a prévia da sua arte'} (Versão {previa.versao})</h2>
      <p className="mt-1 text-sm text-black/65">Confira textos, telefones e cores.</p>
      <p className="mt-2 rounded-lg bg-amarelo/30 px-3 py-2 text-sm font-semibold text-tinta">A marca d&apos;água é só uma proteção desta prévia e <strong>não será impressa</strong>. A sua arte sai limpa, sem nenhuma marca.</p>
      <div className="mt-3 grid gap-3 sm:grid-cols-2">
        {previa.paginas.map((p) => (
          <figure key={p.n} className="select-none">
            <figcaption className="mb-1 text-xs font-bold uppercase tracking-wide text-black/60">{p.rotulo}</figcaption>
            <button type="button" onClick={() => setZoom(p)} className="relative block w-full overflow-hidden rounded-lg border border-black/10" aria-label={`Ampliar ${p.rotulo}`}>
              {img(p, 'block h-auto w-full')}
              <span className="absolute bottom-2 right-2 inline-flex items-center gap-1 rounded-full bg-black/70 px-2 py-1 text-xs font-bold text-white"><ZoomIn className="h-3.5 w-3.5" aria-hidden />Ampliar</span>
            </button>
          </figure>
        ))}
      </div>
      {erro && <p role="alert" className="mt-3 rounded-lg bg-red-50 p-3 text-sm font-semibold text-red-700">{erro}</p>}
      <div className="mt-4 flex flex-col gap-2 sm:flex-row">
        {previa.aprovada ? (
          <p className="inline-flex min-h-12 flex-1 items-center justify-center gap-2 rounded-lg bg-[#0E8A3E]/10 px-4 text-sm font-black text-[#0E8A3E]"><CheckCircle2 className="h-5 w-5" aria-hidden />{indice ? `Arte ${previa.rotulo ?? indice.atual} aprovada.` : 'Arte aprovada.'}{ultimaPendente ? ' Finalize o pagamento abaixo.' : ' Aprove as outras artes para seguir ao pagamento.'}</p>
        ) : (
          <button type="button" disabled={ocupado} onClick={() => void aprovar()} className="inline-flex min-h-12 flex-1 items-center justify-center gap-2 rounded-lg bg-magenta px-4 text-base font-black text-white disabled:opacity-60">{ultimaPendente ? (indice ? `Aprovar arte ${nomeArte} e ir para o pagamento` : 'Aprovar e ir para o pagamento') : `Aprovar arte ${nomeArte}`}</button>
        )}
        <a href={linkWhatsApp(`Olá! Preciso de um ajuste na arte ${previa.rotulo ? `"${previa.rotulo}" ` : ''}do pedido ${numero} (versão ${previa.versao}).`)} target="_blank" rel="noopener" className="inline-flex min-h-12 items-center justify-center gap-2 rounded-lg border-2 border-black/15 px-4 text-sm font-bold hover:border-magenta/50"><MessageCircle className="h-5 w-5 text-[#25d366]" aria-hidden />Pedir ajuste no WhatsApp</a>
      </div>
      {zoom && (
        <div role="dialog" aria-modal="true" aria-label={`${zoom.rotulo} ampliada`} className="fixed inset-0 z-50 flex flex-col bg-black/90" onContextMenu={bloquear}>
          <button type="button" onClick={() => setZoom(null)} aria-label="Fechar" className="ml-auto m-3 flex h-11 w-11 items-center justify-center rounded-full bg-white/15 text-white"><X className="h-6 w-6" aria-hidden /></button>
          <div className="flex-1 overflow-auto p-2">{img(zoom, 'mx-auto h-auto w-[180%] max-w-none sm:w-full sm:max-w-3xl')}</div>
        </div>
      )}
    </section>
  )
}
