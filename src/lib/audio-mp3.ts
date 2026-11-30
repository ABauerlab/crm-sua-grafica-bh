/** Converte uma gravação do navegador (webm/ogg/mp4) em MP3, formato que a API do WhatsApp aceita (evita o erro 131053). */
export async function gravacaoParaMp3(blob: Blob): Promise<Blob> {
  const { Mp3Encoder } = await import('@breezystack/lamejs')
  const Ctx = window.AudioContext ?? (window as unknown as { webkitAudioContext: typeof AudioContext }).webkitAudioContext
  const ctx = new Ctx()
  try {
    const audio = await ctx.decodeAudioData(await blob.arrayBuffer())
    // mono 32 kbps basta para voz e deixa o arquivo pequeno
    const canal = audio.getChannelData(0)
    const pcm = new Int16Array(canal.length)
    for (let i = 0; i < canal.length; i++) pcm[i] = Math.max(-1, Math.min(1, canal[i])) * 0x7fff
    const enc = new Mp3Encoder(1, audio.sampleRate, 32)
    const partes: Uint8Array[] = []
    for (let i = 0; i < pcm.length; i += 1152) {
      const buf = enc.encodeBuffer(pcm.subarray(i, i + 1152))
      if (buf.length) partes.push(new Uint8Array(buf))
    }
    const fim = enc.flush()
    if (fim.length) partes.push(new Uint8Array(fim))
    return new Blob(partes as BlobPart[], { type: 'audio/mpeg' })
  } finally {
    void ctx.close()
  }
}
