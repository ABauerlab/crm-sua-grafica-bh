'use client'
import dynamic from 'next/dynamic'
import { useCallback, useEffect, useRef, useState } from 'react'
import { Calendar, Check, ChevronDown, CreditCard, Lock, MessageCircle, QrCode, Truck } from 'lucide-react'
import { Logo } from '@/components/Logo'
import { brl, linkWhatsApp, MENSAGENS_WHATSAPP } from '@/lib/site'
import { artesDoPedido, carregarSeguranca, chamar, dataCurta, unidadesDoItem, type Checkout, type OpcaoArte } from '@/lib/pagar'
import { PreviaArte } from './PreviaArte'
import { ArteUpsell } from './ArteUpsell'
import { BuscaProdutos } from './BuscaProdutos'
import { Cupom } from './Cupom'
import { Linha } from './Linha'
import { FreteCep } from './FreteCep'
import { Confirmado } from './Confirmado'
import { Confianca, MicroSeloConfianca } from './Confianca'
import { DadosNota } from './DadosNota'
import { Estado } from './Estados'
import { LogoCarregando } from './LogoCarregando'
import { PagamentoPix } from './PagamentoPix'
import { RecusaCartao } from './RecusaCartao'
import { Resumo } from './Resumo'
import { Quantidades } from './Quantidades'
import { Sugestoes } from './Sugestoes'

// O SDK do Mercado Pago só roda no navegador
const PagamentoCartao = dynamic(() => import('./PagamentoCartao'), { ssr: false })

type Fase = { tipo: 'carregando' } | { tipo: 'erro' } | { tipo: 'invalido' } | { tipo: 'ok'; c: Checkout }

/** Checkout próprio da Sua Gráfica BH (Lote 10, mobile-first): resumo enxuto, prévia da arte, pagamento (Pix pré-selecionado,
 *  liberado sem e-mail/CPF; cartão em até 2x sem juros) com o bloco de confiança colado ao botão, e só depois as opções recolhidas
 *  (nota fiscal opcional, arte, entrega, quantidade, cupom e sugestões). Preço combinado à mão esconde quantidade, arte, sugestões e busca. */
export function CheckoutCliente({ token }: { token: string }) {
  const [fase, setFase] = useState<Fase>({ tipo: 'carregando' })
  const [aba, setAba] = useState<'pix' | 'cartao'>('pix')
  const [ocupado, setOcupado] = useState(false)
  const [aviso, setAviso] = useState<string | null>(null)
  const [erroPag, setErroPag] = useState<string | null>(null)
  const [analise, setAnalise] = useState(false)
  // Lote 3: recusa do cartão (na hora ou depois da análise) e contador que recria o formulário do cartão limpo
  const [recusa, setRecusa] = useState<string | null>(null)
  const [tentativa, setTentativa] = useState(0)
  // Esconde a barra sticky mobile quando #pagamento ou o Pix gerado já estão visíveis (fim do botão duplicado)
  const [pagVisivel, setPagVisivel] = useState(false)
  const [pixGerado, setPixGerado] = useState(false)
  const pagRef = useRef<HTMLElement>(null)

  const carregar = useCallback(async (silencioso = false) => {
    if (!silencioso) setFase((f) => (f.tipo === 'ok' ? f : { tipo: 'carregando' }))
    const r = await chamar<Checkout & { erro?: string }>('dados', { acao: 'carregar', token })
    if (r.status === 404) return setFase({ tipo: 'invalido' })
    if (!r.dados.ok) return setFase((f) => (silencioso && f.tipo === 'ok' ? f : { tipo: 'erro' }))
    setFase({ tipo: 'ok', c: r.dados })
  }, [token])

  useEffect(() => { void carregar() }, [carregar])
  useEffect(() => { carregarSeguranca() }, []) // fingerprint do aparelho desde a abertura do checkout

  const estado = fase.tipo === 'ok' ? fase.c.estado : null
  const totalAtual = fase.tipo === 'ok' ? fase.c.total : null

  useEffect(() => { setPixGerado(false) }, [totalAtual, aba])

  useEffect(() => {
    const el = pagRef.current
    if (!el || typeof IntersectionObserver === 'undefined') return
    const obs = new IntersectionObserver(([entry]) => setPagVisivel(entry.isIntersecting), { threshold: 0.15 })
    obs.observe(el)
    return () => obs.disconnect()
  }, [estado])

  // Confirmação em tempo real: confere o pagamento a cada 4 s enquanto a página está aberta
  useEffect(() => {
    if (estado !== 'aberto' && estado !== 'em_analise') return
    const t = setInterval(async () => {
      if (document.hidden) return
      const r = await chamar<{ ok?: boolean; pago?: boolean; recusado?: boolean; mensagem_recusa?: string | null }>('dados', { acao: 'status', token })
      if (r.dados.ok && r.dados.pago) { void carregar(true); return }
      // análise do Mercado Pago (pending_review_manual / in_process) terminou recusada: sai do "analisando" e mostra o motivo
      if (r.dados.ok && r.dados.recusado && (analise || estado === 'em_analise')) {
        setAnalise(false); setAba('cartao'); setRecusa(r.dados.mensagem_recusa ?? 'O banco não aprovou este cartão. Tente outro cartão ou pague no Pix.')
        void carregar(true)
      }
    }, 4000)
    return () => clearInterval(t)
  }, [estado, token, carregar, analise])

  async function acao(corpo: Record<string, unknown>) {
    setOcupado(true); setAviso(null)
    const r = await chamar('dados', { token, ...corpo })
    if (!r.dados.ok) setAviso(String(r.dados.mensagem ?? ({ link_expirado: 'O link foi atualizado. Recarregue a página e tente de novo.', muitas_tentativas: 'Muitas tentativas. Aguarde alguns minutos.', limite_de_itens: 'Você já adicionou o máximo de sugestões.', ja_no_pedido: 'Este item já está no seu pedido.', arte_incluida: 'A arte já está inclusa.', preco_combinado: 'Este pedido tem um valor combinado com você. Para mudar algo, fale com a gente no WhatsApp.' } as Record<string, string>)[String(r.dados.erro)] ?? 'Não foi possível atualizar o pedido.'))
    await carregar(true)
    setOcupado(false)
  }

  if (fase.tipo === 'carregando') return <LogoCarregando />
  if (fase.tipo === 'invalido') return <Estado tipo="invalido" />
  if (fase.tipo === 'erro') return <Estado tipo="erro" onTentar={() => void carregar()} />
  const c = fase.c
  if (c.estado === 'cancelado') return <Estado tipo="cancelado" />
  if (c.estado === 'expirado') return <Estado tipo="expirado" />

  const ajuda = linkWhatsApp(MENSAGENS_WHATSAPP.checkout)
  const topo = (
    <header className="border-b border-black/10 bg-tinta text-white">
      <div className="mx-auto flex max-w-6xl items-center justify-between gap-2 px-4 py-2.5">
        <Logo />
        <div className="flex items-center gap-2">
          <a
            href={ajuda}
            target="_blank"
            rel="noopener"
            aria-label="Ajuda pelo WhatsApp"
            className="inline-flex items-center gap-1 rounded-full bg-[#25d366]/20 px-2.5 py-1.5 text-xs font-bold text-[#7ef2a9] lg:hidden"
          >
            <MessageCircle className="h-3.5 w-3.5 shrink-0" aria-hidden />Ajuda
          </a>
          <span className="inline-flex items-center gap-1.5 rounded-full bg-white/10 px-3 py-1.5 text-xs font-semibold sm:text-sm"><Lock className="h-4 w-4 text-amarelo" aria-hidden />Pagamento seguro</span>
        </div>
      </div>
    </header>
  )
  if (c.estado === 'pago') return <>{topo}<main className="mx-auto max-w-6xl px-4 py-6 sm:py-8"><Confirmado c={c} token={token} onSalvo={() => void carregar(true)} /></main></>

  const chave = c.mp.chave_publica
  const emAnalise = analise || c.estado === 'em_analise'
  const produtos = c.itens.filter((i) => i.tipo !== 'frete')
  const data = dataCurta(c.prazo.data_prevista)
  const artes = artesDoPedido(c)
  const pendentes = artes.filter((a) => !a.aprovada).length
  const primeiraPendenteIdx = artes.findIndex((a) => !a.aprovada)
  const mostraArte = !artes.length && !c.preco_travado
  const parcela2x = c.pagamento.parcelas[1]?.valor ?? Math.round((c.total / Math.max(c.pagamento.parcelas_sem_juros, 1)) * 100) / 100
  const entregaResumo = c.frete?.aplicativo
    ? 'Entrega por aplicativo (valor combinado na entrega)'
    : c.frete && c.frete.valor > 0
      ? `${c.frete.descricao ?? 'Envio'} · ${brl(c.frete.valor)}`
      : `${c.entrega.texto} · Grátis`
  const mostrarStickyMobile = !pagVisivel && !pixGerado && !emAnalise

  const opcao = (ativa: boolean) => `flex min-h-16 w-full items-center gap-3 rounded-xl border-2 px-4 py-3 text-left transition-colors ${ativa ? 'border-magenta bg-magenta/5' : 'border-black/10 bg-white hover:border-magenta/40'}`
  const radio = (ativa: boolean) => <span aria-hidden className={`flex h-5 w-5 shrink-0 items-center justify-center rounded-full border-2 ${ativa ? 'border-magenta bg-magenta text-white' : 'border-black/30'}`}>{ativa && <Check className="h-3 w-3" />}</span>

  return (
    <>
      {topo}
      <main className={`mx-auto max-w-6xl overflow-x-hidden px-4 pt-3 sm:pt-5 lg:pb-10 ${mostrarStickyMobile ? 'pb-24' : 'pb-10'}`}>
        {c.campanha?.ativa && <p className="rounded-lg bg-tinta px-3 py-2 text-center text-[13px] font-bold leading-snug text-white">{(() => { const [tit, ...resto] = String(c.campanha.texto ?? 'Campanha ativa: criação de arte grátis').split(':'); return resto.length ? <><span className="text-amarelo">{tit}:</span>{resto.join(':')}</> : tit })()}{c.campanha.dias_restantes === 1 ? ' (último dia!)' : c.campanha.dias_restantes && c.campanha.dias_restantes <= 4 ? ` (faltam ${c.campanha.dias_restantes} dias)` : ''}</p>}
        {c.pedido.teste && <p className="mt-3 rounded-lg bg-amarelo px-3 py-2 text-center text-sm font-black">PEDIDO DE TESTE</p>}

        <div className="mt-4 grid grid-cols-[minmax(0,1fr)] gap-4 lg:grid-cols-[minmax(0,1fr)_380px] lg:gap-6">
          <div className="min-w-0 space-y-4">
            {/* 1. Resumo objetivo (celular): produto, quantidade, data prevista, entrega, parcelamento e total */}
            <section aria-labelledby="resumo-curto" className="rounded-xl2 bg-white p-4 shadow-sm lg:hidden">
              <div className="flex items-baseline justify-between gap-2">
                <h1 id="resumo-curto" className="text-lg font-black leading-tight">Seu pedido</h1>
                <span className="rounded-full bg-tinta px-2.5 py-0.5 text-xs font-bold text-white">{c.pedido.numero}</span>
              </div>
              <ul className="mt-2 space-y-1 text-sm">
                {produtos.slice(0, 3).map((i, k) => (
                  <li key={i.id ?? k} className="flex justify-between gap-3"><span className="min-w-0 break-words"><b>{unidadesDoItem(i).unidades.toLocaleString('pt-BR')}x</b> {i.descricao.replace(/\s·\s[\d.]+\sun\./i, '')}</span></li>
                ))}
                {produtos.length > 3 && <li className="text-black/60">+ {produtos.length - 3} {produtos.length - 3 === 1 ? 'item' : 'itens'}</li>}
              </ul>
              <div className="mt-2.5 space-y-1 text-sm text-black/75">
                {data && <p className="flex items-start gap-1.5"><Calendar className="mt-0.5 h-4 w-4 shrink-0 text-magenta" aria-hidden /><span>Previsão: <b className="text-tinta">{data}</b></span></p>}
                <p className="flex items-start gap-1.5"><Truck className="mt-0.5 h-4 w-4 shrink-0 text-magenta" aria-hidden /><span className="min-w-0 break-words">{entregaResumo}</span></p>
              </div>
              {c.desconto_valor > 0 && (
                <div className="mt-3 space-y-1 border-t border-black/10 pt-3 text-sm" data-testid="resumo-desconto">
                  <p className="flex justify-between gap-3 text-black/60"><span>Valor original</span><s>{brl(c.total + c.desconto_valor)}</s></p>
                  <p className="flex justify-between gap-3 font-bold text-green-700"><span>Desconto{c.desconto_pct > 0 ? ` de ${String(c.desconto_pct).replace('.', ',')}%` : ''}</span><span>− {brl(c.desconto_valor)}</span></p>
                </div>
              )}
              <div className={`${c.desconto_valor > 0 ? 'mt-2' : 'mt-3 border-t border-black/10 pt-3'} flex items-end justify-between gap-3`}>
                <div>
                  <span className="block text-sm text-black/60">Total{c.desconto_valor > 0 ? ' com desconto' : ''}</span>
                  {c.pagamento.parcelas_sem_juros > 1 && (
                    <span className="text-xs font-semibold text-black/65">ou {c.pagamento.parcelas_sem_juros}x de {brl(parcela2x)} sem juros</span>
                  )}
                </div>
                <span className="text-2xl font-black leading-none">{brl(c.total)}</span>
              </div>
              <details className="group mt-2">
                <summary className="flex min-h-11 cursor-pointer list-none items-center gap-1 text-sm font-bold text-magenta">Ver detalhes do pedido<ChevronDown className="h-4 w-4 transition-transform group-open:rotate-180" aria-hidden /></summary>
                <div className="-mx-4 -mb-4 [&>section]:shadow-none"><Resumo c={c} onRemover={(id) => acao({ acao: 'remover', item: id })} ocupado={ocupado} /></div>
              </details>
            </section>
            <h1 className="hidden text-2xl font-black lg:block">Finalize o seu pedido</h1>

            {aviso && <p role="alert" className="rounded-lg bg-red-50 p-3 text-sm font-semibold text-red-700">{aviso}</p>}

            {/* 2. Prévia da arte (quando houver) com indicador sutil Passo 1 de 2 e aviso único de marca d'água em múltiplas artes */}
            {artes.length > 0 && (
              <div className="space-y-3">
                <p className="inline-flex items-center gap-2 rounded-full bg-magenta/10 px-3 py-1 text-xs font-black text-magenta">
                  Passo 1 de 2 · {pendentes > 0 ? 'Confira e aprove sua arte' : 'Arte aprovada'}
                </p>
                {artes.length > 1 && (
                  <p className="rounded-xl border border-amarelo/60 bg-amarelo/30 px-3.5 py-2.5 text-sm font-semibold text-tinta">
                    A marca d&apos;água nas prévias abaixo é só uma proteção e <strong>não será impressa</strong>. Suas artes saem limpas, sem nenhuma marca.
                  </p>
                )}
                {artes.map((a, k) => (
                  <PreviaArte
                    key={`${a.grupo ?? 1}-${a.versao}`}
                    token={token}
                    numero={c.pedido.numero}
                    previa={a}
                    indice={artes.length > 1 ? { atual: k + 1, total: artes.length } : undefined}
                    ultimaPendente={a.aprovada ? pendentes === 0 : pendentes <= 1}
                    mostrarAvisoMarca={artes.length === 1}
                    idAncora={k === primeiraPendenteIdx ? 'previa-pendente' : undefined}
                    onAprovada={() => void carregar(true)}
                  />
                ))}
              </div>
            )}

            {/* 3. Pagamento: Pix pré-selecionado e liberado sem e-mail/CPF; cartão logo abaixo. Confiança antes e depois do botão. */}
            <section id="pagamento" ref={pagRef} aria-labelledby="pag-t" className="scroll-mt-4 rounded-xl2 bg-white p-4 shadow-sm sm:p-5">
              {artes.length > 0 && (
                <p className="mb-1.5 inline-flex items-center gap-1.5 rounded-full bg-papel px-2.5 py-0.5 text-[11px] font-black text-black/65">
                  Passo 2 de 2 · Pagamento
                </p>
              )}
              <h2 id="pag-t" className="text-lg font-black">Como você quer pagar?</h2>
              <MicroSeloConfianca />
              {emAnalise ? (
                <p className="entra mt-3 rounded-lg bg-amarelo/30 p-4 text-sm font-semibold">Estamos analisando o seu pagamento. Esta tela atualiza sozinha e a confirmação chega no seu WhatsApp assim que for aprovado.</p>
              ) : (
                <>
                  <div role="radiogroup" aria-label="Forma de pagamento" className="mt-3 space-y-2">
                    <button role="radio" aria-checked={aba === 'pix'} type="button" onClick={() => { setAba('pix'); setRecusa(null) }} className={opcao(aba === 'pix')}>
                      {radio(aba === 'pix')}
                      <QrCode className="h-6 w-6 shrink-0 text-[#0E8A3E]" aria-hidden />
                      <span className="min-w-0 flex-1"><b className="block">Pix</b><span className="block text-xs text-black/60">Aprovação na hora</span></span>
                      <span className="shrink-0 text-right"><b className="block">{brl(c.pagamento.pix)}</b><span className="inline-block rounded-full bg-[#0E8A3E] px-2 py-0.5 text-[10px] font-black text-white">RECOMENDADO</span></span>
                    </button>
                    <button role="radio" aria-checked={aba === 'cartao'} type="button" onClick={() => setAba('cartao')} className={opcao(aba === 'cartao')}>
                      {radio(aba === 'cartao')}
                      <CreditCard className="h-6 w-6 shrink-0 text-tinta" aria-hidden />
                      <span className="min-w-0 flex-1"><b className="block">Cartão de crédito</b><span className="block text-xs text-black/60">Até {c.pagamento.parcelas_sem_juros}x sem juros</span></span>
                      <span className="shrink-0 text-right text-sm"><b className="block">{c.pagamento.parcelas_sem_juros}x {brl(parcela2x)}</b><span className="text-xs text-black/60">sem juros</span></span>
                    </button>
                  </div>
                  {recusa && (
                    <RecusaCartao
                      motivo={recusa}
                      numeroPedido={c.pedido.numero}
                      onPix={() => { setRecusa(null); setErroPag(null); setAba('pix') }}
                      onOutroCartao={() => { setRecusa(null); setErroPag(null); setAba('cartao'); setTentativa((n) => n + 1) }}
                    />
                  )}
                  {erroPag && <p role="alert" className="entra mt-3 rounded-lg bg-red-50 p-3 text-sm font-semibold text-red-700">{erroPag}</p>}
                  <div className="mt-4">
                    {aba === 'pix' && <PagamentoPix key={Math.round(c.total * 100)} token={token} total={c.total} onErro={setErroPag} onPixGerado={setPixGerado} />}
                    {aba === 'cartao' && (chave
                      ? (recusa ? null : <PagamentoCartao key={`cartao-${tentativa}`} token={token} total={c.total} email={c.cliente.email} chavePublica={chave} maxParcelas={c.pagamento.max_parcelas} semJuros={c.pagamento.parcelas_sem_juros} onAprovado={() => void carregar(true)} onAnalise={() => { setAnalise(true); void carregar(true) }} onErro={setErroPag} onRecusado={(m) => { setErroPag(null); setRecusa(m) }} />)
                      : <p className="rounded-lg bg-papel p-4 text-sm text-black/70">O pagamento no cartão está indisponível agora. Pague no Pix ou <a className="font-bold text-magenta underline" href={ajuda} target="_blank" rel="noopener">fale com a gente</a>.</p>)}
                  </div>
                </>
              )}
              <Confianca />
            </section>

            {/* 4. Opções recolhidas: quem só quer pagar não precisa abrir nenhuma */}
            <div className="space-y-2">
              <p className="px-1 pt-1 text-xs font-bold uppercase tracking-wide text-black/50">Opcional</p>
              <Linha titulo="Dados para a nota fiscal" valor={c.faltando.length ? 'Opcional agora, pode completar depois do pagamento' : `${c.cliente.nome ?? ''} · documento final ${c.cliente.documento_final ?? ''}`}>
                <DadosNota token={token} c={c} onSalvo={() => void carregar(true)} />
              </Linha>
              {mostraArte && (c.arte.inclusa
                ? <ArteUpsell c={c} ocupado={ocupado} onEscolher={(a: OpcaoArte['codigo']) => acao({ acao: 'arte', arte: a })} />
                : (
                  <Linha titulo="Arte" valor={c.arte.opcoes.find((o) => o.codigo === c.arte.atual)?.titulo ?? 'Escolher como está a sua arte'}>
                    <ArteUpsell c={c} ocupado={ocupado} onEscolher={(a: OpcaoArte['codigo']) => acao({ acao: 'arte', arte: a })} />
                  </Linha>
                ))}
              <Linha titulo="Entrega" valor={c.frete?.aplicativo ? 'Aplicativo, valor combinado na hora da entrega' : c.frete && c.frete.valor > 0 ? `${c.frete.descricao ?? 'Envio'} · ${brl(c.frete.valor)}` : c.entrega.texto}>
                <FreteCep token={token} c={c} ocupado={ocupado} onMudou={() => void carregar(true)} />
              </Linha>
              {!c.preco_travado && c.quantidades.length > 0 && (
                <Linha titulo="Quantidade" valor="Trocar a tiragem do pedido">
                  <Quantidades itens={c.quantidades} ocupado={ocupado} onTrocar={(item, ref) => acao({ acao: 'trocar', item, ref })} />
                </Linha>
              )}
              <Cupom c={c} ocupado={ocupado} onAplicar={(codigo) => acao({ acao: 'cupom', codigo })} onRemover={() => acao({ acao: 'cupom_remover' })} />
              {!c.preco_travado && (
                <Linha titulo="Quer levar mais alguma coisa?" valor="Sugestões e busca de produtos">
                  <div className="space-y-4">
                    <Sugestoes itens={c.sugestoes} ocupado={ocupado} onAdicionar={(ref) => acao({ acao: 'adicionar', ref })} />
                    <BuscaProdutos ocupado={ocupado} onAdicionar={(ref) => acao({ acao: 'adicionar', ref })} />
                  </div>
                </Linha>
              )}
            </div>

            <a href={ajuda} target="_blank" rel="noopener" className="flex items-center justify-center gap-2 rounded-xl2 bg-white p-4 text-sm font-bold shadow-sm hover:text-magenta lg:hidden">
              <MessageCircle className="h-5 w-5 shrink-0 text-[#25d366]" aria-hidden />Precisa de ajuda? Fale com a gente no WhatsApp
            </a>
          </div>

          <aside className="hidden lg:block">
            <div className="sticky top-4 space-y-4">
              <Resumo c={c} onRemover={(id) => acao({ acao: 'remover', item: id })} ocupado={ocupado} />
              <a href={ajuda} target="_blank" rel="noopener" className="flex items-center justify-center gap-2 rounded-xl2 bg-white p-4 text-sm font-bold shadow-sm hover:text-magenta"><MessageCircle className="h-5 w-5 text-[#25d366]" aria-hidden />Precisa de ajuda? Fale com a gente</a>
            </div>
          </aside>
        </div>
        <p className="mt-6 text-center text-xs text-black/50">Sua Gráfica BH · CNPJ 58.481.181/0001-03 · <a className="underline" href={ajuda} target="_blank" rel="noopener">Ajuda pelo WhatsApp</a></p>
      </main>

      {/* Barra sticky mobile inteligente: some quando #pagamento ou Pix gerado já estão visíveis (sem botão duplicado e sem tampar a prévia) */}
      {mostrarStickyMobile && (
        <div className="fixed inset-x-0 bottom-0 z-30 border-t border-black/10 bg-white/95 px-4 pb-[max(0.75rem,env(safe-area-inset-bottom))] pt-2.5 shadow-lg backdrop-blur lg:hidden">
          <div className="mx-auto flex max-w-6xl items-center justify-between gap-3">
            <div className="min-w-0">
              <p className="text-[11px] text-black/60">Total do pedido</p>
              <p className="text-lg font-black leading-tight">{brl(c.total)}</p>
            </div>
            {pendentes > 0 ? (
              <a href="#previa-pendente" className="inline-flex h-11 shrink-0 items-center justify-center gap-1.5 rounded-lg bg-magenta px-4 text-sm font-black text-white">
                Conferir e aprovar arte
              </a>
            ) : (
              <a href="#pagamento" className="inline-flex h-11 shrink-0 items-center justify-center gap-2 rounded-lg bg-[#0E8A3E] px-4 text-sm font-black text-white">
                {aba === 'pix' ? <><QrCode className="h-4 w-4" aria-hidden />Pagar no Pix</> : 'Ir para o pagamento'}
              </a>
            )}
          </div>
        </div>
      )}
    </>
  )
}
