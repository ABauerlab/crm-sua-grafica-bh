// Modelo HTML do orçamento em PDF. Puro (sem APIs do Deno), para rodar na Edge Function e nos testes do Node.
// Recebe só o documento público de `orcamento_documento`: nunca custo, margem, piso, fornecedor nem endereço de retirada.
// Lote 8: o Ref./SKU de cada linha aparece (é o mesmo código público da loja desde 10/11/2026).
// Identidade: paleta e logo do CRM (brand kit: ciano, magenta, amarelo, tinta e azul) e fonte Inter.

export interface OrcamentoDoc {
  numero: string
  versao: number
  data: string
  validade_ate: string | null
  cliente: { nome: string }
  itens: { descricao: string; especificacao?: string | null; sku?: string | null; quantidade: number; valor_unitario: number; valor_total: number }[]
  subtotal: number
  arte: { modo: 'nenhuma' | 'cliente' | 'paga' | 'com_frete'; valor: number; opcoes?: { texto: string; valor: number }[] | null }
  frete: { modo: 'retirada' | 'bike_gratis' | 'uber_cliente' | 'correios'; valor: number }
  desconto: number
  total: number
  condicao_especial?: { valida_ate: string; tipo: string; total: number; texto: string } | null
  data_prevista: string | null
  prazo_inicio: string | null
  hoje: string
  corte_hora: number
  upsell?: { tipo: string; texto: string } | null
  /** Resumo curto da política de troca e cancelamento (app_settings.politica.resumo_pdf), no rodapé */
  politica?: string | null
  /** Quadro "Opções e sugestões alternativas" (orcamentos.alternativas): título e texto, sem custo, SKU nem fornecedor */
  alternativas?: { titulo: string; texto: string }[] | null
  empresa: { nome: string; cnpj: string; telefone?: string | null; email?: string | null; instagram?: string | null; site?: string | null }
  /** padrao: soma dos itens (fluxo normal). comparativo: opções x tiragens, sem total geral. Orçamentos antigos vêm sem o campo (= padrao). */
  modo?: 'padrao' | 'comparativo'
  /** Só no comparativo: blocos por opção, cada um com as tiragens (valores por cenário, nunca somados) */
  opcoes?: OpcaoComparativa[] | null
  /** Só no comparativo: menor e maior valor entre os cenários */
  faixa?: { min: number | null; max: number | null } | null
}

export interface TiragemComparativa {
  id?: string
  sku: string
  descricao: string
  especificacao?: string | null
  /** unidades que o cliente recebe */
  quantidade: number
  valor_unitario: number
  valor_total: number
  prazo_dias?: number | null
  data_pronto?: string | null
}

export interface OpcaoComparativa {
  grupo: number
  titulo: string
  recomendada?: boolean
  tiragens: TiragemComparativa[]
}

/** Aviso fixo do comparativo (no PDF e no CRM): os valores não se somam. */
export const AVISO_COMPARATIVO = 'Valores por cenário. Escolha uma opção para gerarmos o pedido e o link de pagamento.'

const TZ = 'America/Sao_Paulo'

/** Nome do arquivo que o cliente recebe: número do orçamento e data de emissão (ex.: Orcamento-SG-0032-29-10-2026.pdf). */
export const nomeArquivoOrcamento = (numero: string, dataIso: string): string => {
  const [y, m, d] = dataIso.slice(0, 10).split('-')
  return `Orcamento-${String(numero).replace(/[^A-Za-z0-9-]/g, '')}-${d}-${m}-${y}.pdf`
}

export const esc = (v: unknown): string =>
  String(v ?? '').replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;').replace(/"/g, '&quot;').replace(/'/g, '&#39;')

const brl = (n: number) => new Intl.NumberFormat('pt-BR', { style: 'currency', currency: 'BRL' }).format(Number(n) || 0).replace(/ /g, ' ')
const ddmm = (iso: string) => {
  const [, m, d] = iso.slice(0, 10).split('-')
  return `${d}/${m}`
}
const dmy = (iso: string) => {
  const [y, m, d] = iso.slice(0, 10).split('-')
  return `${d}/${m}/${y}`
}
const dataHora = (iso: string) => {
  const p = new Intl.DateTimeFormat('pt-BR', { timeZone: TZ, day: '2-digit', month: '2-digit', hour: '2-digit', minute: '2-digit', hour12: false }).formatToParts(new Date(iso))
  const g = (t: string) => p.find((x) => x.type === t)?.value ?? ''
  return `${g('day')}/${g('month')} às ${g('hour')}:${g('minute')}`
}
const soDia = (iso: string) => {
  const p = new Intl.DateTimeFormat('pt-BR', { timeZone: TZ, day: '2-digit', month: '2-digit', year: 'numeric' }).formatToParts(new Date(iso))
  const g = (t: string) => p.find((x) => x.type === t)?.value ?? ''
  return `${g('day')}/${g('month')}/${g('year')}`
}
const diaSemana = (iso: string) =>
  ['domingo', 'segunda-feira', 'terça-feira', 'quarta-feira', 'quinta-feira', 'sexta-feira', 'sábado'][new Date(`${iso.slice(0, 10)}T12:00:00Z`).getUTCDay()]

// Logo: as três circunferências do brand kit (mesma arte do favicon do CRM)
const LOGO = `<svg class="logo" viewBox="0 0 335.76 320.75" role="img" aria-label="Sua Gráfica BH"><defs><clipPath id="c"><circle cx="112" cy="112" r="100"/></clipPath><clipPath id="m"><circle cx="224" cy="112" r="100"/></clipPath></defs><circle cx="112" cy="112" r="100" fill="#00A6D6"/><circle cx="224" cy="112" r="100" fill="#E6007E"/><circle cx="168" cy="208.995" r="100" fill="#FFD500"/><g clip-path="url(#c)"><circle cx="224" cy="112" r="100" fill="#1F2A86"/><circle cx="168" cy="208.995" r="100" fill="#0E8A3E"/></g><g clip-path="url(#m)"><circle cx="168" cy="208.995" r="100" fill="#E3061E"/></g><g clip-path="url(#c)"><g clip-path="url(#m)"><circle cx="168" cy="208.995" r="100" fill="#171717"/></g></g></svg>`

const CSS = `
@page { size: A4; margin: 12mm 12mm; }
* { box-sizing: border-box; }
html { -webkit-print-color-adjust: exact; print-color-adjust: exact; }
body { margin: 0; font-family: 'Inter', 'Helvetica Neue', Arial, sans-serif; font-size: 12.5pt; line-height: 1.45; color: #171717; background: #fff; }
.page { min-height: 255mm; display: flex; flex-direction: column; }
.topbar { display: flex; height: 5px; margin-bottom: 18px; }
.topbar i { flex: 1; } .topbar i:nth-child(1) { background: #00A6D6; } .topbar i:nth-child(2) { background: #E6007E; } .topbar i:nth-child(3) { background: #FFD500; }
header { display: flex; justify-content: space-between; align-items: center; gap: 16px; }
.marca { display: flex; align-items: center; gap: 10px; }
.logo { width: 54px; height: auto; }
.marca b { display: block; font-family: 'Inter Display', 'Inter', sans-serif; font-size: 21pt; font-weight: 900; letter-spacing: -0.01em; color: #1F2A86; line-height: 1.05; }
.marca span { font-size: 10pt; color: #5c5c5c; }
.doc { text-align: right; }
.doc h1 { margin: 0; font-family: 'Inter Display', 'Inter', sans-serif; font-size: 25pt; font-weight: 900; letter-spacing: -0.01em; line-height: 1; }
.doc span { font-size: 10pt; color: #5c5c5c; }
.meta { display: grid; grid-template-columns: 1.3fr 1fr 1.2fr; gap: 10px; margin: 20px 0 18px; }
.box { border: 1px solid #dedede; border-radius: 6px; padding: 10px 12px; background: #F7F7F4; }
.box small { display: block; font-size: 8.5pt; text-transform: uppercase; letter-spacing: .12em; font-weight: 500; color: #5c5c5c; }
.box strong { font-size: 13.5pt; font-weight: 600; }
table { width: 100%; border-collapse: collapse; }
th { text-align: left; font-size: 9pt; padding-top: 8px; padding-bottom: 8px; font-weight: 500; text-transform: uppercase; letter-spacing: .12em; color: #fff; background: #1F2A86; padding: 6px 8px; }
th.n, td.n { text-align: right; white-space: nowrap; }
td { padding: 10px 8px; border-bottom: 1px solid #e6e6e6; vertical-align: top; }
tr { page-break-inside: avoid; }
td small { display: block; color: #5c5c5c; font-size: 9.5pt; margin-top: 1px; }
td .ref { display: inline-block; margin-top: 3px; font-size: 9pt; color: #5c5c5c; letter-spacing: .02em; }
td .ref b { font-family: 'Roboto Mono', 'Courier New', monospace; font-weight: 600; color: #1F2A86; background: #EEF0FA; border-radius: 3px; padding: 0 4px; }
.cols { display: flex; gap: 18px; margin-top: 16px; align-items: flex-start; }
.cols > div { flex: 1; }
.totais { max-width: 310px; margin-left: auto; }
.totais .l { display: flex; justify-content: space-between; gap: 10px; padding: 4px 0; font-size: 12.5pt; }
.totais .l span:last-child { text-align: right; white-space: nowrap; }
.totais .l.g { color: #0E8A3E; font-weight: 600; }
.totais .t { display: flex; justify-content: space-between; align-items: baseline; margin-top: 4px; padding: 11px 12px; background: #171717; color: #fff; border-radius: 6px; }
.totais .t span { font-size: 10.5pt; } .totais .t b { font-family: 'Inter Display', 'Inter', sans-serif; font-size: 22pt; font-weight: 900; letter-spacing: -0.01em; }
.aviso { border-radius: 6px; padding: 8px 10px; margin-top: 10px; font-size: 11.5pt; }
.especial { background: #FFF6BF; border-left: 4px solid #FFD500; }
.especial b { font-size: 12pt; }
.prazo { background: #E5F6FB; border-left: 4px solid #00A6D6; }
.arte { border: 1px dashed #b5b5b5; }
.arte ul { margin: 4px 0 0; padding-left: 16px; }
.sec { font-size: 8.5pt; text-transform: uppercase; letter-spacing: .12em; color: #5c5c5c; margin: 0 0 3px; font-weight: 500; }
.nota { font-size: 11.5pt; color: #333; margin: 0 0 5px; }
.upsell { margin-top: 18px; font-size: 11.5pt; color: #5c5c5c; }
section.alt { margin: 12px 0 0; padding: 10px 14px; border: 1px solid #cfe3ee; border-left: 5px solid #00A6D6; border-radius: 8px; background: #f4f9fc; page-break-inside: avoid; }
section.alt p { margin: 0 0 6px; font-size: 10.5pt; color: #333; line-height: 1.4; }
section.alt p.intro { color: #555; }
p.arredonda { margin: 4px 0 0; font-size: 8.5pt; color: #666; }
p.politica { margin: 8px 0 0; font-size: 8.5pt; color: #5c5c5c; line-height: 1.35; }
footer { margin-top: auto; padding-top: 10px; border-top: 1px solid #dedede; font-size: 10pt; color: #5c5c5c; display: flex; justify-content: space-between; gap: 14px; }
footer b { color: #171717; }
.passos { margin-top: 18px; }
.passos ol { list-style: none; margin: 6px 0 0; padding: 0; display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px; counter-reset: p; }
.passos li { counter-increment: p; border: 1px solid #dedede; border-radius: 6px; padding: 10px 12px 10px 42px; position: relative; font-size: 11pt; background: #fff; }
.passos li::before { content: counter(p); position: absolute; left: 10px; top: 9px; width: 22px; height: 22px; border-radius: 50%; background: #00A6D6; color: #171717; font-weight: 600; text-align: center; line-height: 22px; font-size: 11pt; }
.passos li b { display: block; font-weight: 600; }
`

export function orcamentoHtml(d: OrcamentoDoc): string {
  if (d.modo === 'comparativo') return orcamentoComparativoHtml(d)
  const emp = d.empresa
  // Lote vendido como 1 linha ("5 un." na especificação ou no nome): mostra as unidades e o valor de cada uma, nunca "1 x total"
  const unidadesReais = (i: OrcamentoDoc['itens'][number]): { qtd: number; unit: number } => {
    const qtd = Number(i.quantidade)
    if (qtd !== 1) return { qtd, unit: Number(i.valor_unitario) }
    const m = `${i.especificacao ?? ''} ${i.descricao}`.match(/([\d.]+)\s*un\./i)
    const n = m ? Number(m[1].replace(/\./g, '')) : 0
    return n > 1 ? { qtd: n, unit: Number(i.valor_total) / n } : { qtd, unit: Number(i.valor_unitario) }
  }
  const linhas = d.itens
    .map((i) => {
      const u = unidadesReais(i)
      const ref = String(i.sku ?? '').trim()
      return `<tr><td>${esc(i.descricao)}${i.especificacao ? `<small>${esc(i.especificacao)}</small>` : ''}${ref ? `<span class="ref">Ref./SKU: <b>${esc(ref)}</b></span>` : ''}</td><td class="n">${esc(u.qtd)}</td><td class="n">${brl(u.unit)}</td><td class="n">${brl(i.valor_total)}</td></tr>`
    })
    .join('')

  // quadro de alternativas (consultoria) e nota de arredondamento, quando o unitário exibido não multiplica exatamente até o total
  const alternativas = d.alternativas?.length
    ? `<section class="alt"><p class="sec">Opções e sugestões alternativas</p><p class="intro">Estas são as alternativas que podemos produzir para o seu pedido:</p>${d.alternativas
        .map((a) => `<p><b>${esc(a.titulo)}.</b> ${esc(a.texto)}</p>`)
        .join('')}</section>`
    : ''
  const arredonda = d.itens.some((i) => { const u = unidadesReais(i); return Math.abs(u.qtd * u.unit - Number(i.valor_total)) >= 0.01 })
    ? '<p class="arredonda">Valores unitários arredondados; vale o total de cada item.</p>'
    : ''

  const artePago = d.arte.modo === 'paga' || d.arte.modo === 'com_frete'
  const freteLinha =
    d.frete.modo === 'bike_gratis'
      ? `<div class="l g"><span>Entrega (região central)</span><span>Grátis</span></div>`
      : d.frete.modo === 'correios'
        ? `<div class="l"><span>Frete (Correios)</span><span>${brl(d.frete.valor)}</span></div>`
        : d.frete.modo === 'uber_cliente'
          ? `<div class="l"><span>Entrega por Uber</span><span>por conta do cliente</span></div>`
          : `<div class="l g"><span>Retirada</span><span>Grátis</span></div>`

  const totais = `<div class="totais">
    <div class="l"><span>Subtotal</span><span>${brl(d.subtotal)}</span></div>
    ${artePago ? (d.arte.valor > 0 ? `<div class="l"><span>${d.arte.modo === 'com_frete' ? 'Arte + frete grátis' : 'Criação de arte'}</span><span>${brl(d.arte.valor)}</span></div>` : `<div class="l g"><span>Criação de arte</span><span>Grátis</span></div>`) : d.arte.modo === 'cliente' ? `<div class="l"><span>Arte</span><span>enviada por você</span></div>` : ''}
    ${freteLinha}
    ${d.desconto > 0 ? `<div class="l g"><span>Desconto especial</span><span>- ${brl(d.desconto)}</span></div>` : ''}
    <div class="t"><span>Total</span><b>${brl(d.total)}</b></div>
  </div>`

  const especial = d.condicao_especial
    ? `<div class="aviso especial"><b>Condição especial válida até ${esc(dataHora(d.condicao_especial.valida_ate))}</b><br>${esc(d.condicao_especial.texto)}. Valor final: <b>${brl(d.condicao_especial.total)}</b></div>`
    : ''

  let prazo = ''
  if (d.data_prevista) {
    const quando = d.prazo_inicio && d.prazo_inicio.slice(0, 10) === d.hoje.slice(0, 10) ? 'hoje' : d.prazo_inicio ? ddmm(d.prazo_inicio) : 'hoje'
    const semArte = d.arte.modo === 'nenhuma' || d.arte.modo === 'cliente' ? 'enviar a arte' : 'aprovar a arte'
    prazo = `<div class="aviso prazo"><b>Previsão: ${esc(ddmm(d.data_prevista))}</b> (${esc(diaSemana(d.data_prevista))})<br>Se pagar e ${semArte} até ${esc(d.corte_hora)}h de ${esc(quando)}, fica pronto em ${esc(ddmm(d.data_prevista))}.</div>`
  }

  const opcoesArte =
    d.arte.modo === 'nenhuma' && d.arte.opcoes?.length
      ? `<div class="aviso arte"><p class="sec">Precisa de arte?</p>Fazemos a sua arte, é só escolher:<ul>${d.arte.opcoes.map((o) => `<li>${esc(o.texto)}: <b>${brl(o.valor)}</b></li>`).join('')}</ul></div>`
      : ''

  const contato = [emp.telefone ? `WhatsApp ${esc(emp.telefone)}` : '', emp.instagram ? esc(emp.instagram) : '', emp.site ? esc(emp.site) : '', emp.email ? esc(emp.email) : '']
    .filter(Boolean)
    .join(' · ')

  const validade = d.validade_ate ? soDia(d.validade_ate) : ''
  const versao = d.versao > 1 ? ` · versão ${esc(d.versao)}` : ''

  return `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(nomeArquivoOrcamento(d.numero, d.data).replace(/\.pdf$/, ''))}</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;900&display=swap">
<style>${CSS}</style></head><body><div class="page">
<div class="topbar"><i></i><i></i><i></i></div>
<header>
  <div class="marca">${LOGO}<div><b>${esc(emp.nome)}</b><span>Gráfica digital em Belo Horizonte</span></div></div>
  <div class="doc"><h1>Orçamento ${esc(d.numero)}</h1><span>Emitido em ${esc(dmy(d.data))}${versao}</span></div>
</header>
<section class="meta">
  <div class="box"><small>Cliente</small><strong>${esc(d.cliente.nome)}</strong></div>
  <div class="box"><small>Válido até</small><strong>${esc(validade)}</strong></div>
  <div class="box"><small>Pronto em</small><strong>${d.data_prevista ? esc(ddmm(d.data_prevista)) : 'a confirmar'}</strong></div>
</section>
<table><thead><tr><th>Item</th><th class="n">Qtd.</th><th class="n">Unitário</th><th class="n">Total</th></tr></thead><tbody>${linhas}</tbody></table>
<section class="cols">
  <div>
    ${prazo}
    ${opcoesArte}
    ${especial}
  </div>
  <div>${totais}</div>
</section>
${alternativas}${arredonda}
<section class="cols">
  <div>
    <p class="sec">Pagamento</p>
    <p class="nota">Pix ou cartão em até 2x sem juros, pelo link que enviamos no WhatsApp logo depois deste PDF. O pedido só entra em produção depois da confirmação do pagamento e da aprovação da arte.</p>
  </div>
  <div>
    <p class="sec">Retirada e entrega</p>
    <p class="nota">Retirada grátis no centro de BH. O endereço e o horário de retirada são enviados depois da confirmação do pagamento.${d.frete.modo === 'bike_gratis' ? ' Entrega grátis na região central, em horário comercial.' : ''}${d.frete.modo === 'uber_cliente' ? ' Se preferir receber em casa, a entrega é por Uber Entrega, por conta do cliente.' : ''}${d.frete.modo === 'correios' ? ' O frete dos Correios já está somado ao total.' : ''}</p>
  </div>
</section>
<section class="passos"><p class="sec">Como fechar seu pedido</p><ol>
  <li><b>Pague</b>Use o link que enviamos logo depois deste PDF: Pix ou cartão em até 2x sem juros.</li>
  <li><b>Envie a arte</b>${d.arte.modo === 'paga' || d.arte.modo === 'com_frete' ? 'Ou aprove a que criamos para você.' : 'Pronta para impressão, até o horário de corte.'}</li>
  <li><b>Receba ou retire</b>Avisamos assim que estiver pronto.</li>
</ol></section>
${d.upsell ? `<p class="upsell">${esc(d.upsell.texto)}</p>` : ''}
${d.politica ? `<p class="nota politica"><b>Condições:</b> ${esc(d.politica)}</p>` : ''}
<footer><div><b>${esc(emp.nome)}</b> · CNPJ ${esc(emp.cnpj)}<br>${contato}</div><div style="text-align:right">Este orçamento vale até ${esc(validade)}.<br>Depois dessa data, os valores e o prazo são recalculados.</div></footer>
</div></body></html>`
}

const CSS_COMPARATIVO = `
.page.comp { min-height: 0; font-size: 11.5pt; }
.page.comp .meta { margin: 12px 0 10px; }
.page.comp .topbar { margin-bottom: 12px; }
.page.comp .doc h1 { font-size: 22pt; }
.page.comp .cols { margin-top: 8px; }
.page.comp .nota { margin: 0 0 2px; }
.page.comp footer { padding-top: 8px; font-size: 9.5pt; }
.page.comp .box { padding: 8px 12px; }
.page.comp .nota { font-size: 10.5pt; }
.page.comp .aviso.arte { margin: 0 0 6px; padding: 6px 10px; font-size: 10.5pt; }
.page.comp footer { margin-top: 10px; }
.aviso-comp { margin: 0 0 12px; padding: 8px 12px; border-radius: 6px; background: #FFF6BF; border-left: 4px solid #FFD500; font-size: 11.5pt; }
.aviso-comp b { display: block; font-size: 12pt; }
section.opcao { margin: 0 0 12px; border: 1px solid #dedede; border-radius: 8px; overflow: hidden; page-break-inside: avoid; }
section.opcao.rec { border-color: #00A6D6; border-width: 2px; }
.opcao-cab { display: flex; justify-content: space-between; align-items: center; gap: 10px; padding: 8px 12px; background: #F7F7F4; }
.opcao-cab h2 { margin: 0; font-family: 'Inter Display', 'Inter', sans-serif; font-size: 14pt; font-weight: 900; color: #1F2A86; }
.opcao-cab p { margin: 2px 0 0; font-size: 10pt; color: #5c5c5c; }
.selo { flex: none; font-size: 8.5pt; font-weight: 600; letter-spacing: .08em; text-transform: uppercase; color: #171717; background: #E5F6FB; border: 1px solid #00A6D6; border-radius: 999px; padding: 3px 9px; }
section.opcao table th { background: #1F2A86; }
section.opcao td { padding: 5px 8px; }
.page.comp footer { line-height: 1.3; }
.page.comp .opcao-cab p { margin: 0; }
section.opcao td.q { font-weight: 600; }
section.opcao td.q .ref { display: block; font-weight: 400; }
section.opcao td.v { font-weight: 600; }
`

/** Layout executivo do orçamento comparativo: um bloco por opção com a tabela de tiragens. Nunca soma cenários. */
export function orcamentoComparativoHtml(d: OrcamentoDoc): string {
  const emp = d.empresa
  const opcoes = (d.opcoes ?? []).filter((o) => o.tiragens?.length)
  const unid = (n: number) => `${Number(n).toLocaleString('pt-BR')} un.`
  const prazoTexto = (t: TiragemComparativa) => (t.prazo_dias ? `${t.prazo_dias} ${t.prazo_dias > 1 ? 'dias úteis' : 'dia útil'}` : t.data_pronto ? `pronto em ${ddmm(t.data_pronto)}` : 'a confirmar')
  // especificação comum a todas as tiragens da opção vai no cabeçalho; a que muda fica na linha
  const blocos = opcoes
    .map((o, idx) => {
      const especs = Array.from(new Set(o.tiragens.map((t) => (t.especificacao ?? '').trim()).filter(Boolean)))
      const nomes = Array.from(new Set(o.tiragens.map((t) => t.descricao.trim())))
      const sub = [nomes.length === 1 ? nomes[0] : '', especs.length === 1 ? especs[0] : ''].filter(Boolean).join(' · ')
      const linhas = o.tiragens
        .map((t) => {
          const extra = [nomes.length > 1 ? t.descricao : '', especs.length > 1 ? t.especificacao ?? '' : ''].filter(Boolean).join(' · ')
          return `<tr><td class="q">${esc(unid(t.quantidade))}${extra ? `<small>${esc(extra)}</small>` : ''}<span class="ref">Ref./SKU: <b>${esc(t.sku)}</b></span></td><td class="n">${brl(t.valor_unitario)}</td><td class="n v">${brl(t.valor_total)}</td><td class="n">${esc(prazoTexto(t))}</td></tr>`
        })
        .join('')
      return `<section class="opcao${o.recomendada ? ' rec' : ''}"><div class="opcao-cab"><div><h2>Opção ${idx + 1}${o.titulo && !/^op[cç][aã]o\s*\d+$/i.test(o.titulo.trim()) ? ` · ${esc(o.titulo)}` : ''}</h2>${sub ? `<p>${esc(sub)}</p>` : ''}</div>${o.recomendada ? '<span class="selo">Recomendada</span>' : ''}</div>
<table><thead><tr><th>Quantidade</th><th class="n">Valor unitário</th><th class="n">Valor total</th><th class="n">Prazo</th></tr></thead><tbody>${linhas}</tbody></table></section>`
    })
    .join('')

  const contato = [emp.telefone ? `WhatsApp ${esc(emp.telefone)}` : '', emp.instagram ? esc(emp.instagram) : '', emp.site ? esc(emp.site) : '', emp.email ? esc(emp.email) : '']
    .filter(Boolean)
    .join(' · ')
  const validade = d.validade_ate ? soDia(d.validade_ate) : ''
  const versao = d.versao > 1 ? ` · versão ${esc(d.versao)}` : ''
  const faixa = d.faixa?.min != null ? (d.faixa.max != null && Math.abs(Number(d.faixa.max) - Number(d.faixa.min)) >= 0.01 ? `${brl(d.faixa.min)} a ${brl(d.faixa.max)}` : `${brl(d.faixa.min)}`) : ''
  const arredondaComp = opcoes.some((o) => o.tiragens.some((t) => Math.abs(Math.round(Number(t.valor_unitario) * 100) / 100 * Number(t.quantidade) - Number(t.valor_total)) >= 0.01))
    ? '<p class="arredonda">Valores unitários arredondados; vale o valor total de cada tiragem.</p>'
    : ''
  const opcoesArte =
    d.arte.modo === 'nenhuma' && d.arte.opcoes?.length
      ? `<div class="aviso arte"><b>Precisa de arte?</b> Fazemos a sua: ${d.arte.opcoes.map((o) => `${esc(o.texto).toLowerCase()} por <b>${brl(o.valor)}</b>`).join(' ou ')}.</div>`
      : ''

  return `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<title>${esc(nomeArquivoOrcamento(d.numero, d.data).replace(/\.pdf$/, ''))}</title>
<link rel="preconnect" href="https://fonts.googleapis.com"><link rel="stylesheet" href="https://fonts.googleapis.com/css2?family=Inter:wght@400;500;600;900&display=swap">
<style>${CSS}${CSS_COMPARATIVO}</style></head><body><div class="page comp">
<div class="topbar"><i></i><i></i><i></i></div>
<header>
  <div class="marca">${LOGO}<div><b>${esc(emp.nome)}</b><span>Gráfica digital em Belo Horizonte</span></div></div>
  <div class="doc"><h1>Orçamento ${esc(d.numero)}</h1><span>Comparativo de opções · emitido em ${esc(dmy(d.data))}${versao}</span></div>
</header>
<section class="meta">
  <div class="box"><small>Cliente</small><strong>${esc(d.cliente.nome)}</strong></div>
  <div class="box"><small>Válido até</small><strong>${esc(validade)}</strong></div>
  <div class="box"><small>Opções</small><strong>${esc(opcoes.length)} ${opcoes.length === 1 ? 'opção' : 'opções'}</strong>${faixa ? `<small style="letter-spacing:0;text-transform:none;font-size:10pt">${faixa}</small>` : ''}</div>
</section>
<div class="aviso-comp"><b>Compare e escolha</b>${esc(AVISO_COMPARATIVO)}</div>
${blocos}
${arredondaComp}
${opcoesArte}
<section class="cols">
  <div>
    <p class="sec">Pagamento</p>
    <p class="nota">Pix ou cartão em até 2x sem juros. Assim que você escolher a opção, enviamos o pedido e o link de pagamento no WhatsApp. O prazo conta da confirmação do pagamento e da aprovação da arte.</p>
  </div>
  <div>
    <p class="sec">Retirada e entrega</p>
    <p class="nota">Retirada grátis no centro de BH. O endereço e o horário de retirada são enviados depois da confirmação do pagamento.</p>
  </div>
</section>
${d.politica ? `<p class="nota politica"><b>Condições:</b> ${esc(d.politica)}</p>` : ''}
<footer><div><b>${esc(emp.nome)}</b> · CNPJ ${esc(emp.cnpj)}<br>${contato}</div><div style="text-align:right">Este orçamento vale até ${esc(validade)}.<br>Depois dessa data, os valores e o prazo são recalculados.</div></footer>
</div></body></html>`
}
