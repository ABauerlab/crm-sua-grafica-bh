'use client'
import { useEffect, useState } from 'react'

const ULTIMO_DIA = '2026-12-31'

/** Faixa da Cortesia de Fim de Ano (arte grátis em pedidos fechados em dezembro). Some sozinha depois do último dia (data de Brasília). */
export function FaixaBlackFriday() {
  const [dias, setDias] = useState<number | null>(null)
  useEffect(() => {
    const hoje = new Date().toLocaleDateString('en-CA', { timeZone: 'America/Sao_Paulo' })
    const d = Math.round((Date.parse(ULTIMO_DIA) - Date.parse(hoje)) / 86_400_000) + 1
    setDias(d >= 1 ? d : 0)
  }, [])
  if (!dias) return null
  return (
    <div className="bg-tinta px-4 py-2 text-center text-xs font-bold text-white sm:text-sm" role="note">
      <span className="text-amarelo">CORTESIA DE FIM DE ANO:</span> criação de arte GRÁTIS nos pedidos fechados em dezembro
      {dias === 1 ? ' · último dia!' : dias <= 4 ? ` · faltam ${dias} dias` : ''}
    </div>
  )
}
