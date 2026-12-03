// Lote 11: painel de Respostas Rápidas (botão ⚡ ao lado do anexo). Escolher coloca o texto no campo
// (nada é enviado sozinho). Cadastro simples no próprio painel: criar, editar e excluir.
import { Pencil, Plus, Search, Trash2, X } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Input } from '@/components/ui/input'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { useApagarResposta, useSalvarResposta } from '@/hooks/inbox'
import { filtrarRespostas } from '@/lib/inbox'
import type { QuickReply } from '@/lib/types'

interface Props {
  respostas: QuickReply[]
  onEscolher: (r: QuickReply) => void
  onFechar: () => void
}

/** Ícone de raio (mesmo desenho do lucide, em SVG próprio). */
export function IconeRaio({ className }: { className?: string }) {
  return (
    <svg viewBox="0 0 24 24" fill="none" stroke="currentColor" strokeWidth={2} strokeLinecap="round" strokeLinejoin="round" className={className} aria-hidden>
      <path d="M4 14a1 1 0 0 1-.78-1.63l9.9-10.2a.5.5 0 0 1 .86.46l-1.92 6.02A1 1 0 0 0 13 10h7a1 1 0 0 1 .78 1.63l-9.9 10.2a.5.5 0 0 1-.86-.46l1.92-6.02A1 1 0 0 0 11 14z" />
    </svg>
  )
}

type Form = { id?: string; shortcut: string; title: string; body: string }

export function PainelRespostas({ respostas, onEscolher, onFechar }: Props) {
  const toast = useToast()
  const [busca, setBusca] = useState('')
  const [form, setForm] = useState<Form | null>(null)
  const salvar = useSalvarResposta()
  const apagar = useApagarResposta()
  const buscaRef = useRef<HTMLInputElement>(null)
  const lista = filtrarRespostas(respostas, busca)

  useEffect(() => {
    buscaRef.current?.focus()
    const k = (e: KeyboardEvent) => e.key === 'Escape' && onFechar()
    window.addEventListener('keydown', k)
    return () => window.removeEventListener('keydown', k)
  }, [onFechar])

  return (
    <div className="mb-2 overflow-hidden rounded-md border bg-background shadow-lg" role="dialog" aria-label="Respostas rápidas">
      <div className="flex items-center gap-2 border-b px-2 py-1.5">
        <Search className="h-4 w-4 shrink-0 text-muted-foreground" aria-hidden />
        <input
          ref={buscaRef}
          value={busca}
          onChange={(e) => setBusca(e.target.value)}
          onKeyDown={(e) => {
            if (e.key === 'Enter' && lista[0] && !form) {
              e.preventDefault()
              onEscolher(lista[0])
            }
          }}
          placeholder="Buscar resposta rápida"
          aria-label="Buscar resposta rápida"
          className="min-h-9 min-w-0 flex-1 bg-transparent text-sm outline-none"
        />
        <button type="button" onClick={() => setForm({ shortcut: '', title: '', body: '' })} className="inline-flex min-h-9 shrink-0 items-center gap-1 rounded-md border px-2 text-xs font-semibold hover:bg-secondary">
          <Plus className="h-3.5 w-3.5" aria-hidden /> Nova
        </button>
        <button type="button" onClick={onFechar} aria-label="Fechar respostas rápidas" className="flex h-9 w-9 shrink-0 items-center justify-center rounded-md hover:bg-secondary">
          <X className="h-4 w-4" />
        </button>
      </div>

      {form && (
        <form
          className="space-y-2 border-b bg-secondary/40 p-2"
          onSubmit={(e) => {
            e.preventDefault()
            salvar.mutate(form, {
              onSuccess: () => { setForm(null); toast('ok', form.id ? 'Resposta rápida atualizada.' : 'Resposta rápida criada.') },
              onError: (er) => toast('error', er.message),
            })
          }}
        >
          <div className="flex flex-wrap gap-2">
            <Input aria-label="Atalho" placeholder="atalho (ex.: prazo)" value={form.shortcut} onChange={(e) => setForm({ ...form, shortcut: e.target.value })} className="h-9 w-32 shrink-0" />
            <Input aria-label="Título" placeholder="Título" value={form.title} onChange={(e) => setForm({ ...form, title: e.target.value })} className="h-9 min-w-[10rem] flex-1" />
          </div>
          <Textarea aria-label="Texto da resposta" rows={3} placeholder="Texto que vai para o campo de mensagem" value={form.body} onChange={(e) => setForm({ ...form, body: e.target.value })} />
          <div className="flex justify-end gap-2">
            <Button type="button" size="sm" variant="outline" onClick={() => setForm(null)}>Cancelar</Button>
            <Button type="submit" size="sm" disabled={salvar.isPending}>{salvar.isPending ? 'Salvando…' : 'Salvar'}</Button>
          </div>
        </form>
      )}

      <ul className="max-h-64 overflow-y-auto overscroll-contain" role="listbox" aria-label="Respostas rápidas">
        {lista.length === 0 && <li className="px-3 py-4 text-center text-sm text-muted-foreground">Nenhuma resposta rápida{busca ? ' com esse termo' : ''}.</li>}
        {lista.map((r) => (
          <li key={r.id} className="group flex items-start gap-1 border-b last:border-b-0 hover:bg-secondary">
            <button type="button" role="option" aria-selected="false" onClick={() => onEscolher(r)} className="flex min-h-11 min-w-0 flex-1 items-start gap-2 px-3 py-2 text-left text-sm">
              <code className="shrink-0 rounded-sm bg-secondary px-1 text-xs font-bold group-hover:bg-background">/{r.shortcut}</code>
              <span className="min-w-0 flex-1">
                <strong className="block truncate">{r.title}</strong>
                <span className="line-clamp-2 text-xs text-muted-foreground">{r.body}</span>
              </span>
            </button>
            <div className="flex shrink-0 items-center py-1.5 pr-1">
              <button type="button" aria-label={`Editar /${r.shortcut}`} onClick={() => setForm({ id: r.id, shortcut: r.shortcut, title: r.title, body: r.body })} className="flex h-9 w-9 items-center justify-center rounded-md text-muted-foreground hover:bg-background hover:text-foreground">
                <Pencil className="h-3.5 w-3.5" />
              </button>
              <button
                type="button"
                aria-label={`Excluir /${r.shortcut}`}
                onClick={() => {
                  if (window.confirm(`Excluir a resposta rápida /${r.shortcut}?`)) apagar.mutate(r.id, { onError: (er) => toast('error', er.message) })
                }}
                className="flex h-9 w-9 items-center justify-center rounded-md text-muted-foreground hover:bg-background hover:text-destructive"
              >
                <Trash2 className="h-3.5 w-3.5" />
              </button>
            </div>
          </li>
        ))}
      </ul>
      <p className="border-t px-3 py-1.5 text-[11px] text-muted-foreground">Dica: digite / no campo para buscar pelo atalho. Escolher só coloca o texto no campo; revise e envie.</p>
    </div>
  )
}
