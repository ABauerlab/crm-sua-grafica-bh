import { useMemo } from 'react'
import { useSearchParams } from 'react-router-dom'
import { resolvePeriod, type Period, type PeriodKey, type PeriodParams } from '@/lib/period'

/**
 * Período do Painel, persistido na URL (useSearchParams) para não se perder ao recarregar.
 * `period` só é recalculado quando os parâmetros da URL mudam (nunca a cada re-render), para não
 * disparar uma nova consulta a cada atualização de outra parte da tela.
 */
export function usePeriodFilter(): { period: Period; raw: PeriodParams; setPeriod: (next: { key: PeriodKey; de?: string; ate?: string; mes?: string }) => void } {
  const [search, setSearch] = useSearchParams()
  const periodo = search.get('periodo') ?? undefined
  const de = search.get('de') ?? undefined
  const ate = search.get('ate') ?? undefined
  const mes = search.get('mes') ?? undefined

  const period = useMemo(() => resolvePeriod({ periodo, de, ate, mes }), [periodo, de, ate, mes])

  const setPeriod = (next: { key: PeriodKey; de?: string; ate?: string; mes?: string }) => {
    const params: Record<string, string> = { periodo: next.key }
    if (next.key === 'personalizado') {
      if (next.de) params.de = next.de
      if (next.ate) params.ate = next.ate
    }
    if (next.key === 'mes' && next.mes) params.mes = next.mes
    setSearch(params, { replace: true })
  }

  return { period, raw: { periodo, de, ate, mes }, setPeriod }
}
