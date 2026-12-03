import { useMutation, useQuery, useQueryClient } from '@tanstack/react-query'
import { AlertTriangle, FileUp, Send } from 'lucide-react'
import { useEffect, useRef, useState } from 'react'
import { Button } from '@/components/ui/button'
import { Textarea } from '@/components/ui/textarea'
import { useToast } from '@/components/ui/toast'
import { invokeFunction } from '@/lib/api'
import { renderizarPrevia, textoEnvioPrevia, urlCheckout, type PaginaPrevia } from '@/lib/arte-previa'
import { windowInfo } from '@/lib/window'
import { supabase } from '@/lib/supabase'
import type { OrderCard } from '@/lib/orders'

/** Etapas em que a arte entra no checkout. Lote 8: o pedido manual em Novo/Cotando (com produto) também, numa ação só. */
export const ETAPAS_ARTE = ['novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'prova']
/** Pedido manual ainda sem produto não recebe arte (o banco recusa com sem_itens). */
export const podeSubirArte = (o: Pick<OrderCard, 'stage' | 'items'>) => ETAPAS_ARTE.includes(o.stage) && (!['novo', 'cotando'].includes(o.stage) || o.items.length > 0)
const TEMPLATE = 'arte_previa_disponivel'

interface Versao { id: string; version: number; created_at: string; approved_at: string | null }
interface Publicado { versao: number; token: string }

/** Seção "Prévia da Arte para o Checkout": PDF -> imagens com marca d'água -> /pagar/<token> -> WhatsApp. */
export function ArtePreviaCheckout({ order }: { order: OrderCard }) {
  const toast = useToast()
  const qc = useQueryClient()
  const inputRef = useRef<HTMLInputElement>(null)
  const [pdf, setPdf] = useState<File | null>(null)
  const [paginas, setPaginas] = useState<PaginaPrevia[]>([])
  const [lendo, setLendo] = useState(false)
  const [arrastando, setArrastando] = useState(false)
  const [ultimo, setUltimo] = useState<Publicado | null>(null)
  const [aviso, setAviso] = useState<string | null>(null)
  const [textoEditado, setTextoEditado] = useState<string | null>(null)

  const { data: versoes } = useQuery({
    queryKey: ['arte-previas', order.id],
    queryFn: async () => {
      const { data, error } = await supabase.from('order_art_previews').select('id, version, created_at, approved_at').eq('order_id', order.id).order('version', { ascending: false })
      if (error) throw new Error(error.message)
      return (data ?? []) as Versao[]
    },
  })
  const { data: conv } = useQuery({
    queryKey: ['arte-previa-conv', order.conversation_id],
    enabled: !!order.conversation_id,
    queryFn: async () => (await supabase.from('conversations').select('last_inbound_at, ad_window_until').eq('id', order.conversation_id!).maybeSingle()).data,
  })
  const { data: tpl } = useQuery({
    queryKey: ['arte-previa-template'],
    queryFn: async () => (await supabase.from('templates_cache').select('status').eq('name', TEMPLATE).eq('language', 'pt_BR').maybeSingle()).data,
  })
  const { data: token } = useQuery({
    queryKey: ['arte-previa-token', order.id],
    queryFn: async () => ((await supabase.from('orders').select('checkout_token').eq('id', order.id).single()).data as { checkout_token: string } | null)?.checkout_token ?? null,
  })
  // O link do checkout já foi enviado a este cliente? Então a mensagem pede para abrir o MESMO link de novo.
  const { data: linkJaEnviado } = useQuery({
    queryKey: ['arte-previa-link-enviado', order.id, token],
    enabled: !!token && !!order.conversation_id,
    queryFn: async () => {
      const { count } = await supabase.from('messages').select('id', { count: 'exact', head: true }).eq('conversation_id', order.conversation_id!).eq('direction', 'out').ilike('body', `%/pagar/${token}%`)
      return (count ?? 0) > 0
    },
  })
  const proxima = (versoes?.[0]?.version ?? 0) + 1
  const textoPadrao = token ? textoEnvioPrevia(order.contact.name ?? '', proxima, urlCheckout(token), !!linkJaEnviado) : ''
  const texto = textoEditado ?? textoPadrao
  const janela = conv ? windowInfo(conv).open : false
  const tplAprovado = tpl?.status === 'APPROVED'

  useEffect(() => () => paginas.forEach((p) => URL.revokeObjectURL(p.url)), [paginas])

  async function escolher(f: File | undefined) {
    if (!f) return
    if (f.type !== 'application/pdf' && !f.name.toLowerCase().endsWith('.pdf')) return toast('error', 'Envie o arquivo da arte em PDF.')
    setLendo(true); setPdf(f); setPaginas([]); setAviso(null)
    try { setPaginas(await renderizarPrevia(f)) } catch (e) { setPdf(null); toast('error', (e as Error).message) }
    setLendo(false)
  }

  async function enviarAoCliente(p: Publicado, textoLivre?: string) {
    if (!order.conversation_id) throw new Error('Pedido sem conversa do WhatsApp para enviar.')
    const link = urlCheckout(p.token)
    const nome = order.contact.name ?? ''
    if (janela) {
      const corpo = (textoLivre ?? textoEnvioPrevia(nome, p.versao, link, !!linkJaEnviado)).trim()
      await invokeFunction('whatsapp-send', { conversation_id: order.conversation_id, text: corpo.includes(link) ? corpo : `${corpo}\n\n${link}` })
      return 'texto'
    }
    if (!tplAprovado) throw new Error(`A janela de 24h está fechada e o template ${TEMPLATE} ainda não foi aprovado pela Meta${tpl ? ` (status ${tpl.status ?? 'pendente'})` : ' ou não foi sincronizado em Templates'}. A prévia já está publicada no link: ${link}`)
    await invokeFunction('whatsapp-send', { conversation_id: order.conversation_id, template_name: TEMPLATE, language: 'pt_BR', variables: [nome.trim().split(/\s+/)[0] || 'cliente', order.number, link] })
    return 'template'
  }

  const publicar = useMutation({
    mutationFn: async (enviar: boolean) => {
      if (!pdf || !paginas.length) throw new Error('Escolha o PDF da arte.')
      const id = crypto.randomUUID()
      const pdfPath = `${order.id}/arte-${id}.pdf`
      const up = await supabase.storage.from('order-files').upload(pdfPath, pdf, { contentType: 'application/pdf' })
      if (up.error) throw new Error(up.error.message)
      const itens: { path: string }[] = []
      for (const p of paginas) {
        const path = `${order.id}/${id}-p${p.n}.jpg`
        const r = await supabase.storage.from('arte-previas').upload(path, p.blob, { contentType: 'image/jpeg' })
        if (r.error) throw new Error(r.error.message)
        itens.push({ path })
      }
      const { data, error } = await supabase.rpc('arte_previa_publicar', { p_order: order.id, p_paginas: itens, p_original_path: pdfPath, p_filename: pdf.name })
      if (error) throw new Error(error.message)
      const r = data as { ok: boolean; mensagem?: string; erro?: string; versao: number; token: string }
      if (!r.ok) throw new Error(r.mensagem ?? r.erro ?? 'Não foi possível publicar a prévia.')
      const pub = { versao: r.versao, token: r.token }
      setUltimo(pub)
      setPdf(null); setPaginas([])
      let como: string | null = null
      if (enviar) { try { como = await enviarAoCliente(pub, texto) } catch (e) { setAviso((e as Error).message) } }
      setTextoEditado(null)
      return { pub, como }
    },
    onSuccess: ({ pub, como }) => toast(como ? 'ok' : 'error', como ? `Arte v${pub.versao} no checkout e mensagem enviada ao cliente.` : `Arte v${pub.versao} publicada no checkout. A mensagem não foi enviada (veja o aviso abaixo).`),
    onError: (e: Error) => toast('error', e.message),
    onSettled: () => { qc.invalidateQueries({ queryKey: ['arte-previas', order.id] }); qc.invalidateQueries({ queryKey: ['orders'] }); qc.invalidateQueries({ queryKey: ['order-files', order.id] }) },
  })

  const reenviar = useMutation({
    mutationFn: async () => {
      const v = versoes?.[0]
      if (!v) throw new Error('Nenhuma prévia publicada.')
      const { data } = await supabase.from('orders').select('checkout_token').eq('id', order.id).single()
      return enviarAoCliente({ versao: v.version, token: (data as { checkout_token: string }).checkout_token })
    },
    onSuccess: () => { setAviso(null); toast('ok', 'Enviado ao cliente.') },
    onError: (e: Error) => { setAviso(e.message); toast('error', e.message) },
  })

  async function baixarOriginal() {
    const { data: f } = await supabase.from('order_files').select('path').eq('order_id', order.id).eq('kind', 'arte').order('created_at', { ascending: false }).limit(1).maybeSingle()
    if (!f) return toast('error', 'Nenhum PDF salvo.')
    const { data, error } = await supabase.storage.from('order-files').createSignedUrl(f.path, 300, { download: true })
    if (error || !data) return toast('error', 'Não foi possível baixar o PDF.')
    window.open(data.signedUrl, '_blank', 'noopener')
  }

  if (!ETAPAS_ARTE.includes(order.stage)) return null
  const atual = versoes?.[0]
  const manual = ['novo', 'cotando'].includes(order.stage)
  if (manual && !order.items.length) {
    return (
      <div className="rounded-md border p-3 text-sm">
        <p className="font-bold">Prévia da Arte para o Checkout</p>
        <p className="text-xs text-muted-foreground">Adicione o produto do catálogo ao pedido antes de subir a arte. Ela entra no mesmo link de pagamento do pedido.</p>
      </div>
    )
  }
  return (
    <div className="space-y-3 rounded-md border p-3">
      <div className="flex flex-wrap items-center justify-between gap-2">
        <div>
          <p className="text-sm font-bold">Prévia da Arte para o Checkout</p>
          <p className="text-xs text-muted-foreground">
            {atual ? `Versão ${atual.version} no ar${atual.approved_at ? ` (aprovada pelo cliente em ${new Date(atual.approved_at).toLocaleString('pt-BR')})` : ' (aguardando o cliente)'}.` : 'Nenhuma prévia publicada.'}
            {' '}Janela do WhatsApp: {janela ? 'aberta (texto livre)' : `fechada (template ${TEMPLATE})`}.
          </p>
          {token && <p className="text-xs text-muted-foreground">Link único do pedido: <span className="font-mono">{urlCheckout(token).replace('https://', '')}</span> (a arte nova sempre entra nele, nunca em outro link).</p>}
          {manual && <p className="text-xs font-semibold">Pedido manual: ao salvar, o pedido vai para Aguardando pagamento e o cliente recebe UMA mensagem com o link que já tem a arte.</p>}
        </div>
        {atual && <Button size="sm" variant="outline" onClick={baixarOriginal}>Baixar PDF original</Button>}
      </div>

      <div
        onDragOver={(e) => { e.preventDefault(); setArrastando(true) }} onDragLeave={() => setArrastando(false)}
        onDrop={(e) => { e.preventDefault(); setArrastando(false); void escolher(e.dataTransfer.files[0]) }}
        className={`flex min-h-20 cursor-pointer flex-col items-center justify-center gap-1 rounded-md border-2 border-dashed p-3 text-center text-sm ${arrastando ? 'border-brand-magenta bg-brand-magenta/5' : 'border-input'}`}
        onClick={() => inputRef.current?.click()} role="button" tabIndex={0} onKeyDown={(e) => { if (e.key === 'Enter') inputRef.current?.click() }}
      >
        <FileUp className="h-5 w-5" aria-hidden />
        {lendo ? 'Gerando a prévia com marca d\'água...' : pdf ? pdf.name : 'Arraste o PDF da arte ou clique para escolher (página 1 = Frente, página 2 = Verso)'}
        <input ref={inputRef} type="file" accept="application/pdf,.pdf" className="hidden" onChange={(e) => { void escolher(e.target.files?.[0]); e.target.value = '' }} />
      </div>

      {paginas.length > 0 && (
        <>
          <div className="grid gap-2 sm:grid-cols-2">
            {paginas.map((p) => (
              <figure key={p.n}><figcaption className="mb-1 text-xs font-bold">{p.rotulo} (com marca d&apos;água)</figcaption><img src={p.url} alt={p.rotulo} className="w-full rounded border" /></figure>
            ))}
          </div>
          {janela && (
            <div>
              <label className="mb-1 block text-xs font-bold" htmlFor={`msg-arte-${order.id}`}>Mensagem ao cliente (pode editar; o link do checkout é mantido)</label>
              <Textarea id={`msg-arte-${order.id}`} rows={5} value={texto} onChange={(e) => setTextoEditado(e.target.value)} />
            </div>
          )}
          <div className="flex flex-wrap gap-2">
            <Button onClick={() => publicar.mutate(true)} disabled={publicar.isPending}><Send className="h-4 w-4" /> {publicar.isPending ? 'Enviando...' : 'Salvar e enviar arte ao cliente'}</Button>
            <Button variant="outline" onClick={() => publicar.mutate(false)} disabled={publicar.isPending}>Só salvar no checkout (sem enviar)</Button>
          </div>
        </>
      )}

      {aviso && (
        <div className="flex items-start gap-2 rounded-md bg-brand-yellow/30 p-2 text-xs" role="alert">
          <AlertTriangle className="mt-0.5 h-4 w-4 shrink-0" aria-hidden />
          <span>{aviso}</span>
          {(ultimo || atual) && <Button size="sm" variant="outline" className="ml-auto shrink-0" onClick={() => reenviar.mutate()} disabled={reenviar.isPending}>Tentar enviar de novo</Button>}
        </div>
      )}
    </div>
  )
}
