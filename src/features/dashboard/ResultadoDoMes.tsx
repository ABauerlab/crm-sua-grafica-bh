import { useQuery } from '@tanstack/react-query'
import { Link } from 'react-router-dom'
import { useAuth } from '@/auth/AuthProvider'
import { formatBRL } from '@/lib/money'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

/** Painel: resultado do mês (lucro operacional, retiradas e resultado após retiradas). Só aparece para o dono; os números vêm da tela Financeiro. */
export function ResultadoDoMes() {
  const { profile } = useAuth()
  const admin = profile?.role === 'admin'
  const { data } = useQuery({
    enabled: admin,
    // chave própria: ['financeiro','painel'] é do financeiro_painel (formato diferente) e quebrava a tela Financeiro
    queryKey: ['financeiro', 'resultado-mes'],
    retry: false,
    queryFn: async () => {
      const hoje = new Date()
      const de = new Date(hoje.getFullYear(), hoje.getMonth(), 1).toISOString().slice(0, 10)
      const { data, error } = await supabase.rpc('financeiro_resumo', { p_de: de, p_ate: hoje.toISOString().slice(0, 10) })
      if (error) throw new Error(error.message)
      return data as { pedidos: { lucro: number }; manual: { receitas: number; despesas: number }; anuncios: { total: number }; lucro_operacional: number; retiradas: number; resultado_apos_retiradas: number }
    },
  })
  if (!admin || !data?.pedidos || !data.manual) return null
  return (
    <section aria-label="Resultado do mês" className="rounded-md border bg-card p-4">
      <div className="mb-2 flex items-baseline justify-between gap-2">
        <h2 className="text-base font-black">Resultado do mês</h2>
        <Link to="/financeiro" className="text-sm font-semibold text-link underline">Abrir financeiro</Link>
      </div>
      <dl className="grid grid-cols-2 gap-3 text-sm md:grid-cols-4">
        <div><dt className="text-[11px] uppercase text-muted-foreground">Lucro dos pedidos</dt><dd className="font-bold tabular">{formatBRL(data.pedidos.lucro)}</dd></div>
        <div><dt className="text-[11px] uppercase text-muted-foreground">Lucro operacional</dt><dd className={cn('font-bold tabular', data.lucro_operacional < 0 && 'text-brand-red')}>{formatBRL(data.lucro_operacional)}</dd></div>
        <div><dt className="text-[11px] uppercase text-muted-foreground">Retiradas dos sócios</dt><dd className="font-bold tabular">{formatBRL(data.retiradas)}</dd></div>
        <div><dt className="text-[11px] uppercase text-muted-foreground">Após retiradas</dt><dd className={cn('font-black tabular', data.resultado_apos_retiradas >= 0 ? 'text-brand-green' : 'text-brand-red')}>{formatBRL(data.resultado_apos_retiradas)}</dd></div>
      </dl>
    </section>
  )
}
