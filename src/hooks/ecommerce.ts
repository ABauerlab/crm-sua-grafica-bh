import { useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'

export interface CarrinhoAbandonado { id: string; nome: string | null; whatsapp: string | null; total: number | null; status: string; atualizado_em: string; avisado_em: string | null; qtd_itens: number }
export interface ResumoEcommerce {
  visitas: number; carrinhos: number; checkouts: number; pagos: number; faturamento: number; pedidos_criados: number; conversao: number
  abandonados_total: number; abandonados: CarrinhoAbandonado[]
}

const DAY = 86_400_000
/** Início do dia (America/Sao_Paulo, UTC-3) n dias atrás; 1 = hoje. */
const inicioDia = (dias: number) => {
  const d = new Intl.DateTimeFormat('en-CA', { timeZone: 'America/Sao_Paulo' }).format(new Date(Date.now() - (dias - 1) * DAY))
  return `${d}T00:00:00-03:00`
}

/** Funil da loja (visitas, carrinhos, checkouts, pagos) e carrinhos abandonados do período; testes ficam de fora (calculado no banco). */
export function useResumoEcommerce(dias: number) {
  return useQuery({
    queryKey: ['ecommerce-resumo', dias],
    queryFn: async () => {
      const { data, error } = await supabase.rpc('ecommerce_resumo', { p_de: inicioDia(dias), p_ate: new Date(Date.now() + 60_000).toISOString() })
      if (error) throw error
      return data as ResumoEcommerce
    },
    staleTime: 60_000,
    refetchInterval: 120_000,
  })
}
