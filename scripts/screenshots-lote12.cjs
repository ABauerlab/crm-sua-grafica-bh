// Lote 12: capturas em tema CLARO e ESCURO, desktop (1440) e celular (390), com o Supabase simulado.
// Também confere, em 390 e 360 px, que não há rolagem horizontal e lista alvos de toque menores que 44 px.
// Uso: VITE_SUPABASE_URL=http://localhost:54321 VITE_SUPABASE_ANON_KEY=x npx vite --port 5199 &  node scripts/screenshots-lote12.cjs
const { chromium } = require('playwright')
const path = require('node:path')
const fs = require('node:fs')
const { mock, login, BASE } = require('./screenshots.cjs')

const OUT = path.join(__dirname, '..', 'docs', 'telas', 'lote12')
fs.mkdirSync(OUT, { recursive: true })
const ONLY = (process.env.ONLY ?? '').split(',').filter(Boolean)
const want = (n) => ONLY.length === 0 || ONLY.includes(n)

const TELAS = [
  ['painel', '/painel', 'role=heading[name="Painel"]'],
  ['kanban', '/kanban', 'text=Marcos Barbearia'],
  ['inbox', '/inbox', 'text=Marcos Barbearia'],
  ['conversa', '/inbox/cv1041', 'text=Quero um kit com cartões e adesivos'],
  ['pedidos', '/pedidos', 'text=Kit Lançamento'],
  ['pagamentos', '/financeiro?aba=pagamentos', 'text=Júlia Confeitaria'],
  ['financeiro', '/financeiro', 'text=Meta Ads dezembro'],
  ['configuracoes', '/configuracoes', 'text=Dados da empresa'],
  ['pedido', '/kanban?pedido=o1', 'text=Pedido #1041'],
]
const SIZES = { desktop: { width: 1440, height: 900 }, celular: { width: 390, height: 844 }, celular360: { width: 360, height: 780 } }
const problemas = []
const ago = (h) => new Date(Date.now() - h * 3600_000).toISOString()
const hojeISO = new Date().toISOString().slice(0, 10)

// dados simulados das telas financeiras (mesmo formato das funções do banco; nenhum dado real)
const FIN = {
  financeiro_resumo: {
    pedidos: { pedidos: 42, faturamento: 18450, custo: 7820, impostos: 1107, taxas: 276.75, lucro: 9246.25, sem_nota: 3 },
    manual: { receitas: 650, despesas: 2380 },
    categorias: [{ categoria: 'Anúncios', tipo: 'despesa', total: 1500 }, { categoria: 'Ferramentas e sistemas', tipo: 'despesa', total: 880 }, { categoria: 'Venda no balcão', tipo: 'receita', total: 650 }],
    meses: [{ mes: '2026-10', lucro_pedidos: 7100, receitas: 300, despesas: 2100 }, { mes: '2026-11', lucro_pedidos: 8800, receitas: 420, despesas: 2250 }, { mes: '2026-12', lucro_pedidos: 9246.25, receitas: 650, despesas: 2380 }],
    resultado: 7516.25,
  },
  financeiro_painel: {
    saldo: 12840.5, receitas: 19100, despesas: 6259.5, saldo_mp: 12840.5, saldo_mp_em: ago(0.1), inicio_automatico: '2026-11-01',
    custos: { pendente: 1340, qtd_pendente: 2, itens: [{ id: 'cu1', numero: 1046, cliente: 'Auto Peças Minas', valor: 340, status: 'pendente', pago_em: null }, { id: 'cu2', numero: 1045, cliente: 'Loja Bella Moda', valor: 1000, status: 'pendente', pago_em: null }] },
    imposto: { devido: 1107, notas: 39, pago: 600, a_pagar: 507, sem_nota_qtd: 3, sem_nota_bruto: 840, sem_nota_imposto: 50.4, por_mes: [{ mes: '2026-12', notas: 39, imposto: 1107 }], pagamentos: [{ id: 'ip1', valor: 600, data: hojeISO, observacao: 'DAS novembro', movimentou: true }] },
  },
}
const LANCAMENTOS = [
  { origem: 'pedido', id: 'l1', tipo: 'receita', categoria: 'Pedido #1046', descricao: 'Kit Lançamento', valor: 749, data: hojeISO, pago: true },
  { origem: 'manual', id: 'l2', tipo: 'despesa', categoria: 'Anúncios', descricao: 'Meta Ads dezembro', valor: 1500, data: hojeISO, pago: true },
  { origem: 'taxa', id: 'l3', tipo: 'despesa', categoria: 'Taxa do Mercado Pago', descricao: 'Pedido #1044', valor: 2.09, data: hojeISO, pago: true },
]
const COBRANCAS = [
  { id: 'pg1', order_id: 'o4', eh_link: false, link_ativo: false, mp_preference_id: null, mp_payment_id: '991', link: null, valor: 139, status: 'aprovado', status_detalhe: null, metodo: 'pix', modo: 'producao', divergencia: null, expira_em: null, aprovado_em: ago(20), criado_em: ago(21), order: { id: 'o4', number: 1044, title: 'Banner 80x120', teste: false, contact: { name: 'Studio Fit BH', wa_id: '5531991110004' } } },
  { id: 'pg2', order_id: 'o3', eh_link: true, link_ativo: true, mp_preference_id: 'pref', mp_payment_id: null, link: 'https://mpago.la/abc', valor: 119, status: 'pendente', status_detalhe: null, metodo: null, modo: 'producao', divergencia: null, expira_em: ago(-20), aprovado_em: null, criado_em: ago(28), order: { id: 'o3', number: 1043, title: '500 cartões de visita', teste: false, contact: { name: 'Júlia Confeitaria', wa_id: '5531991110003' } } },
]
async function mockFinanceiro(ctx) {
  await ctx.route('**/rest/v1/rpc/financeiro_*', (r) => {
    const nome = new URL(r.request().url()).pathname.split('/').pop()
    return r.fulfill({ status: 200, json: FIN[nome] ?? null })
  })
  await ctx.route('**/rest/v1/financeiro_lancamentos**', (r) => r.fulfill({ status: 200, json: LANCAMENTOS }))
  await ctx.route('**/rest/v1/pagamentos?**', (r) => r.fulfill({ status: 200, json: COBRANCAS }))
}

async function conferir(page, tela, tamanho, tema) {
  const r = await page.evaluate(() => {
    const vw = document.documentElement.clientWidth
    const overflow = [document.documentElement, document.body, ...document.querySelectorAll('[role="dialog"], main')]
      .filter((e) => e.scrollWidth > e.clientWidth + 1 && getComputedStyle(e).overflowX !== 'auto' && getComputedStyle(e).overflowX !== 'scroll')
      .map((e) => `${e.tagName.toLowerCase()} ${e.scrollWidth}>${e.clientWidth}`)
    // elementos clicáveis visíveis que saem da tela pela direita (cortados)
    const cortados = [...document.querySelectorAll('button, a[href], [role="tab"], select, input')]
      .filter((e) => {
        const b = e.getBoundingClientRect()
        if (!b.width || !b.height) return false
        let p = e.parentElement
        while (p) { const ox = getComputedStyle(p).overflowX; if (ox === 'auto' || ox === 'scroll' || ox === 'hidden') return false; p = p.parentElement }
        return b.right > vw + 1 || b.left < -1
      })
      .map((e) => (e.getAttribute('aria-label') || e.textContent || e.tagName).trim().slice(0, 30))
    const pequenos = [...document.querySelectorAll('button, a[href], [role="tab"], [role="radio"]')]
      .filter((e) => { const b = e.getBoundingClientRect(); return b.width > 0 && b.height > 0 && (b.height < 40 || b.width < 40) && getComputedStyle(e).visibility !== 'hidden' })
      .map((e) => (e.getAttribute('aria-label') || e.textContent || '').trim().slice(0, 24))
    return { overflow, cortados, pequenos }
  })
  const tag = `${tela} ${tamanho} ${tema}`
  if (r.overflow.length) problemas.push(`OVERFLOW ${tag}: ${r.overflow.join(' | ')}`)
  if (r.cortados.length) problemas.push(`CORTADO ${tag}: ${r.cortados.join(' | ')}`)
  if (tamanho !== 'desktop' && r.pequenos.length) console.log(`  alvos < 40 px em ${tag}: ${r.pequenos.length} (${r.pequenos.slice(0, 6).join(' · ')})`)
}

;(async () => {
  const browser = await chromium.launch()
  for (const tema of ['claro', 'escuro']) {
    for (const [tamanho, viewport] of Object.entries(SIZES)) {
      const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, hasTouch: tamanho !== 'desktop' })
      await mock(ctx)
      await mockFinanceiro(ctx)
      await login(ctx)
      await ctx.addInitScript((t) => localStorage.setItem('sgbh.tema', t), tema)
      const page = await ctx.newPage()
      page.on('pageerror', (e) => console.log('pageerror:', tamanho, tema, e.message))
      for (const [tela, rota, pronto] of TELAS) {
        if (!want(tela)) continue
        await page.goto(`${BASE}${rota}`)
        await page.locator(pronto).locator('visible=true').first().waitFor({ timeout: 8000 }).catch(() => console.log('  (sem marcador)', tela, tamanho, tema))
        if (tela === 'painel') await page.getByRole('switch', { name: 'Modo demonstração' }).click({ timeout: 4000 }).catch(() => {})
        await page.waitForTimeout(tela === 'painel' ? 1800 : 600)
        await conferir(page, tela, tamanho, tema)
        if (tamanho !== 'celular360') await page.screenshot({ path: path.join(OUT, `${tela}-${tamanho}-${tema}.png`) })
      }
      if (want('cobrancas')) {
        await page.goto(`${BASE}/financeiro?aba=pagamentos`)
        await page.getByRole('tab', { name: 'Cobranças' }).click()
        await page.locator('text=Copiar link').locator('visible=true').first().waitFor({ timeout: 8000 }).catch(() => console.log('  (sem marcador) cobrancas', tamanho, tema))
        await page.waitForTimeout(400)
        await conferir(page, 'cobrancas', tamanho, tema)
        if (tamanho !== 'celular360') await page.screenshot({ path: path.join(OUT, `cobrancas-${tamanho}-${tema}.png`) })
      }
      if (want('mais') && tamanho === 'celular') {
        await page.goto(`${BASE}/kanban`)
        await page.getByRole('button', { name: 'Mais', exact: true }).click()
        await page.waitForTimeout(400)
        await page.screenshot({ path: path.join(OUT, `menu-mais-${tamanho}-${tema}.png`) })
        await page.keyboard.press('Escape')
      }
      if (want('modal') && tamanho !== 'celular360') {
        await page.goto(`${BASE}/kanban`)
        await page.locator('text=Marcos Barbearia').locator('visible=true').first().waitFor()
        await page.getByRole('button', { name: /Novo pedido/ }).locator('visible=true').first().click().catch(() => {})
        await page.waitForTimeout(500)
        await conferir(page, 'modal-novo-pedido', tamanho, tema)
        await page.screenshot({ path: path.join(OUT, `modal-novo-pedido-${tamanho}-${tema}.png`) })
      }
      await ctx.close()
    }
  }
  await browser.close()
  if (problemas.length) { console.log('\nPROBLEMAS:\n' + problemas.join('\n')); process.exitCode = 1 }
  else console.log('\nok: nenhuma rolagem horizontal nem botão cortado em 390 e 360 px, nos dois temas')
})()
