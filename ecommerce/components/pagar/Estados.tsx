import { Clock, SearchX, WifiOff } from 'lucide-react'
import { linkWhatsApp } from '@/lib/site'

type Tipo = 'expirado' | 'cancelado' | 'invalido' | 'erro'
const TEXTOS: Record<Tipo, { titulo: string; texto: string; msg: string }> = {
  // Lote 1 (11/12/2026): o link é renovado sozinho ao abrir; esta tela só aparece quando o orçamento precisa ser refeito.
  expirado: { titulo: 'Seu orçamento precisa de uma atualização', texto: 'O valor deste pedido precisa ser conferido antes do pagamento. Fale com a gente no WhatsApp que atualizamos na hora.', msg: 'Olá! Abri o link de pagamento do meu pedido e pediu para atualizar o orçamento. Pode me ajudar?' },
  cancelado: { titulo: 'Este pedido foi cancelado', texto: 'Se foi um engano, fale com a gente no WhatsApp que resolvemos.', msg: 'Olá! Meu pedido aparece como cancelado no link de pagamento. Pode me ajudar?' },
  invalido: { titulo: 'Não encontramos este link', texto: 'Confira se o endereço está completo ou peça um novo link no WhatsApp.', msg: 'Olá! O link de pagamento que recebi não abre. Pode me enviar um novo?' },
  erro: { titulo: 'Não conseguimos carregar agora', texto: 'Pode ser a conexão ou uma instabilidade rápida. Tente de novo em instantes ou fale com a gente.', msg: 'Olá! Estou com dificuldade para abrir o link de pagamento. Pode me ajudar?' },
}

/** Telas de link vencido, pedido cancelado, link inválido e erro de carregamento. */
export function Estado({ tipo, onTentar }: { tipo: Tipo; onTentar?: () => void }) {
  const t = TEXTOS[tipo]
  const Icone = tipo === 'expirado' ? Clock : tipo === 'erro' ? WifiOff : SearchX
  return (
    <div className="entra mx-auto flex min-h-[60vh] max-w-md flex-col items-center justify-center px-6 text-center">
      <span className="flex h-14 w-14 items-center justify-center rounded-lg border border-black/10 bg-white"><Icone className="h-7 w-7 text-tinta/70" aria-hidden /></span>
      <h1 className="mt-5 text-2xl font-black">{t.titulo}</h1>
      <p className="mt-2 text-black/70">{t.texto}</p>
      {tipo === 'erro' && onTentar && <button type="button" onClick={onTentar} className="mt-5 h-12 rounded-lg bg-tinta px-6 font-bold text-white hover:bg-magenta">Tentar de novo</button>}
      <a href={linkWhatsApp(t.msg)} target="_blank" rel="noopener" className="mt-4 inline-flex h-12 items-center justify-center rounded-lg bg-[#25d366] px-6 font-bold text-white">Falar no WhatsApp</a>
    </div>
  )
}
