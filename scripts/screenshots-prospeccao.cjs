// Capturas de /prospeccao (3 abas, desktop e 390px, claro e escuro) com o Supabase simulado, mais a checagem de
// alvos de toque >= 44px e de rolagem horizontal. Uso:
//   VITE_SUPABASE_URL=http://localhost:54321 VITE_SUPABASE_ANON_KEY=x npx vite --port 5199 &  node scripts/screenshots-prospeccao.cjs
const { chromium } = require('playwright')
const path = require('node:path')
const { mock, login, BASE } = require('./screenshots.cjs')

const OUT = path.join(__dirname, '..', 'docs', 'telas', 'prospeccao')
require('node:fs').mkdirSync(OUT, { recursive: true })
const dia = (n) => new Date(Date.now() + n * 86400_000).toISOString().slice(0, 10)
const ago = (h) => new Date(Date.now() - h * 3600_000).toISOString()

const fila = [
  { id: 'x1', evento_id: 'e1', nome_empresa: 'Mineira Embalagens', segmento: 'Embalagens', telefone_principal: '(31) 3333-0101', telefone_normalizado: '553133330101', site: 'https://exemplo.com.br', instagram: 'mineiraembalagens', gancho_abertura: 'Oi, tudo bem? Vi que vocês vão expor na Feira de Negócios de BH em 28 dias. Vocês costumam levar material impresso pro estande? Aqui dá pra retirar na Praça Sete ou receber aí na região.', ja_cliente: true, status: 'fila', tentativas: 0, evento_nome: 'Feira de Negócios de BH', evento_cidade: 'Belo Horizonte', regiao_mg: 'bh_rmbh', data_inicio: dia(28), dias_ate_evento: 28, outros_eventos_ligados: 0, bloqueio_disparo: null, bloqueio_texto: null },
  { id: 'x2', evento_id: 'e2', nome_empresa: 'Café Serra Azul', segmento: 'Alimentos', telefone_principal: '(34) 99999-0202', telefone_normalizado: '5534999990202', site: null, instagram: 'cafeserraazul', gancho_abertura: 'Oi! Vi que vocês estarão no Congresso do Café em Uberlândia. Enviamos rápido pelos Correios, se precisarem de cartões, banners ou adesivos pro estande.', ja_cliente: false, status: 'retentar', tentativas: 1, evento_nome: 'Congresso do Café', evento_cidade: 'Uberlândia', regiao_mg: 'interior', data_inicio: dia(41), dias_ate_evento: 41, outros_eventos_ligados: 1, bloqueio_disparo: 'ja_prospectado', bloqueio_texto: 'Este telefone já recebeu a prospecção (ou está sendo enviada agora). Nunca se repete.' },
  { id: 'x3', evento_id: 'e1', nome_empresa: 'Tech Minas Soluções', segmento: 'Tecnologia', telefone_principal: null, telefone_normalizado: null, site: 'https://exemplo.com.br', instagram: null, gancho_abertura: null, ja_cliente: false, status: 'fila', tentativas: 0, evento_nome: 'Feira de Negócios de BH', evento_cidade: 'Belo Horizonte', regiao_mg: 'bh_rmbh', data_inicio: dia(28), dias_ate_evento: 28, outros_eventos_ligados: 0, bloqueio_disparo: null, bloqueio_texto: null },
]
const ev = (o) => ({ local: 'Expominas', data_fim: null, url_oficial: 'https://exemplo.com.br', url_expositores: null, fonte: 'Expominas BH', porte_estimado: 'medio', ultimo_erro: null, qtd_expositores: 0, qtd_fila: 0, ...o })
const eventos = [
  ev({ id: 'e3', nome: 'Expo Construção Sul de Minas', cidade: 'Pouso Alegre', regiao_mg: 'interior', data_inicio: dia(52), status: 'novo', dias_ate_evento: 52, fonte: 'Busca: Pouso Alegre' }),
  ev({ id: 'e4', nome: 'Congresso Mineiro de Logística', cidade: 'Belo Horizonte', regiao_mg: 'bh_rmbh', data_inicio: dia(33), status: 'novo', dias_ate_evento: 33, local: 'Minascentro' }),
  ev({ id: 'e1', nome: 'Feira de Negócios de BH', cidade: 'Belo Horizonte', regiao_mg: 'bh_rmbh', data_inicio: dia(28), status: 'pronto', dias_ate_evento: 28, qtd_expositores: 24, qtd_fila: 19 }),
  ev({ id: 'e2', nome: 'Congresso do Café', cidade: 'Uberlândia', regiao_mg: 'interior', data_inicio: dia(41), status: 'aprovado', dias_ate_evento: 41, ultimo_erro: 'Lista de expositores não encontrada automaticamente; use Adicionar expositores manualmente.' }),
]
const funil = { eventos_novos: 2, eventos_aprovados: 2, expositores_fila: 19, ligacoes_semana: 14, whatsapp_abertos: 3, taxa_conversao_whatsapp: 21.4, pedidos_pagos_prospeccao: 1, disparos_total: 9, disparos_hoje: 4, limite_diario: 20, respostas_disparo: 3 }
const ligacoes = [
  { id: 'l1', resultado: 'pediu_whatsapp', observacao: 'Quer cartões e banner pro estande', ligado_em: ago(2), prospeccao_expositores: { nome_empresa: 'Mineira Embalagens', prospeccao_eventos: { nome: 'Feira de Negócios de BH' } } },
  { id: 'l2', resultado: 'nao_atendeu', observacao: null, ligado_em: ago(5), prospeccao_expositores: { nome_empresa: 'Café Serra Azul', prospeccao_eventos: { nome: 'Congresso do Café' } } },
  { id: 'l3', resultado: 'sem_interesse', observacao: 'Já tem fornecedor', ligado_em: ago(26), prospeccao_expositores: { nome_empresa: 'Tech Minas Soluções', prospeccao_eventos: { nome: 'Feira de Negócios de BH' } } },
]

;(async () => {
  const browser = await chromium.launch()
  let falhas = 0
  for (const [dev, viewport] of Object.entries({ desktop: { width: 1440, height: 900 }, celular: { width: 390, height: 844 } })) {
    for (const tema of ['claro', 'escuro']) {
      const ctx = await browser.newContext({ viewport, deviceScaleFactor: 1, colorScheme: tema === 'escuro' ? 'dark' : 'light' })
      await ctx.addInitScript((t) => localStorage.setItem('sgbh.tema', t), tema === 'escuro' ? 'escuro' : 'claro')
      await mock(ctx)
      // sobrepõe só as chamadas da prospecção (rota registrada depois tem prioridade)
      await ctx.route('**/rest/v1/**', async (r) => {
        const t = new URL(r.request().url()).pathname.split('/').pop()
        if (t === 'prospeccao_fila_listar') return r.fulfill({ json: fila })
        if (t === 'prospeccao_eventos_listar') return r.fulfill({ json: eventos })
        if (t === 'prospeccao_resumo_funil') return r.fulfill({ json: funil })
        if (t === 'templates_cache') return r.fulfill({ json: (r.request().headers()['accept'] ?? '').includes('pgrst.object') ? { status: process.env.TPL_STATUS || 'APPROVED' } : [{ status: process.env.TPL_STATUS || 'APPROVED' }] })
        if (t === 'prospeccao_ligacoes') return r.fulfill({ json: ligacoes })
        return r.fallback()
      })
      await login(ctx)
      const page = await ctx.newPage()
      page.on('pageerror', (e) => console.log('pageerror:', e.message))
      await page.goto(`${BASE}/prospeccao`)
      await page.getByRole('tab', { name: 'Fila de ligações' }).waitFor()
      for (const [aba, nome, pronto] of [['fila', 'Fila de ligações', 'Mineira Embalagens'], ['eventos', /^Eventos/, 'Expo Construção Sul de Minas'], ['resultado', 'Resultado', 'Taxa']]) {
        await page.getByRole('tab', { name: nome }).click()
        await page.locator(`text=${pronto}`).locator('visible=true').first().waitFor({ timeout: 8000 }).catch(() => console.log('não achou', pronto, aba))
        await page.waitForTimeout(400)
        const r = await page.evaluate(() => {
          const over = document.documentElement.scrollWidth > document.documentElement.clientWidth + 1
          const pequenos = [...document.querySelectorAll('main button, main a[href], main [role="tab"], main select, main input')]
            .filter((e) => { const b = e.getBoundingClientRect(); return b.width > 0 && b.height > 0 && b.height < 43.5 && getComputedStyle(e).visibility !== 'hidden' && !e.closest('[aria-hidden="true"]') })
            .map((e) => `${e.tagName}:${(e.textContent || e.getAttribute('aria-label') || e.placeholder || '').trim().slice(0, 24)} h=${Math.round(e.getBoundingClientRect().height)}`)
          const fontes = [...document.querySelectorAll('main input, main select, main textarea')].filter((e) => parseFloat(getComputedStyle(e).fontSize) < 16 && e.getBoundingClientRect().width > 0).length
          return { over, pequenos, fontes }
        })
        // 44px e 16px valem no celular; no desktop só a rolagem horizontal reprova
        const ok = !r.over && (dev === 'desktop' || (r.pequenos.length === 0 && r.fontes === 0))
        if (!ok) falhas++
        console.log(`${ok ? 'ok ' : 'ATENÇÃO'} ${dev}-${tema}-${aba}`, ok ? '' : JSON.stringify(r))
        await page.screenshot({ path: path.join(OUT, `${aba}-${dev}-${tema}.png`) })
      }
      await ctx.close()
    }
  }
  await browser.close()
  process.exit(falhas ? 1 : 0)
})()
