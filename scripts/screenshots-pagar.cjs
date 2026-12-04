// Capturas do checkout /pagar/<token> (Lote 10) com as rotas /api/v1/pagar simuladas. Nada vai ao Supabase nem ao Mercado Pago.
// Uso: npm --prefix ecommerce run build && node scripts/screenshots-pagar.cjs
// Gera docs/telas/pagar-*.png e falha se houver rolagem horizontal em 390 px.
const { chromium } = require('playwright')
const { spawn } = require('node:child_process')
const path = require('node:path')

const PORTA = 3917
const TOKEN = 'a'.repeat(32)
const raiz = path.join(__dirname, '..')
const saida = (n) => path.join(raiz, 'docs/telas', n)

const svg = (txt, cor) => 'data:image/svg+xml;utf8,' + encodeURIComponent(`<svg xmlns="http://www.w3.org/2000/svg" width="900" height="500"><rect width="900" height="500" fill="${cor}"/><text x="450" y="230" font-size="64" font-family="Arial" font-weight="bold" fill="#fff" text-anchor="middle">${txt}</text><text x="450" y="320" font-size="34" font-family="Arial" fill="#fff" text-anchor="middle">(31) 99999-0000 · @suamarca</text><text x="450" y="420" font-size="40" fill="#ffffff66" text-anchor="middle" transform="rotate(-12 450 420)">PRÉVIA · SUA GRÁFICA BH</text></svg>`)

function checkout(estado, extra = {}) {
  return {
    ok: true, estado,
    pedido: { numero: 'SG-0412', criado_em: '2026-12-03T12:00:00Z', teste: false },
    itens: [
      { id: '11111111-1111-1111-1111-111111111111', descricao: 'Cartão de visita couchê brilho 300g 4x4 · 1.000 un.', quantidade: 1, unitario: 147.99, subtotal: 147.99, extra: false, tipo: 'produto', unidades: 1000 },
    ],
    subtotal: 147.99, desconto_valor: 0, desconto_pct: 0, total: 147.99,
    entrega: { texto: 'Retirada agendada no balcão da Praça Sete', frete_gratis: true },
    prazo: { data_prevista: '2026-12-10', texto: 'O prazo conta da aprovação da arte.' },
    validade_ate: '2026-12-06T20:00:00Z',
    cliente: { nome: 'Paulo Moreira', email: null, documento_final: null, tem_documento: false, whatsapp_final: '0240' },
    faltando: ['email', 'documento'],
    pagamento: { pix: 147.99, max_parcelas: 12, parcelas_sem_juros: 2, parcelas: [{ n: 1, valor: 147.99 }, { n: 2, valor: 74 }], metodo_pago: estado === 'pago' ? 'pix' : null, parcelas_pagas: estado === 'pago' ? 1 : null },
    arte: { atual: 'pronta', inclusa: false, opcoes: [
      { codigo: 'pronta', titulo: 'Já tenho a arte pronta', texto: 'Envio o arquivo no gabarito.', valor: 0 },
      { codigo: 'conferencia', titulo: 'Conferir a minha arte', texto: 'Ajustamos medidas e sangria.', valor: 19.9 },
      { codigo: 'criacao', titulo: 'Criar a arte para mim', texto: 'Nossa equipe cria do zero.', valor: 0 },
    ] },
    sugestoes: [], quantidades: [], preco_travado: true,
    campanha: { ativa: true, texto: 'Cortesia de Fim de Ano: criação de arte grátis em dezembro', dias_restantes: 28 },
    cupom: null, whatsapp: '5531975618243',
    previa: { versao: 1, aprovada: false, aprovada_em: null, paginas: [{ n: 1, rotulo: 'Frente', url: svg('SUA MARCA', '#1d3557') }, { n: 2, rotulo: 'Verso', url: svg('Paulo Moreira', '#e63946') }] },
    mp: { chave_publica: null, modo: 'teste' },
    ...extra,
  }
}

const VARIAS = {
  previas: [
    { grupo: 1, rotulo: 'Cartão de visita', versao: 1, aprovada: true, aprovada_em: '2026-12-04T13:10:00Z', paginas: [{ n: 1, rotulo: 'Frente', url: svg('SUA MARCA', '#1d3557') }, { n: 2, rotulo: 'Verso', url: svg('Paulo Moreira', '#e63946') }] },
    { grupo: 2, rotulo: 'Panfleto A5', versao: 3, aprovada: false, aprovada_em: null, paginas: [{ n: 1, rotulo: 'Frente', url: svg('PROMOÇÃO', '#2a9d8f') }] },
  ],
  previa: { grupo: 2, rotulo: 'Panfleto A5', versao: 3, aprovada: false, aprovada_em: null, paginas: [{ n: 1, rotulo: 'Frente', url: svg('PROMOÇÃO', '#2a9d8f') }] },
  artes_pendentes: 1,
}

async function main() {
  const srv = spawn('npx', ['next', 'start', '-p', String(PORTA)], { cwd: path.join(raiz, 'ecommerce'), stdio: 'ignore', detached: true, env: { ...process.env, NODE_ENV: 'production' } })
  try {
    for (let i = 0; i < 60; i++) { try { const r = await fetch(`http://localhost:${PORTA}/pagar/${TOKEN}`); if (r.ok) break } catch {} await new Promise((r) => setTimeout(r, 500)) }
    const browser = await chromium.launch()
    const casos = [
      { nome: 'pagar-celular.png', vw: 390, vh: 844, estado: 'aberto' },
      { nome: 'pagar-celular-pix.png', vw: 390, vh: 844, estado: 'aberto', gerarPix: true },
      { nome: 'pagar-celular-sucesso.png', vw: 390, vh: 844, estado: 'pago' },
      { nome: 'pagar-desktop.png', vw: 1366, vh: 900, estado: 'aberto' },
      // Lote Extra 2: várias artes no mesmo link, cada uma aprovada separada (a primeira já aprovada)
      { nome: 'lote-extra2/pagar-varias-artes-celular.png', vw: 390, vh: 844, estado: 'aberto', varias: true },
      { nome: 'lote-extra2/pagar-varias-artes-desktop.png', vw: 1366, vh: 900, estado: 'aberto', varias: true },
    ]
    let falhou = false
    for (const k of casos) {
      const page = await browser.newPage({ viewport: { width: k.vw, height: k.vh }, deviceScaleFactor: 2 })
      await page.route('**/api/v1/pagar/dados', async (route) => {
        const b = JSON.parse(route.request().postData() || '{}')
        if (b.acao === 'carregar') return route.fulfill({ json: checkout(k.estado, k.estado === 'pago' ? { previa: undefined } : k.varias ? VARIAS : {}) })
        if (b.acao === 'status') return route.fulfill({ json: { ok: true, pago: false } })
        return route.fulfill({ json: { ok: true } })
      })
      await page.route('**/api/v1/pagar/processar', (route) => route.fulfill({ json: { ok: true, status: 'pendente', metodo: 'pix', pix: { copia_e_cola: '00020126580014br.gov.bcb.pix0136pagamento-exemplo-5204000053039865406147.995802BR5915SUA GRAFICA BH6014BELO HORIZONTE', qr_base64: null, expira_em: '2026-12-04T16:00:00Z' } } }))
      await page.goto(`http://localhost:${PORTA}/pagar/${TOKEN}`, { waitUntil: 'networkidle' })
      await page.waitForTimeout(600)
      if (k.gerarPix) { await page.getByRole('button', { name: /Gerar Pix agora/ }).click(); await page.waitForTimeout(500); await page.locator('#pagamento').scrollIntoViewIfNeeded() }
      const largura = await page.evaluate(() => ({ doc: document.documentElement.scrollWidth, janela: window.innerWidth }))
      if (largura.doc > largura.janela) { console.error(`${k.nome}: rolagem horizontal (${largura.doc} > ${largura.janela})`); falhou = true }
      await page.screenshot({ path: saida(k.nome), fullPage: !k.gerarPix })
      console.log(`ok ${k.nome} (largura ${largura.doc}/${largura.janela})`)
      await page.close()
    }
    await browser.close()
    if (falhou) process.exitCode = 1
  } finally {
    // mata o grupo inteiro (npx + next-server); senão um servidor velho fica na porta e serve o build antigo
    try { process.kill(-srv.pid) } catch { srv.kill() }
  }
}
main().catch((e) => { console.error(e); process.exitCode = 1 })
