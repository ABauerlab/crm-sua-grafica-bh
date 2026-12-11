/**
 * Lote 3 (11/12/2026): prepara o anexo antes de subir para a Meta e evita o erro 131053 (Media upload error).
 * - Imagem (PNG do iPhone, HEIC convertido, P3, 16 bits, transparência): redesenha no canvas e salva em JPEG sRGB 8 bits,
 *   lado maior até 2048 px e bem abaixo de 5 MB. GIF animado e WebP (figurinha) ficam como estão.
 * - Áudio fora de MP3/OGG (ex.: .m4a do iPhone): converte para MP3 mono com o mesmo conversor da gravação.
 */

export const IMAGEM_LADO_MAX = 2048
export const IMAGEM_ALVO_BYTES = 1_500_000
const QUALIDADES = [0.88, 0.8, 0.72, 0.6]

/** Tipos de imagem que passam pelo canvas (o resto segue sem mudança). */
export function imagemPrecisaNormalizar(tipo: string): boolean {
  return /^image\/(png|jpe?g|heic|heif|bmp|tiff?)$/i.test(tipo)
}

/** Áudio que a Meta aceita sem conversão (MP3 e OGG/Opus). */
export function audioPrecisaConverter(tipo: string): boolean {
  if (!tipo.startsWith('audio/')) return false
  return !/^audio\/(mpeg|mp3|ogg)/i.test(tipo)
}

/** Medidas finais mantendo a proporção, com o lado maior limitado. */
export function medidasAjustadas(largura: number, altura: number, max = IMAGEM_LADO_MAX): { largura: number; altura: number } {
  const maior = Math.max(largura, altura)
  if (maior <= max) return { largura, altura }
  const f = max / maior
  return { largura: Math.max(1, Math.round(largura * f)), altura: Math.max(1, Math.round(altura * f)) }
}

export function nomeJpeg(nome: string): string {
  const base = nome.replace(/\.[^.]+$/, '') || 'imagem'
  return `${base}.jpg`
}

async function imagemParaJpeg(file: File): Promise<File> {
  const bitmap = await createImageBitmap(file)
  try {
    const { largura, altura } = medidasAjustadas(bitmap.width, bitmap.height)
    const canvas = document.createElement('canvas')
    canvas.width = largura
    canvas.height = altura
    const ctx = canvas.getContext('2d', { colorSpace: 'srgb' } as CanvasRenderingContext2DSettings)
    if (!ctx) throw new Error('canvas indisponível')
    // fundo branco: JPEG não tem transparência (PNG transparente ficaria preto)
    ctx.fillStyle = '#ffffff'
    ctx.fillRect(0, 0, largura, altura)
    ctx.drawImage(bitmap, 0, 0, largura, altura)
    let blob: Blob | null = null
    for (const q of QUALIDADES) {
      blob = await new Promise<Blob | null>((ok) => canvas.toBlob(ok, 'image/jpeg', q))
      if (blob && blob.size <= IMAGEM_ALVO_BYTES) break
    }
    if (!blob) throw new Error('falha ao gerar JPEG')
    return new File([blob], nomeJpeg(file.name), { type: 'image/jpeg' })
  } finally {
    bitmap.close()
  }
}

/** Devolve o arquivo pronto para envio. Lança erro com mensagem clara se não der para preparar. */
export async function normalizarAnexo(file: File): Promise<File> {
  if (imagemPrecisaNormalizar(file.type)) {
    try {
      return await imagemParaJpeg(file)
    } catch {
      throw new Error(`Não consegui preparar a imagem "${file.name}". Tente salvar como JPG e anexar de novo.`)
    }
  }
  if (audioPrecisaConverter(file.type)) {
    try {
      const { gravacaoParaMp3 } = await import('@/lib/audio-mp3')
      const mp3 = await gravacaoParaMp3(file)
      return new File([mp3], file.name.replace(/\.[^.]+$/, '') + '.mp3', { type: 'audio/mpeg' })
    } catch {
      throw new Error(`Não consegui converter o áudio "${file.name}" para MP3. Grave pelo botão do microfone ou anexe um MP3.`)
    }
  }
  return file
}
