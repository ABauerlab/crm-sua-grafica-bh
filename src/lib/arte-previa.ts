// Prévia protegida da arte: o PDF vira imagens leves NO NAVEGADOR e a marca d'água é queimada nos pixels.
// O PDF original só vai para o bucket privado; ao cliente só chegam estas imagens.
export const MARCA_PREVIA = 'SUA GRÁFICA BH - PRÉVIA PROTEGIDA'
export const MAX_PAGINAS_PREVIA = 6
export const MAX_PDF_BYTES = 50 * 1024 * 1024
const LARGURA = 900

export interface PaginaPrevia { n: number; rotulo: string; blob: Blob; url: string }

export const rotuloPagina = (n: number) => (n === 1 ? 'Frente' : n === 2 ? 'Verso' : `Página ${n}`)

/** Desenha a marca diagonal translucida repetida (texto escuro com contorno claro: legível em qualquer fundo). */
export function desenharMarca(ctx: CanvasRenderingContext2D, w: number, h: number, texto = MARCA_PREVIA) {
  const fonte = Math.max(18, Math.round(w / 26))
  ctx.save()
  ctx.font = `800 ${fonte}px Arial, Helvetica, sans-serif`
  ctx.textAlign = 'center'
  ctx.textBaseline = 'middle'
  ctx.lineWidth = Math.max(2, fonte / 9)
  ctx.strokeStyle = 'rgba(255,255,255,0.35)'
  ctx.fillStyle = 'rgba(20,20,20,0.22)'
  ctx.translate(w / 2, h / 2)
  ctx.rotate(-Math.PI / 6)
  const passoX = ctx.measureText(texto).width + fonte * 2
  const passoY = fonte * 3.4
  const alcance = Math.hypot(w, h)
  let linha = 0
  for (let y = -alcance; y <= alcance; y += passoY, linha++) {
    const desloca = linha % 2 ? passoX / 2 : 0
    for (let x = -alcance; x <= alcance; x += passoX) {
      ctx.strokeText(texto, x + desloca, y)
      ctx.fillText(texto, x + desloca, y)
    }
  }
  ctx.restore()
}

/** Converte cada página do PDF em JPEG de ~900 px com a marca d'água queimada. */
export async function renderizarPrevia(file: File): Promise<PaginaPrevia[]> {
  if (file.size > MAX_PDF_BYTES) throw new Error('O PDF passa de 50 MB.')
  const pdfjs = await import('pdfjs-dist')
  // O worker entra como módulo normal do build (chunk .js que acompanha o app) e se registra em globalThis.pdfjsWorker.
  // Assim o PDF.js não precisa baixar um arquivo .mjs avulso, que falhava quando o servidor não o entregava como JavaScript
  // ou quando a aba ainda apontava para o arquivo de uma versão anterior.
  // @ts-expect-error o pacote não publica tipos para o worker
  await import('pdfjs-dist/build/pdf.worker.min.mjs')
  const worker = await import('pdfjs-dist/build/pdf.worker.min.mjs?url')
  pdfjs.GlobalWorkerOptions.workerSrc = worker.default
  const doc = await pdfjs.getDocument({ data: new Uint8Array(await file.arrayBuffer()) }).promise
  if (doc.numPages > MAX_PAGINAS_PREVIA) throw new Error(`O PDF tem ${doc.numPages} páginas. A prévia aceita até ${MAX_PAGINAS_PREVIA}.`)
  const saida: PaginaPrevia[] = []
  for (let n = 1; n <= doc.numPages; n++) {
    const page = await doc.getPage(n)
    const base = page.getViewport({ scale: 1 })
    const viewport = page.getViewport({ scale: LARGURA / base.width })
    const canvas = document.createElement('canvas')
    canvas.width = Math.round(viewport.width)
    canvas.height = Math.round(viewport.height)
    const ctx = canvas.getContext('2d')
    if (!ctx) throw new Error('O navegador não conseguiu desenhar a prévia.')
    ctx.fillStyle = '#ffffff'
    ctx.fillRect(0, 0, canvas.width, canvas.height)
    await page.render({ canvasContext: ctx, viewport }).promise
    desenharMarca(ctx, canvas.width, canvas.height)
    const blob = await new Promise<Blob | null>((ok) => canvas.toBlob(ok, 'image/jpeg', 0.72))
    if (!blob) throw new Error('Não foi possível gerar a imagem da prévia.')
    saida.push({ n, rotulo: rotuloPagina(n), blob, url: URL.createObjectURL(blob) })
  }
  return saida
}

export const urlCheckout = (token: string) => `https://suagraficabh.com.br/pagar/${token}`

/**
 * Mensagem padrão (janela de 24 h aberta, texto livre). Se o link do checkout já foi enviado ao cliente, a mensagem pede
 * para abrir o MESMO link de novo; o responsável pode editar o texto antes de enviar.
 */
export function textoEnvioPrevia(nome: string, versao: number, link: string, linkJaEnviado = false): string {
  const n = nome.trim().split(/\s+/)[0] || 'tudo bem'
  if (linkJaEnviado) {
    return versao <= 1
      ? `Oi, ${n}! A sua arte ficou pronta! Acesse novamente o link do seu checkout: ${link}\n\nAgora ele já está com a sua arte para você conferir (textos, telefones e cores). Se estiver tudo certinho, é só aprovar e finalizar o pagamento ali mesmo, no Pix ou em até 2x sem juros. Qualquer coisa, me chama por aqui.`
      : `Oi, ${n}! Atualizei a sua arte com os ajustes que você pediu. Acesse de novo o mesmo link do seu checkout: ${link}\n\nSe ficar do seu jeito, é só aprovar e fechar o pedido por lá. Qualquer coisa, me chama por aqui.`
  }
  return versao <= 1
    ? `Oi, ${n}! Sua arte ficou pronta! Clique no link abaixo para conferir todos os detalhes (textos, telefones e cores). Se estiver tudo certinho, você já pode aprovar e finalizar o pagamento ali mesmo no Pix ou em até 2x sem juros: ${link}`
    : `Oi, ${n}! Atualizamos a sua arte com os ajustes pedidos! Dá uma olhada no link abaixo. Se ficar do seu jeito, já pode aprovar e fechar o pedido por lá mesmo: ${link}`
}
