'use client'
import { useEffect, useState } from 'react'
import { usePathname } from 'next/navigation'
import { MENSAGENS_WHATSAPP, linkWhatsApp } from '@/lib/site'
import { IconeWhatsApp } from './IconeWhatsApp'

/** Extrai nome legível a partir do slug da URL enquanto o título da nova rota carrega. */
function nomeDoSlug(rota: string): string {
  const bruto = rota.replace(/^\/produto\//, '').replace(/-[a-f0-9]{12}$/, '')
  const limpo = decodeURIComponent(bruto).replace(/-/g, ' ').trim()
  return limpo || 'deste produto'
}

/** Botão flutuante do WhatsApp com mensagem atualizada a cada troca de rota (sem ler document.title antigo). */
export function WhatsAppButton() {
  const rota = usePathname() ?? '/'
  const [tituloProduto, setTituloProduto] = useState<string | null>(null)
  const ehProduto = rota.startsWith('/produto/')

  useEffect(() => {
    if (!ehProduto) {
      setTituloProduto(null)
      return
    }
    const lerTitulo = () => {
      const h1 = document.querySelector('main h1')?.textContent?.trim()
      if (h1) {
        setTituloProduto(h1)
        return
      }
      const t = document.title.split(' | ')[0]?.trim()
      if (t && t !== 'Sua Gráfica BH') setTituloProduto(t)
    }
    setTituloProduto(nomeDoSlug(rota))
    const raf = requestAnimationFrame(lerTitulo)
    const alvo = document.querySelector('title')
    const obs = alvo ? new MutationObserver(lerTitulo) : null
    obs?.observe(alvo!, { childList: true, characterData: true, subtree: true })
    return () => {
      cancelAnimationFrame(raf)
      obs?.disconnect()
    }
  }, [rota, ehProduto])

  const mensagem = rota.startsWith('/checkout') || rota.startsWith('/carrinho')
    ? MENSAGENS_WHATSAPP.checkout
    : ehProduto
      ? MENSAGENS_WHATSAPP.produto(tituloProduto ?? nomeDoSlug(rota))
      : MENSAGENS_WHATSAPP.home

  return (
    <a
      href={linkWhatsApp(mensagem)}
      target="_blank"
      rel="noopener"
      aria-label="Falar com a Sua Gráfica BH no WhatsApp"
      data-evento="Lead"
      className={`fixed right-4 z-40 flex h-12 w-12 items-center justify-center rounded-full bg-[#25d366] text-white shadow-lg shadow-black/25 transition-transform hover:scale-105 motion-safe:animate-[pulso_2.4s_ease-in-out_infinite] sm:bottom-6 sm:right-6 sm:h-14 sm:w-14 ${
        ehProduto ? 'bottom-20' : 'bottom-4'
      }`}
    >
      <IconeWhatsApp className="h-7 w-7" />
    </a>
  )
}
