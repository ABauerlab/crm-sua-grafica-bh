'use client'
import { useState } from 'react'
import { Check, CheckCircle2, Clock, MessageCircle } from 'lucide-react'
import { brl, linkWhatsApp } from '@/lib/site'
import { artesDoPedido, dataCurta, type Checkout } from '@/lib/pagar'
import { DadosNota } from './DadosNota'
import { PreviaArte } from './PreviaArte'

/** Tela de pagamento confirmado: recibo completo com entrega, linha do tempo, status real da arte e nota fiscal sem ansiedade. */
export function Confirmado({ c, token, onSalvo }: { c: Checkout; token: string; onSalvo: () => void }) {
  // Lote 10: o Pix saiu sem e-mail/CPF; a nota fiscal é pedida aqui, depois do pagamento confirmado
  // (fica aberto depois de salvar para mostrar o "salvo")
  const [faltaNota] = useState(c.faltando.length > 0)
  const parcelas = c.pagamento.parcelas_pagas ?? 1
  const semJuros = c.pagamento.parcelas_sem_juros ?? 2
  const metodo = c.pagamento.metodo_pago === 'pix'
    ? 'Pix'
    : parcelas > semJuros
      ? `Cartão de crédito em ${parcelas}x (com juros do Mercado Pago)`
      : parcelas > 1
        ? `Cartão de crédito em ${parcelas}x de ${brl(Math.round((c.total / parcelas) * 100) / 100)} sem juros`
        : 'Cartão de crédito à vista'

  const artes = artesDoPedido(c)
  const artesPendentes = artes.filter((a) => !a.aprovada)
  const arteJaAprovada = artes.length > 0 && artesPendentes.length === 0
  const temPreviaPendente = artesPendentes.length > 0

  const arte = c.arte.atual
  const passoSemPrevia = arte === 'criacao'
    ? 'Nossa equipe vai chamar você no WhatsApp para entender a sua marca e criar a arte. Se já tiver logo, cores ou referências, é só mandar lá.'
    : arte === 'conferencia'
      ? 'Envie o seu arquivo pelo WhatsApp. A gente confere medidas, sangria e resolução e ajusta o que for preciso antes de imprimir.'
      : 'Envie o arquivo da sua arte pelo WhatsApp. Vamos conferir se está nos gabaritos antes de imprimir.'

  const data = dataCurta(c.prazo.data_prevista)
  const entregaTexto = c.frete?.aplicativo ? 'Entrega por aplicativo (valor pago na entrega)' : c.entrega.texto

  const msg = arteJaAprovada
    ? `Olá! Acabei de pagar o pedido ${c.pedido.numero} com a arte já aprovada no site.`
    : temPreviaPendente
      ? `Olá! Acabei de pagar o pedido ${c.pedido.numero} e tenho uma dúvida sobre a prévia da arte.`
      : `Olá! Acabei de pagar o pedido ${c.pedido.numero} no site e quero ${arte === 'criacao' ? 'começar a criação da minha arte' : 'enviar o arquivo da minha arte'}.`

  const etapas = [
    { titulo: 'Pago', estado: 'ok' as const },
    { titulo: 'Arte', estado: arteJaAprovada ? ('ok' as const) : ('atual' as const) },
    { titulo: 'Produção', estado: arteJaAprovada ? ('atual' as const) : ('futuro' as const) },
    { titulo: c.frete && (c.frete.valor > 0 || c.frete.aplicativo) ? 'Envio' : 'Retirada', estado: 'futuro' as const },
  ]

  return (
    <div className="entra mx-auto max-w-xl space-y-5 rounded-xl2 bg-white p-5 text-center shadow-sm sm:p-8">
      <div>
        <svg viewBox="0 0 64 64" className="pop mx-auto h-20 w-20 sm:h-24 sm:w-24" aria-hidden>
          <circle cx="32" cy="32" r="30" fill="#0E8A3E" />
          <path className="check-traco" d="M18 33l10 10 19-21" fill="none" stroke="#fff" strokeWidth="6" strokeLinecap="round" strokeLinejoin="round" />
        </svg>
        <h1 className="mt-4 text-2xl font-black sm:text-3xl">Pagamento confirmado!</h1>
        <p className="mt-1 text-sm text-black/70 sm:text-base">
          Obrigado pela confiança. Já mandamos a confirmação no seu WhatsApp (final {c.cliente.whatsapp_final}).
        </p>
      </div>

      {/* Linha do tempo simples de 4 passos */}
      <ol aria-label="Andamento do pedido" className="grid grid-cols-4 gap-1.5 rounded-xl bg-papel p-3 text-center">
        {etapas.map((etapa, idx) => (
          <li key={etapa.titulo} className="flex flex-col items-center gap-1">
            <span
              className={`flex h-7 w-7 items-center justify-center rounded-full text-xs font-black ${
                etapa.estado === 'ok'
                  ? 'bg-[#0E8A3E] text-white'
                  : etapa.estado === 'atual'
                    ? 'bg-magenta text-white ring-4 ring-magenta/20'
                    : 'bg-black/10 text-black/45'
              }`}
            >
              {etapa.estado === 'ok' ? <Check className="h-4 w-4" aria-hidden /> : idx + 1}
            </span>
            <span className={`text-[11px] font-bold leading-tight ${etapa.estado === 'futuro' ? 'text-black/45' : 'text-tinta'}`}>
              {etapa.titulo}
            </span>
          </li>
        ))}
      </ol>

      {/* Recibo objetivo com entrega/retirada */}
      <dl className="space-y-2 rounded-xl bg-papel p-4 text-left text-sm">
        <div className="flex justify-between gap-3"><dt className="text-black/60">Pedido</dt><dd className="font-bold text-tinta">{c.pedido.numero}</dd></div>
        <div className="flex justify-between gap-3"><dt className="text-black/60">Valor pago</dt><dd className="font-bold text-tinta">{brl(c.total)}</dd></div>
        <div className="flex justify-between gap-3"><dt className="text-black/60">Forma</dt><dd className="text-right font-bold text-tinta">{metodo}</dd></div>
        <div className="flex justify-between gap-3"><dt className="shrink-0 text-black/60">Entrega</dt><dd className="text-right font-bold text-tinta">{entregaTexto}</dd></div>
        {data && <div className="flex justify-between gap-3"><dt className="shrink-0 text-black/60">Previsão</dt><dd className="text-right font-bold text-tinta">{data}</dd></div>}
      </dl>

      {/* Próximo passo coerente com o estado real da arte */}
      {arteJaAprovada ? (
        <div className="rounded-xl border-2 border-[#0E8A3E]/35 bg-[#0E8A3E]/5 p-4 text-left">
          <p className="flex items-center gap-2 font-black text-[#0E8A3E]">
            <CheckCircle2 className="h-5 w-5 shrink-0" aria-hidden />
            Arte aprovada! Seu pedido já vai para a produção
          </p>
          <p className="mt-1.5 text-sm text-black/75">
            Tudo certo com o seu arquivo. Não precisa enviar nada novamente: nossa equipe inicia a produção e avisa você no WhatsApp assim que ficar pronto.
          </p>
        </div>
      ) : temPreviaPendente ? (
        <div className="space-y-3 text-left">
          <div className="rounded-xl border-2 border-magenta/35 bg-magenta/5 p-4">
            <p className="font-black text-tinta">Falta só aprovar a sua prévia abaixo</p>
            <p className="mt-1 text-sm text-black/75">
              O seu pagamento já está confirmado. Confira a prévia logo abaixo e clique em aprovar para liberarmos a produção imediatamente.
            </p>
          </div>
          {artesPendentes.map((a, k) => (
            <PreviaArte
              key={`${a.grupo ?? 1}-${a.versao}`}
              token={token}
              numero={c.pedido.numero}
              previa={a}
              indice={artes.length > 1 ? { atual: k + 1, total: artes.length } : undefined}
              ultimaPendente={artesPendentes.length <= 1}
              mostrarAvisoMarca={k === 0}
              aposPagamento
              onAprovada={onSalvo}
            />
          ))}
        </div>
      ) : (
        <div className="rounded-xl border-2 border-magenta/30 bg-magenta/5 p-4 text-left">
          <p className="font-black text-tinta">Próximo passo: a sua arte</p>
          <p className="mt-1 text-sm text-black/75">{passoSemPrevia}</p>
          <p className="mt-1.5 text-xs text-black/55">O prazo de produção conta a partir da aprovação da arte.</p>
        </div>
      )}

      {/* Nota fiscal organizada em passo claro e calmo */}
      {faltaNota && (
        <div className="rounded-xl border border-black/15 bg-white p-4">
          <DadosNota token={token} c={c} onSalvo={onSalvo} posPagamento />
        </div>
      )}

      {/* Horário de atendimento para eliminar ansiedade fora do expediente */}
      <p className="flex items-start gap-2 rounded-lg bg-papel px-3.5 py-2.5 text-left text-xs leading-relaxed text-black/70">
        <Clock className="mt-0.5 h-4 w-4 shrink-0 text-magenta" aria-hidden />
        <span>
          <b>Horário de atendimento e produção:</b> segunda a quinta das 08h às 17h e sexta das 08h às 18h30. Se você pagou fora do expediente, nossa equipe dá sequência logo no início do próximo dia útil.
        </span>
      </p>

      <a
        href={linkWhatsApp(msg)}
        target="_blank"
        rel="noopener"
        className="inline-flex min-h-14 w-full items-center justify-center gap-2 rounded-xl bg-[#25d366] px-5 py-3 text-base font-black leading-snug text-white shadow-md transition hover:brightness-105"
      >
        <MessageCircle className="h-5 w-5 shrink-0" aria-hidden />
        <span>{arteJaAprovada ? 'Acompanhar pelo WhatsApp' : 'Falar com a gente no WhatsApp'}</span>
      </a>
    </div>
  )
}
