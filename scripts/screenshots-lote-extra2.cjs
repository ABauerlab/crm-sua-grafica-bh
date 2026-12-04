// Lote Extra 2: capturas com o Supabase simulado (nenhum dado real), desktop (1440) e celular (390), claro e escuro.
//  - selo FRETE PAGO no card do Kanban, topo do pedido com "Dados para Envio" e botão de copiar, aba Pronto p/ Envio em /pedidos
//  - pedido manual rápido (modal) e aba Itens com Vincular SKU + margem ao vivo
//  - várias artes no mesmo pedido (CRM)
// Uso: VITE_SUPABASE_URL=http://localhost:54321 VITE_SUPABASE_ANON_KEY=x npx vite --port 5199 &  node scripts/screenshots-lote-extra2.cjs
const { chromium } = require('playwright')
const path = require('node:path')
const fs = require('node:fs')
const { mock, login, BASE, orders: baseOrders, fins: baseFins } = require('./screenshots.cjs')

const OUT = path.join(__dirname, '..', 'docs', 'telas', 'lote-extra2')
fs.mkdirSync(OUT, { recursive: true })
const ago = (h) => new Date(Date.now() - h * 3600_000).toISOString()
const problemas = []

const contato = { id: 'c8', name: 'Ateliê Flor de Lis', wa_id: '5511987650008' }
const contato9 = { id: 'c9', name: 'Bruno Eventos', wa_id: '5531991110009' }
const comum = {
  notes: null, origin_ad_id: null, origin_label: null, origin_url: null, discount_pct: 0, tax_pct: 6, payment_fee_pct: 1.5, payment_link: null, payment_external_id: null,
  art_mode: 'cliente', art_approved_at: null, art_checklist: {}, due_date: null, delivered_at: null, updated_at: ago(1), urgente: false, teste: false, nf_faltantes: [],
}
const pedidoFrete = {
  ...comum, id: 'o8', number: 1048, contact_id: 'c8', conversation_id: 'cv1048', title: 'Cartão de visita 4x4 + frete', stage: 'pronto_envio', stage_entered_at: ago(2),
  price_override_reason: null, payment_status: 'aprovado', payment_method: 'pix', payment_confirmed_at: ago(40), payment_manual: false, paid_at: ago(40), art_status: 'aprovada',
  supplier_order_no: 'F-56012', delivery_method: 'correios', delivery_service: 'SEDEX', delivery_origem: 'item', delivery_fee: 35.9,
  delivery_address: 'Rua das Acácias, 215, casa 2 - Vila Mariana - São Paulo/SP - CEP 04101-300', delivery_tracking: null, created_at: ago(60),
  contact: contato, conversation: { id: 'cv1048', ai_handled: false, unread_count: 0, last_inbound_at: ago(3), ad_window_until: null },
  items: [{ description: 'Cartão de visita couchê 300g 4x4 1.000 un', qty: 1, code: 'CV4X41000C' }, { description: 'Frete Correios SEDEX · prazo de 3 dias úteis', qty: 1, code: null }],
}
const pedidoRapido = {
  ...comum, id: 'o9', number: 1049, contact_id: 'c9', conversation_id: 'cv1049', title: 'Cartão de visita do Bruno', stage: 'novo', stage_entered_at: ago(0.3),
  price_override_reason: 'Pedido manual rápido: valor combinado com o cliente', payment_status: 'pendente', payment_method: 'pix', payment_confirmed_at: null, payment_manual: false, paid_at: null,
  art_status: 'aguardando', supplier_order_no: null, delivery_method: 'retirada', delivery_service: null, delivery_origem: 'padrao', delivery_fee: null, delivery_address: null, delivery_tracking: null,
  created_at: ago(0.3), contact: contato9, conversation: { id: 'cv1049', ai_handled: false, unread_count: 0, last_inbound_at: ago(0.5), ad_window_until: null },
  items: [{ description: 'Cartão de visita do Bruno', qty: 1, code: null }],
}
const pedidoArtes = {
  ...comum, id: 'o10', number: 1050, contact_id: 'c9', conversation_id: 'cv1049', title: 'Kit Evento', stage: 'aguardando_pagamento', stage_entered_at: ago(5),
  price_override_reason: null, payment_status: 'pendente', payment_method: 'pix', payment_confirmed_at: null, payment_manual: false, paid_at: null, art_status: 'enviada',
  supplier_order_no: null, delivery_method: 'motoboy', delivery_service: 'Motoboy', delivery_origem: 'checkout', delivery_fee: null,
  delivery_address: 'Av. Afonso Pena, 1500, sala 3 - Centro - Belo Horizonte/MG - CEP 30130-005', delivery_tracking: null, created_at: ago(8),
  contact: contato9, conversation: { id: 'cv1049', ai_handled: true, unread_count: 1, last_inbound_at: ago(1), ad_window_until: null },
  items: [{ description: 'Cartão de visita 4x4 1.000 un', qty: 1, code: 'CV4X41000C' }, { description: 'Panfleto A5 1.000 un', qty: 1, code: 'PF-A5-1000' }],
}
const extras = [pedidoFrete, pedidoRapido, pedidoArtes]
const finsExtra = [
  { order_id: 'o8', gross: 183.89, total: 183.89, cost: 86.9, tax: 11.03, fee: 2.76, net_profit: 83.2, margin_pct: 45.2 },
  { order_id: 'o9', gross: 180, total: 180, cost: 60, tax: 10.8, fee: 2.7, net_profit: 106.5, margin_pct: 59.2 },
  { order_id: 'o10', gross: 366, total: 366, cost: 143, tax: 21.96, fee: 5.49, net_profit: 195.55, margin_pct: 53.4 },
]
const itensRapido = [{ id: 'i9', order_id: 'o9', code: null, fora_catalogo: true, description: 'Cartão de visita do Bruno', qty: 1, unit_cost: 60, unit_price: 180, lead_days: null, created_at: ago(0.3) }]
const artes = [
  { id: 'a1', order_id: 'o10', version: 1, created_at: ago(6), approved_at: ago(4), grupo: 1, rotulo: 'Cartão de visita', ordem: 1, removida_em: null },
  { id: 'a2', order_id: 'o10', version: 2, created_at: ago(3), approved_at: null, grupo: 2, rotulo: 'Panfleto A5', ordem: 2, removida_em: null },
  { id: 'a3', order_id: 'o10', version: 3, created_at: ago(1), approved_at: null, grupo: 2, rotulo: 'Panfleto A5', ordem: 2, removida_em: null },
]
const simSku = { ok: true, simulacao: true, sku: 'CV4X41000C', produto: 'Cartão de visita couchê 300g 4x4 (1000 un)', custo: 58.4, preco_sugerido: 147.99, preco_aplicado: 180, usa_sugerido: false, prazo_dias_uteis: 4, lucro_liquido: 108.0, margem_pct: 60, pago: false, prejuizo: false }

async function mockExtra(ctx) {
  await ctx.route('**/rest/v1/**', async (r) => {
    const url = new URL(r.request().url())
    const t = url.pathname.split('/').pop()
    const single = (r.request().headers()['accept'] ?? '').includes('pgrst.object')
    const responder = (json) => r.fulfill({ status: 200, headers: { 'content-range': `0-0/${Array.isArray(json) ? json.length : 1}` }, json: single && Array.isArray(json) ? json[0] ?? null : json })
    if (t === 'kanban_pedidos') {
      const base = baseOrders.map((o) => ({ ...o, fin: baseFins.find((f) => f.order_id === o.id) }))
      const q = JSON.parse(r.request().postData() || '{}')
      const novos = extras.map((o) => ({ ...o, fin: finsExtra.find((f) => f.order_id === o.id), orcamento_status: null })).filter((o) => !q.p_etapas || q.p_etapas.includes(o.stage))
      return r.fulfill({ status: 200, json: [...novos, ...base.filter((o) => !q.p_etapas || q.p_etapas.includes(o.stage))] })
    }
    if (t === 'kanban_resumo') {
      const base = baseOrders.map((o) => { const f = baseFins.find((x) => x.order_id === o.id); return { stage: o.stage, ecommerce: false, qtd: 1, total: f.total, pagos_qtd: o.paid_at ? 1 : 0, pagos_total: o.paid_at ? f.total : 0, pagos_lucro: o.paid_at ? f.net_profit : 0 } })
      return r.fulfill({ status: 200, json: [...base, ...extras.map((o) => ({ stage: o.stage, ecommerce: false, qtd: 1, total: finsExtra.find((f) => f.order_id === o.id).total, pagos_qtd: o.paid_at ? 1 : 0, pagos_total: 0, pagos_lucro: 0 }))] })
    }
    if (t === 'orders' && !single) {
      return r.fulfill({ status: 200, json: [...extras, ...baseOrders] })
    }
    if (t === 'orders' && single) return responder({ checkout_token: 'b'.repeat(32) })
    if (t === 'order_financials') return r.fulfill({ status: 200, json: [...finsExtra, ...baseFins] })
    if (t === 'order_items' && (url.searchParams.get('order_id') ?? '') === 'eq.o9') return responder(itensRapido)
    if (t === 'order_art_previews') return responder(artes.filter((a) => (url.searchParams.get('order_id') ?? '') === `eq.${a.order_id}`).sort((a, b) => b.version - a.version))
    if (t === 'pedido_item_vincular_sku') return responder(simSku)
    if (t === 'definir_preco_item_pedido') return responder({ ok: true, faixa: 'ok', lucro_liquido: 118.6, piso: 150, piso_duro: 72, total_linha: 199.9, requer_confirmacao: false })
    return r.fallback()
  })
}

async function conferir(page, tag) {
  const r = await page.evaluate(() => {
    const vw = document.documentElement.clientWidth
    return [document.documentElement, document.body, ...document.querySelectorAll('[role="dialog"], main')]
      .filter((e) => e.scrollWidth > e.clientWidth + 1 && !['auto', 'scroll'].includes(getComputedStyle(e).overflowX))
      .map((e) => `${e.tagName.toLowerCase()} ${e.scrollWidth}>${e.clientWidth} (vw ${vw})`)
      // blocos do Lote Extra 2 cortados à direita (dentro de contêiner com rolagem não aparecem como overflow da página)
      .concat([...document.querySelectorAll('[aria-label="Dados para Envio"], [data-pedido-rapido], [data-vincular-sku], [data-arte-grupo], [data-entrega]')]
        .filter((e) => { const b = e.getBoundingClientRect(); return b.width > 0 && b.right > vw + 1 && !e.closest('article') }) // cards do Kanban rolam na horizontal de propósito
        .map((e) => `${e.getAttribute('aria-label') ?? e.getAttributeNames().find((n) => n.startsWith('data-'))} sai da tela (${Math.round(e.getBoundingClientRect().right)} > ${vw})`))
  })
  if (r.length) problemas.push(`OVERFLOW ${tag}: ${r.join(' | ')}`)
}

;(async () => {
  const browser = await chromium.launch()
  const SIZES = { desktop: { width: 1440, height: 900 }, celular: { width: 390, height: 844 } }
  for (const tema of ['claro', 'escuro']) {
    for (const [tamanho, viewport] of Object.entries(SIZES)) {
      const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, hasTouch: tamanho !== 'desktop' })
      await mock(ctx)
      await mockExtra(ctx)
      await login(ctx)
      await ctx.addInitScript((t) => { localStorage.setItem('sgbh.tema', t) }, tema)
      await ctx.grantPermissions(['clipboard-read', 'clipboard-write'])
      const page = await ctx.newPage()
      page.on('pageerror', (e) => console.log('pageerror:', tamanho, tema, e.message))
      const foto = async (nome) => { await conferir(page, `${nome} ${tamanho} ${tema}`); await page.screenshot({ path: path.join(OUT, `${nome}-${tamanho}-${tema}.png`) }) }

      // 1. Kanban com o selo FRETE PAGO e a coluna Pronto p/ Envio
      await page.goto(`${BASE}/kanban`)
      if (tamanho === 'celular') await page.getByLabel('Etapa', { exact: true }).selectOption('pronto_envio', { timeout: 8000 }).catch(() => console.log('  (sem seletor) etapa', tamanho, tema))
      await page.locator('text=Ateliê Flor de Lis').locator('visible=true').first().waitFor({ timeout: 8000 }).catch(() => console.log('  (sem card) kanban', tamanho, tema))
      const card = page.locator('article', { hasText: 'Ateliê Flor de Lis' }).first()
      await card.scrollIntoViewIfNeeded().catch(() => {})
      await page.waitForTimeout(500)
      await foto('kanban-frete-pago')
      await card.screenshot({ path: path.join(OUT, `card-frete-pago-${tamanho}-${tema}.png`) }).catch(() => {})

      // 2. Pedido aberto: selo grande + Dados para Envio com Copiar endereço completo
      await page.goto(`${BASE}/kanban?pedido=o8`)
      await page.locator('text=Dados para Envio').locator('visible=true').first().waitFor({ timeout: 8000 }).catch(() => console.log('  (sem bloco) envio', tamanho, tema))
      await page.waitForTimeout(400)
      await foto('pedido-dados-envio')

      // 3. /pedidos > Pronto p/ Envio
      await page.goto(`${BASE}/pedidos`)
      await page.locator('nav[aria-label="Visões dos pedidos"] button', { hasText: 'Pronto p/ Envio' }).dispatchEvent('click', {}, { timeout: 8000 }).catch(() => console.log('  (sem aba) envio', tamanho, tema))
      await page.waitForTimeout(500)
      if (tamanho === 'celular') await page.locator('[aria-label="Pedidos prontos para envio"]').evaluate((e) => e.scrollIntoView({ block: 'start' })).catch(() => console.log('  (sem lista) envio', tamanho, tema))
      await foto('pedidos-pronto-envio')

      // 4. Novo pedido > Pedido rápido (sem SKU) com valor e custo
      await page.goto(`${BASE}/kanban`)
      await page.locator('text=Marcos Barbearia').locator('visible=true').first().waitFor({ timeout: 8000 }).catch(() => {})
      await page.getByRole('button', { name: /Novo pedido/ }).locator('visible=true').first().click().catch(() => console.log('  (sem botão) novo pedido', tamanho, tema))
      await page.getByRole('switch', { name: 'Pedido rápido sem SKU' }).click({ timeout: 5000 }).catch(() => console.log('  (sem switch) rápido', tamanho, tema))
      await page.getByLabel('O que é o pedido').fill('1.000 cartões 4x4 com verniz').catch(() => {})
      await page.getByLabel('Valor combinado').fill('180').catch(() => {})
      await page.getByLabel('Custo', { exact: true }).fill('60').catch(() => {})
      await page.waitForTimeout(300)
      await foto('pedido-rapido-modal')
      await page.keyboard.press('Escape')

      // 5. Aba Itens do pedido rápido: Vincular SKU (simulação) + margem ao vivo ao editar a venda
      await page.goto(`${BASE}/kanban?pedido=o9`)
      await page.getByRole('tab', { name: 'Itens' }).click({ timeout: 8000 }).catch(() => console.log('  (sem aba) itens', tamanho, tema))
      await page.getByRole('button', { name: 'Vincular SKU' }).first().click({ timeout: 5000 }).catch(() => console.log('  (sem botão) vincular', tamanho, tema))
      await page.getByLabel('SKU', { exact: true }).fill('CV4X41000C').catch(() => {})
      await page.getByRole('button', { name: /Puxar/ }).click().catch(() => {})
      await page.locator('[data-vincular-sku] >> text=Preço sugerido').first().waitFor({ timeout: 5000 }).catch(() => console.log('  (sem simulação) vincular', tamanho, tema))
      const preco = page.locator('label', { hasText: 'Preço unitário' }).locator('input').first()
      await preco.fill('199,90').catch(() => {})
      await page.waitForTimeout(500)
      await page.locator('[data-vincular-sku]').first().scrollIntoViewIfNeeded().catch(() => {})
      await foto('pedido-rapido-vincular-sku')

      // 6. Várias artes no mesmo pedido (CRM)
      await page.goto(`${BASE}/kanban?pedido=o10`)
      await page.getByRole('tab', { name: /Arte/ }).first().click({ timeout: 8000 }).catch(() => console.log('  (sem aba) arte', tamanho, tema))
      await page.locator('[data-arte-grupo]').first().waitFor({ timeout: 5000 }).catch(() => console.log('  (sem lista) artes', tamanho, tema))
      await page.getByRole('button', { name: /Adicionar outra arte/ }).click().catch(() => {})
      await page.getByLabel('Nome da nova arte').fill('Adesivo redondo').catch(() => {})
      await page.locator('[data-arte-grupo]').first().scrollIntoViewIfNeeded().catch(() => {})
      await page.waitForTimeout(300)
      await foto('pedido-varias-artes')

      await ctx.close()
    }
  }
  await browser.close()
  if (problemas.length) { console.log('\nPROBLEMAS:\n' + problemas.join('\n')); process.exitCode = 1 }
  else console.log('\nok: capturas do Lote Extra 2 sem rolagem horizontal (desktop e 390 px, claro e escuro)')
})()
