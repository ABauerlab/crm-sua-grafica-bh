// Catálogo em PDF (05/12/2026): botão "Catálogo" na barra de ações da conversa, temas claro e escuro,
// desktop (1440) e celular (390), com o Supabase simulado. Mostra o botão, a confirmação e o estado com a janela fechada.
// Uso: VITE_SUPABASE_URL=http://localhost:54321 VITE_SUPABASE_ANON_KEY=x npx vite --port 5199 &  node scripts/screenshots-catalogo.cjs
const { chromium } = require('playwright')
const path = require('node:path')
const fs = require('node:fs')
const { mock, login, BASE } = require('./screenshots.cjs')

const OUT = path.join(__dirname, '..', 'docs', 'telas', 'catalogo')
fs.mkdirSync(OUT, { recursive: true })
const SIZES = { desktop: { width: 1440, height: 900 }, celular: { width: 390, height: 844 } }
const problemas = []

;(async () => {
  const browser = await chromium.launch()
  for (const tema of ['claro', 'escuro']) {
    for (const [tamanho, viewport] of Object.entries(SIZES)) {
      for (const janela of ['aberta', 'fechada']) {
        const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, hasTouch: tamanho !== 'desktop' })
        await mock(ctx)
        await login(ctx)
        await ctx.addInitScript((t) => localStorage.setItem('sgbh.tema', t), tema)
        // com o relógio adiantado, a sessão simulada precisa durar mais que a janela
        await ctx.addInitScript(() => {
          const k = 'sb-localhost-auth-token'
          const s = JSON.parse(localStorage.getItem(k) || '{}')
          s.expires_at = Math.floor(Date.now() / 1000) + 30 * 86400
          localStorage.setItem(k, JSON.stringify(s))
        })
        let enviado = null
        await ctx.route('**/functions/v1/whatsapp-send**', (r) => {
          enviado = r.request().postDataJSON()
          return r.fulfill({ status: 200, json: { ok: true, wa_message_id: 'wamid.teste' } })
        })
        const page = await ctx.newPage()
        // janela fechada: o relógio da página anda 5 dias (a última mensagem e a janela do anúncio ficam para trás)
        if (janela === 'fechada') await page.clock.install({ time: new Date(Date.now() + 5 * 24 * 3600_000) })
        page.on('pageerror', (e) => problemas.push(`pageerror ${tamanho} ${tema}: ${e.message}`))
        await page.goto(`${BASE}/inbox/cv1041`)
        await page.locator('text=Quero um kit com cartões e adesivos').locator('visible=true').first().waitFor({ timeout: 10000 })
        await page.waitForTimeout(500)
        const nome = tamanho === 'desktop' ? 'Enviar catálogo' : 'Catálogo'
        const botao = page.getByRole('button', { name: new RegExp(`^${nome}`) }).locator('visible=true').first()
        await botao.waitFor({ timeout: 5000 })
        const caixa = await botao.boundingBox()
        if (tamanho === 'celular' && caixa && caixa.height < 44) problemas.push(`alvo < 44 px (${caixa.height}) ${tema}`)
        const tag = `${tamanho}-${tema}`
        if (janela === 'fechada') {
          if ((await botao.getAttribute('aria-disabled')) !== 'true') problemas.push(`botão não desabilitado com janela fechada ${tag}`)
          if ((await botao.getAttribute('title')) !== 'Disponível apenas com janela aberta') problemas.push(`sem aviso de janela ${tag}`)
          await botao.scrollIntoViewIfNeeded()
          await page.screenshot({ path: path.join(OUT, `janela-fechada-${tag}.png`) })
        } else {
          await botao.scrollIntoViewIfNeeded()
          await page.screenshot({ path: path.join(OUT, `botao-${tag}.png`) })
          await botao.click()
          const sim = page.getByRole('button', { name: 'Enviar', exact: true }).locator('visible=true').first()
          await sim.waitFor({ timeout: 3000 })
          await page.screenshot({ path: path.join(OUT, `confirmar-${tag}.png`) })
          await sim.click()
          await page.locator('text=Catálogo enviado.').first().waitFor({ timeout: 5000 }).catch(() => problemas.push(`sem toast de sucesso ${tag}`))
          if (!enviado || enviado.catalogo !== true || enviado.conversation_id !== 'cv1041') problemas.push(`corpo do envio errado ${tag}: ${JSON.stringify(enviado)}`)
        }
        await ctx.close()
      }
    }
  }
  await browser.close()
  if (problemas.length) { console.log('PROBLEMAS:\n' + problemas.join('\n')); process.exitCode = 1 }
  else console.log('ok: botão Catálogo (aberta/fechada), confirmação e envio conferidos em desktop e 390 px, claro e escuro')
})()
