'use client'
import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { consentimento, definirConsentimento } from '@/lib/meta'

/** Aviso de cookies (LGPD): compacto para não tampar o WhatsApp nem bloquear o conteúdo no celular. */
export function Consentimento() {
  const [mostrar, setMostrar] = useState(false)
  const rota = usePathname() ?? '/'
  useEffect(() => { setMostrar(consentimento() === null) }, [])
  if (!mostrar) return null
  const escolher = (v: 'sim' | 'nao') => { definirConsentimento(v); setMostrar(false) }
  const acimaSticky = rota.startsWith('/produto/')
  return (
    <div
      role="dialog"
      aria-label="Cookies"
      className={`fixed left-3 right-20 z-40 rounded-xl bg-tinta/95 px-3 py-2.5 text-xs leading-snug text-white shadow-xl backdrop-blur sm:left-4 sm:right-auto sm:max-w-sm sm:p-3 ${
        acimaSticky ? 'bottom-20 sm:bottom-4' : 'bottom-3 sm:bottom-4'
      }`}
    >
      <p className="text-white/90">
        Usamos cookies para medir anúncios e melhorar o site.{' '}
        <a href="https://crm.suagraficabh.com.br/privacidade" className="underline hover:text-amarelo">Privacidade</a>.
      </p>
      <div className="mt-2 flex items-center gap-2">
        <button type="button" onClick={() => escolher('sim')} className="rounded-md bg-amarelo px-3 py-1.5 text-xs font-bold text-tinta hover:bg-amarelo-escuro">Aceitar</button>
        <button type="button" onClick={() => escolher('nao')} className="rounded-md border border-white/25 px-3 py-1.5 text-xs font-semibold text-white/85 hover:border-white">Recusar</button>
      </div>
    </div>
  )
}
