// Lote 11: gaveta do perfil do cliente (estilo WhatsApp Web). Abre ao clicar no cabeçalho da conversa:
// lateral direita no computador e tela cheia no celular. Abas Perfil, Mídias, Documentos e Áudios.
import { Camera, Check, Copy, ExternalLink, Lock, MessageCircle, Trash2 } from 'lucide-react'
import { useMemo, useRef, useState } from 'react'
import { Link } from 'react-router-dom'
import { Badge } from '@/components/ui/badge'
import { Sheet } from '@/components/ui/sheet'
import { Tabs, TabsContent, TabsList, TabsTrigger } from '@/components/ui/tabs'
import { useToast } from '@/components/ui/toast'
import { useNotes } from '@/hooks/crm'
import { useGaleria, useOrcamentosDoContato, useTrocarAvatar } from '@/hooks/inbox'
import { contactLabel, formatPhone, formatTime } from '@/lib/format'
import { linkWaMe, separarGaleria, type AbaGaleria } from '@/lib/inbox'
import { formatBRL } from '@/lib/money'
import { ORCAMENTO_STATUS, orcamentoNumero } from '@/lib/orcamentos'
import { ORIGENS } from '@/lib/origem'
import { stageInfo, type OrderCard } from '@/lib/orders'
import type { ConversationWithContact } from '@/lib/types'
import { cn } from '@/lib/utils'
import { windowInfo } from '@/lib/window'
import { AvatarContato } from './AvatarContato'
import { ContactPanel } from './ContactPanel'
import { LinhaAudio, LinhaDocumento, MiniaturaMidia } from './MediaView'

export type AbaPerfil = 'perfil' | AbaGaleria

interface Props {
  open: boolean
  onOpenChange: (o: boolean) => void
  conversation: ConversationWithContact
  pedidos: OrderCard[]
  aba: AbaPerfil
  onAba: (a: AbaPerfil) => void
}

export function PerfilDrawer({ open, onOpenChange, conversation, pedidos, aba, onAba }: Props) {
  const { data: galeria, isLoading } = useGaleria(conversation.id, open)
  const g = useMemo(() => separarGaleria(galeria ?? []), [galeria])
  return (
    <Sheet open={open} onOpenChange={onOpenChange} title="Dados do contato" className="sm:max-w-md">
      <Tabs value={aba} onValueChange={(v) => onAba(v as AbaPerfil)} className="flex min-h-0 flex-1 flex-col">
        <TabsList aria-label="Seções do perfil">
          <TabsTrigger value="perfil">Perfil</TabsTrigger>
          <TabsTrigger value="midias">Mídias{g.midias.length ? ` (${g.midias.length})` : ''}</TabsTrigger>
          <TabsTrigger value="documentos">Documentos{g.documentos.length ? ` (${g.documentos.length})` : ''}</TabsTrigger>
          <TabsTrigger value="audios">Áudios{g.audios.length ? ` (${g.audios.length})` : ''}</TabsTrigger>
        </TabsList>
        <TabsContent value="perfil" className="p-0">
          <AbaPerfilConteudo conversation={conversation} pedidos={pedidos} />
        </TabsContent>
        <TabsContent value="midias">
          {isLoading ? <p className="text-sm text-muted-foreground">Carregando…</p> : g.midias.length === 0 ? <Vazio texto="Nenhuma foto ou vídeo nesta conversa." /> : (
            <ul className="grid grid-cols-3 gap-1.5" aria-label="Fotos e vídeos da conversa">
              {g.midias.map((m) => <li key={m.id}><MiniaturaMidia message={m} /></li>)}
            </ul>
          )}
        </TabsContent>
        <TabsContent value="documentos">
          {isLoading ? <p className="text-sm text-muted-foreground">Carregando…</p> : g.documentos.length === 0 ? <Vazio texto="Nenhum documento ou PDF nesta conversa." /> : (
            <ul className="space-y-1.5" aria-label="Documentos da conversa">{g.documentos.map((m) => <LinhaDocumento key={m.id} message={m} />)}</ul>
          )}
        </TabsContent>
        <TabsContent value="audios">
          {isLoading ? <p className="text-sm text-muted-foreground">Carregando…</p> : g.audios.length === 0 ? <Vazio texto="Nenhum áudio nesta conversa." /> : (
            <ul className="space-y-1.5" aria-label="Áudios da conversa">{g.audios.map((m) => <LinhaAudio key={m.id} message={m} />)}</ul>
          )}
        </TabsContent>
      </Tabs>
    </Sheet>
  )
}

function Vazio({ texto }: { texto: string }) {
  return <p className="py-10 text-center text-sm text-muted-foreground">{texto}</p>
}

function AbaPerfilConteudo({ conversation, pedidos }: { conversation: ConversationWithContact; pedidos: OrderCard[] }) {
  const { contact } = conversation
  const toast = useToast()
  const trocar = useTrocarAvatar(contact)
  const arquivo = useRef<HTMLInputElement>(null)
  const [copiado, setCopiado] = useState(false)
  const { data: orcs } = useOrcamentosDoContato(contact.id, true)
  const { data: notas } = useNotes(conversation.id)
  const win = windowInfo(conversation)
  const ref = contact.first_referral
  const origem = ref
    ? `Anúncio: ${ref.headline || 'sem título'}`
    : contact.origem_declarada
      ? ORIGENS.find((o) => o.value === contact.origem_declarada)?.label ?? contact.origem_declarada
      : 'Direto (sem anúncio registrado)'
  const consent = contact.marketing_consent === 'opted_in' ? 'Autorizou promoções' : contact.marketing_consent === 'opted_out' ? 'Pediu para não receber' : 'Sem registro'
  const copiar = async () => {
    await navigator.clipboard?.writeText(`+${contact.wa_id}`)
    setCopiado(true)
    setTimeout(() => setCopiado(false), 1500)
  }
  const enviarFoto = (f: File | null) =>
    trocar.mutate(f, {
      onSuccess: () => toast('ok', f ? 'Foto do contato salva.' : 'Foto removida.'),
      onError: (e) => toast('error', e.message),
    })

  return (
    <div className="space-y-5 p-4">
      <section className="flex flex-col items-center gap-2 text-center">
        <AvatarContato contact={contact} className="h-24 w-24 text-3xl" />
        <input ref={arquivo} type="file" accept="image/jpeg,image/png,image/webp" className="hidden" onChange={(e) => { enviarFoto(e.target.files?.[0] ?? null); e.target.value = '' }} />
        <div className="flex flex-wrap justify-center gap-1.5">
          <button type="button" disabled={trocar.isPending} onClick={() => arquivo.current?.click()} className="inline-flex min-h-9 items-center gap-1 rounded-md border px-2.5 text-xs font-semibold hover:bg-secondary disabled:opacity-50">
            <Camera className="h-3.5 w-3.5" aria-hidden /> {contact.avatar_path ? 'Trocar foto/logo' : 'Enviar foto/logo'}
          </button>
          {contact.avatar_path && (
            <button type="button" disabled={trocar.isPending} onClick={() => enviarFoto(null)} className="inline-flex min-h-9 items-center gap-1 rounded-md border px-2.5 text-xs font-semibold text-destructive hover:bg-secondary disabled:opacity-50">
              <Trash2 className="h-3.5 w-3.5" aria-hidden /> Remover
            </button>
          )}
        </div>
        <p className="text-[11px] text-muted-foreground">A API oficial do WhatsApp não mostra a foto de perfil do cliente. Envie a logo ou uma foto (até 2 MB).</p>
        <div className="min-w-0">
          <p className="break-words text-lg font-black">{contactLabel(contact)}</p>
          {contact.company && <p className="text-sm text-muted-foreground">{contact.company}</p>}
        </div>
        <div className="flex flex-wrap items-center justify-center gap-1.5 text-sm">
          <span className="tabular">{formatPhone(contact.wa_id)}</span>
          <button type="button" onClick={() => void copiar()} aria-label="Copiar telefone" className="inline-flex h-8 w-8 items-center justify-center rounded-md hover:bg-secondary">
            {copiado ? <Check className="h-4 w-4 text-brand-green" /> : <Copy className="h-4 w-4" />}
          </button>
          <a href={linkWaMe(contact.wa_id)} target="_blank" rel="noreferrer" aria-label="Abrir no WhatsApp (wa.me)" className="inline-flex h-8 w-8 items-center justify-center rounded-md hover:bg-secondary">
            <MessageCircle className="h-4 w-4" />
          </a>
        </div>
      </section>

      <dl className="grid grid-cols-1 gap-2 rounded-md border p-3 text-sm min-[380px]:grid-cols-2">
        <Info rotulo="E-mail" valor={contact.email} />
        <Info rotulo="CPF/CNPJ" valor={contact.document} />
        <Info rotulo="Origem" valor={origem} />
        <Info rotulo="Promoções" valor={consent} />
        <Info rotulo="Janela" valor={win.open ? `Aberta (${win.kind}) · restam ${win.remaining}` : 'Fechada · só template'} destaque={win.open ? 'text-brand-green' : 'text-brand-red'} />
        <div className="min-w-0">
          <dt className="text-[11px] uppercase tracking-wide text-muted-foreground">Etiquetas</dt>
          <dd className="flex flex-wrap gap-1">
            {[...(contact.tags ?? []), ...(conversation.labels ?? [])].length ? (
              [...new Set([...(contact.tags ?? []), ...(conversation.labels ?? [])])].map((t) => <Badge key={t} className="bg-secondary text-secondary-foreground">{t}</Badge>)
            ) : (
              <span className="text-muted-foreground">—</span>
            )}
          </dd>
        </div>
      </dl>

      <section>
        <h3 className="mb-2 text-xs font-bold uppercase tracking-wide">Pedidos e orçamentos</h3>
        {pedidos.length === 0 && !(orcs ?? []).length ? (
          <p className="text-sm text-muted-foreground">Nenhum pedido ou orçamento ainda.</p>
        ) : (
          <ul className="space-y-1.5">
            {pedidos.map((o) => (
              <li key={o.id}>
                <Link to={`/kanban?pedido=${o.id}`} className="flex min-h-11 items-center justify-between gap-2 rounded-md border px-3 py-2 text-sm hover:bg-secondary md:min-h-9">
                  <span className="min-w-0 truncate"><strong>Pedido #{o.number}</strong> {o.title}</span>
                  <span className="flex shrink-0 items-center gap-2">
                    <span className="tabular font-semibold">{formatBRL(o.fin.total)}</span>
                    <Badge className={cn(stageInfo(o.stage).chip)}>{stageInfo(o.stage).label}</Badge>
                  </span>
                </Link>
              </li>
            ))}
            {(orcs ?? []).filter((x) => !x.teste).map((x) => {
              const st = ORCAMENTO_STATUS[x.status]
              const linha = (
                <>
                  <span className="min-w-0 truncate"><strong>{orcamentoNumero(x.numero)}</strong> <span className="text-muted-foreground">orçamento de {new Date(x.criado_em).toLocaleDateString('pt-BR')}</span></span>
                  <span className="flex shrink-0 items-center gap-2">
                    {x.modo === 'comparativo' ? <Badge className="bg-brand-magenta/10 text-brand-magenta">Comparativo</Badge> : <span className="tabular font-semibold">{formatBRL(x.total)}</span>}
                    <Badge className={st?.chip}>{st?.label ?? x.status}</Badge>
                  </span>
                </>
              )
              const cls = 'flex min-h-11 items-center justify-between gap-2 rounded-md border border-dashed px-3 py-2 text-sm md:min-h-9'
              return (
                <li key={x.id}>
                  {x.order_id ? <Link to={`/kanban?pedido=${x.order_id}`} className={cn(cls, 'hover:bg-secondary')}>{linha}</Link> : <div className={cls}>{linha}</div>}
                </li>
              )
            })}
          </ul>
        )}
      </section>

      {(notas ?? []).length > 0 && (
        <section>
          <h3 className="mb-2 flex items-center gap-1 text-xs font-bold uppercase tracking-wide"><Lock className="h-3 w-3" aria-hidden /> Notas internas</h3>
          <ul className="space-y-1.5">
            {(notas ?? []).slice(-5).reverse().map((n) => (
              <li key={n.id} className="rounded-md border border-dashed border-brand-yellow bg-brand-yellow/15 px-3 py-2 text-sm">
                <p className="whitespace-pre-wrap break-words">{n.body}</p>
                <p className="mt-0.5 text-right text-[11px] text-muted-foreground">{new Date(n.created_at).toLocaleDateString('pt-BR')} {formatTime(n.created_at)}</p>
              </li>
            ))}
          </ul>
        </section>
      )}

      <details className="rounded-md border">
        <summary className="flex min-h-11 cursor-pointer items-center gap-1 px-3 text-sm font-bold">
          <ExternalLink className="h-3.5 w-3.5" aria-hidden /> Editar cadastro, criar pedido e consentimento
        </summary>
        <ContactPanel key={conversation.id} conversation={conversation} />
      </details>
    </div>
  )
}

function Info({ rotulo, valor, destaque }: { rotulo: string; valor: string | null | undefined; destaque?: string }) {
  return (
    <div className="min-w-0">
      <dt className="text-[11px] uppercase tracking-wide text-muted-foreground">{rotulo}</dt>
      <dd className={cn('break-words font-semibold', !valor && 'font-normal text-muted-foreground', destaque)}>{valor || '—'}</dd>
    </div>
  )
}
