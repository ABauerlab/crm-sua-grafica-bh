import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import type { Period } from '@/lib/period'

export interface PainelBloco {
  de: string
  ate: string
  faturamento: number
  lucro_liquido: number
  pedidos_pagos: number
  pedidos_criados: number
  leads: number
  ticket_medio: number | null
  margem_pct: number | null
  conversao_pct: number | null
  anuncio: PainelBlocoCanal
  organico: PainelBlocoCanal
}
export interface PainelBlocoCanal {
  leads: number
  pedidos_criados: number
  pedidos_pagos: number
  faturamento: number
  lucro_liquido: number
  conversao_pct: number | null
}
export interface PainelResumo {
  atual: PainelBloco
  anterior: PainelBloco
}
export interface PainelSerieDia {
  dia: string
  faturamento: number
  lucro_liquido: number
}
export interface PainelOrigem {
  origin_label: string | null
  faturamento: number
  pedidos_pagos: number
}

/** Chave de cache arredondada ao minuto (não ao timestamp exato), para trocas de aba ou re-renders
 * não dispararem uma nova consulta: só muda quando o período filtrado realmente muda. */
const key = (p: Pick<Period, 'from' | 'to'>) => [Math.floor(p.from.getTime() / 60_000), Math.floor(p.to.getTime() / 60_000)]

/** KPIs do período filtrado + período anterior equivalente, vindos de uma única RPC (painel_resumo). */
export function usePainelResumo(p: Pick<Period, 'from' | 'to'>, enabled = true) {
  return useQuery({
    queryKey: ['painel', 'resumo', ...key(p)],
    enabled,
    queryFn: async (): Promise<PainelResumo> => {
      const { data, error } = await supabase.rpc('painel_resumo', { p_from: p.from.toISOString(), p_to: p.to.toISOString() })
      if (error) throw new Error(error.message)
      return data as PainelResumo
    },
  })
}

/** Série diária de faturamento e lucro líquido no período (o front agrupa em semanas quando for longo). */
export function usePainelSerieDiaria(p: Pick<Period, 'from' | 'to'>, enabled = true) {
  return useQuery({
    queryKey: ['painel', 'serie', ...key(p)],
    enabled,
    queryFn: async (): Promise<PainelSerieDia[]> => {
      const { data, error } = await supabase.rpc('painel_serie_diaria', { p_from: p.from.toISOString(), p_to: p.to.toISOString() })
      if (error) throw new Error(error.message)
      return (data ?? []) as PainelSerieDia[]
    },
  })
}

/** Faturamento por origem (anúncio ou orgânico) no período, para o gráfico "De onde vem o faturamento". */
export function usePainelOrigem(p: Pick<Period, 'from' | 'to'>, enabled = true) {
  return useQuery({
    queryKey: ['painel', 'origem', ...key(p)],
    enabled,
    queryFn: async (): Promise<PainelOrigem[]> => {
      const { data, error } = await supabase.rpc('painel_origem', { p_from: p.from.toISOString(), p_to: p.to.toISOString() })
      if (error) throw new Error(error.message)
      return (data ?? []) as PainelOrigem[]
    },
  })
}

/** Funil das últimas 24 h (Lote Final): o mesmo número do resumo diário das 08h30. Só o dono lê (painel_ultimas_24h). */
export interface PainelUltimas24h {
  de: string
  ate: string
  leads: number
  links: number
  pedidos_criados: number
  pagos: number
  conversao_pct: number | null
  conversao_links_pct: number | null
  receita: number
  lucro_bruto: number
  lucro_liquido: number
  pronto_rodar: number
  pronto_retirada: number
  pronto_retirada_parados: number
  pronto_envio: number
  pronto_envio_parados: number
}

export function usePainelUltimas24h(enabled = true) {
  return useQuery({
    queryKey: ['painel', 'ultimas24h'],
    enabled,
    refetchInterval: 5 * 60_000,
    queryFn: async (): Promise<PainelUltimas24h> => {
      const { data, error } = await supabase.rpc('painel_ultimas_24h')
      if (error) throw new Error(error.message)
      return data as PainelUltimas24h
    },
  })
}
