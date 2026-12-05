// Orçamento comparativo (05/12/2026): aba Orçamentos do pedido com um comparativo (2 opções x 3 tiragens) e o editor,
// temas claro e escuro, desktop (1440) e celular (390), com o Supabase simulado. Confere alvos de toque >= 44 px no celular.
// Uso: VITE_SUPABASE_URL=http://localhost:54321 VITE_SUPABASE_ANON_KEY=x npx vite --port 5199 &  node scripts/screenshots-comparativo.cjs
const { chromium } = require('playwright')
const path = require('node:path')
const fs = require('node:fs')
const { mock, login, BASE } = require('./screenshots.cjs')

const OUT = path.join(__dirname, '..', 'docs', 'telas', 'comparativo')
fs.mkdirSync(OUT, { recursive: true })
const SIZES = { desktop: { width: 1440, height: 900 }, celular: { width: 390, height: 844 } }
const problemas = []
const ago = (h) => new Date(Date.now() - h * 3600_000).toISOString()

const base = { order_id: null, contact_id: 'c1', conversation_id: 'cv1041', origem_id: null, arte_modo: 'nenhuma', arte_valor: 0, frete_modo: 'retirada', desconto_valor: 0,
  regra_preco: 'planilha', confianca_preco: 'alta', pdf_path: null, pdf_gerado_em: null, link_pagamento: null, teste: false, motivo_perda: null, motivo_perda_em: null, motivo_perda_obs: null }
const orcamentos = [
  { ...base, id: 'cmp1', numero: 741, status: 'rascunho', modo: 'comparativo', subtotal: 0, total: 0, validade_ate: ago(-120), data_prevista: null, margem_liquida_pct: null, lucro_liquido: null, pdf_enviado_em: ago(0.3), criado_em: ago(0.5), comparativo_enviado_em: ago(0.3) },
  { ...base, id: 'orc1', numero: 732, order_id: 'o1', status: 'enviado', modo: 'padrao', subtotal: 459, total: 459, validade_ate: ago(-48), data_prevista: new Date(Date.now() + 5 * 864e5).toISOString().slice(0, 10), margem_liquida_pct: 31.2, lucro_liquido: 143.2, pdf_enviado_em: ago(0.8), criado_em: ago(0.9), comparativo_enviado_em: null },
]
const tir = (g, titulo, rec, ordem, sku, un, total, prazo) => ({ id: `${sku}`, orcamento_id: 'cmp1', grupo_opcao: g, titulo_opcao: titulo, ordem, recomendada: rec, sku, descricao: titulo === 'Talão numerado' ? 'TALÃO NUMERADO 1 VIA' : 'FOLHA AVULSA A5 75g',
  especificacao: titulo === 'Talão numerado' ? '50 folhas · 15 x 7 cm · numerado' : 'A5 · 75 g · 4X0', quantidade: 1, unidades: un, valor_unitario: total / un, preco_total: total, lucro_liquido: total * 0.32, lucro_bruto: total * 0.45, piso: total * 0.9, prazo_dias: prazo, data_pronto: null, escolhido_em: null })
const cenarios = [
  tir(1, 'Talão numerado', true, 1, 'TAL100', 100, 149.9, 5), tir(1, 'Talão numerado', true, 2, 'TAL250', 250, 229.9, 5), tir(1, 'Talão numerado', true, 3, 'TAL500', 500, 339.9, 6),
  tir(2, 'Folha avulsa', false, 1, 'FOL100', 100, 119.9, 1), tir(2, 'Folha avulsa', false, 2, 'FOL250', 250, 189.9, 1), tir(2, 'Folha avulsa', false, 3, 'FOL500', 500, 279.9, 2),
]

;(async () => {
  const browser = await chromium.launch()
  for (const tema of ['claro', 'escuro']) {
    for (const [tamanho, viewport] of Object.entries(SIZES)) {
      const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, hasTouch: tamanho !== 'desktop' })
      await mock(ctx)
      await login(ctx)
      await ctx.addInitScript((t) => localStorage.setItem('sgbh.tema', t), tema)
      // rotas do comparativo registradas depois do mock (a última rota registrada vale primeiro)
      await ctx.route('**/rest/v1/orcamentos**', (r) => r.fulfill({ status: 200, json: orcamentos }))
      await ctx.route('**/rest/v1/orcamento_cenarios**', (r) => r.fulfill({ status: 200, json: cenarios }))
      await ctx.route('**/rest/v1/rpc/orcamento_cenario_previa**', (r) => {
        const b = r.request().postDataJSON() ?? {}
        return r.fulfill({ status: 200, json: { ok: true, sku: b.p_sku, descricao: 'TALÃO NUMERADO 1 VIA', especificacao: '50 folhas · 15 x 7 cm', unidades: 100 * (b.p_quantidade ?? 1), preco_total: 149.9, lucro_bruto: 71.2, prazo_dias: 5 } })
      })
      const page = await ctx.newPage()
      page.on('pageerror', (e) => problemas.push(`pageerror ${tamanho} ${tema}: ${e.message}`))
      const tag = `${tamanho}-${tema}`
      await page.goto(`${BASE}/kanban?pedido=o1`)
      await page.getByRole('tab', { name: /Orçamentos/ }).first().click({ timeout: 10000 })
      const escolher = page.getByRole('button', { name: 'Escolher esta opção' }).first()
      await escolher.waitFor({ timeout: 8000 })
      const gaveta = page.getByRole('dialog').last()
      for (const t of ['Comparativo', 'R$ 119,90 a R$ 339,90', 'Opção 1 · Talão numerado', 'Recomendada', 'Valores por cenário']) {
        if (!(await gaveta.getByText(t, { exact: false }).first().isVisible().catch(() => false))) problemas.push(`falta "${t}" ${tag}`)
      }
      if (await gaveta.getByText('R$ 0,00').first().isVisible().catch(() => false)) problemas.push(`comparativo mostrou R$ 0,00 ${tag}`)
      if (tamanho === 'celular') {
        const caixa = await escolher.boundingBox()
        if (caixa && caixa.height < 44) problemas.push(`"Escolher esta opção" < 44 px (${caixa.height}) ${tema}`)
      }
      await page.getByText('Opção 1 · Talão numerado').first().scrollIntoViewIfNeeded()
      await page.screenshot({ path: path.join(OUT, `aba-${tag}.png`) })
      await escolher.click()
      await page.getByRole('button', { name: /^Confirmar R\$/ }).first().waitFor({ timeout: 3000 })
      await page.screenshot({ path: path.join(OUT, `confirmar-${tag}.png`) })
      await page.getByRole('button', { name: 'Cancelar' }).first().click()
      await page.getByRole('button', { name: /Novo comparativo/ }).first().click()
      await page.getByText('Novo orçamento comparativo').first().waitFor({ timeout: 5000 })
      await page.screenshot({ path: path.join(OUT, `editor-${tag}.png`) })
      await ctx.close()
    }
  }
  await browser.close()
  if (problemas.length) { console.error('PROBLEMAS:\n- ' + problemas.join('\n- ')); process.exit(1) }
  console.log(`OK: capturas em ${path.relative(process.cwd(), OUT)}`)
})()
