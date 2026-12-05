// Testes locais do orçamento em PDF (Node >= 22): npm run test:orcamento
// Cobrem o modelo HTML (sem dados internos, escape, condição especial, frete, arte) e os PDFs de exemplo versionados.
import assert from 'node:assert/strict'
import { execFileSync } from 'node:child_process'
import { existsSync, readdirSync, readFileSync } from 'node:fs'
import { AVISO_COMPARATIVO, esc, nomeArquivoOrcamento, orcamentoHtml, type OrcamentoDoc } from '../supabase/functions/_shared/orcamento-html.ts'

const base: OrcamentoDoc = {
  numero: 'SG-0007', versao: 1, data: '2026-10-29', validade_ate: '2026-10-31T18:00:00+00:00',
  cliente: { nome: 'Maria <b>Souza</b> & Filhos' },
  itens: [{ descricao: 'COUCHE BRILHO - 300g', especificacao: '1.000 un. · 300 g · 4X4 · 91 x 51 mm', quantidade: 1, valor_unitario: 153.9, valor_total: 153.9 }],
  subtotal: 153.9, arte: { modo: 'nenhuma', valor: 0, opcoes: [{ texto: 'Só a arte', valor: 39.9 }, { texto: 'Arte com frete grátis na região central', valor: 49.9 }] },
  frete: { modo: 'retirada', valor: 0 }, desconto: 0, total: 153.9, condicao_especial: null,
  data_prevista: '2026-11-05', prazo_inicio: '2026-10-30', hoje: '2026-10-29', corte_hora: 12,
  upsell: { tipo: 'cartao_adesivo_panfleto', texto: 'Que tal incluir adesivos ou panfletos?' },
  empresa: { nome: 'Sua Gráfica BH', cnpj: '58.481.181/0001-03', telefone: '(31) 97561-8243', email: 'contato@suagraficabh.com.br', instagram: null, site: null },
}
const html = (o: Partial<OrcamentoDoc> = {}) => orcamentoHtml({ ...base, ...o })
assert.doesNotMatch(html(), /Condições:/, 'sem política configurada, o rodapé não muda')
assert.match(html({ politica: 'Produto personalizado, produzido após a aprovação da arte. Sem cancelamento após a aprovação da arte.' }), /Condições:<\/b> Produto personalizado, produzido após a aprovação da arte\. Sem cancelamento/, 'resumo da política no rodapé do PDF')
assert.doesNotMatch(html({ politica: 'Produto personalizado.' }), /custo|margem|piso|fornecedor/i, 'política no PDF sem dado interno')

// escape: nada do cliente vira HTML
assert.equal(esc(`<script>"a" & 'b'</script>`), '&lt;script&gt;&quot;a&quot; &amp; &#39;b&#39;&lt;/script&gt;')
const h = html()
assert.ok(!h.includes('<b>Souza</b>') && h.includes('Maria &lt;b&gt;Souza&lt;/b&gt; &amp; Filhos'), 'nome do cliente escapado')

// conteúdo mínimo
for (const t of ['Orçamento SG-0007', '29/10/2026', '31/10/2026', 'R$ 153,90', 'CNPJ 58.481.181/0001-03', '(31) 97561-8243', 'Pix', 'cartão', 'Retirada grátis no centro de BH', 'depois da confirmação do pagamento'])
  assert.ok(h.includes(t), `falta "${t}"`)
assert.ok(h.includes('Se pagar e enviar a arte até 12h de 30/10, fica pronto em 05/11.'), 'prazo com data de calendário')
assert.ok(html({ prazo_inicio: '2026-10-29' }).includes('até 12h de hoje, fica pronto em 05/11'), 'prazo "hoje"')
assert.ok(h.includes('Precisa de arte?') && h.includes('R$ 39,90') && h.includes('R$ 49,90'), 'opções de arte quando ainda não há arte definida')
assert.ok(h.includes('Que tal incluir adesivos ou panfletos?'), 'upsell discreto')
assert.ok(!h.includes('Instagram') && !h.includes('undefined') && !h.includes('null'), 'campos ausentes não aparecem')
assert.ok(html({ empresa: { ...base.empresa, instagram: '@suagraficabh', site: 'suagraficabh.com.br' } }).includes('@suagraficabh · suagraficabh.com.br'), 'Instagram e site, quando existirem')

// sem dado interno nem endereço de retirada
const proibidos = /(\bcusto\b|\bmargem\b|\bpiso\b|\blucro\b|fornecedor|rio de janeiro|sala 2|22º|30160)/i
for (const doc of [h, html({ frete: { modo: 'bike_gratis', valor: 0 } }), html({ frete: { modo: 'uber_cliente', valor: 0 } })]) assert.ok(!proibidos.test(doc), 'o HTML não pode conter dado interno nem endereço')

// Lote 8: Ref./SKU público em cada linha (mesmo código da loja), escapado; linha sem SKU não mostra o rótulo
const comSku = html({ itens: [{ ...base.itens[0], sku: 'CV4X41000C' }, { descricao: 'Crachá', quantidade: 7, valor_unitario: 10, valor_total: 70, sku: 'CRA1445 + CRA4410' }] })
assert.ok(comSku.includes('Ref./SKU: <b>CV4X41000C</b>') && comSku.includes('Ref./SKU: <b>CRA1445 + CRA4410</b>'), 'Ref./SKU em cada linha')
assert.ok(!html().includes('Ref./SKU'), 'sem SKU no documento, sem rótulo')
assert.ok(html({ itens: [{ ...base.itens[0], sku: '<x>' }] }).includes('Ref./SKU: <b>&lt;x&gt;</b>'), 'SKU escapado')
assert.ok(!proibidos.test(comSku), 'com SKU, continua sem custo, margem, piso, lucro, fornecedor nem endereço')

// o cliente nunca vê que a entrega é de bicicleta
assert.ok(!/bicicleta|bike/i.test(html({ frete: { modo: 'bike_gratis', valor: 0 } })), 'o PDF não diz que a entrega é de bicicleta')

// frete
assert.ok(html({ frete: { modo: 'bike_gratis', valor: 0 } }).includes('Entrega (região central)'), 'frete grátis na região central')
const uber = html({ frete: { modo: 'uber_cliente', valor: 0 } })
assert.ok(uber.includes('Entrega por Uber') && uber.includes('por conta do cliente'), 'Uber por conta do cliente')

// arte
const comArte = html({ arte: { modo: 'paga', valor: 39.9, opcoes: null }, total: 193.8 })
assert.ok(comArte.includes('Criação de arte') && comArte.includes('R$ 39,90') && !comArte.includes('Precisa de arte?'), 'arte paga')
assert.ok(html({ arte: { modo: 'com_frete', valor: 49.9, opcoes: null } }).includes('Arte + frete grátis'), 'arte com frete')
assert.ok(html({ arte: { modo: 'paga', valor: 0, opcoes: null } }).includes('Grátis'), 'arte grátis por condição especial')

// condição especial: validade com data e hora de Brasília, valor final, sem explicar o cálculo
const cond = html({ condicao_especial: { valida_ate: '2026-10-30T18:30:00+00:00', tipo: 'desconto', total: 300.9, texto: 'Desconto especial já aplicado ao total' }, desconto: 10, total: 300.9, versao: 2 })
assert.ok(cond.includes('Condição especial válida até 30/10 às 15:30'), 'linha da condição especial')
assert.ok(cond.includes('Valor final: <b>R$ 300,90</b>') && cond.includes('versão 2'), 'valor final e versão')
assert.ok(!proibidos.test(cond) && !/gordura|degrau|percentual/i.test(cond), 'a condição não mostra como foi calculada')

// nome do arquivo e passos para fechar
assert.equal(nomeArquivoOrcamento('SG-0032', '2026-10-29'), 'Orcamento-SG-0032-29-10-2026.pdf')
assert.equal(nomeArquivoOrcamento('SG-0032<x>', '2026-01-05'), 'Orcamento-SG-0032x-05-01-2026.pdf', 'nome sem caracteres perigosos')
assert.ok(h.includes('Como fechar seu pedido') && h.includes('<title>Orcamento-SG-0007-29-10-2026</title>'))
assert.ok(html({ arte: { modo: 'paga', valor: 39.9, opcoes: null } }).includes('Ou aprove a que criamos para você.'))

// uma página para orçamento comum: 10 itens quebram sem cortar linha (page-break-inside: avoid)
assert.ok(html().includes('page-break-inside: avoid'))

// layout consolidado: uma linha por produto, quadro de alternativas e nota de arredondamento
const alt = html({
  itens: [{ descricao: 'Caneta Roy', especificacao: 'Retrátil', quantidade: 500, valor_unitario: 3.07, valor_total: 1537.45 }],
  subtotal: 1537.45, total: 1537.45,
  alternativas: [{ titulo: 'Sacola', texto: 'Oxford ou algodão cru.' }, { titulo: 'Bloco', texto: 'Também em 100 folhas.' }],
})
assert.ok(alt.includes('Opções e sugestões alternativas') && alt.includes('<b>Sacola.</b> Oxford ou algodão cru.'), 'quadro de alternativas')
assert.ok(alt.includes('Valores unitários arredondados'), 'nota de arredondamento quando o unitário não fecha com o total')
assert.ok(!html().includes('Opções e sugestões alternativas') && !html().includes('Valores unitários arredondados'), 'sem alternativas e com contas exatas, nada disso aparece')
assert.ok(!proibidos.test(alt) && !/lote/i.test(alt), 'quadro sem dado interno nem lotes')
assert.ok(html({ alternativas: [{ titulo: '<b>x</b>', texto: 'a & b' }] }).includes('&lt;b&gt;x&lt;/b&gt;'), 'alternativas escapadas')


// PDFs de exemplo versionados: 6 arquivos, até 2 páginas, leves e sem dado interno (confere só se o pdftotext existir)
const pasta = new URL('../docs/exemplos-orcamento/', import.meta.url).pathname

// Orçamento comparativo (05/12/2026): 2 opções x 3 tiragens, valores por cenário e nunca um total somado
const cmp: OrcamentoDoc = {
  ...base, modo: 'comparativo', itens: [], subtotal: 0, total: 0, upsell: null, data_prevista: null,
  faixa: { min: 89.9, max: 419.9 },
  opcoes: [
    { grupo: 1, titulo: 'Talão numerado', recomendada: true, tiragens: [
      { sku: 'TAL-100', descricao: 'Talão numerado', especificacao: '50 x 2 vias · 15 x 7 cm', quantidade: 100, valor_unitario: 0.899, valor_total: 89.9, prazo_dias: 5 },
      { sku: 'TAL-250', descricao: 'Talão numerado', especificacao: '50 x 2 vias · 15 x 7 cm', quantidade: 250, valor_unitario: 0.6796, valor_total: 169.9, prazo_dias: 5 },
      { sku: 'TAL-500', descricao: 'Talão numerado', especificacao: '50 x 2 vias · 15 x 7 cm', quantidade: 500, valor_unitario: 0.5198, valor_total: 259.9, prazo_dias: 6 },
    ] },
    { grupo: 2, titulo: 'Folha avulsa', tiragens: [
      { sku: 'FOL-100', descricao: 'Folha avulsa', especificacao: 'A5 · 75 g', quantidade: 100, valor_unitario: 1.199, valor_total: 119.9, prazo_dias: 1 },
      { sku: 'FOL-250', descricao: 'Folha avulsa', especificacao: 'A5 · 75 g', quantidade: 250, valor_unitario: 0.9196, valor_total: 229.9, prazo_dias: 1 },
      { sku: 'FOL-500', descricao: 'Folha avulsa', especificacao: 'A5 · 75 g', quantidade: 500, valor_unitario: 0.8398, valor_total: 419.9, prazo_dias: 2 },
    ] },
  ],
}
const hc = orcamentoHtml(cmp)
for (const t of ['Orçamento SG-0007', 'Comparativo de opções', 'Opção 1 · Talão numerado', 'Opção 2 · Folha avulsa', 'Recomendada', 'Maria &lt;b&gt;Souza&lt;/b&gt;', 'CNPJ 58.481.181/0001-03', '31/10/2026'])
  assert.ok(hc.includes(t), `comparativo: falta "${t}"`)
for (const o of cmp.opcoes!) for (const t of o.tiragens) {
  assert.ok(hc.includes(`Ref./SKU: <b>${t.sku}</b>`), `comparativo: falta o Ref./SKU ${t.sku}`)
  assert.ok(hc.includes(`${t.quantidade} un.`), `comparativo: falta a tiragem de ${t.quantidade}`)
}
for (const v of ['R$ 89,90', 'R$ 169,90', 'R$ 259,90', 'R$ 119,90', 'R$ 229,90', 'R$ 419,90']) assert.ok(hc.includes(v), `comparativo: falta o valor ${v}`)
assert.ok(hc.includes('5 dias úteis') && hc.includes('1 dia útil'), 'comparativo: prazo em dias úteis por tiragem')
assert.ok(hc.includes(AVISO_COMPARATIVO) && AVISO_COMPARATIVO === 'Valores por cenário. Escolha uma opção para gerarmos o pedido e o link de pagamento.', 'comparativo: aviso de valores por cenário')
// nada de total geral: nem a caixa "Total", nem subtotal, nem a soma dos 6 cenários (R$ 1.289,40), nem a soma de uma opção
assert.ok(!/<div class="t"><span>Total<\/span>/.test(hc) && !hc.includes('Subtotal'), 'comparativo: sem linha de Total Geral')
for (const soma of ['1.289,40', '519,70', '769,70', 'R$ 0,00']) assert.ok(!hc.includes(soma), `comparativo: soma indevida ${soma}`)
assert.ok(!hc.includes('link que enviamos logo depois deste PDF'), 'comparativo: não promete link antes da escolha')
assert.ok(!proibidos.test(hc) && !/fornecedor/i.test(hc), 'comparativo: sem custo, margem, piso, lucro, fornecedor nem endereço')
assert.equal((hc.match(/<section class="opcao/g) ?? []).length, 2, 'comparativo: um bloco por opção')
assert.equal((hc.match(/class="selo"/g) ?? []).length, 1, 'comparativo: selo só na recomendada')
assert.ok(!orcamentoHtml({ ...cmp, opcoes: cmp.opcoes!.map((o) => ({ ...o, recomendada: false })) }).includes('class="selo"'), 'comparativo: sem selo quando nenhuma é recomendada')
// regressão: o padrão (sem modo, como os históricos) segue com a mesma tabela e o total
assert.equal(orcamentoHtml(base), orcamentoHtml({ ...base, modo: 'padrao' }), 'padrão: modo ausente = padrao (orçamentos históricos)')
assert.ok(/<div class="t"><span>Total<\/span><b>R\$\s153,90<\/b>/.test(h), 'padrão: total segue no PDF')
assert.ok(!h.includes('Comparativo de opções') && !h.includes(AVISO_COMPARATIVO), 'padrão: sem layout comparativo')
assert.ok(html({ alternativas: [{ titulo: 'Papel 250 g', texto: 'Mais leve e mais barato.' }] }).includes('Opções e sugestões alternativas'), 'padrão: quadro de alternativas antigo intacto')
const pdfs = existsSync(pasta) ? readdirSync(pasta).filter((f) => f.endsWith('.pdf')) : []
assert.ok(pdfs.length >= 6, 'pelo menos 6 PDFs de exemplo em docs/exemplos-orcamento')
let temPdftotext = true
try {
  execFileSync('pdftotext', ['-v'], { stdio: 'ignore' })
} catch {
  temPdftotext = false
}
for (const f of pdfs) {
  const bytes = readFileSync(pasta + f)
  assert.ok(bytes.length < 400 * 1024, `${f} deve ser leve (< 400 KB)`)
  assert.ok(bytes.subarray(0, 4).toString() === '%PDF', `${f} não é PDF`)
  if (!temPdftotext) continue
  const texto = execFileSync('pdftotext', [pasta + f, '-'], { encoding: 'utf8' })
  assert.ok(!proibidos.test(texto), `${f} contém dado interno ou endereço de retirada`)
  assert.ok(/Orçamento SG-\d+/.test(texto) && texto.includes('58.481.181/0001-03'), `${f} sem número ou CNPJ`)
  const paginas = Number(/Pages:\s+(\d+)/.exec(execFileSync('pdfinfo', [pasta + f], { encoding: 'utf8' }))?.[1])
  assert.ok(paginas >= 1 && paginas <= 2, `${f} com ${paginas} páginas`)
}
console.log(`OK: modelo do orçamento (escape, arte, frete, condição especial, sem dado interno) e ${pdfs.length} PDFs de exemplo${temPdftotext ? '' : ' (pdftotext ausente: texto dos PDFs não conferido)'}`)
