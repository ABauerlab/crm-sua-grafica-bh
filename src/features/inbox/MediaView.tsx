import { useQuery } from '@tanstack/react-query'
import { Download, ExternalLink, FileText, Loader2, MapPin, Mic, Play, RefreshCw, User, X, ZoomIn, ZoomOut } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import { createPortal } from 'react-dom'
import { Skeleton } from '@/components/ui/skeleton'
import { fetchMedia, fetchMediaLink, transcreverAudio } from '@/lib/api'
import { tamanhoLegivel } from '@/lib/messages'
import type { Message } from '@/lib/types'
import { cn } from '@/lib/utils'
import { Destacado } from './destaque'

const TIPOS_COM_ARQUIVO = ['image', 'audio', 'document', 'video', 'sticker']
export const VELOCIDADES = [1, 1.5, 2] as const

interface Fonte {
  url: string
  download: string
  mime: string | null
  nome: string
}

/** Endereço da mídia: URL assinada do bucket (media_path) e, sem ela, o arquivo baixado pelo servidor (media_id). */
function useFonte(message: Message, enabled: boolean) {
  const link = useQuery({
    queryKey: ['media-link', message.id, message.media_path],
    enabled,
    // a URL assinada vale 1 h; renova antes de vencer
    staleTime: 50 * 60 * 1000,
    retry: 0,
    queryFn: () => fetchMediaLink(message.id),
  })
  const planoB = enabled && link.isSuccess && !link.data?.url
  const blob = useQuery({
    queryKey: ['media', message.id],
    enabled: planoB,
    staleTime: Infinity,
    retry: 0,
    queryFn: () => fetchMedia(message.id),
  })
  const [blobUrl, setBlobUrl] = useState<string | null>(null)
  useEffect(() => {
    if (!blob.data) return
    const u = URL.createObjectURL(blob.data)
    setBlobUrl(u)
    return () => URL.revokeObjectURL(u)
  }, [blob.data])

  const meta = message.meta ?? {}
  const nomeMeta = typeof meta.filename === 'string' ? meta.filename : null
  const mimeMeta = typeof meta.mime_type === 'string' ? meta.mime_type : null
  let fonte: Fonte | null = null
  if (link.data?.url) {
    fonte = { url: link.data.url, download: link.data.download_url ?? link.data.url, mime: link.data.mime ?? mimeMeta, nome: nomeMeta ?? link.data.nome ?? 'arquivo' }
  } else if (blobUrl) {
    fonte = { url: blobUrl, download: blobUrl, mime: blob.data?.type || mimeMeta, nome: nomeMeta ?? 'arquivo' }
  }
  const carregando = link.isLoading || (planoB && blob.isLoading)
  const erro = blob.error instanceof Error ? blob.error.message : link.isError ? 'Arquivo indisponível.' : null
  return { fonte, carregando, erro }
}

function ehPdf(message: Message, fonte: Fonte): boolean {
  return (fonte.mime ?? '').includes('application/pdf') || /\.pdf$/i.test(fonte.nome) || /^\[Orçamento .* em PDF\]/.test(message.body ?? '')
}

/** Botões Abrir (nova aba) e Baixar. */
function Acoes({ fonte, className }: { fonte: Fonte; className?: string }) {
  return (
    <div className={cn('flex flex-wrap gap-1', className)}>
      <a href={fonte.url} target="_blank" rel="noreferrer" className="inline-flex items-center gap-1 rounded-md border bg-background/80 px-2 py-0.5 text-xs font-medium hover:bg-secondary">
        <ExternalLink className="h-3.5 w-3.5" aria-hidden /> Abrir
      </a>
      <a href={fonte.download} download={fonte.nome} className="inline-flex items-center gap-1 rounded-md border bg-background/80 px-2 py-0.5 text-xs font-medium hover:bg-secondary">
        <Download className="h-3.5 w-3.5" aria-hidden /> Baixar
      </a>
    </div>
  )
}

/** Janela sobre a tela (Esc fecha). */
function Sobreposicao({ titulo, onFechar, barra, children }: { titulo: string; onFechar: () => void; barra?: React.ReactNode; children: React.ReactNode }) {
  useEffect(() => {
    const k = (e: KeyboardEvent) => e.key === 'Escape' && onFechar()
    window.addEventListener('keydown', k)
    const overflow = document.body.style.overflow
    document.body.style.overflow = 'hidden'
    return () => {
      window.removeEventListener('keydown', k)
      document.body.style.overflow = overflow
    }
  }, [onFechar])
  return createPortal(
    <div role="dialog" aria-modal="true" aria-label={titulo} className="fixed inset-0 z-[60] flex flex-col bg-neutral-950 text-white">
      <div className="flex items-center gap-2 px-3 py-2">
        <p className="min-w-0 flex-1 truncate text-sm font-semibold">{titulo}</p>
        {barra}
        <button type="button" onClick={onFechar} aria-label="Fechar" className="flex h-9 w-9 items-center justify-center rounded-full hover:bg-white/15">
          <X className="h-5 w-5" />
        </button>
      </div>
      <div className="min-h-0 flex-1">{children}</div>
    </div>,
    document.body,
  )
}

const ZOOMS = [1, 1.5, 2, 3, 4]

/** Imagem em tela cheia com zoom (botões, roda do mouse e clique) e arrastar para ver as bordas. */
export function Lightbox({ fonte, onFechar }: { fonte: Fonte; onFechar: () => void }) {
  const [nivel, setNivel] = useState(0)
  const zoom = ZOOMS[nivel]
  const area = useRef<HTMLDivElement>(null)
  const arrasto = useRef<{ x: number; y: number; l: number; t: number } | null>(null)
  const mudar = (d: number) => setNivel((n) => Math.min(ZOOMS.length - 1, Math.max(0, n + d)))
  const barra = (
    <div className="flex items-center gap-1">
      <button type="button" onClick={() => mudar(-1)} disabled={nivel === 0} aria-label="Diminuir zoom" className="flex h-9 w-9 items-center justify-center rounded-full hover:bg-white/15 disabled:opacity-40"><ZoomOut className="h-5 w-5" /></button>
      <span className="w-12 text-center text-xs tabular">{Math.round(zoom * 100)}%</span>
      <button type="button" onClick={() => mudar(1)} disabled={nivel === ZOOMS.length - 1} aria-label="Aumentar zoom" className="flex h-9 w-9 items-center justify-center rounded-full hover:bg-white/15 disabled:opacity-40"><ZoomIn className="h-5 w-5" /></button>
      <Acoes fonte={fonte} className="ml-1 text-foreground" />
    </div>
  )
  return (
    <Sobreposicao titulo={fonte.nome === 'arquivo' ? 'Imagem da conversa' : fonte.nome} onFechar={onFechar} barra={barra}>
      <div
        ref={area}
        className={cn('h-full w-full overflow-auto', zoom > 1 ? 'cursor-grab active:cursor-grabbing' : 'cursor-zoom-in')}
        onWheel={(e) => { if (e.ctrlKey || e.metaKey || zoom === 1) { e.preventDefault(); mudar(e.deltaY < 0 ? 1 : -1) } }}
        onPointerDown={(e) => { if (zoom > 1 && area.current) arrasto.current = { x: e.clientX, y: e.clientY, l: area.current.scrollLeft, t: area.current.scrollTop } }}
        onPointerMove={(e) => { const a = arrasto.current; if (a && area.current) { area.current.scrollLeft = a.l - (e.clientX - a.x); area.current.scrollTop = a.t - (e.clientY - a.y) } }}
        onPointerUp={() => { arrasto.current = null }}
        onPointerLeave={() => { arrasto.current = null }}
        onClick={(e) => { if (e.target === e.currentTarget) onFechar() }}
      >
        <div className="flex min-h-full min-w-full items-center justify-center p-4" onClick={(e) => { if (e.target === e.currentTarget) onFechar() }}>
          <img
            src={fonte.url}
            alt="Imagem da conversa"
            draggable={false}
            onDoubleClick={() => setNivel((n) => (n === 0 ? 2 : 0))}
            onClick={() => { if (zoom === 1) setNivel(2) }}
            style={zoom === 1 ? { maxHeight: 'calc(100vh - 5rem)', maxWidth: '100%' } : { width: `${zoom * 100}%`, maxWidth: 'none' }}
            className="select-none object-contain"
          />
        </div>
      </div>
    </Sobreposicao>
  )
}

/** PDF dentro do CRM (visualizador do navegador), com abrir e baixar. */
export function VisualizadorPdf({ fonte, onFechar }: { fonte: Fonte; onFechar: () => void }) {
  return (
    <Sobreposicao titulo={fonte.nome} onFechar={onFechar} barra={<Acoes fonte={fonte} className="text-foreground" />}>
      <iframe src={fonte.url} title={fonte.nome} className="h-full w-full bg-white" />
    </Sobreposicao>
  )
}

/** Player de áudio com velocidade 1x, 1.5x e 2x e a transcrição logo abaixo. */
export function PlayerAudio({ message, fonte }: { message: Message; fonte: Fonte }) {
  const ref = useRef<HTMLAudioElement>(null)
  const [vel, setVel] = useState<number>(1)
  useEffect(() => {
    if (ref.current) ref.current.playbackRate = vel
  }, [vel])
  return (
    <div className="mb-1 w-72 max-w-full">
      <audio ref={ref} src={fonte.url} controls preload="metadata" className="w-full" onLoadedMetadata={() => { if (ref.current) ref.current.playbackRate = vel }} />
      <div className="mt-1 flex items-center gap-1">
        <span className="text-[11px] text-muted-foreground">Velocidade</span>
        {VELOCIDADES.map((v) => (
          <button
            key={v}
            type="button"
            onClick={() => setVel(v)}
            aria-pressed={vel === v}
            className={cn('rounded-full border px-2 py-0.5 text-[11px] font-semibold tabular', vel === v ? 'border-brand-blue bg-brand-blue text-white' : 'bg-background/80 hover:bg-secondary')}
          >
            {String(v).replace('.', ',')}x
          </button>
        ))}
        <a href={fonte.download} download className="ml-auto inline-flex items-center gap-1 text-[11px] text-muted-foreground underline hover:text-foreground">
          <Download className="h-3 w-3" aria-hidden /> Baixar
        </a>
      </div>
      <Transcricao message={message} />
    </div>
  )
}

/** Texto do áudio (messages.meta.transcricao). Áudio recebido sem texto ganha o botão Transcrever. */
export function Transcricao({ message }: { message: Message }) {
  const meta = message.meta ?? {}
  const texto = typeof meta.transcricao === 'string' ? meta.transcricao : ''
  const erro = typeof meta.transcricao_erro === 'string' ? meta.transcricao_erro : ''
  const [estado, setEstado] = useState<'parado' | 'enviando' | 'falhou'>('parado')
  const [msgErro, setMsgErro] = useState('')
  // recém-chegado: o servidor transcreve em segundo plano (alguns segundos)
  const recente = Date.now() - new Date(message.created_at).getTime() < 90_000
  const pedir = async () => {
    setEstado('enviando')
    try {
      await transcreverAudio(message.id, !!texto)
      setEstado('parado')
    } catch (e) {
      setMsgErro(e instanceof Error ? e.message : 'Não foi possível transcrever.')
      setEstado('falhou')
    }
  }
  if (texto) {
    return (
      <div className="mt-1.5 rounded-md border-l-4 border-brand-blue/60 bg-background/70 px-2 py-1">
        <p className="text-[10px] font-bold uppercase tracking-wide text-muted-foreground">Transcrição</p>
        <p className="whitespace-pre-wrap break-words text-sm"><Destacado texto={texto} /></p>
      </div>
    )
  }
  if (message.direction !== 'in') return null
  if (estado === 'enviando' || (recente && !erro)) {
    return <p className="mt-1 flex items-center gap-1 text-xs text-muted-foreground"><Loader2 className="h-3 w-3 animate-spin" aria-hidden /> Transcrevendo o áudio…</p>
  }
  return (
    <div className="mt-1 flex flex-wrap items-center gap-2 text-xs text-muted-foreground">
      <span>{estado === 'falhou' ? msgErro : erro === 'sem_fala' ? 'Sem fala reconhecida.' : erro ? 'Não foi possível transcrever.' : 'Sem transcrição.'}</span>
      <button type="button" onClick={pedir} className="inline-flex items-center gap-1 font-semibold text-link underline">
        <RefreshCw className="h-3 w-3" aria-hidden /> Transcrever
      </button>
    </div>
  )
}

/** Mostra imagem, vídeo, áudio, figurinha ou documento. A mídia vem do bucket do CRM (URL assinada) ou, sem cópia, da Meta. */
export function MediaView({ message }: { message: Message }) {
  const enabled = (!!message.media_id || !!message.media_path) && TIPOS_COM_ARQUIVO.includes(message.type)
  const { fonte, carregando, erro } = useFonte(message, enabled)
  const [aberto, setAberto] = useState<'imagem' | 'pdf' | null>(null)

  if (!enabled) return null
  if (carregando) return <Skeleton className="mb-1 h-32 w-48" />
  if (!fonte) {
    return (
      <div className="mb-1">
        <p className="text-xs text-muted-foreground">{erro ?? 'Arquivo indisponível.'}</p>
        {message.type === 'audio' && <Transcricao message={message} />}
      </div>
    )
  }
  if (message.type === 'image') {
    return (
      <div className="mb-1">
        <button type="button" onClick={() => setAberto('imagem')} className="block cursor-zoom-in" aria-label="Ampliar imagem">
          <img src={fonte.url} alt="Imagem da conversa" className="max-h-64 rounded-md object-contain" loading="lazy" />
        </button>
        <Acoes fonte={fonte} className="mt-1" />
        {aberto === 'imagem' && <Lightbox fonte={fonte} onFechar={() => setAberto(null)} />}
      </div>
    )
  }
  if (message.type === 'sticker') return <img src={fonte.url} alt="Figurinha" className="mb-1 h-32 w-32 object-contain" loading="lazy" />
  if (message.type === 'video') {
    return (
      <div className="mb-1">
        <video src={fonte.url} controls preload="metadata" className="max-h-64 max-w-full rounded-md" />
        <Acoes fonte={fonte} className="mt-1" />
      </div>
    )
  }
  if (message.type === 'audio') return <PlayerAudio message={message} fonte={fonte} />

  const tam = tamanhoLegivel(message.meta?.tamanho)
  const pdf = ehPdf(message, fonte)
  return (
    <div className="mb-1 rounded-md border bg-background/60 px-3 py-2">
      <button type="button" onClick={() => (pdf ? setAberto('pdf') : window.open(fonte.url, '_blank', 'noopener'))} className="flex w-full items-center gap-2 text-left text-sm font-semibold text-link">
        <FileText className="h-5 w-5 shrink-0" aria-hidden />
        <span className="min-w-0 break-all underline">{fonte.nome}</span>
        {tam && <span className="shrink-0 text-xs font-normal text-muted-foreground">{tam}</span>}
      </button>
      <div className="mt-1.5 flex flex-wrap items-center gap-1">
        {pdf && (
          <button type="button" onClick={() => setAberto('pdf')} className="inline-flex items-center gap-1 rounded-md border bg-background/80 px-2 py-0.5 text-xs font-medium hover:bg-secondary">
            <FileText className="h-3.5 w-3.5" aria-hidden /> Visualizar PDF
          </button>
        )}
        <Acoes fonte={fonte} />
      </div>
      {aberto === 'pdf' && <VisualizadorPdf fonte={fonte} onFechar={() => setAberto(null)} />}
    </div>
  )
}

/** Mensagens de localização chegam como texto com link do mapa. */
export function LocationLink({ body }: { body: string }) {
  const m = /(https:\/\/www\.google\.com\/maps\?q=[-\d.,]+)/.exec(body)
  if (!m) return null
  return (
    <a href={m[1]} target="_blank" rel="noreferrer" className="mb-1 inline-flex items-center gap-1 font-semibold text-link underline">
      <MapPin className="h-4 w-4" aria-hidden /> Abrir no mapa
    </a>
  )
}

/** Cartões de contato compartilhados pelo cliente. */
export function ContactsView({ message }: { message: Message }) {
  const lista = (Array.isArray(message.meta?.contatos) ? message.meta?.contatos : []) as { nome: string; telefones: string[] }[]
  if (!lista.length) return null
  return (
    <ul className="mb-1 space-y-1">
      {lista.map((c, i) => (
        <li key={i} className="flex items-center gap-2 rounded-md border bg-background/60 px-3 py-2 text-sm">
          <User className="h-4 w-4 shrink-0" aria-hidden />
          <span><strong>{c.nome}</strong>{c.telefones?.[0] ? ` · ${c.telefones[0]}` : ''}</span>
        </li>
      ))}
    </ul>
  )
}

// ---------------------------------------------------------------------------------------------
// Lote 11: galeria da gaveta do perfil (Mídias, Documentos e Áudios). Reaproveita a mesma fonte
// (URL assinada do bucket chat-midias ou cópia da Meta), o Lightbox com zoom, o visualizador de
// PDF e o player com velocidade e transcrição. Documentos e áudios só pedem o arquivo ao abrir.
// ---------------------------------------------------------------------------------------------

function dataCurta(iso: string): string {
  return new Date(iso).toLocaleDateString('pt-BR', { day: '2-digit', month: '2-digit', year: '2-digit' })
}

/** Quadradinho da aba Mídias: foto (abre com zoom), vídeo ou figurinha. */
export function MiniaturaMidia({ message }: { message: Message }) {
  const { fonte, carregando, erro } = useFonte(message, true)
  const [aberto, setAberto] = useState(false)
  const rotulo = message.type === 'video' ? 'Vídeo' : message.type === 'sticker' ? 'Figurinha' : 'Foto'
  return (
    <>
      <button
        type="button"
        onClick={() => fonte && setAberto(true)}
        disabled={!fonte}
        aria-label={`${rotulo} de ${dataCurta(message.created_at)}${message.direction === 'out' ? ' (enviada)' : ' (recebida)'}`}
        className="group relative aspect-square w-full overflow-hidden rounded-md border bg-secondary"
      >
        {carregando ? (
          <Skeleton className="h-full w-full" />
        ) : !fonte ? (
          <span className="flex h-full items-center justify-center p-1 text-center text-[10px] text-muted-foreground">{erro ?? 'Indisponível'}</span>
        ) : message.type === 'video' ? (
          <span className="flex h-full flex-col items-center justify-center gap-1 bg-black/70 text-white">
            <Play className="h-6 w-6" aria-hidden />
            <span className="text-[10px]">Vídeo</span>
          </span>
        ) : (
          <img src={fonte.url} alt="" loading="lazy" className="h-full w-full object-cover transition-transform group-hover:scale-105" />
        )}
        <span className="absolute inset-x-0 bottom-0 bg-black/60 px-1 text-[10px] tabular text-white">{dataCurta(message.created_at)}</span>
      </button>
      {aberto && fonte && message.type !== 'video' && <Lightbox fonte={fonte} onFechar={() => setAberto(false)} />}
      {aberto && fonte && message.type === 'video' && (
        <Sobreposicao titulo={fonte.nome === 'arquivo' ? 'Vídeo da conversa' : fonte.nome} onFechar={() => setAberto(false)} barra={<Acoes fonte={fonte} className="text-foreground" />}>
          <div className="flex h-full items-center justify-center p-4">
            <video src={fonte.url} controls autoPlay className="max-h-full max-w-full" />
          </div>
        </Sobreposicao>
      )}
    </>
  )
}

/** Linha da aba Documentos: nome, data e tamanho; ao abrir, visualiza o PDF dentro do CRM (ou abre em nova aba). */
export function LinhaDocumento({ message }: { message: Message }) {
  const [pedido, setPedido] = useState(false)
  const [aberto, setAberto] = useState(false)
  const { fonte, carregando, erro } = useFonte(message, pedido)
  const nomeMeta = typeof message.meta?.filename === 'string' ? message.meta.filename : null
  const nome = nomeMeta ?? (message.body?.match(/^\[(Orçamento [^\]]+)\]/)?.[1] ?? 'Documento')
  const tam = tamanhoLegivel(message.meta?.tamanho)
  useEffect(() => {
    if (!pedido || !fonte) return
    if (ehPdf(message, fonte)) setAberto(true)
    else window.open(fonte.url, '_blank', 'noopener')
    setPedido(false)
  }, [pedido, fonte, message])
  return (
    <li className="flex items-center gap-2 rounded-md border bg-background px-3 py-2">
      <FileText className="h-5 w-5 shrink-0 text-brand-blue" aria-hidden />
      <div className="min-w-0 flex-1">
        <p className="truncate text-sm font-semibold" title={nome}>{nome}</p>
        <p className="text-[11px] text-muted-foreground tabular">
          {dataCurta(message.created_at)} · {message.direction === 'out' ? 'enviado' : 'recebido'}{tam ? ` · ${tam}` : ''}
        </p>
        {erro && !fonte && <p className="text-[11px] text-destructive">{erro}</p>}
      </div>
      <button type="button" onClick={() => (!fonte ? setPedido(true) : ehPdf(message, fonte) ? setAberto(true) : window.open(fonte.url, '_blank', 'noopener'))} className="inline-flex min-h-9 shrink-0 items-center gap-1 rounded-md border px-2.5 text-xs font-semibold hover:bg-secondary">
        {carregando ? <Loader2 className="h-3.5 w-3.5 animate-spin" aria-hidden /> : <ExternalLink className="h-3.5 w-3.5" aria-hidden />} Abrir
      </button>
      {aberto && fonte && <VisualizadorPdf fonte={fonte} onFechar={() => setAberto(false)} />}
    </li>
  )
}

/** Linha da aba Áudios: data e transcrição; "Ouvir" carrega o player com velocidade (Lote 5). */
export function LinhaAudio({ message }: { message: Message }) {
  const [ouvir, setOuvir] = useState(false)
  const { fonte, carregando, erro } = useFonte(message, ouvir)
  const transcricao = typeof message.meta?.transcricao === 'string' ? message.meta.transcricao : ''
  return (
    <li className="space-y-1.5 rounded-md border bg-background px-3 py-2">
      <div className="flex items-center gap-2">
        <Mic className="h-4 w-4 shrink-0 text-brand-blue" aria-hidden />
        <p className="min-w-0 flex-1 text-xs text-muted-foreground tabular">
          {dataCurta(message.created_at)} {new Date(message.created_at).toLocaleTimeString('pt-BR', { hour: '2-digit', minute: '2-digit' })} · {message.direction === 'out' ? 'enviado' : 'recebido'}
        </p>
        {!ouvir && (
          <button type="button" onClick={() => setOuvir(true)} className="inline-flex min-h-9 items-center gap-1 rounded-md border px-2.5 text-xs font-semibold hover:bg-secondary">
            <Play className="h-3.5 w-3.5" aria-hidden /> Ouvir
          </button>
        )}
      </div>
      {ouvir && (carregando ? <Skeleton className="h-10 w-full" /> : fonte ? <PlayerAudio message={message} fonte={fonte} /> : <p className="text-xs text-destructive">{erro ?? 'Arquivo indisponível.'}</p>)}
      {!ouvir && (transcricao ? <p className="line-clamp-3 text-sm"><Destacado texto={transcricao} /></p> : <p className="text-xs italic text-muted-foreground">Sem transcrição.</p>)}
    </li>
  )
}
