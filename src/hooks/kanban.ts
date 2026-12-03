// Lote 9 (dezembro): carga server-side do Kanban (kanban_pedidos e kanban_resumo, SECURITY INVOKER com RLS).
// As chaves começam com 'orders' para o realtime (useRealtimeSync) e as mutações de pedido invalidarem junto.
import { keepPreviousData, useQuery } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import type { OrderCard, OrderStage } from '@/lib/orders'
import type { Canal, Ordem, ResumoLinha } from '@/lib/kanban'

export interface KanbanConsulta {
  etapas: OrderStage[]
  canal: Canal
  busca: string
  desde: string | null
  ordem: Ordem
  limite: number
}

export function useKanbanPedidos(c: KanbanConsulta, enabled = true) {
  return useQuery({
    queryKey: ['orders', 'kanban', c],
    enabled: enabled && c.etapas.length > 0,
    placeholderData: keepPreviousData,
    queryFn: async (): Promise<OrderCard[]> => {
      const { data, error } = await supabase.rpc('kanban_pedidos', {
        p_etapas: c.etapas,
        p_canal: c.canal,
        p_busca: c.busca.trim() || null,
        p_desde: c.desde,
        p_ordem: c.ordem,
        p_limite: c.limite,
        p_offset: 0,
      })
      if (error) throw error
      return (data ?? []) as unknown as OrderCard[]
    },
  })
}

export function useKanbanResumo(busca: string, desde: string | null) {
  return useQuery({
    queryKey: ['orders', 'kanban-resumo', busca.trim(), desde],
    placeholderData: keepPreviousData,
    queryFn: async (): Promise<ResumoLinha[]> => {
      const { data, error } = await supabase.rpc('kanban_resumo', { p_busca: busca.trim() || null, p_desde: desde })
      if (error) throw error
      return (data ?? []) as ResumoLinha[]
    },
  })
}
