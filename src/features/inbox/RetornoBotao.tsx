import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { CalendarClock, Loader2, X } from 'lucide-react'
import { useEffect, useState } from 'react'
import { Input } from '@/components/ui/input'
import { useToast } from '@/components/ui/toast'
import { supabase } from '@/lib/supabase'
import { cn } from '@/lib/utils'

export const RETORNO_TEXTOS = {
  botao: 'Marcar retorno',
  botaoCurto: 'Retorno',
  titulo: 'Cliente disse que fecha outro dia? Marque a data e a gente chama no início desse dia (09h).',
  escolher: 'Chamar o cliente em',
  nota: 'Nota (opcional): o que ficou combinado',
  confirmar: 'Marcar',
  marcado: 'Retorno marcado. A gente chama o cliente no início do dia.',
  cancelado: 'Retorno cancelado.',
  auto: 'Marcado automaticamente pela fala do cliente',
} as const

type RetornoPendente = { id: string; data_retorno: string; nota: string | null; origem: 'atendente' | 'auto' | 'laura'; trecho: string | null }

const base =
  'inline-flex min-h-11 items-center gap-1 whitespace-nowrap rounded-full border px-3 text-sm font-semibold md:min-h-9 md:rounded-sm md:px-2.5 md:text-xs'

/** yyyy-mm-dd no fuso do navegador (a equipe está em BH). */
function iso(d: Date): string {
  const p = (n: number) => String(n).padStart(2, '0')
  return `${d.getFullYear()}-${p(d.getMonth() + 1)}-${p(d.getDate())}`
}
function somaDias(dias: number): Date {
  const d = new Date()
  d.setHours(12, 0, 0, 0)
  d.setDate(d.getDate() + dias)
  return d
}
/** Próximo dia útil depois de `dias` (pula sábado e domingo). */
function diaUtil(dias: number): Date {
  const d = somaDias(dias)
  while (d.getDay() === 0 || d.getDay() === 6) d.setDate(d.getDate() + 1)
  return d
}
function proximaSegunda(): Date {
  const d = somaDias(1)
  while (d.getDay() !== 1) d.setDate(d.getDate() + 1)
  return d
}
export function formatarDiaRetorno(dataIso: string): string {
  const [a, m, d] = dataIso.split('-').map(Number)
  const dt = new Date(a, m - 1, d, 12)
  const sem = dt.toLocaleDateString('pt-BR', { weekday: 'short' }).replace('.', '')
  return `${sem} ${String(d).padStart(2, '0')}/${String(m).padStart(2, '0')}`
}

export function useRetornoPendente(conversationId: string | undefined) {
  return useQuery({
    queryKey: ['retorno', conversationId],
    enabled: !!conversationId,
    refetchInterval: 60_000,
    queryFn: async () => {
      const { data, error } = await supabase
        .from('retornos_agendados')
        .select('id, data_retorno, nota, origem, trecho')
        .eq('conversation_id', conversationId!)
        .eq('status', 'pendente')
        .limit(1)
        .maybeSingle()
      if (error) throw error
      return (data as RetornoPendente | null) ?? null
    },
  })
}

/**
 * "Marcar retorno" da barra de ações da Inbox: o cliente disse que fecha outro dia (inclusive no modo manual).
 * No início do dia marcado o motor de follow-up chama o cliente (texto livre ou template) ou, no modo manual, alerta o dono.
 * Quando a fala do cliente já trouxe a data, o retorno aparece marcado sozinho e pode ser cancelado ou trocado aqui.
 */
export function RetornoBotao({ conversationId }: { conversationId: string }) {
  const qc = useQueryClient()
  const toast = useToast()
  const { data: pendente } = useRetornoPendente(conversationId)
  const [aberto, setAberto] = useState(false)
  const [data, setData] = useState('')
  const [nota, setNota] = useState('')

  useEffect(() => {
    setAberto(false)
    setData('')
    setNota('')
  }, [conversationId])

  const invalidar = () => {
    qc.invalidateQueries({ queryKey: ['retorno', conversationId] })
    qc.invalidateQueries({ queryKey: ['retornos-dia'] })
  }

  const marcar = useMutation({
    mutationFn: async () => {
      const { data: r, error } = await supabase.rpc('retorno_agendar', { p_conversa: conversationId, p_data: data, p_nota: nota.trim() || null })
      if (error) throw error
      const res = r as { ok?: boolean; motivo?: string }
      if (!res?.ok) throw new Error(res?.motivo === 'data_no_passado' ? 'Escolha uma data a partir de hoje.' : res?.motivo === 'data_longe_demais' ? 'Escolha uma data nos próximos 4 meses.' : 'Não foi possível marcar o retorno.')
    },
    onSuccess: () => {
      setAberto(false)
      setData('')
      setNota('')
      toast('ok', RETORNO_TEXTOS.marcado)
      invalidar()
    },
    onError: (e: Error) => toast('error', e.message),
  })

  const cancelar = useMutation({
    mutationFn: async (id: string) => {
      const { error } = await supabase.rpc('retorno_cancelar', { p_id: id })
      if (error) throw error
    },
    onSuccess: () => {
      toast('ok', RETORNO_TEXTOS.cancelado)
      invalidar()
    },
    onError: (e: Error) => toast('error', e.message),
  })

  const atalhos: { rotulo: string; d: Date }[] = [
    { rotulo: 'Amanhã', d: diaUtil(1) },
    { rotulo: 'Em 2 dias', d: diaUtil(2) },
    { rotulo: 'Segunda', d: proximaSegunda() },
    { rotulo: 'Em 1 semana', d: diaUtil(7) },
  ]

  if (pendente) {
    const dica = [pendente.origem === 'auto' ? RETORNO_TEXTOS.auto + (pendente.trecho ? `: “${pendente.trecho}”` : '') : null, pendente.nota].filter(Boolean).join('. ')
    return (
      <span
        role="group"
        aria-label={`Retorno marcado para ${formatarDiaRetorno(pendente.data_retorno)}`}
        title={dica || undefined}
        className="inline-flex items-center gap-1 rounded-full border border-brand-cyan bg-brand-cyan/10 pl-3 md:rounded-sm md:pl-2"
      >
        <CalendarClock className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden />
        <span className="text-sm font-semibold md:text-xs">Retorno {formatarDiaRetorno(pendente.data_retorno)}</span>
        {pendente.origem === 'auto' && <span className="rounded bg-brand-cyan/20 px-1 text-[10px] font-bold uppercase">auto</span>}
        <button
          type="button"
          aria-label="Cancelar o retorno marcado"
          title="Cancelar o retorno"
          disabled={cancelar.isPending}
          onClick={() => cancelar.mutate(pendente.id)}
          className="inline-flex min-h-11 min-w-11 items-center justify-center rounded-full text-muted-foreground hover:bg-secondary disabled:opacity-40 md:min-h-9 md:min-w-9 md:rounded-sm"
        >
          {cancelar.isPending ? <Loader2 className="h-4 w-4 animate-spin" aria-hidden /> : <X className="h-4 w-4" aria-hidden />}
        </button>
      </span>
    )
  }

  return (
    <span className="relative inline-flex">
      <button type="button" title={RETORNO_TEXTOS.titulo} aria-expanded={aberto} onClick={() => setAberto((v) => !v)} className={cn(base, 'hover:bg-secondary')}>
        <CalendarClock className="h-4 w-4 md:h-3.5 md:w-3.5" aria-hidden />
        <span className="md:hidden">{RETORNO_TEXTOS.botaoCurto}</span>
        <span className="hidden md:inline">{RETORNO_TEXTOS.botao}</span>
      </button>
      {aberto && (
        <div role="dialog" aria-label={RETORNO_TEXTOS.botao} className="absolute bottom-full left-0 z-30 mb-2 w-72 max-w-[85vw] space-y-2 rounded-lg border bg-card p-3 shadow-lg">
          <p className="text-sm font-semibold">{RETORNO_TEXTOS.escolher}</p>
          <div className="flex flex-wrap gap-1">
            {atalhos.map((a) => (
              <button
                key={a.rotulo}
                type="button"
                onClick={() => setData(iso(a.d))}
                className={cn('min-h-11 rounded-full border px-3 text-sm font-semibold md:min-h-8 md:text-xs', data === iso(a.d) ? 'border-brand-cyan bg-brand-cyan/10' : 'hover:bg-secondary')}
              >
                {a.rotulo}
              </button>
            ))}
          </div>
          <Input type="date" aria-label="Data do retorno" min={iso(new Date())} value={data} onChange={(e) => setData(e.target.value)} />
          <Input aria-label="Nota do retorno" maxLength={300} placeholder={RETORNO_TEXTOS.nota} value={nota} onChange={(e) => setNota(e.target.value)} />
          <div className="flex justify-end gap-1">
            <button type="button" onClick={() => setAberto(false)} className="min-h-11 rounded-full px-3 text-sm font-semibold text-muted-foreground hover:bg-secondary md:min-h-9 md:text-xs">
              Fechar
            </button>
            <button
              type="button"
              disabled={!data || marcar.isPending}
              onClick={() => marcar.mutate()}
              className="inline-flex min-h-11 items-center justify-center gap-1 rounded-full bg-primary px-4 text-sm font-bold text-primary-foreground disabled:opacity-50 md:min-h-9 md:text-xs"
            >
              {marcar.isPending && <Loader2 className="h-4 w-4 animate-spin" aria-hidden />}
              {RETORNO_TEXTOS.confirmar}
            </button>
          </div>
        </div>
      )}
    </span>
  )
}
