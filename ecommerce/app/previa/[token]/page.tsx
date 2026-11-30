import type { Metadata } from 'next'
import { linkWhatsApp } from '@/lib/site'

// Rota antiga desativada: a aprovação da arte agora acontece dentro do checkout (/pagar/<token>)
export const metadata: Metadata = { title: 'Prévia da sua arte', robots: { index: false, follow: false }, referrer: 'no-referrer' }

export default function PaginaPreviaAntiga() {
  return (
    <main className="mx-auto flex min-h-[60vh] max-w-lg flex-col items-center justify-center px-4 py-12 text-center">
      <h1 className="text-2xl font-black">Este link mudou</h1>
      <p className="mt-3 text-black/70">A prévia da arte agora fica junto do seu pedido, no link de pagamento. Fale com a gente no WhatsApp e enviamos o link atualizado.</p>
      <a href={linkWhatsApp('Olá! Preciso do link atualizado da prévia da minha arte.')} target="_blank" rel="noopener" className="mt-6 inline-flex min-h-12 items-center justify-center rounded-lg bg-magenta px-6 font-black text-white">Falar no WhatsApp</a>
    </main>
  )
}
