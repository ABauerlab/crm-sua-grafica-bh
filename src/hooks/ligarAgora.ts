import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { supabase } from '@/lib/supabase'
import type { AcaoLigacao, CategoriaLigacao, LinhaLigacao } from '@/lib/ligarAgora'

export const LIGAR_AGORA_KEY = ['ligar_agora'] as const

/** Fila "Ligar agora": o banco já aplica prioridade e higiene (pago, perdido, opt-out, luto, contato recente, itens tratados). */
export function useLigarAgora() {
  return useQuery({
    queryKey: LIGAR_AGORA_KEY,
    refetchInterval: 60_000,
    queryFn: async (): Promise<LinhaLigacao[]> => {
      const { data, error } = await supabase.rpc('ligar_agora_listar')
      if (error) throw new Error(error.message)
      return ((data ?? []) as LinhaLigacao[]).map((l) => ({
        ...l,
        total: Number(l.total ?? 0),
        horas_parado: Number(l.horas_parado ?? 0),
        quantidade: l.quantidade == null ? null : Number(l.quantidade),
      }))
    },
  })
}

export function useRegistrarLigacao() {
  const qc = useQueryClient()
  return useMutation({
    mutationFn: async (a: { order_id: string; categoria: CategoriaLigacao; acao: AcaoLigacao; horas?: number; nota?: string }) => {
      const { data, error } = await supabase.rpc('ligar_agora_registrar', {
        p_order: a.order_id, p_categoria: a.categoria, p_acao: a.acao, p_horas: a.horas ?? 24, p_nota: a.nota ?? null,
      })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; mensagem?: string }
      if (!r?.ok) throw new Error(r?.mensagem ?? 'Não foi possível registrar.')
      return r
    },
    onSuccess: () => qc.invalidateQueries({ queryKey: LIGAR_AGORA_KEY }),
  })
}
