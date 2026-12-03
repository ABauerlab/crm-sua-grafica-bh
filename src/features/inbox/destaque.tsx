import { createContext, useContext } from 'react'
import { partesDestacadas } from '@/lib/inbox'

/** Lote 11: termo da busca dentro da conversa, para destacar no texto e na transcrição do áudio. */
export const DestaqueContext = createContext('')

/** Texto com as ocorrências do termo da busca marcadas (sem acento e sem maiúsculas). */
export function Destacado({ texto }: { texto: string }) {
  const termo = useContext(DestaqueContext)
  if (!termo || termo.trim().length < 2) return <>{texto}</>
  return (
    <>
      {partesDestacadas(texto, termo).map((p, i) =>
        p.achou ? (
          <mark key={i} className="rounded-sm bg-brand-yellow px-0.5 text-ink">
            {p.t}
          </mark>
        ) : (
          <span key={i}>{p.t}</span>
        ),
      )}
    </>
  )
}
