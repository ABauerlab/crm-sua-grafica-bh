// Contratos que mudanças futuras podem quebrar (offline): toda função do banco e toda Edge Function que os workflows do n8n chamam
// precisa existir no repositório; o modelo do agente não pode ser alias; o prompt não pode voltar a mandar cotar sem qualificar.
import { readFileSync, readdirSync, existsSync } from 'node:fs'
import { fileURLToPath } from 'node:url'
import { dirname, join } from 'node:path'

const raiz = join(dirname(fileURLToPath(import.meta.url)), '..')
const n8n = join(raiz, 'n8n')
const migs = readdirSync(join(raiz, 'supabase/migrations')).map((f) => readFileSync(join(raiz, 'supabase/migrations', f), 'utf8')).join('\n').toLowerCase()
const falhas: string[] = []

// Funções aplicadas direto no banco sem migration no repositório (dívida conhecida): ficam listadas aqui até virarem migration.
const SEM_MIGRATION_CONHECIDAS = new Set(['agente_agendar_followup', 'agente_salvar_contato', 'verificar_frete', 'buscar_conhecimento', 'agente_preco'])

const rpcs = new Set<string>()
const edges = new Set<string>()
for (const f of readdirSync(n8n).filter((x) => x.endsWith('.json'))) {
  const s = readFileSync(join(n8n, f), 'utf8')
  for (const m of s.matchAll(/\/rest\/v1\/rpc\/([a-z_0-9]+)/g)) rpcs.add(m[1])
  for (const m of s.matchAll(/\/functions\/v1\/([a-z\-_0-9]+)/g)) edges.add(m[1])
  if (/gemini-flash-latest/.test(s)) falhas.push(`${f}: usa o alias gemini-flash-latest (fixe a versão)`)
}
for (const r of rpcs) {
  if (SEM_MIGRATION_CONHECIDAS.has(r)) continue
  if (!new RegExp(`function\\s+(public\\.|private\\.)?${r}\\s*\\(`).test(migs)) falhas.push(`RPC ${r} chamada pelo n8n não tem migration`)
}
for (const e of edges) if (!existsSync(join(raiz, 'supabase/functions', e))) falhas.push(`Edge Function ${e} chamada pelo n8n não existe em supabase/functions`)

// Prompt do WF2: sem as instruções antigas que mandavam cotar e enviar PDF de imediato
const wf2 = readFileSync(join(n8n, 'GBH-WF2-Agente.json'), 'utf8')
for (const proibido of ['COTE LOGO, SEM ENROLAR', 'Conduza com fechamento assumido', 'cote tudo, envie o PDF e só depois pergunte', 'AVANCE PARA A COTAÇÃO!']) {
  if (wf2.includes(proibido)) falhas.push(`WF2 voltou a conter a instrução "${proibido}" (conflita com a regra 19: qualificar antes de orçar)`)
}
for (const obrigatorio of ['espere a resposta do cliente antes de orçar', 'largura, profundidade e altura finais', 'conferindo que nenhum ficou de fora', 'Nunca envie link do site', 'Não use o nome do perfil do WhatsApp', 'nunca repita pergunta já respondida', 'em_palavras, descricao, numero', 'Cupom VOLTEI5']) {
  if (!wf2.includes(obrigatorio)) falhas.push(`WF2 perdeu a regra "${obrigatorio}"`)
}
// A loja ainda não está aberta: nenhum fluxo do agente pode mandar link do site ao cliente
if (/a assistente virtual da Sua/.test(wf2)) falhas.push('WF2 voltou a dizer que a Laura é assistente virtual')
if (wf2.includes('link_produto')) falhas.push('WF2 voltou a mandar link_produto (a loja ainda não está aberta ao público)')
const bp = readFileSync(join(n8n, 'GBH-FERRAMENTA-buscar_produto.json'), 'utf8')
if (bp.includes('link_produto')) falhas.push('buscar_produto voltou a devolver link_produto')
if (!bp.includes('em_palavras')) falhas.push('buscar_produto deve entregar em_palavras (descrição oficial da impressão) ao agente')
// Gatilhos de desconto fixo (cupom e relâmpago): a ferramenta aceita e o banco decide
const ce = readFileSync(join(n8n, 'GBH-FERRAMENTA-condicao_especial.json'), 'utf8')
for (const g of ['RELAMPAGO', 'VOLTEI5']) if (!ce.includes(g)) falhas.push(`condicao_especial não aceita o gatilho ${g}`)
if (!/VOLTEI5/.test(wf2)) falhas.push('WF2 perdeu a descrição do gatilho VOLTEI5')
// Contrato do contexto: o bloco base lê estas chaves
for (const chave of ['campos_ja_cadastrados_nao_repetir_pergunta', 'campos_faltantes_crm', 'ultimas_mensagens', 'orcamento_aberto', 'pedido_ativo']) {
  if (!wf2.includes(chave)) falhas.push(`WF2 não lê mais a chave de contexto ${chave}`)
}

// Fase 1 (20/11/2026): prompt consolidado num bloco só, sem os rótulos antigos por rodada;
// confere a SUBSTÂNCIA de cada regra que antes vinha de rounds separados (ver docs/n8n-mapa.md).
for (const r of ['ENCERRAMENTO:', 'pedir aprovação ou confirmação', 'Kit cracha + cordão', '[respondendo a:', 'chame chamar_dono (gravidade alta)', 'nunca prometa entrega ou serviço que a ferramenta não trouxe', 'nota fiscal é padrão em todo pedido', 'chame agendar_followup e não faça pergunta nova', 'explique a diferença em uma frase simples', 'sugira uma vez um complemento natural', 'a equipe confere sangria e corte de todo pedido', 'urgência só real']) {
  if (!wf2.includes(r)) falhas.push(`WF2 perdeu a regra "${r}"`)
}
const mig18c = readFileSync(join(raiz, 'supabase', 'migrations', '20261218000003_orcamento_alinhado_ao_chat_e_motivo_de_perda.sql'), 'utf8')
for (const marca of ['montar_orcamento_base', 'alinhado_ao_chat', 'motivo_perda_trg']) if (!mig18c.includes(marca)) falhas.push(`migration do orçamento alinhado ao chat perdeu ${marca}`)
const mig18 = readFileSync(join(raiz, 'supabase', 'migrations', '20261218000002_atendimento_rodada_18.sql'), 'utf8')
for (const marca of ['fiscal_extrair', 'condicao_fora_padrao_trg', 'saida_travas_extra', 'saida_repeticao', 'dedupe_orientacao', 'aprov_pagamento_v2']) {
  if (!mig18.includes(marca)) falhas.push(`migration da rodada 18/11 perdeu ${marca}`)
}

// Botão Responder com IA: gatilho de rascunho no WF1, regra do modo rascunho no WF2 (voz da Laura, nunca João Victor) e função do servidor
const wf1 = readFileSync(join(n8n, 'GBH-WF1-Entrada-e-roteamento.json'), 'utf8')
for (const no of ['Rascunho: receber pedido', 'Rascunho: chamar o agente', 'Rascunho: extrair o texto', 'Rascunho: salvar para o atendente']) if (!wf1.includes(no)) falhas.push(`WF1 perdeu o nó do botão Responder com IA: ${no}`)
if (!wf2.includes('MODO RASCUNHO') || !/NUNCA assine nem se apresente como Jo[ãa]o Victor/.test(wf2)) falhas.push('WF2 perdeu a regra do modo rascunho (voz da Laura, nunca João Victor)')
if (!existsSync(join(raiz, 'supabase/functions/ia-rascunho/index.ts'))) falhas.push('Edge Function ia-rascunho não existe')

// Decisão do dono (20/11/2026): nunca dizer "de qualquer banco" ao citar o Pix. O prompt mantém um filtro
// defensivo (comentário "frase proibida") mas o texto de regra não deve mais instruir isso.
const wf2SemFiltro = wf2.replace(/frase proibida: Pix em qualquer banco/i, '').replace(/\/qualquer banco\/i/i, '')
if (/\bqualquer banco\b/i.test(wf2SemFiltro)) falhas.push('WF2 voltou a instruir "qualquer banco" no texto da regra')
// Regressão 24/11/2026 (Jordan, Alice, Paulo + cron): busca por medida/frente e verso, guarda de loop, pedido pago e permissão do cron
const mReg = readFileSync(join(raiz, 'supabase/migrations/20261224020000_regressao_busca_loop_pos_pagamento_cron.sql'), 'utf8')
for (const marca of ['medida_axb_cm', "then '4X4'", 'v_tam2', 'max_ferramenta_por_rodada = 20', 'max_chamadas_por_rodada = 50', 'alteracao_pos_pagamento', "session_user in ('postgres', 'supabase_admin')"]) {
  if (!mReg.includes(marca)) falhas.push(`migration de regressão 24/11 perdeu "${marca}"`)
}
// "10x15cm frente e verso" tem que virar 100 x 150 (PA65G6, 4X4): reproduz a conta da migration em TypeScript
const medida = (t: string) => { const m = t.match(/(?:^| )([0-9]{1,2}(?:[.,][0-9])?) ?x ?([0-9]{1,2}(?:[.,][0-9])?)( ?cm)?(?: |$)/); if (!m) return null; const a = Number(m[1].replace(',', '.')), b = Number(m[2].replace(',', '.')); return m[3] || Math.min(a, b) >= 5 ? `${Math.round(a * 10)} x ${Math.round(b * 10)}` : null }
if (medida('panfleto 10x15cm frente e verso') !== '100 x 150') falhas.push('medida 10x15cm deve virar 100 x 150')
if (medida('panfleto 10 x 15 cm') !== '100 x 150') falhas.push('medida "10 x 15 cm" deve virar 100 x 150')
if (medida('flyer 4x4') !== null || medida('cartao 4x0') !== null) falhas.push('cores 4x4 e 4x0 não podem virar medida')
// Lista grande: o despachante não pode voltar ao limite curto e o prompt libera uma busca por item distinto
if (!wf2.includes('uma busca por item distinto') || !wf2.includes('UM único montar_orcamento')) falhas.push('WF2 perdeu a regra de lista grande (uma busca por item e um único orçamento)')
if (wf2.includes('no máximo 2 chamadas por resposta')) falhas.push('WF2 voltou ao limite de 2 buscas por resposta')
// Pedido pago nunca altera
for (const r of ['PEDIDO PAGO: NUNCA confirme alteração']) if (!wf2.includes(r)) falhas.push(`WF2 perdeu a regra pós-pagamento "${r}"`)
if (!existsSync(join(raiz, 'supabase/tests/regressao_24nov.sql'))) falhas.push('supabase/tests/regressao_24nov.sql não existe')
// Lote 1 (26/11/2026): blindagem da API do WhatsApp. Confere a migration, o servidor de envio, o modal, o WF2 e o despachante.
const mL1 = readFileSync(join(raiz, 'supabase/migrations/20261226000001_lote1_blindagem_whatsapp.sql'), 'utf8')
for (const marca of ['msg_recusa_forte', 'proativas_hoje', 'contato_bloqueado_proativo', 'recusa_desde_proativa', 'trava_diaria_global', 'optout_total', 'messages_recusa_cancela_followups',
  'reativacao_reservar', 'reativacao_cancelar', 'orcamento_pronto_vencido', 'margem_financeira', 'saida_rascunho_bloqueado', 'busca_repetida', 'busca_sem_progresso', 'buscas_sem_retorno',
  'agente_vigia_rodadas', 'agente_lento', 'timeout_vigia']) {
  if (!mL1.includes(marca)) falhas.push(`migration do Lote 1 perdeu "${marca}"`)
}
if (!existsSync(join(raiz, 'supabase/tests/lote1_blindagem.sql'))) falhas.push('supabase/tests/lote1_blindagem.sql não existe')
// O regex de recusa é o mesmo no banco e aqui: \m e \M do Postgres viram \b no JavaScript
const pgParaJs = (re: string) => new RegExp(re.replace(/\\m/g, '\\b').replace(/\\M/g, '\\b'), 'i')
const reRecusa = mL1.match(/create or replace function private\.msg_recusa_forte[\s\S]*?~\* '(.+?)';\n\$f\$/)
if (!reRecusa) falhas.push('não achei o regex de msg_recusa_forte na migration do Lote 1')
else {
  const rec = pgParaJs(reRecusa[1])
  for (const frase of ['Agora não', 'agora nao', 'Depois eu vejo', 'No momento não', 'no momento nao', 'Por enquanto não', 'por enquanto nao', 'Não quero', 'nao quero mais', 'Não tenho interesse', 'nao tenho interesse']) {
    if (!rec.test(frase)) falhas.push(`recusa não reconhecida: "${frase}"`)
  }
  for (const frase of ['Quero 500 cartões', 'Pode mandar o link?', 'Ok, vou pagar agora', 'Qual o prazo de entrega?', '🤍']) {
    if (rec.test(frase)) falhas.push(`falso positivo de recusa: "${frase}"`)
  }
}
// vazamento:margem só em contexto financeiro (Wesley e Waner)
const reMargem = mL1.match(/array\['margem', '(.+?)'\], \/\* margem_financeira \*\//)
if (!reMargem) falhas.push('não achei o regex de margem financeira na migration do Lote 1')
else {
  const mg = pgParaJs(reMargem[1])
  for (const ok of ['a frente tem a margem diferente do verso', 'Fique atento às margens de segurança', 'deixe uma margem de segurança de 3 mm', 'a margem de corte fica livre']) {
    if (mg.test(ok)) falhas.push(`margem técnica não pode ser bloqueada: "${ok}"`)
  }
  for (const ruim of ['nossa margem de lucro é de 65 reais', 'a nossa margem é pequena', 'meu lucro mínimo é 65', 'a margem líquida é 40%']) {
    if (!mg.test(ruim)) falhas.push(`margem financeira deveria ser bloqueada: "${ruim}"`)
  }
}
// Trava pós-pagamento (Paulo): bloqueia promessa de logística/priorização, deixa passar "vou verificar com o responsável"
const rePago = mL1.match(/saida_sem_verificacao\(p_texto\) ~\* '(.+?)' then/)
if (!rePago) falhas.push('não achei o regex pós-pagamento na migration do Lote 1')
else {
  const pg = pgParaJs(rePago[1].replace(/\\y/g, '\\b'))
  const semVerificacao = (t: string) => t.split(/(?<=[.!?])\s+|\n+/).filter((x) => !/(verific|ver se|confer|checar|saber se|se (ainda )?(d[aá]|é poss[ií]vel|consigo|conseguimos|podemos|posso))/i.test(x)).join(' ')
  for (const ruim of ['Já anotei aqui para priorizarmos a saída depois das 17h.', 'Já estou organizando o envio das suas carteirinhas.', 'Confirmei com a produção para saírem sem furo.', 'Já alterei a cor do texto na arte.']) {
    if (!pg.test(semVerificacao(ruim))) falhas.push(`promessa pós-pagamento deveria ser bloqueada: "${ruim}"`)
  }
  for (const ok of ['Vou verificar com o responsável se ainda dá tempo.', 'Seu pedido já entrou na fila e te aviso quando estiver pronto.']) {
    if (pg.test(semVerificacao(ok))) falhas.push(`resposta neutra não pode ser bloqueada: "${ok}"`)
  }
}
// Envio: a reativação passa pela reserva do servidor (trava diária, opt-out, orcamento_pronto velho) antes de falar com a Meta
const send = readFileSync(join(raiz, 'supabase/functions/whatsapp-send/index.ts'), 'utf8')
if (!send.includes("rpc('reativacao_reservar'") || !send.includes("rpc('reativacao_cancelar'")) falhas.push('whatsapp-send perdeu a reserva da reativação')
if (send.indexOf("rpc('reativacao_reservar'") > send.indexOf('await fetch(`${GRAPH}/${env.WHATSAPP_PHONE_NUMBER_ID}/messages`')) falhas.push('whatsapp-send precisa reservar a reativação ANTES de enviar à Meta')
const modal = readFileSync(join(raiz, 'src/features/orders/ReativarPagamentosPendentes.tsx'), 'utf8')
if (!modal.includes('proativo') || !modal.includes('ORCAMENTO_RECENTE_HORAS') || modal.includes('useRegistrarReativacao')) falhas.push('modal de reativação precisa usar o envio com trava no servidor (proativo, 24 h) e não registrar no navegador')
// Reativação em duas abas e segundo toque: lembrete de utilidade só com orçamento válido e no máximo 2 reativações por pedido
const mSegundo = readFileSync(join(raiz, 'supabase/migrations/20261231000013_reativar_segundo_toque.sql'), 'utf8')
for (const marca of ["'limite_reativacoes'", "'orcamento_vencido'", 'orcamento_valido_do_pedido', 'lembrete_params']) {
  if (!mSegundo.includes(marca)) falhas.push(`migration do segundo toque perdeu "${marca}"`)
}
if (!modal.includes("'orcamento_lembrete_pedido'") || !modal.includes('MAX_REATIVACOES')) falhas.push('painel de janela fechada precisa do lembrete de utilidade no 2º toque e do limite de reativações')
if (!readFileSync(join(raiz, 'src/pages/Kanban.tsx'), 'utf8').includes('ReativarClientes')) falhas.push('Kanban precisa do botão único Reativar clientes')
// WF2 e despachante
const wf2L1 = JSON.parse(wf2) as { nodes: { name: string; maxTries?: number; retryOnFail?: boolean }[]; settings: { executionTimeout?: number } }
const agente = wf2L1.nodes.find((n) => n.name === 'Agente de atendimento')
if (!agente || agente.maxTries !== 2 || !agente.retryOnFail) falhas.push('agente do WF2 precisa de exatamente 1 retry (maxTries 2)')
if ((wf2L1.settings.executionTimeout ?? 999) > 300) falhas.push('WF2 precisa de teto de execução de 300 s')
const desp = readFileSync(join(n8n, 'GBH-FERRAMENTA-despachar.json'), 'utf8')
if (!desp.includes('p_args: { termo: String($json.termo')) falhas.push('despachante precisa enviar termo e quantidade ao agente_tool_inicio (freio de buscas)')
// Lote 2 (26/11/2026): sinônimos, acabamento por ficha e prefixo, SKUs gêmeos, anúncio determinístico e tokens do WF2.
const mL2 = readFileSync(join(raiz, 'supabase/migrations/20261227000001_lote2_catalogo_acabamento.sql'), 'utf8')
const mL2b = readFileSync(join(raiz, 'supabase/migrations/20261227000002_lote2_gemeos_completar.sql'), 'utf8')
for (const marca of ["'raspadinha'", "'carteirinha'", "'plaquinha'", "('CVL',", "'verniz_localizado_fv'", "('COM0013', 'SÓ A LONA / REFIL, SEM ESTRUTURA'", "('ROLLUP001', 'KIT COMPLETO: ESTRUTURA + LONA'", 'acabamento_nao_encontrado', 'orientacao_acabamento', "v_origem := 'anuncio'", 'buscar_produto_base', "cron.schedule('catalogo-acabamento'"]) {
  if (!mL2.includes(marca)) falhas.push(`migration do Lote 2 perdeu "${marca}"`)
}
if (!mL2b.includes('buscar_completar_gemeos') || !mL2b.includes("lucro_ok")) falhas.push('migration dos gêmeos precisa completar os SKUs gêmeos com calcular_preco e a trava de lucro')
if (!/NUNCA diga "hoje só trabalhamos com/.test(mL2)) falhas.push('a orientação de acabamento precisa proibir "hoje só trabalhamos com..."')
// Regex de acabamento: pedido do cliente e título do anúncio
const acabs: Record<string, RegExp> = {}
for (const m of mL2.matchAll(/^\s*\('([a-z_]+)', '[^']+', '(.+?)', (?:true|false)\)[,]?$/gm)) acabs[m[1]] = pgParaJs(m[2].replace(/\\s/g, '\\s'))
if (!acabs.verniz_localizado?.test('cartao de visita verniz localizado frente e verso') || !acabs.verniz_localizado.test('brilho especial nos detalhes')) falhas.push('regex de verniz localizado precisa casar o pedido do cliente e o título da ficha')
if (!acabs.hot_stamping?.test('cartao de visita com hot stamping') || !acabs.hot_stamping.test('hotstamping')) falhas.push('regex de hot stamping precisa casar as duas grafias')
if (acabs.hot_stamping?.test('cartao de visita fosco')) falhas.push('regex de hot stamping casou texto sem hot stamping')
// WF2: tokens no campo certo do nó Gemini (options.maxOutputTokens, nunca parameters.options)
const wf2L2 = JSON.parse(wf2) as { nodes: { name: string; parameters: { options?: { maxOutputTokens?: number }; parameters?: unknown } }[] }
const gem = wf2L2.nodes.find((n) => n.name.startsWith('Modelo Gemini'))
if (!gem || gem.parameters.options?.maxOutputTokens !== 4096 || gem.parameters.parameters !== undefined) falhas.push('nó Gemini do WF2 precisa de options.maxOutputTokens = 4096 e sem parameters.options perdido')
const promptL2 = wf2L2.nodes.find((n) => n.name === 'Prompt consolidado (Fase 1)') as unknown as { parameters: { jsCode: string } } | undefined
if (!promptL2 || !promptL2.parameters.jsCode.includes('acabamento_nao_encontrado') || !promptL2.parameters.jsCode.includes('hoje só trabalhamos com') || !promptL2.parameters.jsCode.includes('orientacao_gemeos')) falhas.push('prompt do WF2 perdeu as regras de acabamento e de SKUs gêmeos')
// Sub-workflow e despachante levam acabamento, anúncio e diferencial até a Laura
const subL2 = readFileSync(join(n8n, 'GBH-FERRAMENTA-buscar_produto.json'), 'utf8')
for (const marca of ['filtros.acabamento', 'filtros.conversation_id', 'x.diferencial = dif', 'orientacao_acabamento', 'orientacao_gemeos']) {
  if (!subL2.includes(marca)) falhas.push(`sub-workflow buscar_produto perdeu "${marca}"`)
}
if (!desp.includes('f.conversation_id = $json.conversation_id')) falhas.push('despachante precisa enviar conversation_id nos filtros da busca (anúncio determinístico)')
// Lote 3 (26/11/2026): saúde do banco, extrato do Mercado Pago, template v2, rastreio da Meta (EMQ) e SKU exato.
const mL3 = readFileSync(join(raiz, 'supabase/migrations/20261228000001_lote3_saude_banco.sql'), 'utf8')
for (const marca of ["loja_arvore_cache_atualizar", "schedule := '7 6,9 * * *'", "timeout_milliseconds := 15000", "schedule := '20 6,23 * * *', active := true", 'buscar_sku_exato']) {
  if (!mL3.includes(marca)) falhas.push(`migration do Lote 3 perdeu "${marca}"`)
}
const mL3b = readFileSync(join(raiz, 'supabase/migrations/20261228000005_lote3_busca_loja_usa_indice.sql'), 'utf8')
if (!mL3b.includes("coalesce(v_palavras[1], '')") || !mL3b.includes('like all')) falhas.push('migration da busca da loja precisa somar LIKE simples para usar o índice trigram')
const mL3c = readFileSync(join(raiz, 'supabase/migrations/20261228000002_lote3_capi_rastreio.sql'), 'utf8')
if (!mL3c.includes('meta_tracking') || !mL3c.includes('rastreio_site') || !mL3c.includes("<> 'business_messaging'")) falhas.push('Purchase do site precisa levar fbp, fbc, IP e navegador (sem afetar o WhatsApp)')
const lojaCheckout = readFileSync(join(raiz, 'supabase/functions/loja-checkout/index.ts'), 'utf8')
if (!lojaCheckout.includes("body.rastreio.consentimento === true") || !lojaCheckout.includes('pedido_registrar_rastreio')) falhas.push('loja-checkout precisa gravar o rastreio só com consentimento')
const rotaCheckout = readFileSync(join(raiz, 'ecommerce/app/api/v1/checkout/create-preference/route.ts'), 'utf8')
if (!rotaCheckout.includes('consentimento === true') || !rotaCheckout.includes('delete corpo.rastreio')) falhas.push('a rota do checkout só repassa IP e navegador com consentimento')
const pagoAvisar = readFileSync(join(raiz, 'supabase/functions/cliente-pago-avisar/index.ts'), 'utf8')
if (!pagoAvisar.includes('TPL_CONFIRMACAO_V2 = TEMPLATE_POR_INTENCAO.pago') || !pagoAvisar.includes("stV2 === 'APPROVED'")) falhas.push('cliente-pago-avisar precisa preferir o template v2 só quando aprovado e manter o atual como reserva')
const mBuscaCache = readFileSync(join(raiz, 'supabase/migrations/20261229000001_lote3_loja_buscar_cache.sql'), 'utf8')
for (const marca of ['loja_buscar_calcular', "interval '3 hours'", "cron.schedule('loja-buscar-cache'", "'buscar:'"]) {
  if (!mBuscaCache.includes(marca)) falhas.push(`cache da busca vazia da loja perdeu "${marca}"`)
}
// Lote A (30/11/2026): PARAR, follow-ups educados, blindagem do orçamento, campanha de dezembro e fotos.
const mA1 = readFileSync(join(raiz, 'supabase/migrations/20261230000001_lote_a_parar_followups.sql'), 'utf8')
for (const marca of ["template_janela_fechada = 'pos_venda_satisfacao'", 'lote_a_pos_entrega_utility', 'msg_encerra_conversa', 'limite_lembretes', "'marketing_pausado'", "interval '20 hours'"]) {
  if (!mA1.includes(marca)) falhas.push(`migration do Lote A (follow-ups) perdeu "${marca}"`)
}
if (mA1.includes("template_janela_fechada = 'pos_venda_avaliacao'")) falhas.push('a entrega (POS_ENTREGA) não pode voltar ao template de marketing pos_venda_avaliacao')
const mA2 = [20261230000002, 20261230000003, 20261230000004].map((n) => readFileSync(join(raiz, 'supabase/migrations', readdirSync(join(raiz, 'supabase/migrations')).find((f) => f.startsWith(String(n)))!), 'utf8')).join('\n')
for (const marca of ['item_nao_conferido', 'valor_ambiguo', "interval '15 minutes'", 'assinatura_pedido', 'nao_otimizar_lote', "interval '60 minutes'", 'desconto_pct']) {
  if (!mA2.includes(marca)) falhas.push(`migration do Lote A (orçamento) perdeu "${marca}"`)
}
const mA5 = readFileSync(join(raiz, 'supabase/migrations/20261230000005_lote_a_cortesia_fim_de_ano.sql'), 'utf8')
if (!mA5.includes("'2026-12-31'") || !mA5.includes('Cortesia de Fim de Ano')) falhas.push('campanha de dezembro (Cortesia de Fim de Ano até 31/12) perdida')
for (const marca of ["'2026-12-01'", 'Cortesia de Fim de Ano da Sua Gráfica BH', 'ARTE SEM PAGAMENTO (exceção', 'LIGAÇÃO: se o cliente pedir para ligar', 'a partir de 100 unidades', 'CONTEXTO DESTA CONVERSA']) {
  if (!wf2.includes(marca)) falhas.push(`WF2 perdeu "${marca}" (Lote A)`)
}
if (wf2.includes('"name": "gerar_link_previa"')) falhas.push('WF2 não pode mais ter a ferramenta gerar_link_previa (prévia automática desligada em 30/11/2026)')
if (!wf2.includes('"name": "abrir_arte_sem_pagamento"')) falhas.push('WF2 precisa ter a ferramenta abrir_arte_sem_pagamento')
const mP1 = readFileSync(join(raiz, 'supabase/migrations/20261230000008_arte_sem_pagamento_e_cliente_quer_ligar.sql'), 'utf8')
for (const marca of ["'arte_sem_pagamento'", 'cliente_quer_ligar', "interval '15 minutes'", "alter_job", 'arte_sem_pagamento_abrir', "ai_handled = false"]) {
  if (!mP1.includes(marca)) falhas.push(`migration do Prompt 1 perdeu "${marca}"`)
}
const orders = readFileSync(join(raiz, 'src/lib/orders.ts'), 'utf8')
if (!orders.includes("value: 'arte_sem_pagamento'")) falhas.push('Kanban precisa da etapa arte_sem_pagamento')
const fotosOp = readFileSync(join(raiz, 'supabase/functions/produto-opcoes/index.ts'), 'utf8')
for (const marca of ['4X4', "'Separei % op%'", "ultimaEntrada.type === 'reaction'"]) {
  if (!fotosOp.includes(marca)) falhas.push(`produto-opcoes perdeu a trava "${marca}" (fotos 4x4, sem duplicar, sem reação)`)
}
if (!subL2.includes('rotulo')) falhas.push('buscar_produto precisa devolver o rotulo único por opção')
// Prompt 2: prévia protegida da arte no checkout
const mP2 = readFileSync(join(raiz, 'supabase/migrations/20261230000010_arte_previa_checkout.sql'), 'utf8')
for (const marca of ['arte_previa_publicar', 'checkout_aprovar_arte', "'arte-previas'", "'aguardando_pagamento'", 'order_art_previews']) {
  if (!mP2.includes(marca)) falhas.push(`migration do Prompt 2 perdeu "${marca}"`)
}
if (/original_path|order-files/.test(mP2.split('checkout_carregar(p_token text)')[1] ?? '')) falhas.push('checkout_carregar não pode devolver o caminho do PDF original')
const cd2 = readFileSync(join(raiz, 'supabase/functions/checkout-dados/index.ts'), 'utf8')
if (!cd2.includes("from('arte-previas')") || cd2.includes("from('order-files')")) falhas.push('checkout-dados só pode assinar o bucket arte-previas (nunca order-files)')
const pv2 = readFileSync(join(raiz, 'ecommerce/components/pagar/PreviaArte.tsx'), 'utf8')
for (const marca of ['onContextMenu', 'draggable={false}', 'select-none', 'Aprovar e ir para o pagamento', 'Pedir ajuste no WhatsApp']) {
  if (!pv2.includes(marca)) falhas.push(`PreviaArte perdeu "${marca}"`)
}
if (/download=|<a [^>]*download/.test(pv2)) falhas.push('PreviaArte não pode ter botão de download')
// Prompt 3: arte antes do pagamento, prévia /previa desligada, abertura e convite
const mP3 = readFileSync(join(raiz, 'supabase/migrations/20261231000001_prompt3_alertas_arte_e_previa_off.sql'), 'utf8')
for (const marca of ['cliente_enviou_arte', 'cliente_quer_ver_arte', 'previa_desativada', 'promessa:link_previa', 'messages_arte_alertas']) {
  if (!mP3.includes(marca)) falhas.push(`migration do Prompt 3 perdeu "${marca}"`)
}
for (const marca of ['PRÉVIA DE ARTE (regra nova)', 'PRIMEIRA RESPOSTA DA CONVERSA', 'todo o Brasil', 'região central de BH', 'CONVITE (regra nova)', 'CLIENTE VAI CONFERIR']) {
  if (!wf2.includes(marca)) falhas.push(`WF2 perdeu "${marca}" (Prompt 3)`)
}
const artePrevia = readFileSync(join(raiz, 'src/features/orders/ArtePreviaCheckout.tsx'), 'utf8')
if (!artePrevia.includes('ETAPAS_ARTE') || !artePrevia.includes('Só salvar no checkout')) falhas.push('ArtePreviaCheckout perdeu etapas ou o botão de só salvar')
if (!readFileSync(join(raiz, 'src/features/orders/OrderCardView.tsx'), 'utf8').includes('Subir arte no checkout')) falhas.push('card do Kanban precisa do botão "Subir arte no checkout"')
const mP3b = readFileSync(join(raiz, 'supabase/migrations/20261231000002_orcamento_envio_so_se_cliente_pediu.sql'), 'utf8')
for (const marca of ['orcamento_envio_permitido', 'cliente_nao_pediu', "interval '48 hours'", 'envio_orcamento_bloqueado']) {
  if (!mP3b.includes(marca)) falhas.push(`migration da trava de segundo envio perdeu "${marca}"`)
}
const pdfTool = readFileSync(join(n8n, 'GBH-FERRAMENTA-gerar_pdf_orcamento.json'), 'utf8')
if (!pdfTool.includes('orcamento_envio_permitido') || !pdfTool.includes('Envio liberado?')) falhas.push('a ferramenta gerar_pdf_orcamento precisa consultar orcamento_envio_permitido antes de enviar')
const mP3c = readFileSync(join(raiz, 'supabase/migrations/20261231000003_link_pagamento_so_se_cliente_pediu.sql'), 'utf8')
for (const marca of ['orcamento_link_permitido', 'link_ja_enviado', 'envio_link_bloqueado']) {
  if (!mP3c.includes(marca)) falhas.push(`migration da trava do link perdeu "${marca}"`)
}
if (!readFileSync(join(n8n, 'GBH-FERRAMENTA-gerar_link_pagamento.json'), 'utf8').includes('orcamento_link_permitido')) falhas.push('gerar_link_pagamento precisa consultar orcamento_link_permitido')
const mP3d = readFileSync(join(raiz, 'supabase/migrations/20261231000004_cliente_encerrou_ou_vai_voltar.sql'), 'utf8')
for (const marca of ['msg_vai_voltar', 'cliente_encerrado', 'promessa:pergunta_apos_encerramento']) {
  if (!mP3d.includes(marca)) falhas.push(`migration do cliente que encerrou perdeu "${marca}"`)
}
if (!wf2.includes('CLIENTE ENCERROU OU VAI VOLTAR')) falhas.push('WF2 perdeu a regra CLIENTE ENCERROU OU VAI VOLTAR')
const mP3e = readFileSync(join(raiz, 'supabase/migrations/20261231000005_arte_primeiro_pagamento_depois.sql'), 'utf8')
for (const marca of ['orcamento_arte_primeiro', 'arte_primeiro', "''novo'', ''cotando''", 'trava_de_lucro']) {
  if (!mP3e.includes(marca)) falhas.push(`migration da arte primeiro perdeu "${marca}"`)
}
if (!wf2.includes('FECHAMENTO HÍBRIDO')) falhas.push('WF2 perdeu a regra FECHAMENTO HÍBRIDO (Lote 3 de dezembro)')
for (const f of ['GBH-FERRAMENTA-gerar_pdf_orcamento.json', 'GBH-FERRAMENTA-gerar_link_pagamento.json']) {
  if (!readFileSync(join(n8n, f), 'utf8').includes('orcamento_arte_primeiro')) falhas.push(`${f} precisa consultar orcamento_arte_primeiro`)
}
// Lote 1 do plano de dezembro: blindagem de dinheiro
const mDez1 = readFileSync(join(raiz, 'supabase/migrations/20261231000015_lote1_blindagem_dinheiro.sql'), 'utf8')
for (const marca of ['checkout_preco_travado', "'preco_combinado'", 'orders_bloquear_sem_itens', 'pedido_estorno_aplicar', 'pedido_marcar_estornado', 'estorno_taxa', "status = 'cancelado' where order_id = o.id and status = 'pendente'"]) {
  if (!mDez1.includes(marca)) falhas.push(`migration do Lote 1 de dezembro perdeu "${marca}"`)
}
const checkoutCli = readFileSync(join(raiz, 'ecommerce/components/pagar/CheckoutCliente.tsx'), 'utf8')
if (!checkoutCli.includes('!c.preco_travado && c.quantidades.length') || !checkoutCli.includes('{!c.preco_travado && (')) falhas.push('checkout precisa esconder quantidades, sugestões e busca quando o preço foi combinado à mão')
if (!readFileSync(join(raiz, 'src/hooks/orders.ts'), 'utf8').includes('Escolha o produto do pedido no catálogo.')) falhas.push('pedido manual precisa nascer com o produto (sem card de R$ 0)')
if (readFileSync(join(raiz, 'src/features/dashboard/ResultadoDoMes.tsx'), 'utf8').includes("queryKey: ['financeiro', 'painel']")) falhas.push("ResultadoDoMes não pode usar a chave ['financeiro','painel'] (quebra a tela Financeiro)")
if (!readFileSync(join(raiz, 'src/features/orders/OrderDrawer.tsx'), 'utf8').includes('pedido_marcar_estornado')) falhas.push('aba Pagamento precisa do botão Marcar como estornado')
// Lote 2 do plano de dezembro: anti-spam global, número do orçamento, segurança e deploy de funções pelo CI
const mDez2 = readFileSync(join(raiz, 'supabase/migrations/20261231000016_lote2_antispam_seguranca.sql'), 'utf8')
for (const marca of ["if private.proativas_hoje(v_contact) >= 1 then", "motivo = 'reativacao_manual_no_dia'", 'orcamento_numero_do_pedido', 'pedido_ref_dono', 'orcamento_numeros_dos_pedidos',
  'origem_script_obter', 'security_invoker = true', "revoke execute on function %s from public, anon", 'followup_fila_order_id_idx', 'orcamentos_order_id_idx', 'meta_eventos_pedido_id_idx']) {
  if (!mDez2.includes(marca)) falhas.push(`migration do Lote 2 de dezembro perdeu "${marca}"`)
}
// A trava diária não pode voltar a depender de existir pedido (modo conversa também conta)
const reserva = mDez2.slice(mDez2.indexOf('create or replace function public.reativacao_reservar'), mDez2.indexOf('revoke all on function public.reativacao_reservar'))
if (reserva.indexOf('private.proativas_hoje(v_contact)') > reserva.indexOf('if p_order is not null then\n    if (select count(*)')) falhas.push('reativacao_reservar: proativas_hoje precisa valer antes e fora do ramo com pedido')
// Loja e checkout continuam com a chave publicável: o revoke não pode citar loja_*, checkout_* nem meta_evento_registrar
const revokeBloco = mDez2.slice(mDez2.indexOf('-- ------------------------------------------------------------------ 4. segurança'), mDez2.indexOf('create or replace function public.origem_script_obter'))
for (const proibido of ['loja_', 'checkout_', 'meta_evento_registrar', 'origem_sessao_registrar']) {
  if (revokeBloco.includes(`'${proibido}`)) falhas.push(`o revoke de anon não pode atingir ${proibido} (loja/checkout/serviço usam a chave publicável)`)
}
for (const arq of ['src/features/orders/ReativarPagamentosPendentes.tsx', 'src/features/orders/ReativarHoje.tsx']) {
  const t = readFileSync(join(raiz, arq), 'utf8')
  if (t.includes('orcamentoNumero(p.number)')) falhas.push(`${arq}: o texto ao cliente usa o número do ORÇAMENTO (useOrcamentoNumeros), nunca orcamentoNumero(p.number)`)
  if (!t.includes('useOrcamentoNumeros')) falhas.push(`${arq} precisa buscar o número do orçamento (useOrcamentoNumeros)`)
}
if (!readFileSync(join(raiz, 'src/features/orders/ReativarHoje.tsx'), 'utf8').includes('disabled={enviando || p.laura_hoje}')) falhas.push('Reativar de hoje: quem já recebeu follow-up da Laura hoje não pode ser marcado')
if (!existsSync(join(raiz, 'supabase/tests/lote2_antispam_dez.sql'))) falhas.push('supabase/tests/lote2_antispam_dez.sql não existe')
// Lote 3 do plano de dezembro: fechamento híbrido, pausa real, fim das rodadas mudas, buscas, saudação, anúncio, lote e frete
{
  const mDez3 = readFileSync(join(raiz, 'supabase/migrations/20261231000017_lote3_laura_fechamento_hibrido.sql'), 'utf8')
  for (const marca of ['fechamento_hibrido', 'lote3_pausa_real', 'lote3_mensagem_nova', 'lote3_ja_enviado_na_rodada', 'lote3_limite_buscas', 'lote3_saudacao_unica',
    'lote3_padrao_anuncio', 'lote3_troca_de_produto', 'lote3_lote_cordao', 'lote3_frete_cotacao', 'lote3_reprocessar', 'lote3_descartada', 'agente_rodada_reiniciar', 'agente_rodada_reprocessar', 'vigia_150s']) {
    if (!mDez3.includes(marca)) falhas.push(`migration do Lote 3 de dezembro perdeu "${marca}"`)
  }
  for (const m of ['20261231000018_lote3_cordao_quantidade.sql', '20261231000019_lote3_quer_ver_arte.sql', '20261231000020_lote3_ajustes.sql']) {
    if (!existsSync(join(raiz, 'supabase/migrations', m))) falhas.push(`migration ${m} não existe`)
  }
  if (!existsSync(join(raiz, 'supabase/tests/lote3_laura_dez.sql'))) falhas.push('supabase/tests/lote3_laura_dez.sql não existe')
  if (!wf2.includes('rpc/agente_rodada_reiniciar')) falhas.push('WF2 precisa zerar a rodada por agente_rodada_reiniciar (sem PATCH direto)')
  if (!wf2.includes('Regra fechamento híbrido')) falhas.push('WF2 perdeu o nó Regra fechamento híbrido')
  if (!readFileSync(join(n8n, 'GBH-FERRAMENTA-despachar.json'), 'utf8').includes('g.orientacao')) falhas.push('despachar precisa repassar a orientação da guarda (limite_buscas, mensagem_nova)')
  if (!readFileSync(join(n8n, 'GBH-FERRAMENTA-verificar_frete.json'), 'utf8').includes('frete_a_partir_de_valor')) falhas.push('verificar_frete sem itens precisa devolver só frete_a_partir_de_valor (estimativa)')
  if (!readFileSync(join(n8n, 'GBH-FERRAMENTA-gerar_pdf_orcamento.json'), 'utf8').includes('FECHAMENTO HIBRIDO')) falhas.push('gerar_pdf_orcamento precisa do texto do fechamento híbrido')
}
// Lote 4 do plano de dezembro: opções do fornecedor ao vivo (preço de venda do banco, nunca custo) e manobras do dono
{
  const mDez4 = readFileSync(join(raiz, 'supabase/migrations/20261231000021_lote4_opcoes_fornecedor.sql'), 'utf8')
  for (const marca of ['origem_acabamento_venda', 'origem_acabamentos_precificados', 'public.origem_opcoes', 'origem_consulta_falhou_alertar', 'lote4_acabamento_origem',
    'acabamento_custo_fornecedor', 'origem_sessao_voltou', "'origem_fornecedor'", 'p_em_unidades']) {
    if (!mDez4.includes(marca)) falhas.push(`migration do Lote 4 de dezembro perdeu "${marca}"`)
  }
  // A resposta pública das opções nunca leva custo
  const opc = mDez4.slice(mDez4.indexOf('create or replace function public.origem_opcoes'), mDez4.indexOf('revoke all on function public.origem_opcoes'))
  const chavesJson = [...opc.matchAll(/jsonb_build_object\(([^;]*)/g)].map((m) => m[1]).join(' ')
  if (!opc || /'(custo|custo_total|valor|subseq|custo_fornecedor)'\s*,/.test(chavesJson)) falhas.push('origem_opcoes não pode devolver custo ao agente')
  const fn = readFileSync(join(raiz, 'supabase/functions/origem-consultar/index.ts'), 'utf8')
  for (const marca of ["rpc('origem_opcoes'", "'a_confirmar'", 'origem_consulta_falhou_alertar', 'AbortController']) {
    if (!fn.includes(marca)) falhas.push(`origem-consultar perdeu "${marca}"`)
  }
  const desp = readFileSync(join(n8n, 'GBH-FERRAMENTA-despachar.json'), 'utf8')
  if (!desp.includes('functions/v1/origem-consultar') || !desp.includes('"timeout": 20000')) falhas.push('despachar precisa chamar origem-consultar com timeout de 20 s')
  if (!wf2.includes('consultar_opcoes_fornecedor') || !wf2.includes('OPÇÕES DO FORNECEDOR')) falhas.push('WF2 precisa da ferramenta consultar_opcoes_fornecedor e da regra OPÇÕES DO FORNECEDOR')
  for (const m of ['VERNIZ LOCALIZADO', 'MILHEIRO MAIS VANTAJOSO', 'MODELOS A PARTIR DE 100 UNIDADES']) if (!wf2.includes(m)) falhas.push(`WF2 perdeu a manobra ${m}`)
  if (!readFileSync(join(raiz, 'src/hooks/settings.ts'), 'utf8').includes('origem_fornecedor')) falhas.push('preferências de aviso precisam do tipo origem_fornecedor')
  if (!existsSync(join(raiz, 'supabase/tests/lote4_opcoes_dez.sql'))) falhas.push('supabase/tests/lote4_opcoes_dez.sql não existe')
}
// Lote Extra 1 (03/12/2026): catálogo enriquecido + cultura "proibido perder venda" + João Victor só quando o cliente chama
{
  const mx = readFileSync(join(raiz, 'supabase/migrations/20261231000033_lote_extra1_catalogo_cultura.sql'), 'utf8')
  for (const marca of ['catalogo_uso', 'termos_categoria', 'pivos_tecnicos', 'kits_comerciais_itens', 'lx1_abaixo_do_minimo', 'lx1_nunca_nao',
    'lx1_multi_produto', 'lx1_material_rigido', 'cliente_chamou_joao', 'lx1_cordao_fazemos_sim', 'orientacao_sem_margem', 'abaixo_do_pacote']) {
    if (!mx.includes(marca)) falhas.push(`migration do Lote Extra 1 perdeu "${marca}"`)
  }
  if (/fazemos sim as %s unidades/i.test(mx) === false) falhas.push('aviso do cordão precisa dizer "Fazemos sim as X unidades!"')
  if (!wf2.includes('PROIBIDO PERDER VENDA') || !wf2.includes('Regras Lote Extra 1 (proibido perder venda)')) falhas.push('WF2 precisa do nó Regras Lote Extra 1 (proibido perder venda)')
  if (!wf2.includes('nunca ofereça nem cite o João Victor por conta própria') || !wf2.includes('Exceção BauerLab')) falhas.push('WF2 precisa da regra do João Victor com a exceção BauerLab')
  const bp = readFileSync(join(n8n, 'GBH-FERRAMENTA-buscar_produto.json'), 'utf8')
  for (const campo of ['abaixo_do_minimo', 'pivos', 'kits_sugeridos', 'orientacao_consultiva', 'produtos_na_conversa', 'orientacao_sem_produto']) {
    if (!bp.includes(campo)) falhas.push(`buscar_produto (n8n) precisa repassar ${campo} ao agente`)
  }
  const st = readFileSync(join(raiz, 'src/hooks/settings.ts'), 'utf8')
  const nt = readFileSync(join(raiz, 'src/features/notifications/NotificationsTab.tsx'), 'utf8')
  if (!st.includes('cliente_chamou_joao') || !nt.includes('cliente_chamou_joao')) falhas.push('preferências de aviso precisam do tipo cliente_chamou_joao')
}
// Lote Extra 2 (04/12/2026): frete pago no pedido + Pronto p/ Envio, várias artes no /pagar e pedido manual rápido
{
  const lx = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const mx = lx('supabase/migrations/20261231000034_lote_extra2_frete_artes_manual.sql')
  for (const marca of ['lock_timeout', 'pedido_entrega_sincronizar', 'frete_servico_da_descricao', 'pedido_endereco_envio', "'pronto_envio'", 'orders_a_pronto_rota',
    'pedido_definir_entrega', 'lx2_envio', 'lx2_pulado', 'pedido_com_envio', 'arte_previas_ativas', 'arte_previa_publicar_grupo', 'arte_previa_remover', 'arte_previa_rotular',
    'todas_aprovadas', 'pedido_item_valores_log', 'order_items_valores_guarda', 'lx2_valor_zero', 'pedido_manual_rapido', 'pedido_item_vincular_sku', 'pedido_item_editar_valores']) {
    if (!mx.includes(marca)) falhas.push(`migration do Lote Extra 2 perdeu "${marca}"`)
  }
  // migration aditiva: nada de drop table/column
  if (/drop\s+(table|column)/i.test(mx)) falhas.push('migration do Lote Extra 2 precisa ser aditiva (sem drop table/column)')
  if (!existsSync(join(raiz, 'supabase/tests/lote_extra2.sql')) || !lx('supabase/tests/lote_extra2.sql').trimEnd().endsWith('rollback;')) falhas.push('supabase/tests/lote_extra2.sql precisa existir e terminar em rollback')
  // etapa nova no front, logo depois de Pronto p/ Retirada
  const ord = lx('src/lib/orders.ts')
  if (!ord.includes("value: 'pronto_envio'") || !ord.includes('Pronto p/ Envio') || !ord.includes('Pronto p/ Retirada')) falhas.push('ORDER_STAGES precisa de Pronto p/ Retirada e Pronto p/ Envio')
  if (!ord.includes('FRETE PAGO · ') || !ord.includes('RETIRADA PRAÇA SETE')) falhas.push('etiquetaEntrega precisa de FRETE PAGO · ... e RETIRADA PRAÇA SETE')
  if (!lx('src/lib/kanban.ts').includes("'pronto', 'pronto_envio'")) falhas.push('ETAPAS_PRODUCAO precisa de pronto_envio depois de pronto')
  const ent = lx('src/features/orders/Entrega.tsx')
  for (const p of ['export function EntregaBadge', 'export function DadosEnvio', 'Copiar endereço completo', 'navigator.clipboard.writeText', "rpc('pedido_definir_entrega'", 'Código de rastreio', 'Destinatário', 'Valor do frete']) {
    if (!ent.includes(p)) falhas.push(`Entrega.tsx perdeu ${p}`)
  }
  if (!lx('src/features/orders/OrderCardView.tsx').includes('<EntregaBadge')) falhas.push('card do Kanban sem a etiqueta de entrega')
  const ordp = lx('src/pages/Orders.tsx')
  if (!ordp.includes('<EntregaBadge') || !ordp.includes("v: 'envio'") || !ordp.includes('<DadosEnvio')) falhas.push('/pedidos precisa da etiqueta, da aba Pronto p/ Envio e dos Dados para Envio')
  if (/delivery_method === 'uber' \? 'Entrega'/.test(ordp)) falhas.push('/pedidos ainda trata só uber como entrega')
  const dr = lx('src/features/orders/OrderDrawer.tsx')
  if (!dr.includes('<EntregaBadge order={order} grande />') || !dr.includes('<DadosEnvio order={order} />')) falhas.push('topo do OrderDrawer sem etiqueta e Dados para Envio')
  if (!dr.includes('<VincularSku') || !dr.includes('data-margem-viva')) falhas.push('aba Itens sem Vincular SKU e margem ao vivo')
  if (!lx('src/features/orders/StatusPedido.tsx').includes('!pedidoComEnvio(order)')) falhas.push('StatusPedido: botão Pronto (retirada) não pode aparecer para pedido com envio')
  const aviso = lx('src/lib/aviso-operacional.ts')
  const corpoPronto = aviso.slice(aviso.indexOf('export function textoPedidoPronto'))
  if (!/correios/.test(corpoPronto) || !corpoPronto.includes('rastreio')) falhas.push('textoPedidoPronto precisa de texto próprio para Correios (rastreio)')
  // pedido rápido sem SKU só pelo banco; o caminho com catálogo segue obrigatório (Lote 1)
  const ho = lx('src/hooks/orders.ts')
  if (!ho.includes("rpc('pedido_manual_rapido'") || !ho.includes('Escolha o produto do pedido no catálogo.')) falhas.push('useCreateOrder precisa do ramo rápido e manter o produto obrigatório no caminho normal')
  for (const f of ['src/pages/Kanban.tsx', 'src/features/inbox/ContactPanel.tsx']) if (!lx(f).includes('<PedidoRapidoCampos')) falhas.push(`${f} sem o pedido rápido`)
  // várias artes: CRM, Edge Function e /pagar
  const ap = lx('src/features/orders/ArtePreviaCheckout.tsx')
  for (const p of ["rpc('arte_previa_publicar_grupo'", "rpc('arte_previa_remover'", "rpc('arte_previa_rotular'", 'Adicionar outra arte', 'Substituir']) if (!ap.includes(p)) falhas.push(`ArtePreviaCheckout perdeu ${p}`)
  const cd = lx('supabase/functions/checkout-dados/index.ts')
  if (!cd.includes('previas') || !cd.includes("createSignedUrl(p.path")) falhas.push('checkout-dados precisa assinar todas as artes (previas)')
  if (!lx('ecommerce/lib/pagar.ts').includes('export const artesDoPedido')) falhas.push('loja: artesDoPedido (compatível com previa única)')
  if (!checkoutCli.includes('artesDoPedido(c).map') && !checkoutCli.includes('artesDoPedido(c)')) falhas.push('/pagar precisa desenhar todas as artes')
  const pa = lx('ecommerce/components/pagar/PreviaArte.tsx')
  if (!pa.includes('todas_aprovadas') || !pa.includes('Arte {indice.atual} de {indice.total}')) falhas.push('PreviaArte precisa de "Arte X de Y" e esperar todas aprovadas para ir ao pagamento')
  // preservação: Pix direto, janela, trava do preço manual no /pagar, marca d'água
  if (!lx('src/features/inbox/ChatPanel.tsx').includes('<PixDiretoAcoes')) falhas.push('Lote Extra 2 quebrou o Pix direto')
  if (!lx('src/features/orders/OrderCardView.tsx').includes('<JanelaBadge')) falhas.push('Lote Extra 2 quebrou o badge de janela')
  if (!checkoutCli.includes('preco_travado')) falhas.push('Lote Extra 2 quebrou a trava de preço manual no /pagar')
}
// Deploy de Edge Functions pelo CI: _shared alterado publica quem importa (direta ou indiretamente)
{
  const { funcoesParaPublicar } = await import('./funcoes-alteradas.ts')
  const g = new Map<string, string[]>([
    ['supabase/functions/a/index.ts', ['supabase/functions/_shared/x.ts']],
    ['supabase/functions/b/index.ts', ['supabase/functions/_shared/y.ts']],
    ['supabase/functions/_shared/y.ts', ['supabase/functions/_shared/x.ts']],
    ['supabase/functions/c/index.ts', []],
    ['supabase/functions/_shared/x.ts', []],
    ['supabase/functions/_shared/y.ts', ['supabase/functions/_shared/x.ts']],
  ])
  const casos: [string[], string[]][] = [
    [['supabase/functions/_shared/x.ts'], ['a', 'b']],
    [['supabase/functions/c/index.ts', 'src/App.tsx'], ['c']],
    [['src/App.tsx', 'docs/x.md'], []],
  ]
  for (const [alterados, esperado] of casos) {
    const r = funcoesParaPublicar(alterados, ['a', 'b', 'c'], g).join(',')
    if (r !== esperado.join(',')) falhas.push(`funcoes-alteradas(${alterados.join(' ')}) = "${r}", esperado "${esperado.join(',')}"`)
  }
  const ci = readFileSync(join(raiz, '.github/workflows/gate.yml'), 'utf8')
  // --yes: a CLI nova pede confirmação e, sem terminal, não publica nada (falha do deploy do Lote 4)
  for (const marca of ['deploy-funcoes:', 'needs: gate', 'SUPABASE_ACCESS_TOKEN', 'SUPABASE_PROJECT_REF', 'scripts/funcoes-alteradas.ts', 'supabase functions deploy', '--yes']) {
    if (!ci.includes(marca)) falhas.push(`gate.yml perdeu "${marca}"`)
  }
  // versão fixa da CLI: "latest" consulta a API do GitHub e falha por limite de requisições (deploy do Lote 5)
  if (/setup-cli[\s\S]{0,200}version:\s*latest/.test(ci)) falhas.push('gate.yml precisa fixar a versão da CLI do Supabase (não use latest)')
}
// Lote 5 (dezembro): mídias e áudio 100% visíveis
{
  const mDez5 = readFileSync(join(raiz, 'supabase/migrations/20261231000022_lote5_midias_e_audio.sql'), 'utf8')
  for (const marca of ["'chat-midias'", 'public.mensagem_gravar_transcricao', "'transcricao'", "'orcamentos/' || o.pdf_path", 'to service_role']) {
    if (!mDez5.includes(marca)) falhas.push(`migration do Lote 5 perdeu "${marca}"`)
  }
  // a transcrição nova nunca muda o body (as travas leem o body do áudio)
  const grav = mDez5.slice(mDez5.indexOf('create or replace function public.mensagem_gravar_transcricao'), mDez5.indexOf('revoke all on function public.mensagem_gravar_transcricao'))
  if (!grav || /set\s+body/i.test(grav)) falhas.push('mensagem_gravar_transcricao não pode mudar messages.body')
  const midia = await import('../supabase/functions/_shared/midia.ts')
  const casos: [string, string | null][] = [
    ['chat-midias/in/c1/m1.ogg', 'chat-midias|in/c1/m1.ogg'],
    ['orcamentos/abc/SG-0001-v1.pdf', 'orcamentos|abc/SG-0001-v1.pdf'],
    ['produto-fotos/x.jpg', 'produto-fotos|x.jpg'],
    ['catalogo-fornecedor/tabela.pdf', null],
    ['chat-midias/../orcamentos/x.pdf', null],
    ['chat-midias/', null],
    ['', null],
  ]
  for (const [entrada, esperado] of casos) {
    const r = midia.separarMediaPath(entrada)
    const txt = r ? `${r.bucket}|${r.caminho}` : null
    if (txt !== esperado) falhas.push(`separarMediaPath("${entrada}") = ${txt}, esperado ${esperado}`)
  }
  if (midia.extensaoDoMime('audio/ogg; codecs=opus') !== 'ogg') falhas.push('extensaoDoMime precisa ignorar os parâmetros do mime')
  if (midia.caminhoMidia('in', 'c', 'm', 'application/pdf') !== 'in/c/m.pdf') falhas.push('caminhoMidia mudou o formato in|out/<conversa>/<id>.<ext>')
  if (midia.limparTranscricao('Transcrição: "Oi, quero 500 cartões"') !== 'Oi, quero 500 cartões') falhas.push('limparTranscricao precisa tirar rótulo e aspas')
  if (midia.limparTranscricao('[silêncio]') !== '') falhas.push('limparTranscricao precisa tratar silêncio como vazio')
  const fn = (n: string) => readFileSync(join(raiz, 'supabase/functions', n, 'index.ts'), 'utf8')
  const webhook = fn('whatsapp-webhook')
  if (!webhook.includes('copiarMidiaDaMensagem') || !webhook.includes('transcreverMensagem')) falhas.push('whatsapp-webhook precisa copiar a mídia recebida e transcrever todo áudio')
  if (webhook.indexOf('guardarMidiasRecebidas(db, midias)') < webhook.indexOf('acionarAgente(String(gravada)')) falhas.push('whatsapp-webhook precisa avisar o agente antes de copiar a mídia')
  if (!fn('whatsapp-send').includes('media_path: mediaPath')) falhas.push('whatsapp-send precisa gravar media_path do anexo')
  if (!fn('orcamento-pdf').includes('media_path: path ?')) falhas.push('orcamento-pdf precisa gravar media_path do PDF')
  if (!fn('produto-fotos').includes('media_path: `${BUCKET}/${f.arquivo}`')) falhas.push('produto-fotos precisa gravar media_path da foto')
  if (!fn('produto-opcoes').includes('media_path: `${BUCKET}/${arquivo}`')) falhas.push('produto-opcoes precisa gravar media_path da foto')
  const media = fn('whatsapp-media')
  if (!media.includes("modo') === 'url'") || !media.includes('createSignedUrl')) falhas.push('whatsapp-media precisa do modo url com URL assinada')
  if (!existsSync(join(raiz, 'supabase/functions/audio-transcrever/index.ts'))) falhas.push('audio-transcrever não existe')
  const mv = readFileSync(join(raiz, 'src/features/inbox/MediaView.tsx'), 'utf8')
  for (const marca of ['fetchMediaLink', 'Lightbox', 'transcricao', 'VELOCIDADES', 'application/pdf']) if (!mv.includes(marca)) falhas.push(`MediaView perdeu "${marca}"`)
}
// Retorno combinado (06/12/2026): cliente marca o dia de fechar e a gente chama no início dele, na IA ou no modo manual
{
  const mr = readFileSync(join(raiz, 'supabase/migrations/20261231000044_retorno_agendado.sql'), 'utf8')
  for (const marca of ['retornos_agendados', 'retorno_extrair_data', 'messages_retorno_auto', 'followup_montar_retorno', "'RETORNO'", 'retorno_combinado',
    'alertado_', 'retorno_agendar', 'retorno_cancelar', 'retornos_agendados_um_pendente']) {
    if (!mr.includes(marca)) falhas.push(`migration do retorno combinado perdeu "${marca}"`)
  }
  if (!readFileSync(join(raiz, 'src/features/inbox/ChatPanel.tsx'), 'utf8').includes('RetornoBotao')) falhas.push('ChatPanel perdeu o botão Marcar retorno')
}
// Lote 6 (dezembro): recuperação com no máximo 3 toques, motivo da trava e limpeza sem_resposta_ciclo
{
  const m6 = ['20261231000023_lote6_recuperacao_3_toques.sql', '20261231000024_lote6_ajustes_sequencia.sql', '20261231000025_lote6_trava_palavras_inteiras.sql']
    .map((f) => readFileSync(join(raiz, 'supabase/migrations', f), 'utf8')).join('\n')
  for (const marca of ['lote6_conversa_ativa', 'lote6_q_depois_do_preco', 'lote6_ancora_recente', 'lote6_sequencia', 'limite_3_toques', 't1_fora_de_1a2h',
    'sem_resposta_ciclo', 'messages_rec_trava', 'followup_fila_rec_toque', 'recuperacao-limpar-ciclo', 'proativas_hoje', 'marketing_pausado', 'UTILITY']) {
    if (!m6.includes(marca)) falhas.push(`migrations do Lote 6 perderam "${marca}"`)
  }
  // o balcão é ponto de retirada, nunca "loja"; e nenhum texto de toque cita SKU, custo ou piso
  const textos = [...m6.matchAll(/'([^'\n]{30,})'/g)].map((x) => x[1]).filter((t) => /Praça Sete|Rua Rio de Janeiro/.test(t))
  if (!textos.length) falhas.push('Lote 6: os toques precisam citar o balcão da Praça Sete')
  for (const t of textos) if (/\bloja\b/i.test(t)) falhas.push(`Lote 6: o balcão não é loja ("${t.slice(0, 60)}...")`)
  const ord = readFileSync(join(raiz, 'src/lib/orders.ts'), 'utf8')
  if (!ord.includes('TICKET_GRANDE') || !ord.includes('motivo_trava') || !ord.includes('recuperacao_toque')) falhas.push('orders.ts perdeu o tipo do Lote 6 (motivo_trava, recuperacao_toque, TICKET_GRANDE)')
  const filtros = readFileSync(join(raiz, 'src/features/orders/useOrderFilters.ts'), 'utf8')
  if (!filtros.includes('Tickets grandes travados') || !filtros.includes('travadosGrandes')) falhas.push('Kanban perdeu o filtro "Tickets grandes travados"')
  if (!readFileSync(join(raiz, 'src/features/orders/OrderCardView.tsx'), 'utf8').includes('Travou:')) falhas.push('card do pedido perdeu o selo "Travou"')
}
// Lote 7 (dezembro): Pix direto pela chave (taxa 0, só o dono confirma, caminho único, conciliação só sugere)
{
  const m7 = readFileSync(join(raiz, 'supabase/migrations/20261231000026_lote7_pix_direto.sql'), 'utf8')
  for (const marca of ["when m = 'pix_direto' then 'pix_direto'", "'pix_direto', jsonb_build_object('pct', 0, 'fixo', 0)", 'pix_direto_eventos_confirmado_pedido',
    'pix_direto_eventos_confirmado_mp', "private.confirmar_pagamento(p_order, 'manual', 'pix_direto'", 'pix_direto_confirmado', "'ja_pago'",
    'pagamento@suagraficabh.com.br', 'comprovante', 'janela_aberta']) {
    if (!m7.includes(marca)) falhas.push(`migration do Lote 7 perdeu "${marca}"`)
  }
  // confirmar e sugerir são só do dono; nada do Pix direto aberto ao anon
  const corpo = (fn: string) => m7.slice(m7.indexOf(`function public.${fn}(`), m7.indexOf('$function$;', m7.indexOf(`function public.${fn}(`)))
  for (const fn of ['pix_direto_confirmar', 'pix_direto_sugestoes', 'pix_direto_sugestao_descartar']) {
    if (!corpo(fn).includes('private.is_admin()')) falhas.push(`${fn} precisa exigir private.is_admin()`)
  }
  if (/to\s+[^;]*\banon\b/i.test(m7.split('\n').filter((l) => /^\s*grant/i.test(l)).join('\n'))) falhas.push('Lote 7: nenhuma função do Pix direto pode ser liberada ao anon')
  // conciliação só sugere: a função de sugestões nunca escreve em orders/pagamentos
  if (/update\s+public\.orders|insert\s+into\s+public\.pagamentos/i.test(corpo('pix_direto_sugestoes'))) falhas.push('pix_direto_sugestoes não pode baixar pedido sozinha')
  if (/—/.test(corpo('pix_direto_mensagem'))) falhas.push('mensagem do Pix não pode ter travessão')
  const pix = readFileSync(join(raiz, 'src/features/orders/PixDireto.tsx'), 'utf8')
  for (const marca of ['pix_direto_mensagem', 'pix_direto_registrar_envio', 'pix_direto_confirmar', 'pix_direto_sugestoes', 'janela_aberta', "profile?.role === 'admin'"]) {
    if (!pix.includes(marca)) falhas.push(`PixDireto.tsx perdeu "${marca}"`)
  }
  if (!readFileSync(join(raiz, 'src/features/inbox/ChatPanel.tsx'), 'utf8').includes('<PixDiretoAcoes')) falhas.push('Inbox perdeu os botões de Pix direto')
  if (!readFileSync(join(raiz, 'src/features/orders/OrderDrawer.tsx'), 'utf8').includes('<PixDiretoAcoes')) falhas.push('detalhe do pedido perdeu os botões de Pix direto')
  if (!readFileSync(join(raiz, 'src/pages/Payments.tsx'), 'utf8').includes('<PixConciliacao')) falhas.push('/pagamentos perdeu a conciliação de Pix')
}
// Lote 8 (dezembro): Hub de Pedidos, PDF com Ref./SKU, prazo do acabamento somado e arte sempre no mesmo link
{
  const m8 = readFileSync(join(raiz, 'supabase/migrations/20261231000027_lote8_pdf_sku_prazo_acabamento.sql'), 'utf8')
  for (const marca of ["'sku', i.sku", 'acabamento_dias_adicionais', 'private.prazo_frase_data(v_frase, v_pronto)', 'private.orcamento_skus_da_linha', 'public.add_business_days(v_pronto, v_dias_acab)', "lock_timeout"]) {
    if (!m8.includes(marca)) falhas.push(`migration do Lote 8 (PDF) perdeu "${marca}"`)
  }
  if (/custo|piso|margem|fornecedor/i.test(m8.slice(m8.indexOf('v_doc := jsonb_build_object('), m8.indexOf("return v_doc ||")))) falhas.push('Lote 8: o documento público do orçamento não pode ter custo, piso, margem nem fornecedor')
  if (/grant[^;]*(prazo_frase_data|orcamento_skus_da_linha)[^;]*(anon|authenticated)/i.test(m8)) falhas.push('Lote 8: funções privadas novas não podem ir para anon/authenticated')
  const html = readFileSync(join(raiz, 'supabase/functions/_shared/orcamento-html.ts'), 'utf8')
  if (!html.includes('Ref./SKU: <b>${esc(ref)}</b>')) falhas.push('PDF do orçamento perdeu o Ref./SKU escapado por linha')
  if (/dia útil do acabamento/.test(html)) falhas.push('PDF voltou a mostrar "(+ N dia útil do acabamento)"')
  const a8 = readFileSync(join(raiz, 'supabase/migrations/20261231000028_lote8_arte_pedido_manual.sql'), 'utf8')
  for (const marca of ["'sem_itens'", 'public.pedido_sincronizar_orcamento(p_order)', "if o.stage in ('novo', 'cotando', 'arte_sem_pagamento') then"]) {
    if (!a8.includes(marca)) falhas.push(`migration do Lote 8 (arte) perdeu "${marca}"`)
  }
  if (/checkout_token\s*(:=|=\s*(gen_random|encode|md5))/i.test(a8)) falhas.push('Lote 8: publicar a arte nunca gera token/link novo')
  const prev = readFileSync(join(raiz, 'src/features/orders/ArtePreviaCheckout.tsx'), 'utf8')
  if (!prev.includes("'novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'prova'") || !prev.includes('podeSubirArte')) falhas.push('ArtePreviaCheckout perdeu o pedido manual (Novo/Cotando) com arte')
  if (!prev.includes('urlCheckout(p.token)') || !prev.includes("supabase.from('orders').select('checkout_token')")) falhas.push('a arte precisa sair sempre no checkout_token do pedido')
  const hub = readFileSync(join(raiz, 'src/lib/pedidos-hub.ts'), 'utf8')
  for (const marca of ["art_status === 'aprovada'", '!o.supplier_order_no?.trim()', 'supplier_order_no', 'wa_id', 'i.code']) {
    if (!hub.includes(marca)) falhas.push(`Hub de Pedidos perdeu "${marca}"`)
  }
  const pg = readFileSync(join(raiz, 'src/pages/Orders.tsx'), 'utf8')
  for (const marca of ["{ v: 'rodar', label: 'Pronto para rodar' }", '<JanelaBadge', '<NumeroFornecedor', 'casaBusca(o, busca)', 'baixarArteAprovada']) {
    if (!pg.includes(marca)) falhas.push(`/pedidos perdeu "${marca}"`)
  }
  if (!readFileSync(join(raiz, 'src/features/orders/OrderCardView.tsx'), 'utf8').includes('<JanelaBadge')) falhas.push('card do pedido perdeu o badge da janela de 24 h')
  if (!readFileSync(join(raiz, 'src/hooks/orders.ts'), 'utf8').includes('last_inbound_at,ad_window_until')) falhas.push('ORDER_SELECT precisa trazer a janela (last_inbound_at e ad_window_until)')
}
// Lote 9 (dezembro): Kanban para alto volume (carga server-side, funil, ordenação, busca e card rico)
{
  const m9 = readFileSync(join(raiz, 'supabase/migrations/20261231000029_lote9_kanban_volume.sql'), 'utf8')
  for (const marca of ['public.kanban_pedidos(', 'public.kanban_resumo(', 'security invoker', 'supplier_order_no', 'i.code', 'c.wa_id', "'sg-'", 'lock_timeout', 'orders_kanban_etapa_criado_idx']) {
    if (!m9.includes(marca)) falhas.push(`migration do Lote 9 perdeu "${marca}"`)
  }
  if (/security definer/i.test(m9)) falhas.push('Lote 9: as funções do Kanban precisam ser SECURITY INVOKER (o RLS de pedidos continua valendo)')
  if (/grant[^;]*kanban_(pedidos|resumo)[^;]*\banon\b/i.test(m9)) falhas.push('Lote 9: kanban_pedidos/kanban_resumo não podem ir para anon')
  const kb = readFileSync(join(raiz, 'src/pages/Kanban.tsx'), 'utf8')
  for (const marca of ['useKanbanPedidos', 'useKanbanResumo', 'FUNIS.map', 'ORDENS.map', 'ordenarPedidos(lista, ordem)', 'carregarMais', 'ETAPAS_FINAIS', "usePreferenciaUsuario<Funil>('funil'", 'Tickets grandes travados', 'nº do fornecedor']) {
    if (!kb.includes(marca)) falhas.push(`Kanban perdeu "${marca}"`)
  }
  if (/useOrders\(\)/.test(kb)) falhas.push('Kanban voltou a baixar todos os pedidos (useOrders); use kanban_pedidos')
  const card = readFileSync(join(raiz, 'src/features/orders/OrderCardView.tsx'), 'utf8')
  for (const marca of ['<JanelaBadge', 'Travou:', 'Toque {order.recuperacao_toque}/3', 'formatBRL(order.fin.total)', 'origemCurta(order)', 'slaNivel(order, settings)', 'pedidoNumero(order)', '<SkuBadge', '/inbox/${order.conversation.id}']) {
    if (!card.includes(marca)) falhas.push(`card do Kanban perdeu "${marca}"`)
  }
  if (!readFileSync(join(raiz, 'src/features/orders/useOrderFilters.ts'), 'utf8').includes('casaBusca(o, q)')) falhas.push('busca do Kanban precisa usar casaBusca (SG, telefone, SKU e nº do fornecedor)')
  if (!readFileSync(join(raiz, 'src/hooks/orders.ts'), 'utf8').includes("setQueriesData<unknown>({ queryKey: ['orders'] }")) falhas.push('mover card precisa atualizar todas as consultas de pedidos (Kanban paginado)')
}
// Lote 10 (dezembro): checkout /pagar mobile-first, Pix sem e-mail/CPF antes, confiança colada ao botão
{
  const m10 = readFileSync(join(raiz, 'supabase/migrations/20261231000031_lote10_checkout_nf_depois.sql'), 'utf8')
  for (const marca of ['public.checkout_salvar_nota(', 'private.checkout_pedido(p_token)', "'nf_dados_salvos'", 'from public, anon, authenticated', 'to service_role']) {
    if (!m10.includes(marca)) falhas.push(`migration do Lote 10 perdeu "${marca}"`)
  }
  const proc = readFileSync(join(raiz, 'supabase/functions/checkout-mp-processar/index.ts'), 'utf8')
  if (proc.includes('Faltam seus dados (nome, e-mail e CPF/CNPJ)')) falhas.push('Lote 10: o Pix não pode exigir e-mail e CPF antes de gerar')
  for (const marca of ['resolverPagador(entrada.tipo', "'X-meli-session-id': device", 'validar_antes_de_cobrar', 'registrarObjeto(db, p, cfg.modo)']) {
    if (!proc.includes(marca)) falhas.push(`checkout-mp-processar perdeu "${marca}"`)
  }
  const cd10 = readFileSync(join(raiz, 'supabase/functions/checkout-dados/index.ts'), 'utf8')
  if (!cd10.includes("case 'nota':") || !cd10.includes("rpc('checkout_salvar_nota'")) falhas.push('checkout-dados precisa da ação nota (NF opcional, também depois de pago)')
  const chk = readFileSync(join(raiz, 'ecommerce/components/pagar/CheckoutCliente.tsx'), 'utf8')
  for (const marca of ["useState<'pix' | 'cartao'>('pix')", '<Confianca />', '<DadosNota', 'id="pagamento"', '<PreviaArte', 'overflow-x-hidden']) {
    if (!chk.includes(marca)) falhas.push(`checkout /pagar perdeu "${marca}"`)
  }
  if (/dadosOk|Preencha e salve os seus dados/.test(chk)) falhas.push('Lote 10: o pagamento não pode ficar travado esperando os dados do cliente')
  const conf = readFileSync(join(raiz, 'ecommerce/components/pagar/Confianca.tsx'), 'utf8')
  for (const marca of ['SITE.cnpj', 'Ponto de retirada', 'Arte aprovada por você antes de imprimir', 'Mercado Pago']) {
    if (!conf.includes(marca)) falhas.push(`bloco de confiança perdeu "${marca}"`)
  }
  if (/\bloja\b/i.test(conf)) falhas.push('o balcão é ponto de retirada, nunca "loja"')
  const cartao = readFileSync(join(raiz, 'ecommerce/components/pagar/PagamentoCartao.tsx'), 'utf8')
  if (!cartao.includes('carregarSeguranca()') || !cartao.includes('device_id: await lerDeviceId()') || !readFileSync(join(raiz, 'ecommerce/lib/pagar.ts'), 'utf8').includes('security.js')) falhas.push('cartão precisa manter o security.js (lib/pagar.ts) e o device_id (X-meli-session-id)')
  if (!readFileSync(join(raiz, 'ecommerce/components/pagar/Confirmado.tsx'), 'utf8').includes('<DadosNota')) falhas.push('tela de sucesso precisa pedir os dados da nota fiscal')
  if (!readFileSync(join(raiz, 'ecommerce/components/pagar/PreviaArte.tsx'), 'utf8').includes("marca d&apos;água")) falhas.push('prévia da arte precisa avisar da marca d\'água')
}
// Lote 11 (dezembro): Inbox estilo WhatsApp Web (gaveta do perfil, galeria, busca e respostas rápidas)
{
  const m11 = readFileSync(join(raiz, 'supabase/migrations/20261231000032_lote11_inbox_whatsapp_web.sql'), 'utf8')
  for (const marca of ['public.conversa_buscar(', 'security invoker', 'extensions.unaccent', "meta ->> 'transcricao'", 'add column if not exists avatar_path', "'contato-avatares', 'contato-avatares', false", 'private.is_staff()', 'on conflict (shortcut) do nothing', 'lock_timeout', "('retirada',", "('garantia-arte',", "('logo',", "('pix',", 'pagamento@suagraficabh.com.br', '58.481.181/0001-03', 'Rua Rio de Janeiro, 462, 22º andar, Sala 2217, Edifício Helena Passig, Praça Sete, Centro, Belo Horizonte', 'comprovante']) {
    if (!m11.includes(marca)) falhas.push(`migration do Lote 11 perdeu "${marca}"`)
  }
  if (/security definer/i.test(m11)) falhas.push('Lote 11: conversa_buscar precisa ser SECURITY INVOKER (o RLS de messages vale)')
  if (/grant[^;]*conversa_buscar[^;]*\banon\b/i.test(m11)) falhas.push('Lote 11: conversa_buscar não pode ir para anon')
  if (/\bloja\b/i.test(m11.slice(m11.indexOf('insert into public.quick_replies')))) falhas.push('Lote 11: o balcão é ponto de retirada, nunca "loja" (respostas rápidas)')
  const chat = readFileSync(join(raiz, 'src/features/inbox/ChatPanel.tsx'), 'utf8')
  for (const marca of [
    // Lote 11
    '<PerfilDrawer', '<AvatarContato', "abrirPerfil('perfil')", 'useBuscaConversa', 'navegarOcorrencia', 'data-msg-id={m.id}', '<DestaqueContext.Provider', 'aria-label="Respostas rápidas"', '<PainelRespostas', 'inserirResposta(atual, r.body)', 'aria-label="Buscar na conversa"',
    // preservados (Lotes 5, 7 e anteriores): Pix direto, envio otimista, janela 24h/72h, IA/Humano, "/" e template
    '<PixDiretoAcoes', 'tmp-${Date.now()}', 'Janela de {win.kind} aberta', 'win.kind === \'72h\'', 'Assumir conversa', 'Devolver para a IA', 'takeOver', 'giveBack', "text.startsWith('/')", '<ReabrirJanela', '<TemplatePicker', 'aria-label="Anexar arquivo"',
  ]) {
    if (!chat.includes(marca)) falhas.push(`ChatPanel perdeu "${marca}"`)
  }
  // o botão de respostas rápidas fica logo depois do anexo
  if (chat.indexOf('aria-label="Respostas rápidas" aria-expanded') < chat.indexOf('aria-label="Anexar arquivo"')) falhas.push('o botão ⚡ Respostas rápidas fica ao lado (depois) do anexo')
  const mv = readFileSync(join(raiz, 'src/features/inbox/MediaView.tsx'), 'utf8')
  for (const marca of ['export function Lightbox', 'export function VisualizadorPdf', 'export function PlayerAudio', 'export function Transcricao', 'VELOCIDADES', 'Visualizar PDF', 'Aumentar zoom', 'Baixar', 'Abrir', 'export function MiniaturaMidia', 'export function LinhaDocumento', 'export function LinhaAudio', '<Destacado texto={texto} />']) {
    if (!mv.includes(marca)) falhas.push(`MediaView perdeu "${marca}"`)
  }
  const pd = readFileSync(join(raiz, 'src/features/inbox/PerfilDrawer.tsx'), 'utf8')
  for (const marca of ['value="perfil"', 'value="midias"', 'value="documentos"', 'value="audios"', '<MiniaturaMidia', '<LinhaDocumento', '<LinhaAudio', 'useTrocarAvatar', 'linkWaMe(contact.wa_id)', 'useOrcamentosDoContato', '/kanban?pedido=', '<ContactPanel', 'contact.document', 'contact.email', 'Origem']) {
    if (!pd.includes(marca)) falhas.push(`gaveta do perfil perdeu "${marca}"`)
  }
  const hk = readFileSync(join(raiz, 'src/hooks/inbox.ts'), 'utf8')
  for (const marca of ["rpc('conversa_buscar'", "from(BUCKET_AVATAR).createSignedUrl", "'contato-avatares'", "from('quick_replies').update(", "from('quick_replies').insert(", "from('quick_replies').delete()"]) {
    if (!hk.includes(marca)) falhas.push(`hooks da Inbox perderam "${marca}"`)
  }
  if (!readFileSync(join(raiz, 'src/features/inbox/MessageBubble.tsx'), 'utf8').includes('<Destacado')) falhas.push('a busca precisa destacar o trecho no balão da mensagem')
}
// Lote 12 (dezembro): design system claro/escuro, navegação mobile e preservação dos Lotes 1 a 11
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const css = ler('src/index.css')
  const tw = ler('tailwind.config.js')
  const html = ler('index.html')
  const tema = ler('src/lib/theme.ts')
  const layout = ler('src/components/Layout.tsx')
  const toggle = ler('src/components/ThemeToggle.tsx')
  const sheet = ler('src/components/ui/sheet.tsx')
  // tokens semânticos nos dois temas
  if (!/darkMode:\s*'class'/.test(tw)) falhas.push("Lote 12: tailwind precisa de darkMode: 'class'")
  for (const t of ['elevated', 'overlay']) if (!tw.includes(`${t}:`)) falhas.push(`Lote 12: tailwind perdeu o token ${t}`)
  const escuro = css.slice(css.indexOf('.dark {'))
  if (!css.includes('.dark {')) falhas.push('Lote 12: index.css sem o bloco .dark')
  for (const tk of ['--background', '--foreground', '--card', '--elevated', '--primary', '--secondary', '--muted-foreground', '--border', '--input', '--ring', '--destructive', '--success', '--warning', '--sidebar', '--overlay']) {
    if (!css.includes(`${tk}:`)) falhas.push(`Lote 12: token ${tk} sumiu do tema claro`)
    if (!escuro.includes(`${tk}:`)) falhas.push(`Lote 12: token ${tk} sumiu do tema escuro`)
  }
  if (!css.includes('--background: 220 14% 97%')) falhas.push('Lote 12: fundo claro deve ser #F5F6F8')
  if (!escuro.includes('--background: 225 24% 6%') || !escuro.includes('--card: 225 24% 10%')) falhas.push('Lote 12: fundo escuro #0B0D12 e superfície #13161F')
  for (const cor of ['--brand-cyan: #00a6d6', '--brand-magenta: #e6007e', '--brand-yellow: #ffd500', '--brand-ink: #171717']) if (!css.includes(cor)) falhas.push(`Lote 12: paleta oficial do Brandkit perdeu ${cor}`)
  if (!css.includes("input:not([type='checkbox']):not([type='radio']), select, textarea { font-size: 16px !important; }")) falhas.push('Lote 12: campos com 16 px no celular (sem zoom no iPhone)')
  // sem cores fora da paleta (laranja, âmbar etc.) nas telas do CRM
  const telas: string[] = []
  const varrer = (d: string) => { for (const e of readdirSync(join(raiz, d), { withFileTypes: true })) { const p = `${d}/${e.name}`; if (e.isDirectory()) varrer(p); else if (/\.tsx?$/.test(e.name)) telas.push(p) } }
  varrer('src')
  for (const f of telas) {
    const m = ler(f).match(/\b(?:bg|text|border|ring)-(?:amber|orange|emerald|rose|violet|zinc|sky|slate|lime|fuchsia)-\d{2,3}\b/)
    if (m) falhas.push(`Lote 12: ${f} usa cor fora da paleta (${m[0]}); use os tokens da marca`)
  }
  // tema aplicado antes da renderização, salvo no navegador
  if (!tema.includes("THEME_STORAGE_KEY = 'sgbh.tema'")) falhas.push('Lote 12: a chave do tema é sgbh.tema')
  for (const p of ["'claro'", "'escuro'", "'sistema'", 'prefers-color-scheme: dark', 'localStorage.setItem(THEME_STORAGE_KEY']) if (!tema.includes(p)) falhas.push(`Lote 12: theme.ts perdeu ${p}`)
  const scriptTema = html.indexOf("localStorage.getItem('sgbh.tema')")
  if (scriptTema < 0 || scriptTema > html.indexOf('/src/main.tsx')) falhas.push('Lote 12: o script do tema precisa rodar no <head> antes do app (sem flash)')
  if (!html.includes('viewport-fit=cover')) falhas.push('Lote 12: viewport-fit=cover para a área segura do iPhone')
  // alternador no desktop (sidebar), no menu da conta e no celular (menu Mais)
  if ((layout.match(/<ThemeToggle/g) ?? []).length < 3) falhas.push('Lote 12: alternador de tema na sidebar, no menu da conta e no menu Mais do celular')
  for (const p of ['role="radiogroup"', 'aria-checked={ativo}', "'Claro'", "'Escuro'", "'Sistema'", 'min-h-11']) if (!toggle.includes(p)) falhas.push(`Lote 12: ThemeToggle perdeu ${p}`)
  // logo oficial adaptado ao fundo
  const logo = ler('src/components/brand/Logo.tsx')
  if (!logo.includes("onDark ? 'text-white' : 'text-ink'") || !logo.includes('®')) falhas.push('Lote 12: logo horizontal do Brandkit (BH® e versão para fundo escuro)')
  // navegação inferior na zona do polegar
  for (const rota of ["to: '/inbox'", "to: '/kanban'", "to: '/pedidos'", "to: '/financeiro'"]) if (!layout.includes(rota)) falhas.push(`Lote 12: barra inferior perdeu ${rota}`)
  for (const p of ['aria-label="Navegação rápida"', 'pb-safe', 'h-16', 'Mais', 'md:hidden', 'aria-label="Fechar menu"']) if (!layout.includes(p)) falhas.push(`Lote 12: navegação mobile perdeu ${p}`)
  if (!css.includes('.pb-safe { padding-bottom: env(safe-area-inset-bottom); }')) falhas.push('Lote 12: utilitário pb-safe (área segura)')
  // gavetas e modais em tela cheia/folha no celular, com fechar visível e ação presa ao rodapé
  for (const p of ['h-dvh-full', 'pt-safe', 'pb-safe', 'aria-label="Fechar"', 'data-modal-corpo', 'rounded-t-2xl', 'overflow-y-auto']) if (!sheet.includes(p)) falhas.push(`Lote 12: Sheet/Modal perdeu ${p}`)
  if (!css.includes('[data-modal-corpo] > .flex.justify-end:last-child') || !css.includes('position: sticky')) falhas.push('Lote 12: botões finais do modal presos ao rodapé')
  if (!css.includes('height: 100dvh')) falhas.push('Lote 12: altura 100dvh no celular')
  // tabelas largas viram cartões abaixo de 768 px
  if (!css.includes('.tabela-cards') || !css.includes('content: attr(data-rotulo)')) falhas.push('Lote 12: CSS tabela-cards')
  for (const f of ['src/pages/Orders.tsx', 'src/pages/Payments.tsx']) {
    const s = ler(f)
    if (!s.includes('tabela-cards')) falhas.push(`Lote 12: ${f} sem tabela responsiva em cartões`)
    if (/className="w-full min-w-\[/.test(s)) falhas.push(`Lote 12: ${f} com largura mínima fixa no celular (use md:min-w-...)`)
    if (!s.includes('data-rotulo="Cliente"')) falhas.push(`Lote 12: ${f} sem rótulos nas células dos cartões`)
  }
  // checkout público sempre claro
  if (!ler('ecommerce/app/globals.css').includes(':root { color-scheme: light; }')) falhas.push('Lote 12: a loja e o /pagar ficam em tema claro')
  if (!ler('ecommerce/app/pagar/[token]/page.tsx').includes("colorScheme: 'light'")) falhas.push('Lote 12: /pagar/<token> sempre em tema claro')
  // preservação dos Lotes 6 a 11
  const card = ler('src/features/orders/OrderCardView.tsx')
  for (const p of ['Travou: ', 'Toque {order.recuperacao_toque}/3', '<JanelaBadge']) if (!card.includes(p)) falhas.push(`Lote 12 quebrou o card do Kanban: ${p}`)
  if (!ler('src/hooks/kanban.ts').includes("rpc('kanban_pedidos'")) falhas.push('Lote 12 quebrou a carga server-side do Kanban (Lote 9)')
  if (!ler('src/pages/Orders.tsx').includes('<JanelaBadge')) falhas.push('Lote 12 quebrou o badge de janela no Hub /pedidos (Lote 8)')
  if (!ler('src/features/inbox/ChatPanel.tsx').includes('<PixDiretoAcoes')) falhas.push('Lote 12 quebrou o Pix direto (Lote 7)')
}
// Lote Final (04/12/2026): abertura humana, nome limpo, rajada, vigia de silêncio, resumo diário e higiene
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const mLF = readFileSync(join(raiz, 'supabase/migrations/20261231000035_lote_final_amarracao.sql'), 'utf8')
  for (const marca of ["lock_timeout = '3s'", 'private.nome_humano', 'private.saudacao_corrigir', 'private.saida_abertura_limpar', 'abertura_humanizada', 'rodada_rajada_concluida', 'reprocessar_dispensado', "'lead_sem_resposta'", 'painel_ultimas_24h', 'resumo_diario_enviar', "'30 11 * * *'", '_ler', 'private.is_admin()']) {
    if (!mLF.includes(marca)) falhas.push(`migration do Lote Final perdeu "${marca}"`)
  }
  for (const marca of ['regra do Lote Final, vale sobre qualquer regra anterior de abertura', 'nunca na abertura', 'nome não informado', 'em MEIA frase']) {
    if (!wf2.includes(marca)) falhas.push(`WF2 perdeu a abertura humana do Lote Final ("${marca}")`)
  }
  if (!readFileSync(join(raiz, 'supabase/migrations/20261231000036_lote_final_pronto_rodar.sql'), 'utf8').includes("'pronto_rodar'")) falhas.push('painel_ultimas_24h perdeu o Pronto p/ Rodar')
  if (!ler('supabase/functions/proativo-enviar/index.ts').includes('duplicado: true')) falhas.push('proativo-enviar perdeu o bloqueio de repetição (Lote Final)')
  if (!ler('supabase/functions/_shared/alertas.ts').includes("'resumo_diario'")) falhas.push('alertas.ts perdeu o resumo diário (Lote Final)')
  if (!ler('src/pages/Dashboard.tsx').includes('<Ultimas24h') || !ler('src/hooks/painel.ts').includes("rpc('painel_ultimas_24h')")) falhas.push('Painel perdeu o card Últimas 24 h (Lote Final)')
}
// Auditoria da Laura (04/12/2026): memória da conversa no contexto (caso Mayara), saudação pela memória e conflitos de regra
{
  const mAud = readFileSync(join(raiz, 'supabase/migrations/20261231000038_auditoria_laura_memoria_saudacao.sql'), 'utf8')
  for (const marca of ["lock_timeout = '5s'", 'private.agente_historico_janela', 'private.agente_memoria', 'private.msg_cumprimento', 'private.saida_resaudacao_limpar', 'private.prazo_urgente_alertar', "'prazo_urgente'", 'saida_resaudacao_removida', 'agente_contexto_pre_aud', 'agente_saida_segura_pre_aud']) {
    if (!mAud.includes(marca)) falhas.push(`migration da auditoria da Laura perdeu "${marca}"`)
  }
  for (const marca of ['Regra saudação e conflitos (auditoria)', 'c.memoria && c.memoria.ja_respondeu', 'SAUDAÇÃO: conversa em andamento', 'PRAZO URGENTE (auditoria 04/12', 'CRACHÁ + CORDÃO (auditoria 04/12)', 'oferta_anuncio']) {
    if (!wf2.includes(marca)) falhas.push(`WF2 perdeu a regra da auditoria da Laura ("${marca}")`)
  }
  if (!readFileSync(join(raiz, 'supabase/tests/auditoria_laura.sql'), 'utf8').includes('Mayara')) falhas.push('teste SQL da auditoria perdeu o cenário Mayara')
}
// Catálogo oficial em PDF (05/12/2026): arquivo no repositório, botão da Inbox, envio único da Laura e travas no banco
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const pdfPath = join(raiz, 'public/catalogo/Catalogo_Sua_Grafica_BH.pdf')
  if (!existsSync(pdfPath)) falhas.push('catálogo em PDF sumiu de public/catalogo')
  else {
    const pdf = readFileSync(pdfPath)
    // v2 (vitrine fotográfica): até 5 MB, o limite do bucket público `catalogo`
    if (pdf.byteLength >= 5 * 1024 * 1024) falhas.push(`catálogo em PDF passou de 5 MB (${pdf.byteLength} bytes)`)
    const txt = pdf.toString('latin1')
    const paginas = (txt.match(/\/Type\s*\/Page[^s]/g) ?? []).length
    if (paginas < 26 || paginas > 34) falhas.push(`catálogo em PDF com ${paginas} páginas (o combinado é 22 a 28 de vitrine + 5 fixas)`)
  }
  // vitrine: 120 a 160 produtos, todos com foto própria (sem repetir), nome e linha curta, nas 10 seções
  {
    const vit = JSON.parse(ler('scripts/catalogo/vitrine.json')) as { id: string; produtos: { nome: string; linha: string; foto: string }[]; extras: string[] }[]
    const prods = vit.flatMap((s) => s.produtos)
    if (vit.length !== 10) falhas.push(`vitrine do catálogo com ${vit.length} seções (são 10)`)
    if (prods.length < 120 || prods.length > 160) falhas.push(`vitrine do catálogo com ${prods.length} produtos (o combinado é 120 a 160)`)
    if (new Set(prods.map((p) => p.foto)).size !== prods.length) falhas.push('vitrine do catálogo com foto repetida')
    if (new Set(prods.map((p) => p.nome)).size !== prods.length) falhas.push('vitrine do catálogo com produto repetido')
    for (const p of prods) {
      if (!p.nome || !p.linha || !/^[0-9a-f]{2}\/[0-9a-f]{32}\.jpg$/.test(p.foto)) falhas.push(`card do catálogo incompleto: ${p.nome}`)
      if (/r\$|\d+,\d{2}\b|revend|seu cliente|\b20(1[7-9]|2[0-5])\b|sku/i.test(`${p.nome} ${p.linha}`)) falhas.push(`card do catálogo com preço, SKU, data velha ou revenda: ${p.nome}`)
    }
    const camp = vit.find((s) => s.id === 'eventos')?.produtos.slice(0, 2).map((p) => p.nome).join(' + ')
    if (camp !== 'Crachá em PVC + Cordão Personalizado') falhas.push(`abertura de Eventos deve ser Crachá + Cordão (está "${camp}")`)
  }
  const gerador = ler('scripts/catalogo/gerar-catalogo-pdf.cjs').toLowerCase()
  for (const proibido of ['revenda', 'revender', 'oferecer ao seu cliente', 'arte do seu cliente', 'r$ ']) {
    if (gerador.includes(proibido) || ler('scripts/catalogo/vitrine.json').toLowerCase().includes(proibido)) falhas.push(`gerador do catálogo contém "${proibido}" (linguagem de cliente final, sem preço)`)
  }
  const mCat = ler('supabase/migrations/20261231000039_catalogo_pdf_envio.sql')
  for (const marca of ["lock_timeout = '5s'", 'catalogo_envios_laura_unico', 'catalogo_envio_reservar', 'catalogo_envio_concluir', "'negociacao_ativa'", "'opt_out'", "'cliente_irritado'", "'sem_despedida'", "'janela_fechada'", 'private.msg_desistencia_educada']) {
    if (!mCat.includes(marca)) falhas.push(`migration do catálogo perdeu "${marca}"`)
  }
  const botao = ler('src/features/inbox/CatalogoBotao.tsx')
  for (const marca of ['Disponível apenas com janela aberta', 'catalogo: true', 'min-h-11', 'Enviar o catálogo?']) {
    if (!botao.includes(marca)) falhas.push(`botão Catálogo da Inbox perdeu "${marca}"`)
  }
  if (!ler('src/features/inbox/ChatPanel.tsx').includes('<CatalogoBotao')) falhas.push('ChatPanel perdeu o botão Catálogo')
  if (!ler('supabase/functions/whatsapp-send/index.ts').includes('input.catalogo === true')) falhas.push('whatsapp-send perdeu o modo catálogo')
  if (!existsSync(join(raiz, 'supabase/functions/catalogo-enviar/index.ts'))) falhas.push('Edge Function catalogo-enviar não existe')
  if (!ler('supabase/functions/_shared/midia.ts').includes("'catalogo'")) falhas.push('whatsapp-media não aceita o bucket catalogo (MediaView não abriria o PDF)')
  if (!ler('supabase/config.toml').includes('[functions.catalogo-enviar]')) falhas.push('config.toml sem catalogo-enviar')
  for (const marca of ['Regra catálogo em PDF', 'enviar_catalogo_pdf', 'CATÁLOGO EM PDF (05/12']) {
    if (!wf2.includes(marca)) falhas.push(`WF2 perdeu a ferramenta do catálogo ("${marca}")`)
  }
  if (!ler('n8n/GBH-FERRAMENTA-despachar.json').includes('catalogo-enviar')) falhas.push('despachar não chama catalogo-enviar')
}
// Orçamento comparativo (05/12/2026) + fallback comercial da Laura
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const mComp = ler('supabase/migrations/20261231000042_orcamento_comparativo.sql')
  for (const marca of ["modo in ('padrao', 'comparativo')", 'orcamento_cenarios', 'orcamento_comparativo_salvar', 'orcamento_comparativo_escolher',
    'Escolha uma opção do comparativo antes de gerar o link de pagamento.', 'orcamento_link_permitido_pre_comp', 'preparar_link_pagamento_pre_comp',
    'orcamento_documento_pre_comp', "coalesce(q.modo, ''padrao'') = ''padrao''", 'lucro_bruto_minimo']) {
    if (!mComp.includes(marca)) falhas.push(`migration do comparativo perdeu "${marca}"`)
  }
  // orcamento_opcao_escolher (opções da Laura) segue intacta: o comparativo tem tabela própria
  if (/function public\.orcamento_opcao_escolher/i.test(mComp)) falhas.push('o comparativo não pode mexer em orcamento_opcao_escolher')
  const edge = ler('supabase/functions/orcamento-pdf/index.ts')
  for (const marca of ["doc.modo === 'comparativo'", "row.status === 'rascunho' && !comparativo", "link_motivo: 'orcamento_comparativo'", 'comparativo_vencido']) {
    if (!edge.includes(marca)) falhas.push(`orcamento-pdf perdeu a trava do comparativo ("${marca}")`)
  }
  const i = edge.indexOf("if (comparativo) return json({ ...resposta, enviado: true, link_enviado: false")
  if (i < 0 || i > edge.indexOf('const link = await enviarLinkDePagamento')) falhas.push('orcamento-pdf precisa sair antes do link de pagamento no comparativo')
  if (!ler('supabase/tests/orcamento_comparativo.sql').includes('orcamento_link_permitido bloqueia comparativo')) falhas.push('teste SQL do comparativo sumiu')
  const tab = ler('src/features/orders/OrcamentosTab.tsx')
  for (const marca of ['Escolher esta opção', 'Comparativo', 'faixaComparativo', 'A partir de']) if (!tab.includes(marca)) falhas.push(`aba Orçamentos perdeu "${marca}"`)
  // WF2: regra de fallback presente, na cadeia antes da ficha, sem mexer nas regras anteriores
  const w = JSON.parse(wf2) as { nodes: { name: string; parameters: { jsCode?: string } }[]; connections: Record<string, { main: { node: string }[][] }> }
  const fb = w.nodes.find((n) => n.name === 'Regra fallback comercial (fora do catálogo)')
  if (!fb) falhas.push('WF2 sem o nó "Regra fallback comercial (fora do catálogo)"')
  else {
    for (const marca of ['UMA busca ampliada', 'no máximo 2 alternativas', 'Só chame chamar_dono', 'PROIBIDO inventar']) if (!fb.parameters.jsCode?.includes(marca)) falhas.push(`regra de fallback perdeu "${marca}"`)
    if (w.connections['Regra catálogo em PDF']?.main?.[0]?.[0]?.node !== fb.name) falhas.push('fallback precisa vir logo depois de "Regra catálogo em PDF"')
    // Lote 3: as regras do Lote 3 entram entre o fallback e a ficha
    if (w.connections[fb.name]?.main?.[0]?.[0]?.node !== 'Regras Lote 3 (dez26)' || w.connections['Regras Lote 3 (dez26)']?.main?.[0]?.[0]?.node !== 'Regras Lote 5 (dez26)' || w.connections['Regras Lote 5 (dez26)']?.main?.[0]?.[0]?.node !== 'Regras Prospecção e diferenciais (dez26)' || w.connections['Regras Prospecção e diferenciais (dez26)']?.main?.[0]?.[0]?.node !== 'Regras Auditoria Laura (dez26)' || w.connections['Regras Auditoria Laura (dez26)']?.main?.[0]?.[0]?.node !== 'Ficha do que o cliente já respondeu') falhas.push('fallback precisa ligar em "Regras Lote 3 (dez26)", ela em "Regras Lote 5 (dez26)" e esta em "Ficha do que o cliente já respondeu"')
  }
  if (existsSync(join(raiz, 'supabase/functions/orcamento-anexo-manual')) || /orcamento-anexo-manual|orcamento_anexo_manual/.test(ler('supabase/config.toml'))) falhas.push('a função temporária orcamento-anexo-manual não pode voltar')
}
// Lote 1 (11/12/2026): link nunca vencido, orçamento sem SKU, Pix só no e-mail, sem pagamento na entrega
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m50 = ler('supabase/migrations/20261231000050_lote1_link_pix_sem_sku.sql')
  for (const marca of ['function public.checkout_link_garantir', "grant execute on function public.checkout_link_garantir(uuid, text) to service_role",
    'perform public.checkout_link_garantir(o.id, private.checkout_modo_atual(o.id))', 'oi.sku is not null', "value - 'documento'",
    "'pagamento_oficial'", "'pagamento-100-antecipado'", 'pagamento:pix_chave_errada', 'pagamento:na_entrega', 'frete:valor_inventado',
    'pagamento:confirmacao_sem_banco', 'private.agente_saida_segura_pre_l1', '\\m99 ?(pop|t[aá]xi|moto|entrega)\\M']) {
    if (!m50.includes(marca)) falhas.push(`migration do Lote 1 perdeu "${marca}"`)
  }
  // o "99" sozinho casava com centavos (R$ 83,99) e barrava preço normal
  if (/uber\|\\m99\\M/.test(m50)) falhas.push('trava de frete voltou a usar \\m99\\M (casa com centavos)')
  const m51 = ler('supabase/migrations/20261231000051_lote1_orcamento_pago_e_trava_piso.sql')
  for (const marca of ['orders_orcamento_rascunho_pago', 'v_receita >= v_min', "return 'Não foi possível conferir a trava de lucro.'"]) {
    if (!m51.includes(marca)) falhas.push(`migration complementar do Lote 1 perdeu "${marca}"`)
  }
  const proc = ler('supabase/functions/checkout-mp-processar/index.ts')
  if (!proc.includes("db.rpc('checkout_link_garantir'")) falhas.push('checkout-mp-processar precisa renovar o link por checkout_link_garantir')
  if (proc.includes('Este link de pagamento venceu. Peça um novo no WhatsApp.')) falhas.push('checkout-mp-processar voltou a recusar link vencido sem renovar')
  if (!ler('ecommerce/components/pagar/Estados.tsx').includes('Seu orçamento precisa de uma atualização')) falhas.push('tela /pagar voltou a dizer que o link venceu')
  // Pix direto e resposta rápida: nada de CNPJ como chave
  for (const f of ['src/features/orders/PixDireto.tsx', 'src/lib/aviso-operacional.ts']) if (existsSync(join(raiz, f)) && /chave[^\n]{0,40}cnpj/i.test(ler(f))) falhas.push(`${f} cita CNPJ como chave Pix`)
  // motivos de perda: as telas só oferecem os que o banco aceita
  const orc = ler('src/lib/orcamentos.ts')
  if (!/MOTIVOS_PERDA_MANUAIS: MotivoPerda\[\] = \['preco', 'prazo', 'sumiu', 'decidiu_depois', 'abandonou_checkout', 'outro'\]/.test(orc)) falhas.push('MOTIVOS_PERDA_MANUAIS diverge da lista aceita pelo banco')
  for (const f of ['src/features/orders/OrcamentosTab.tsx', 'src/features/orders/PerderPedido.tsx', 'src/features/inbox/PerderContato.tsx']) {
    if (ler(f).includes('(Object.keys(MOTIVO_PERDA) as MotivoPerda[])')) falhas.push(`${f} voltou a oferecer sem_resposta_ciclo (motivo só automático)`)
  }
  // WF2: a regra antiga mandava "vou confirmar" + chamar o dono para entrada/pagar depois
  const w = JSON.parse(wf2) as { nodes: { name: string; parameters: { jsCode?: string } }[] }
  const aud = w.nodes.find((n) => n.name === 'Regra saudação e conflitos (auditoria)')?.parameters.jsCode ?? ''
  for (const marca of ['PAGAMENTO OFICIAL', "tira('se pedirem entrada, pagar depois ou outra condição fora de Pix/2x", 'ctx.pagamento_oficial']) {
    if (!aud.includes(marca)) falhas.push(`WF2 perdeu a regra do Lote 1 ("${marca}")`)
  }
  if (!ler('supabase/tests/lote1_link_pix_sem_sku.sql').includes("trava: preço terminado em ,99 não é corrida")) falhas.push('teste SQL do Lote 1 sumiu')
}

// Lote 2 (11/12/2026): reação nunca substitui texto, kit/anúncio com preço oficial, travas anti "a confirmar",
// prazo fora do pedido, confirmação antes da arte, catálogo de despedida pelo banco e foto só por SKU
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m52 = ler('supabase/migrations/20261231000052_lote2_laura_reacao_kit_travas.sql')
  for (const marca of ['private.l2_tipo_processavel', 'rajada_pergunta_pulada', 'private.agente_saida_segura_pre_l2', 'promessa:a_confirmar',
    'prazo:sku_fora_do_pedido', 'preco:soma_avulsa_do_kit', 'private.l2_frase_neutra', 'confirmar_pedido_primeiro', '120248170692360160',
    "'kit_promocional'", "'orientacao_humana'", "'nota_fiscal'", 'dono_editou_pedido_em', 'catalogo_despedida_reservar', 'modo=fila',
    'anuncio-orfao-vigiar', "'substituicoes-ageis-prazo'", "'nota-fiscal-antes-depois-pagamento'", "coalesce(n, ''tudo bem'')"]) {
    if (!m52.includes(marca)) falhas.push(`migration do Lote 2 perdeu "${marca}"`)
  }
  // a trava "a confirmar" só passa quando o dono foi chamado de fato
  if (!/promessa:a_confirmar[\s\S]{0,400}chamar_dono|chamar_dono[\s\S]{0,400}promessa:a_confirmar/.test(m52)) falhas.push('trava a_confirmar precisa liberar quando chamar_dono foi chamado')
  const cat = ler('supabase/functions/catalogo-enviar/index.ts')
  if (!cat.includes("modo === 'fila'") || !cat.includes('catalogo_despedida_pendentes')) falhas.push('catalogo-enviar perdeu o modo fila do catálogo de despedida')
  if (!ler('supabase/functions/_shared/catalogo.ts').includes('catalogo_despedida_reservar')) falhas.push('enviarCatalogo precisa reservar a linha da fila de despedida')
  const pf = ler('supabase/functions/produto-fotos/index.ts')
  if (!pf.includes('if (sku) lista = lista.filter((f) => !f.aproximada).slice(0, quer)')) falhas.push('produto-fotos voltou a mandar foto do grupo para um SKU')
  if (!pf.includes('if (!sku && lista.length < quer && origemBase)')) falhas.push('produto-fotos voltou a buscar fotos do grupo para um SKU')
  const po = ler('supabase/functions/produto-opcoes/index.ts')
  if (!po.includes("fotosDoSku(db, o.sku, 4)") || !po.includes('fotosUsadasNestaRodada.has(f.arquivo)')) falhas.push('produto-opcoes precisa usar a hierarquia de fotos do SKU (Lote 7) sem repetir foto na rodada')
  if (po.includes("foto_aprovadas") || po.includes("foto_resolver_grupo")) falhas.push('produto-opcoes voltou a usar foto de grupo genérico')
  if (!po.includes('tituloOpcao(o.titulo_produto, o.descricao_curta)')) falhas.push('produto-opcoes precisa montar o título da opção por tituloOpcao (sem concatenar a descrição técnica crua)')
  if (!pf.includes('fotosDoSku(db, sku, quer)')) falhas.push('produto-fotos precisa usar a hierarquia de fotos do SKU antes de cair em sem_foto')
  const m63 = ler('supabase/migrations/20261231000063_lote7_foto_opcao_hierarquia.sql')
  for (const marca of ['foto_opcao_candidatas', "'nivel', 1", "'nivel', 2", 'verificar_marca', 'private.dono_ou_servidor()']) {
    if (!m63.includes(marca)) falhas.push(`migration do Lote 7 (fotos por SKU) perdeu "${marca}"`)
  }
  if (!existsSync(join(raiz, 'supabase/tests/lote7_foto_opcao.sql'))) falhas.push('supabase/tests/lote7_foto_opcao.sql não existe')
  // n8n: WF1 manda o texto da bolha (rajada) e o WF2 tem a regra de confirmar antes da arte
  const w1 = JSON.parse(ler('n8n/GBH-WF1-Entrada-e-roteamento.json')) as { nodes: { name: string; parameters: { jsonBody?: string } }[] }
  if (!(w1.nodes.find((n) => n.name === 'Ainda pode responder? (modo humano, pagamento)')?.parameters.jsonBody ?? '').includes('p_texto')) falhas.push('WF1 parou de mandar p_texto ao agente_pode_enviar_rodada (rajada)')
  const w2 = JSON.parse(wf2) as { nodes: { name: string; parameters: { jsCode?: string } }[]; connections: Record<string, { main: { node: string }[][] }> }
  const l2 = w2.nodes.find((n) => n.name === 'Regras Lote 2 (dez26)')?.parameters.jsCode ?? ''
  for (const marca of ['Tá de acordo com o pedido, o prazo (diga a data) e o valor?', 'confirmar_pedido_primeiro', 'orientacao_humana', 'kit_promocional', 'nota_fiscal', 'sem_foto']) {
    if (!l2.includes(marca)) falhas.push(`WF2 perdeu a regra do Lote 2 ("${marca}")`)
  }
  if (w2.connections['Regra fechamento híbrido']?.main?.[0]?.[0]?.node !== 'Regras Lote 2 (dez26)') falhas.push('WF2: Regras Lote 2 saiu do caminho do prompt')
  if (!(w2.nodes.find((n) => n.name === 'Repetir a chamada ao agente')?.parameters.jsCode ?? '').includes("$('Regras Lote 2 (dez26)')")) falhas.push('WF2: a repetição precisa partir do prompt com as regras do Lote 2')
  if (!ler('supabase/tests/lote2_laura_reacao_kit_travas.sql').includes('rollback')) falhas.push('teste SQL do Lote 2 sumiu ou perdeu o rollback')
}

// Lote 3 (11/12/2026): checkout com recusa, mídia normalizada, templates oficiais, entrega/data única, PDF desatualizado,
// cancelados em leitura, pedido rápido padrão, Kanban no celular, anúncios órfãos e busca por nome comercial
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  // templates: nenhum nome fora da lista oficial; o antigo aviso operacional não volta
  const oficiais = new Set([...ler('src/lib/templates-oficiais.ts').matchAll(/name: '([a-z0-9_]+)', language/g)].map((m) => m[1]))
  const sh = new Set([...ler('supabase/functions/_shared/templates.ts').matchAll(/name: '([a-z0-9_]+)', language/g)].map((m) => m[1]))
  if (oficiais.size < 20 || [...oficiais].some((n) => !sh.has(n)) || [...sh].some((n) => !oficiais.has(n))) falhas.push('templates-oficiais.ts e _shared/templates.ts precisam ter a mesma lista')
  const listar = (d: string, out: string[] = []): string[] => {
    for (const n of readdirSync(join(raiz, d), { withFileTypes: true })) {
      if (n.name === 'node_modules') continue
      const p2 = join(d, n.name)
      if (n.isDirectory()) listar(p2, out)
      else if (/\.(ts|tsx)$/.test(n.name)) out.push(p2)
    }
    return out
  }
  for (const f of [...listar('src'), ...listar('supabase/functions')]) {
    if (f.endsWith('templates-oficiais.ts') || f.endsWith('_shared/templates.ts')) continue
    const t = ler(f)
    if (t.includes('aviso_operacional_pedido') && !/Lote 3|nunca foi aprovado/.test(t)) falhas.push(`${f} cita aviso_operacional_pedido (template nunca aprovado)`)
    for (const m of t.matchAll(/(?:template_name|templateName|nome_template|TPL_[A-Z0-9_]+)\s*[:=]\s*['"]([a-z][a-z0-9_]{5,})['"]/g)) {
      if (!oficiais.has(m[1])) falhas.push(`${f} usa o template "${m[1]}" que não está em templates-oficiais.ts`)
    }
  }
  if (!ler('src/pages/Templates.tsx').includes('templatesForaDoCache')) falhas.push('tela Templates sem o alerta de template não aprovado')
  const av = ler('src/lib/aviso-operacional.ts')
  if (!av.includes('TEMPLATE_POR_INTENCAO') || !av.includes('Como prefere receber?') || !av.includes('Correios')) falhas.push('aviso de pronto sem as opções de entrega ou sem o mapa de templates')
  // mídia e reenvio
  const mn = ler('src/lib/midia-normalizar.ts')
  if (!mn.includes("'image/jpeg'") || !mn.includes('audioPrecisaConverter')) falhas.push('midia-normalizar sem JPEG e conversão de áudio')
  const cp = ler('src/features/inbox/ChatPanel.tsx')
  if (!cp.includes('normalizarAnexo(arg.file)') || !cp.includes('onReenviar={reenviar}')) falhas.push('ChatPanel precisa normalizar o anexo e ter o botão Reenviar')
  if (!ler('supabase/functions/_shared/parse.ts').includes('error_data?.details')) falhas.push('parse.ts perdeu o error_data.details da Meta')
  // checkout: recusa de cartão
  const rc = ler('ecommerce/components/pagar/RecusaCartao.tsx')
  if (!rc.includes('Pagamento não aprovado') || !rc.includes('Tentar outro cartão') || !rc.includes('Pix')) falhas.push('RecusaCartao sem a tela de recusa e os dois botões')
  if (!ler('ecommerce/components/pagar/CheckoutCliente.tsx').includes('cartao-${tentativa}')) falhas.push('CheckoutCliente precisa remontar o formulário do cartão a cada tentativa')
  if (!ler('supabase/functions/_shared/checkout.ts').includes('telefoneMp')) falhas.push('checkout.ts sem o telefone do pagador')
  // banco: migrações do Lote 3
  const m53 = ler('supabase/migrations/20261231000053_lote3_busca_nome_comercial_trava_especificacao.sql')
  for (const marca of ['nome_comercial', 'l3_trava_especificacao', 'promessa:oferta_consulta', 'especificacao:nao_verificada', 'fotolivro']) {
    if (!m53.includes(marca)) falhas.push(`migration 053 perdeu "${marca}"`)
  }
  const m56 = ler('supabase/migrations/20261231000056_lote3_fonte_unica_entrega_data_pdf.sql')
  for (const marca of ['pedido_previsao', 'pdf_entradas_hash', 'orcamento_pdf_situacao', 'orcamento_documento_pre_l3', 'pagamento_pos_reservar_msg_pre_l3', 'orcamento_numero_do_pedido']) {
    if (!m56.includes(marca)) falhas.push(`migration 056 perdeu "${marca}"`)
  }
  if (!ler('supabase/functions/orcamento-pdf/index.ts').includes('input.forcar')) falhas.push('orcamento-pdf perdeu o forcar (Regerar PDF)')
  if (!ler('src/features/orders/OrcamentosTab.tsx').includes('Regerar PDF') || !ler('src/features/orders/OrcamentosTab.tsx').includes('PDF desatualizado')) falhas.push('aba Orçamentos sem Regerar PDF e o selo PDF desatualizado')
  // kanban, pedido rápido, anúncios órfãos
  const kb = ler('src/pages/Kanban.tsx')
  if (!kb.includes('Ver cancelados/arquivados') || !kb.includes('rapido: RAPIDO_VAZIO') || !kb.includes('data-kpis')) falhas.push('Kanban sem cancelados/arquivados, pedido rápido padrão ou resumo recolhido no celular')
  if (!ler('src/features/orders/OrderDrawer.tsx').includes('somenteLeitura')) falhas.push('OrderDrawer sem o modo leitura de pedido encerrado')
  if (!ler('src/pages/Campaigns.tsx').includes("rpc('anuncios_orfaos'")) falhas.push('Campanhas sem a lista de anúncios órfãos')
  // n8n: workflows com repetição nas chamadas ao banco
  for (const [f, no] of [['GBH-WF5-Pagamento-e-alertas.json', 'Eventos de pagamento pendentes'], ['GBH-WF8-Status-do-pedido.json', 'Reservar avisos pedidos pelo CRM'], ['GBH-WF6-Follow-ups.json', 'Expirar condições e orçamentos vencidos'], ['GBH-WF9-Erros-e-observabilidade.json', 'Liberar envios travados (reprocesso seguro)']]) {
    const w = JSON.parse(ler(`n8n/${f}`)) as { nodes: { name: string; retryOnFail?: boolean }[] }
    if (!w.nodes.find((n) => n.name === no)?.retryOnFail) falhas.push(`${f}: o nó "${no}" precisa de retryOnFail`)
  }
  for (const f of ['lote3_busca_trava_especificacao.sql', 'lote3_fonte_unica_entrega.sql']) if (!ler(`supabase/tests/${f}`).includes('rollback')) falhas.push(`teste SQL ${f} sumiu ou perdeu o rollback`)
}

// Lote 5 (12/12/2026): prazo definitivo (sem encaixe), luto sem catálogo comercial e financeiro por competência
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m60 = ler('supabase/migrations/20261231000060_lote5_prazo_definitivo_luto.sql')
  for (const marca of ["lock_timeout = '5s'", 'l5_promete_encaixe', 'l5_motivo_encaixe', 'l5_conversa_luto', 'prazo:encaixe_proibido', 'prazo_definitivo', 'agente_saida_segura_pre_l5', 'agente_chamar_dono_pre_l5', 'catalogo_despedida_reservar_pre_l5', 'catalogo_envio_reservar_pre_l5', "'luto'"]) {
    if (!m60.includes(marca)) falhas.push(`migration do Lote 5 (prazo/luto) perdeu "${marca}"`)
  }
  if (/d[aá] pra encaixar/i.test(m60.split('create or replace function private.prazo_urgente_alertar')[1] ?? '')) falhas.push('Lote 5: o alerta de prazo urgente não pode pedir encaixe')
  // WF2: regra PRAZO DEFINITIVO publicada e a instrução antiga de avisar o responsável removida do fluxo
  const w5 = JSON.parse(ler('n8n/GBH-WF2-Agente.json')) as { nodes: { name: string; parameters: { jsCode?: string } }[] }
  const r5 = w5.nodes.find((n) => n.name === 'Regras Lote 5 (dez26)')
  if (!r5) falhas.push('WF2 sem o nó "Regras Lote 5 (dez26)"')
  else for (const marca of ['PRAZO DEFINITIVO', 'NUNCA existe encaixe', 'NÃO chame chamar_dono', 'luto']) if (!r5.parameters.jsCode?.includes(marca)) falhas.push(`regra do Lote 5 perdeu "${marca}"`)
  // financeiro: competência, retirada de sócio, Meta real sem dupla contagem
  const m58 = ler('supabase/migrations/20261231000058_lote5_financeiro_competencia_retirada.sql')
  for (const marca of ["lock_timeout = '5s'", 'competencia', 'retirada_socio', 'financeiro_lancamentos_log', 'financeiro_agregado', 'ad_daily', 'ad_manual_spend', 'lancamentos_ignorados', 'lucro_operacional', 'resultado_apos_retiradas', "p_base text"]) {
    if (!m58.includes(marca)) falhas.push(`migration do Lote 5 (financeiro) perdeu "${marca}"`)
  }
  const fin = ler('src/pages/Financeiro.tsx')
  for (const marca of ['Lucro operacional', 'Retiradas dos sócios', 'Resultado após retiradas', 'Por competência', 'Por caixa', 'retirada_socio', 'p_base']) if (!fin.includes(marca)) falhas.push(`tela Financeiro perdeu "${marca}"`)
  if (!ler('supabase/tests/lote5_financeiro_competencia.sql').includes('LOTE5 OK') || !ler('supabase/tests/lote5_prazo_definitivo_luto.sql').includes('LOTE5 OK')) falhas.push('testes SQL do Lote 5 sumiram')
}
// Lote 4 (12/12/2026): AQUECE_2M, BOM_DIA_9H e reativação de pagamentos em aguardo (3%)
{
  const mL4 = readFileSync('supabase/migrations/20261231000057_lote4_aquece_bomdia_reativa3.sql', 'utf8')
  for (const marca of ['fu_agendar_aquece', 'fu_agendar_bomdia', 'followup_reservar_pre_l4', 'followup_montar_pre_l4', 'reativa3_preparar', 'reativacao_perder_3d_executar', 'reativacao-perder-3d', 'sem_resposta_reativacao', 'REATIVA_3', 'AQUECE_2M', 'BOM_DIA_9H', 'proativas_hoje_total', "lock_timeout = '5s'"]) {
    if (!mL4.includes(marca)) falhas.push(`migration do Lote 4 perdeu "${marca}"`)
  }
  // texto de aquecimento e bom dia nunca vai por template (nunca gasta marketing)
  if (!/via',\s*'livre'/.test(mL4)) falhas.push('Lote 4: AQUECE/BOM_DIA precisam sair só por texto livre')
  const ui = readFileSync('src/features/orders/ReativarAguardoTres.tsx', 'utf8')
  if (!ui.includes('reativa3_preparar')) falhas.push('Lote 4: a aba de aguardo precisa chamar reativa3_preparar (o banco decide o desconto)')
  if (/discount_pct|0[.,]97|\* ?0[.,]03/.test(ui)) falhas.push('Lote 4: a tela nunca calcula o desconto')
  if (!readFileSync('src/features/orders/ReativarClientes.tsx', 'utf8').includes('PainelAguardoTres')) falhas.push('Lote 4: aba "Pagamentos em aguardo (3%)" ausente')
}

// Lote 6 (12/12/2026): luto nos follow-ups, upload da arte do site e funil próprio da loja (loja_eventos + aba E-commerce)
{
  const m61 = readFileSync(join(raiz, 'supabase/migrations/20261231000061_lote6_luto_followups.sql'), 'utf8')
  if (!/lock_timeout/.test(m61) || !m61.includes('l5_conversa_luto') || !/followup_reservar/.test(m61) || !m61.includes("motivo = 'luto'")) falhas.push('Lote 6: migration 061 perdeu o bloqueio de luto (contato_bloqueado_proativo + fila da cadência)')
  const m62 = readFileSync(join(raiz, 'supabase/migrations/20261231000062_lote6_loja_eventos.sql'), 'utf8')
  if (!/lock_timeout/.test(m62) || !m62.includes('enable row level security') || !m62.includes('ecommerce_resumo') || !m62.includes('loja_evento_purchase')) falhas.push('Lote 6: migration 062 incompleta (RLS, resumo e purchase no banco)')
  if (!/'page_view', 'add_to_cart', 'begin_checkout'\)/.test(m62)) falhas.push('Lote 6: o registro público não pode aceitar purchase (nasce no banco)')
  if (/\bnome\b|whatsapp|email/i.test(m62.slice(m62.indexOf('create table if not exists public.loja_eventos'), m62.indexOf(');', m62.indexOf('create table if not exists public.loja_eventos'))))) falhas.push('Lote 6: loja_eventos não pode guardar dado pessoal')
  const arq = readFileSync(join(raiz, 'supabase/functions/loja-arquivo/index.ts'), 'utf8')
  if (!arq.includes("['site', 'ecommerce'].includes(String(o.origin_label))")) falhas.push("Lote 6: loja-arquivo precisa aceitar pedidos origin_label 'ecommerce' (sem isso o checkout do site não gera o Pix)")
  const meta = readFileSync(join(raiz, 'ecommerce/lib/meta.ts'), 'utf8')
  if (!meta.includes('/api/v1/loja-eventos') || !/registrarLoja\(nome, eventId, dados\)\s*\n\s*if \(consentimento\(\) !== 'sim'\) return null/.test(meta)) falhas.push('Lote 6: rastrear() precisa registrar o funil próprio com o MESMO event_id e antes do corte por consentimento')
  if (!existsSync(join(raiz, 'ecommerce/app/api/v1/loja-eventos/route.ts'))) falhas.push('Lote 6: rota /api/v1/loja-eventos não existe')
  if (!readFileSync(join(raiz, 'src/App.tsx'), 'utf8').includes('path="/ecommerce"')) falhas.push('Lote 6: rota /ecommerce do CRM não existe')
  if (!readFileSync(join(raiz, 'src/components/Layout.tsx'), 'utf8').includes("to: '/ecommerce'")) falhas.push('Lote 6: aba E-commerce sumiu do menu')
  for (const t of ['lote6_luto_followups', 'lote6_loja_eventos']) if (!existsSync(join(raiz, `supabase/tests/${t}.sql`))) falhas.push(`supabase/tests/${t}.sql não existe`)
}
// Prospecção de eventos e expositores de MG (13/12/2026): blindagem anti-disparo frio, workflows do n8n e RLS sem anon
{
  const nomes = ['GBH-PROSP-1-Radar-Eventos-MG.json', 'GBH-PROSP-2-Extrator-Expositores.json']
  for (const f of nomes) {
    if (!existsSync(join(n8n, f))) { falhas.push(`Prospecção: n8n/${f} não existe`); continue }
    const txt = readFileSync(join(n8n, f), 'utf8')
    let wf: { name?: string; nodes?: { name: string; type: string; parameters?: Record<string, unknown>; credentials?: unknown }[]; connections?: unknown; settings?: { executionTimeout?: number } }
    try { wf = JSON.parse(txt) } catch { falhas.push(`Prospecção: ${f} não é JSON válido`); continue }
    if (!wf.name?.startsWith('GBH | PROSP-') || !Array.isArray(wf.nodes) || !wf.nodes.length || !wf.connections) falhas.push(`Prospecção: ${f} sem nome GBH | PROSP-, nós ou conexões`)
    const limite = wf.settings?.executionTimeout
    if (!limite || limite > 300) falhas.push(`Prospecção: ${f} precisa de executionTimeout de no máximo 300 s`)
    if (/"credentials"/.test(txt)) falhas.push(`Prospecção: ${f} não pode carregar referência de credenciais`)
    // Blindagem: nenhum caminho de envio ao WhatsApp (nem pelo CRM, nem pela Meta, nem pelo agente)
    if (/whatsapp-send|agente-enviar|proativo-enviar|alertas-enviar|cliente-pago-avisar|catalogo-enviar|graph\.facebook\.com|whatsapp_biz|enviar_proativo|wa_id/i.test(txt)) falhas.push(`Prospecção: ${f} tem caminho de envio de WhatsApp (proibido disparo frio)`)
    for (const n of wf.nodes ?? []) if (/whatsapp/i.test(n.type)) falhas.push(`Prospecção: ${f} usa o nó ${n.type}`)
    // Sem agente com ferramentas: chamadas JSON diretas
    for (const n of wf.nodes ?? []) if (/langchain|\.agent$/i.test(n.type)) falhas.push(`Prospecção: ${f} não pode usar AI Agent (chamada direta de extração)`)
    if (/gemini-flash-latest|gemini-pro|2\.5-flash-lite/.test(txt)) falhas.push(`Prospecção: ${f} deve usar o Flash-Lite atual fixo`)
    if (/fornecedor/i.test(txt)) falhas.push(`Prospecção: ${f} cita o fornecedor`)
  }
  const p1 = readFileSync(join(n8n, nomes[0]), 'utf8')
  if (!p1.includes('prospeccao_evento_salvar') || !p1.includes('0 6 * * *') || !p1.includes('America/Sao_Paulo')) falhas.push('Prospecção: PROSP-1 precisa agendar todo dia 6h (America/Sao_Paulo) e gravar por prospeccao_evento_salvar')
  const p2 = readFileSync(join(n8n, nomes[1]), 'utf8')
  if (!p2.includes('prospeccao_expositores_importar_lote') || !p2.includes('prospeccao_evento_marcar') || !p2.includes('errorTrigger')) falhas.push('Prospecção: PROSP-2 precisa importar o lote, devolver o evento a aprovado no erro e ter o gatilho de erro')
  if (/cpf|document/i.test(p2)) falhas.push('Prospecção: PROSP-2 não coleta CPF nem documento (LGPD B2B)')
  // Automação (13/12/2026): radar diário com busca na web, aprovação automática com teto e plano B de pesquisa no PROSP-2
  if (!p1.includes('prospeccao_auto_aprovar') || !p1.includes('gbh-prosp2-extrator') || !p1.includes('google_search')) falhas.push('Prospecção: PROSP-1 precisa pesquisar na web, aprovar pelo teto diário do banco (prospeccao_auto_aprovar) e acionar o PROSP-2')
  if (!p2.includes('google_search') || !p2.includes('Pedido busca web')) falhas.push('Prospecção: PROSP-2 precisa do plano B de pesquisa na web quando não há página de expositores')
  if (/duckduckgo\.com/i.test(p1 + p2)) falhas.push('Prospecção: o DuckDuckGo bloqueia o servidor (CAPTCHA); use a pesquisa do Gemini')
  {
    const m66 = readFileSync(join(raiz, 'supabase/migrations/20261231000066_prospeccao_automatica.sql'), 'utf8')
    if (!/lock_timeout/.test(m66)) falhas.push('Prospecção: migration 066 sem lock_timeout')
    if (!m66.includes('max_extracoes_dia') || !m66.includes('prospeccao_auto_aprovar') || !m66.includes('private.prospeccao_autorizado()')) falhas.push('Prospecção: migration 066 precisa do teto diário e da conferência de acesso')
    if (/\bto anon\b|grant[^;]*\banon\b/i.test(m66.replace(/revoke[^;]*;/gi, ''))) falhas.push('Prospecção: migration 066 sem grant para anon')
    if (/fornecedor/i.test(m66)) falhas.push('Prospecção: migration 066 cita o fornecedor')
    const ui = readFileSync(join(raiz, 'src/pages/Prospeccao.tsx'), 'utf8')
    if (!ui.includes('prospeccao_config_salvar') || !ui.includes('Buscar expositores automaticamente')) falhas.push('Prospecção: a tela precisa do interruptor e do limite diário da automação')
  }

  const mp = readFileSync(join(raiz, 'supabase/migrations/20261231000064_prospeccao_eventos.sql'), 'utf8')
  if (!/lock_timeout/.test(mp)) falhas.push('Prospecção: migration sem lock_timeout')
  if ((mp.match(/enable row level security/g) ?? []).length < 3) falhas.push('Prospecção: RLS ligada nas 3 tabelas')
  if (/\bto anon\b|grant[^;]*\banon\b/i.test(mp.replace(/revoke[^;]*;/gi, ''))) falhas.push('Prospecção: nenhum grant para anon')
  if (/\bcpf\b/i.test(mp)) falhas.push('Prospecção: sem campo de CPF')
  if (!mp.includes('private.prospeccao_autorizado()')) falhas.push('Prospecção: as funções precisam conferir equipe ou service role')
  if (/fornecedor/i.test(mp)) falhas.push('Prospecção: migration cita o fornecedor')
  const edge = readFileSync(join(raiz, 'supabase/functions/prospeccao-disparar/index.ts'), 'utf8')
  if (!edge.includes('requireStaff') || !edge.includes('N8N_PROSPECCAO_RADAR_WEBHOOK_URL') || !edge.includes('N8N_PROSPECCAO_EXTRATOR_WEBHOOK_URL') || !edge.includes("'aprovado'")) falhas.push('Prospecção: prospeccao-disparar precisa de requireStaff, dos dois segredos e de reverter para aprovado')
  // O único envio da prospecção é o botão de 1 clique, sempre pelas travas do banco e só com o template aprovado
  const envio = readFileSync(join(raiz, 'supabase/functions/_shared/prospeccao-envio.ts'), 'utf8')
  if (!edge.includes('enviarProspeccao') || (edge.match(/\/messages`/g) ?? []).length !== 0) falhas.push('Prospecção: prospeccao-disparar deve enviar só por _shared/prospeccao-envio.ts')
  if (!envio.includes('prospeccao_disparo_reservar') || !envio.includes('prospeccao_disparo_cancelar') || !envio.includes('prospeccao_disparo_confirmar') || !envio.includes("tpl.status !== 'APPROVED'") || !envio.includes("'prospeccao_evento_b2b'")) falhas.push('Prospecção: o disparo de 1 clique precisa reservar (travas do banco), exigir template APPROVED, cancelar se a Meta recusar e confirmar')
  if ((envio.match(/\/messages`/g) ?? []).length !== 1) falhas.push('Prospecção: deve haver um único ponto de envio ao WhatsApp (_shared/prospeccao-envio.ts)')
  const auto = readFileSync(join(raiz, 'supabase/functions/prospeccao-auto/index.ts'), 'utf8')
  if (!auto.includes('CRON_SECRET') || !auto.includes('prospeccao_auto_proximo') || !auto.includes('enviarProspeccao') || (auto.match(/\/messages`/g) ?? []).length !== 0) falhas.push('Prospecção: prospeccao-auto precisa do segredo do cron, de prospeccao_auto_proximo e do envio compartilhado')
  if (!envio.includes('prospeccao_expositor_invalido') || !envio.includes('prospeccao_circuito_abrir') || !envio.includes('131026')) falhas.push('Prospecção: o envio precisa marcar número inválido (131026) e abrir o disjuntor em erro de qualidade da Meta')
  if (!/\[functions\.prospeccao-auto\]\s*\nverify_jwt = false/.test(readFileSync(join(raiz, 'supabase/config.toml'), 'utf8'))) falhas.push('Prospecção: prospeccao-auto precisa de verify_jwt = false (só o cron chama, com x-cron-secret)')
  {
    const m67 = readFileSync(join(raiz, 'supabase/migrations/20261231000067_prospeccao_disparo_automatico.sql'), 'utf8')
    if (!/lock_timeout/.test(m67)) falhas.push('Prospecção: migration 067 sem lock_timeout')
    if (/to anon\b/i.test(m67.replace(/revoke[^;]*;/gi, ''))) falhas.push('Prospecção: migration 067 não pode liberar anon')
    if (!m67.includes('prospeccao_auto_proximo') || !m67.includes('prospeccao_circuito_abrir') || !m67.includes('prospeccao_circuito_avaliar') || !m67.includes('prospeccao_celular_valido') || !m67.includes("'09:00'") || !m67.includes("'17:30'") || !m67.includes('prospeccao-disparo-automatico') || !m67.includes('estoque_minimo_pular')) falhas.push('Prospecção: migration 067 incompleta (seleção, horário 09:00-17:30, disjuntor, estoque, cron)')
    if (!existsSync(join(raiz, 'supabase/tests/prospeccao_disparo_automatico.sql'))) falhas.push('supabase/tests/prospeccao_disparo_automatico.sql não existe')
    const ui2 = readFileSync(join(raiz, 'src/pages/Prospeccao.tsx'), 'utf8')
    if (!ui2.includes('Disparo automático') || !ui2.includes('p_limite_disparos_dia')) falhas.push('Prospecção: a tela precisa do interruptor Disparo automático e do limite diário')
  }
  {
    const m65 = readFileSync(join(raiz, 'supabase/migrations/20261231000065_prospeccao_disparo_1clique.sql'), 'utf8')
    if (!/lock_timeout/.test(m65)) falhas.push('Prospecção: migration 065 sem lock_timeout')
    if (!/prospeccao_disparos[\s\S]*telefone_normalizado text not null unique/.test(m65)) falhas.push('Prospecção: um disparo por telefone para sempre (unique em telefone_normalizado)')
    if (!/prospeccao_disparos_hoje\(\) >= 20/.test(m65)) falhas.push('Prospecção: limite diário de 20 disparos')
    for (const motivo of ['ja_prospectado', 'optout', 'conversa_ativa', 'limite_diario']) if (!m65.includes(`'${motivo}'`)) falhas.push(`Prospecção: trava ${motivo} ausente na migration 065`)
    if (!/prospeccao_disparos enable row level security/.test(m65) || /to anon\b/i.test(m65.replace(/revoke[^;]*;/gi, ''))) falhas.push('Prospecção: prospeccao_disparos com RLS e sem anon')
    if (!/modo_atendimento, collected_data\)\s*values \(v_contact, true, 'ia'/.test(m65)) falhas.push('Prospecção: a conversa do disparo nasce com a IA ligada e o contexto do evento')
    if (!/marketing_consent = 'opted_out'/.test(m65) || !/followup_fila set status = 'cancelado'/.test(m65)) falhas.push('Prospecção: "Não tenho interesse" grava opt-out e cancela follow-ups')
    if (/fornecedor/i.test(m65)) falhas.push('Prospecção: migration 065 cita o fornecedor')
    const wh = readFileSync(join(raiz, 'supabase/functions/whatsapp-webhook/index.ts'), 'utf8')
    if (!wh.includes('isProspeccaoNaoInteresse') || !wh.includes('prospeccao_optout_botao') || !wh.includes('!prospeccaoRecusa')) falhas.push('Prospecção: o webhook precisa tratar o botão "Não tenho interesse" sem acionar a Laura')
    const ui = readFileSync(join(raiz, 'src/pages/Prospeccao.tsx'), 'utf8')
    if (!ui.includes('Prospectar no WhatsApp (1 clique)') || !ui.includes('bloqueio_texto')) falhas.push('Prospecção: botão de 1 clique com aviso de bloqueio na Fila')
    const tpl = readFileSync(join(raiz, 'src/lib/agent-templates.ts'), 'utf8')
    if (!tpl.includes("name: 'prospeccao_evento_b2b'")) falhas.push('Prospecção: template prospeccao_evento_b2b fora da lista oficial')
    const wf2 = readFileSync(join(n8n, 'GBH-WF2-Agente.json'), 'utf8')
    if (!wf2.includes('Regras Prospecção e diferenciais (dez26)') || !wf2.includes('no máximo UMA vez por conversa')) falhas.push('Prospecção: WF2 sem as regras de diferenciais sem repetição')
    if (/"credentials"/.test(wf2)) falhas.push('Prospecção: export do WF2 sem credenciais')
  }
  if (!/\[functions\.prospeccao-disparar\]\s*\nverify_jwt = true/.test(readFileSync(join(raiz, 'supabase/config.toml'), 'utf8'))) falhas.push('Prospecção: prospeccao-disparar precisa de verify_jwt = true no config.toml')
  if (!readFileSync(join(raiz, 'src/App.tsx'), 'utf8').includes('path="/prospeccao"')) falhas.push('Prospecção: rota /prospeccao não existe')
  if (!readFileSync(join(raiz, 'src/components/Layout.tsx'), 'utf8').includes("to: '/prospeccao'")) falhas.push('Prospecção: item /prospeccao sumiu do menu')
  if (!existsSync(join(raiz, 'supabase/tests/prospeccao_eventos.sql'))) falhas.push('supabase/tests/prospeccao_eventos.sql não existe')
}
// Busca de acabamento composto (hot stamping) e anúncios órfãos (13/12/2026)
{
  const m68 = readFileSync(join(raiz, 'supabase/migrations/20261231000068_busca_acabamento_composto_anuncios_orfaos.sql'), 'utf8')
  const t68 = readFileSync(join(raiz, 'supabase/tests/busca_acabamento_composto.sql'), 'utf8')
  if (!/lock_timeout/.test(m68)) falhas.push('Acabamento composto: migration 068 sem lock_timeout')
  if (/fornecedor/i.test(m68) || /fornecedor/i.test(t68)) falhas.push('Acabamento composto: migration ou teste cita o fornecedor')
  // O regex de cada acabamento precisa consumir a palavra inteira: sobra de "ing", "izado" ou "ica" quebrava a busca do produto
  const tags: Record<string, RegExp> = {}
  for (const m of m68.matchAll(/^\s*\('([a-z_]+)', '(.+)'\),?$/gm)) tags[m[1]] = pgParaJs(m[2])
  const consome = (tag: string, frase: string, resto: string) => {
    const r = tags[tag]
    if (!r) { falhas.push(`Acabamento composto: tag ${tag} sumiu da migration 068`); return }
    if (!r.test(frase)) { falhas.push(`Acabamento composto: ${tag} não casa "${frase}"`); return }
    const sobra = frase.replace(new RegExp(r.source, 'gi'), ' ').replace(/\s+/g, ' ').trim()
    if (sobra !== resto) falhas.push(`Acabamento composto: ${tag} deixa "${sobra}" em "${frase}" (esperado "${resto}")`)
  }
  for (const f of ['hot stamping', 'hotstamping', 'hot stamp', 'hot  stamping']) consome('hot_stamping', `cartao de visita com ${f}`, 'cartao de visita com')
  consome('hot_stamping', 'hot stamping', '')
  for (const f of ['verniz localizado', 'verniz local', 'uv localizado', 'verniz uv localizado', 'verniz parcial', 'uv local']) consome('verniz_localizado', `cartao de visita ${f}`, 'cartao de visita')
  for (const f of ['lam fosca', 'laminacao fosca', 'laminado fosco']) consome('laminacao_fosca', `cartao de visita ${f}`, 'cartao de visita')
  consome('laminacao_brilho', 'cartao de visita laminacao brilhante', 'cartao de visita')
  consome('soft_touch', 'cartao de visita softtouch', 'cartao de visita')
  consome('holografica', 'cartao de visita holografica', 'cartao de visita')
  if (tags.verniz_total?.test('cartao de visita verniz uv localizado')) falhas.push('Acabamento composto: "verniz uv localizado" não pode virar verniz total (UV)')
  if (!tags.verniz_total?.test('cartao de visita verniz uv') || !tags.verniz_total.test('verniz total')) falhas.push('Acabamento composto: verniz total precisa continuar casando "verniz uv" e "verniz total"')
  for (const [tag, r] of Object.entries(tags)) if (r.test('cartao de visita 4x4 couche 300g 500 unidades')) falhas.push(`Acabamento composto: ${tag} casou um pedido sem acabamento`)
  // Filtro de material exótico: o acabamento pedido não pode ser descartado como exótico
  if (!m68.includes('private.busca_exoticos(v_acab)') || !/hotstamping[\s\S]*metalizad[\s\S]*'hot_stamping' = any/.test(m68)) falhas.push('Acabamento composto: buscar_produto_base precisa liberar hotstamping/metalizado quando o cliente pediu hot stamping')
  if (!/c\.descricao[\s\S]{0,80}c\.nome_comercial/.test(m68)) falhas.push('Acabamento composto: as tags por SKU precisam considerar descricao e nome_comercial')
  // Variantes de escrita trocadas pelo nome oficial antes da busca
  for (const [ordem, canonico] of [[70, 'hot stamping'], [71, 'verniz localizado'], [72, 'verniz localizado'], [73, 'laminacao fosca'], [74, 'laminacao brilho'], [75, 'soft touch']] as const) {
    if (!new RegExp(`\\(${ordem}, '[^']+', '${canonico}'`).test(m68)) falhas.push(`Acabamento composto: sinônimo canônico ${ordem} (${canonico}) ausente`)
  }
  // Anúncios: 18 SKUs de hot stamping, 10 de retrovisor; os genéricos NÃO são mapeados sem decisão do dono
  for (const sku of ['CFHF50', 'CFHF100', 'CFHF250', 'CFHF50C', 'CFHF100C', 'CFHF250C', 'CFHF500', 'CFHF1000', 'CFHF1000C', 'CFHF1000C1', 'CFHF1000C2', 'CFHF1000CC', 'CHVL500', 'CHVL1000', 'CHVL1000C1', 'CHVL1000C2', 'CHVL1000C3', 'CHVL1000C4']) {
    if (!m68.includes(`'${sku}'`)) falhas.push(`Acabamento composto: anúncio de hot stamping sem o SKU ${sku}`)
  }
  for (let i = 1; i <= 10; i++) if (!m68.includes(`'CRT${String(i).padStart(4, '0')}'`)) falhas.push(`Acabamento composto: anúncio de retrovisor sem o SKU CRT${String(i).padStart(4, '0')}`)
  for (const ad of ['120248170692250160', '120248122024220160', '120248077705080160', '120248077708990160']) if (!m68.includes(ad)) falhas.push(`Acabamento composto: anúncio ${ad} não mapeado`)
  for (const ad of ['120248122019110160', '120248077699210160']) if (m68.includes(ad)) falhas.push(`Acabamento composto: anúncio genérico ${ad} foi mapeado sem decisão do dono`)
  // Painel e alerta mostram o título do anúncio
  if (!/returns table \(ad_id text, conversas bigint, ultima timestamptz, titulo text, nome_meta text\)/.test(m68) || !m68.includes('private.anuncio_titulo(r.ad_id)')) falhas.push('Acabamento composto: anuncios_orfaos e o alerta precisam devolver o título do anúncio')
  const camp = readFileSync(join(raiz, 'src/pages/Campaigns.tsx'), 'utf8')
  if (!camp.includes('a.titulo') || !camp.includes('a.nome_meta') || !camp.includes('data-anuncio-titulo')) falhas.push('Acabamento composto: o painel de anúncios sem produto precisa exibir o título ao lado do ID')
  // Teste SQL cobre as duas buscas do caso real
  for (const frase of ["'cartao de visita com hot stamping'", "'hot stamping'", "'hotstamping'", 'acabamento_nao_encontrado', "^(CFHF|CHVL)"]) if (!t68.includes(frase)) falhas.push(`Acabamento composto: teste SQL sem ${frase}`)
}
// Anúncios genéricos mapeados: lista de órfãos zerada (13/12/2026)
{
  const m69 = readFileSync(join(raiz, 'supabase/migrations/20261231000069_anuncios_genericos_mapear.sql'), 'utf8')
  const t69 = readFileSync(join(raiz, 'supabase/tests/anuncios_genericos_mapear.sql'), 'utf8')
  const m68b = readFileSync(join(raiz, 'supabase/migrations/20261231000068_busca_acabamento_composto_anuncios_orfaos.sql'), 'utf8')
  if (!/lock_timeout/.test(m69)) falhas.push('Anúncios genéricos: migration 069 sem lock_timeout')
  if (/fornecedor/i.test(m69) || /fornecedor/i.test(t69)) falhas.push('Anúncios genéricos: migration ou teste cita o fornecedor')
  // Cartão Geral copia a vitrine do anúncio de dezembro (SV1200, CVL1000, CFHF500)
  if (!m69.includes("'120248122019110160'") || !m69.includes("a.ad_id = '120248322369220160'") || !/not exists \(select 1 from public\.anuncios_produtos x where x\.ad_id = '120248122019110160'\)/.test(m69)) falhas.push('Anúncios genéricos: Cartão Geral precisa copiar a vitrine do anúncio de dezembro, de forma idempotente')
  // Cartão Premium: 8 CVL + 12 CFHF + 6 CHVL
  const prem = m69.slice(m69.indexOf("'120248077699210160'"))
  const skusPrem = [...prem.matchAll(/'((?:CVL|CFHF|CHVL)[0-9A-Z]*)'/g)].map((m) => m[1])
  const uniq = new Set(skusPrem)
  if (uniq.size !== 26 || [...uniq].filter((s) => s.startsWith('CVL')).length !== 8 || [...uniq].filter((s) => s.startsWith('CFHF')).length !== 12 || [...uniq].filter((s) => s.startsWith('CHVL')).length !== 6) falhas.push(`Anúncios genéricos: Cartão Premium precisa de 8 CVL, 12 CFHF e 6 CHVL (achou ${uniq.size})`)
  // Os 6 anúncios antes órfãos estão mapeados nas migrations 068 e 069 (e nada além disso sobra no alerta)
  const mapeados = m68b + '\n' + m69
  for (const ad of ['120248170692250160', '120248122024220160', '120248122019110160', '120248077708990160', '120248077699210160', '120248077705080160']) {
    if (!mapeados.includes(`'${ad}'`)) falhas.push(`Anúncios genéricos: anúncio ${ad} sem mapeamento nas migrations 068/069`)
  }
  if (!t69.includes('120248077699210160') || !t69.includes('orfaos_total_14d') || !t69.includes('ainda orfas')) falhas.push('Anúncios genéricos: teste SQL precisa conferir que os 6 anúncios saíram da lista de órfãos')
}

// Pix só pelo link /pagar (14/12/2026): a Laura nunca envia chave Pix manual (alerta de golpe nos bancos)
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m70 = ler('supabase/migrations/20261231000070_pix_so_pelo_link.sql')
  for (const marca of ["set lock_timeout = '5s'", 'private.agente_contexto_pre_pix', "'pix_via', 'link_pagar'", 'pagamento:pix_chave_manual', "p_texto ~* 'pagamento@suagraficabh'", '000201', "slug = 'pagamento-100-antecipado'", 'embedding = null', 'chamar_dono']) {
    if (!m70.includes(marca)) falhas.push(`migration Pix só pelo link perdeu "${marca}"`)
  }
  if (/'chave_pix'/.test(m70)) falhas.push('migration Pix só pelo link voltou a expor chave_pix ao contexto da Laura')
  const t70 = ler('supabase/tests/pix_so_pelo_link.sql')
  if (!t70.includes('mensagens reais sem falso positivo') || !t70.includes("'bloqueia: '") || !t70.includes('rollback;')) falhas.push('teste SQL Pix só pelo link precisa cobrir mensagens reais (0 falsos positivos) e terminar em rollback')
  const w70 = JSON.parse(wf2) as { nodes: { name: string; parameters: { jsCode?: string } }[] }
  const aud70 = w70.nodes.find((n) => n.name === 'Regra saudação e conflitos (auditoria)')?.parameters.jsCode ?? ''
  for (const marca of ['NUNCA envie chave Pix', 'chame chamar_dono (gravidade alta)', 'ctx.pagamento_oficial']) {
    if (!aud70.includes(marca)) falhas.push(`WF2 perdeu a regra de Pix só pelo link ("${marca}")`)
  }
  if (/chavePix|A ÚNICA chave Pix/.test(aud70)) falhas.push('WF2 voltou a mandar a chave Pix manual')
  if (/pagamento@suagraficabh/.test(wf2)) falhas.push('WF2 cita a chave Pix manual')
  // /pagar: razão social do favorecido na aba Pix e no bloco de confiança
  for (const f of ['ecommerce/components/pagar/Confianca.tsx', 'ecommerce/components/pagar/PagamentoPix.tsx']) {
    if (!ler(f).includes('SITE.razaoSocial')) falhas.push(`${f} precisa mostrar a razão social do favorecido`)
  }
  if (!ler('ecommerce/lib/site.ts').includes("razaoSocial: '58.481.181 João Victor Bauer Rocha Gomes'")) falhas.push('SITE.razaoSocial diverge da razão social oficial')
}

// Botão "Pix direto" envia o link /pagar (14/12/2026): nunca a chave manual (alerta de golpe nos bancos)
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m71 = ler('supabase/migrations/20261231000071_pix_direto_envia_link.sql')
  for (const marca of ["set lock_timeout = '5s'", "'https://suagraficabh.com.br/pagar/' || o.checkout_token", "'link', v_link", 'Link de pagamento (Pix) enviado', "shortcut = 'pix'", '58.481.181 João Victor Bauer Rocha Gomes', 'revoke all on function public.pix_direto_mensagem(uuid) from public, anon']) {
    if (!m71.includes(marca)) falhas.push(`migration do Pix direto por link perdeu "${marca}"`)
  }
  const corpoMsg = m71.slice(m71.indexOf('function public.pix_direto_mensagem'), m71.indexOf('function public.pix_direto_registrar_envio'))
  if (/pagamento@|'chave'|cfg ->> 'chave'/.test(corpoMsg) || /—/.test(corpoMsg)) falhas.push('pix_direto_mensagem voltou a usar a chave manual ou travessão')
  const pixTsx = ler('src/features/orders/PixDireto.tsx')
  for (const marca of ['EnviarLinkPix', 'Enviar link do Pix', 'm.link', 'semLink', 'comChave', "'pix_direto_mensagem'", "'pix_direto_registrar_envio'"]) {
    if (!pixTsx.includes(marca)) falhas.push(`PixDireto.tsx perdeu "${marca}"`)
  }
  if (/m\.chave|EnviarChavePix|Enviar chave Pix|Copiar chave Pix/.test(pixTsx)) falhas.push('PixDireto.tsx voltou a copiar ou enviar a chave Pix manual')
  if (/Cliente prefere pagar pela chave Pix/.test(ler('src/features/orders/OrderDrawer.tsx'))) falhas.push('OrderDrawer voltou a orientar o envio da chave Pix')
  const t71 = ler('supabase/tests/pix_direto_link.sql')
  if (!t71.includes('mensagem leva o link /pagar do pedido') || !t71.includes('mensagem sem chave manual') || !t71.includes('rollback;')) falhas.push('teste SQL do Pix direto por link precisa cobrir link, ausência da chave e terminar em rollback')
}

// Base de conhecimento: Pix só pelo link /pagar, com razão social e chamar_dono (14/12/2026)
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m72 = ler('supabase/migrations/20261231000072_conhecimento_pix_so_pelo_link.sql')
  for (const marca of ["set lock_timeout = '5s'", "slug = 'pix-so-pelo-link'", "slug = 'pagamento_pix'", "slug = 'pagamento-100-antecipado'", "slug = 'tom-vendedor'", "slug = 'fechar'", "slug = 'fu_f2'",
    '58.481.181 João Victor Bauer Rocha Gomes', '58.481.181/0001-03', 'chamar_dono', 'embedding = null, embedding_em = null', 'where not exists (select 1 from public.conhecimento where slug = \'pix-so-pelo-link\')']) {
    if (!m72.includes(marca)) falhas.push(`migration do conhecimento Pix só pelo link perdeu "${marca}"`)
  }
  if (/pagamento@|—/.test(m72)) falhas.push('migration do conhecimento Pix só pelo link cita a chave manual ou usa travessão')
  const t72 = ler('supabase/tests/conhecimento_pix_so_pelo_link.sql')
  if (!t72.includes('nenhum trecho ativo cita a chave manual') || !t72.includes('saida_travas_pagamento') || !t72.includes('rollback;')) falhas.push('teste SQL do conhecimento Pix só pelo link precisa cobrir a chave, a trava de saída e terminar em rollback')
}

// Base de conhecimento: trecho de acabamentos de cordões e credenciais limpo, com slug e vetor (14/12/2026). O nome do fornecedor nunca é escrito aqui:
// a migration lê o termo do título antigo e aborta se sobrar qualquer menção; o sigilo do repositório é conferido pelo teste de regras.
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m73 = ler('supabase/migrations/20261231000073_conhecimento_acabamentos_cordoes_limpeza.sql')
  for (const marca of ["set lock_timeout = '5s'", "slug = 'acabamentos-cordoes-credenciais'", "titulo ilike 'Acabamentos de Cord%'", 'raise exception', "regexp_replace(titulo, '^.*Credenciais\\s+', '')", 'embedding = null, embedding_em = null', "categoria = 'guia'", 'ferramenta de produto e de orçamento']) {
    if (!m73.includes(marca)) falhas.push(`migration de limpeza dos acabamentos perdeu "${marca}"`)
  }
  if (/R\$|—/.test(m73.slice(m73.indexOf('conteudo ='), m73.indexOf('proximo_passo =')))) falhas.push('trecho de acabamentos não pode ter valor fixo nem travessão')
  const m74 = ler('supabase/migrations/20261231000074_conhecimento_acabamentos_resposta_pronta.sql')
  for (const marca of ["set lock_timeout = '5s'", "coalesce(resposta_pronta, '') = ''", 'revisar = true', 'revisar = false']) {
    if (!m74.includes(marca)) falhas.push(`migration da resposta pronta dos acabamentos perdeu "${marca}"`)
  }
  if (!ler('supabase/functions/conhecimento/index.ts').includes(".not('resposta_pronta', 'is', null)")) falhas.push('a função conhecimento mudou o critério de indexação: revise a migration 074')
  const t73 = ler('supabase/tests/conhecimento_limpeza_acabamentos.sql')
  if (!t73.includes('nenhum registro sem slug') || !t73.includes('resposta pronta') || !t73.includes('rollback;')) falhas.push('teste SQL da limpeza dos acabamentos precisa cobrir slug, resposta pronta e terminar em rollback')
}

// Auditoria dos 6 atendimentos da Laura (16/12/2026): sinônimos, travas de saída, frete do pedido, vigia, WF2 e foto honesta.
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m75 = ler('supabase/migrations/20261231000075_laura_auditoria_seis_casos.sql')
  for (const marca of ["set lock_timeout = '5s'", "'cartao premiado', 'raspe e ganhe'", "'cartao premiado', 'tinta raspavel'", 'on conflict (grupo, termo) do nothing',
    'foto:prometida_sem_envio', 'documento:prometido_sem_envio', 'espera:resposta_seca', 'espera:protelatoria_sem_acao', 'compra:fora_da_empresa', 'catalogo:nega_sem_busca_alternativa',
    'agente_saida_segura_pre_aud6', 'verificar_frete_conversa', 'auditoria_16_12', 'private.laura_auditoria_motivos']) {
    if (!m75.includes(marca)) falhas.push(`migration da auditoria dos 6 casos perdeu "${marca}"`)
  }
  if (/—/.test(m75)) falhas.push('migration da auditoria dos 6 casos usa travessão')
  const t75 = ler('supabase/tests/laura_auditoria_seis_casos.sql')
  if (!t75.includes('rollback;') || !t75.includes('trava do Pix manual intacta') || !t75.includes('promessa de foto sem imagem')) falhas.push('teste SQL da auditoria dos 6 casos precisa cobrir foto, Pix intacto e terminar em rollback')
  const wf2a = JSON.parse(ler('n8n/GBH-WF2-Agente.json')) as { nodes: { name: string; parameters?: { jsCode?: string; conditions?: unknown } }[]; connections: Record<string, { main: { node: string }[][] }> }
  const regras = wf2a.nodes.find((n) => n.name === 'Regras Auditoria Laura (dez26)')?.parameters?.jsCode ?? ''
  for (const marca of ['UMA busca alternativa', 'chamar_dono', 'papelaria', 'fotos_enviadas', 'ok', 'INCLUSIVE para pedido já pago e pronto para envio', 'consultar_opcoes_fornecedor']) {
    if (!regras.includes(marca)) falhas.push(`WF2: regras da auditoria perderam "${marca}"`)
  }
  if (wf2a.connections['Regras Prospecção e diferenciais (dez26)']?.main?.[0]?.[0]?.node !== 'Regras Auditoria Laura (dez26)' || wf2a.connections['Regras Auditoria Laura (dez26)']?.main?.[0]?.[0]?.node !== 'Ficha do que o cliente já respondeu') falhas.push('WF2: o nó de regras da auditoria saiu da cadeia do prompt')
  const retry = JSON.stringify(wf2a.nodes.find((n) => n.name === 'Bloqueou por preço? Repetir uma vez')?.parameters ?? {})
  for (const m of ['foto:prometida_sem_envio', 'espera:protelatoria_sem_acao', 'compra:fora_da_empresa', 'catalogo:nega_sem_busca_alternativa']) if (!retry.includes(m)) falhas.push(`WF2: a repetição de uma rodada não cobre o motivo ${m}`)
  if (!ler('n8n/GBH-FERRAMENTA-verificar_frete.json').includes('verificar_frete_conversa')) falhas.push('ferramenta verificar_frete não usa verificar_frete_conversa')
  if (!ler('n8n/GBH-FERRAMENTA-enviar_foto_produto.json').includes('fotos_enviadas') || /vai separar as fotos e já envia/.test(ler('n8n/GBH-FERRAMENTA-enviar_foto_produto.json'))) falhas.push('ferramenta enviar_foto_produto voltou a prometer foto sem envio')
  const po = ler('supabase/functions/produto-opcoes/index.ts')
  if (!po.includes('fotos_enviadas') || !po.includes('opcoesSemFoto') || !po.includes('urlPublicaDaVitrine')) falhas.push('produto-opcoes precisa devolver fotos_enviadas, opcoes_sem_foto e usar a URL pública da vitrine como último recurso')
}

// Lote B (16/12/2026): reativação sempre renova o link /pagar antes de enviar, 3% visível no /pagar e falha assíncrona da prospecção.
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m76 = ler('supabase/migrations/20261231000076_reativacao_link_renovado_e_prospeccao_falha.sql')
  for (const marca of ["lock_timeout = '5s'", 'link_pagar_renovar_para_envio', 'checkout_link_garantir', 'link_indisponivel', 'followup_link_indisponivel', 'reativa3_preparar', 'followup_montar',
    'prospeccao_disparo_falha_meta', "'falhou'", 'prospeccao_circuito_abrir', 'erro_codigo', '131026']) {
    if (!m76.includes(marca)) falhas.push(`migration do Lote B (link renovado e falha da prospecção) perdeu "${marca}"`)
  }
  const reativa = m76.slice(m76.indexOf('function public.reativa3_preparar'))
  if (!/checkout_link_garantir/.test(reativa.slice(0, reativa.indexOf('$$;', 20) + 3))) falhas.push('reativa3_preparar precisa renovar o link pelo banco (checkout_link_garantir) mesmo sem desconto')
  const m77 = ler('supabase/migrations/20261231000077_prospeccao_vaga_do_dia_falhou.sql')
  if (!m77.includes("status = 'enviado'") || !m77.includes("'reservado'")) falhas.push('a vaga do dia da prospecção precisa devolver a vaga do disparo que falhou (só enviado ou reservado recente conta)')
  const m78 = ler('supabase/migrations/20261231000078_reativar_listas_com_link_pelo_token.sql')
  if (!m78.includes('checkout_token') || !m78.includes("'https://suagraficabh.com.br/pagar/'")) falhas.push('listas de reativação precisam montar o link /pagar pelo token quando payment_link está vazio')
  const t = ler('supabase/tests/reativacao_link_prospeccao_falha.sql')
  if (!t.includes('rollback;') || !t.includes('desconto_valor') || !t.includes('181,81') || !t.includes('prospeccao_disparo_falha_meta')) falhas.push('teste SQL do Lote B precisa cobrir link renovado, desconto de 3% e falha da prospecção, terminando em rollback')
  const wh = ler('supabase/functions/whatsapp-webhook/index.ts')
  if (!wh.includes('prospeccao_disparo_falha_meta') || !wh.includes("s.status === 'failed'")) falhas.push('whatsapp-webhook precisa registrar a falha assíncrona da Meta na prospecção')
  if (!ler('src/lib/linkPagar.ts').includes('link_pagar_renovar_para_envio')) falhas.push('src/lib/linkPagar.ts precisa chamar link_pagar_renovar_para_envio')
  for (const f of ['src/features/orders/ReativarPagamentosPendentes.tsx', 'src/features/orders/ReativarHoje.tsx', 'src/features/inbox/ChatPanel.tsx', 'src/pages/Kanban.tsx']) {
    if (!ler(f).includes('renovarLinkPagar(')) falhas.push(`${f} precisa renovar o link /pagar antes de enviar ou copiar`)
  }
  const cc = ler('ecommerce/components/pagar/CheckoutCliente.tsx')
  for (const marca of ['Valor original', 'c.total + c.desconto_valor', 'c.desconto_pct', 'c.desconto_valor']) if (!cc.includes(marca)) falhas.push(`/pagar no celular precisa mostrar valor original, % e desconto ("${marca}")`)
  // o desconto exibido é exatamente original - desconto = total (o mesmo cálculo da view order_financials)
  const orig = 348.89, pct = 3, desc = Math.round(orig * pct) / 100, total = Math.round((orig - desc) * 100) / 100
  if (Math.abs(orig - desc - total) > 0.005 || desc !== 10.47 || total !== 338.42) falhas.push('conta do desconto de 3% não fecha (348,89 - 10,47 = 338,42)')
}
// Lote C (16/12/2026): fila "Ligar agora" (prioridade e higiene no banco) e "Calcular frete" na conversa (motor real, sem custo)
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const lig = await import('../src/lib/ligarAgora.ts')
  const fr = await import('../src/lib/freteManual.ts')
  const m = ['079', '080', '081'].map((n) => readdirSync(join(raiz, 'supabase/migrations')).find((f) => f.startsWith(`20261231000${n}_`))).map((f) => (f ? ler(`supabase/migrations/${f}`) : ''))
  const sql = m.join('\n').toLowerCase()
  // banco: higiene da fila
  for (const marca of [
    "payment_status is distinct from 'aprovado'", "status_lead, '') <> 'perdido'", 'marketing_consent is distinct from', 'marketing_suppressions', 'private.l5_conversa_luto', 'private.cliente_encerrado',
    "interval '4 hours'", "'descartado'", 'adiar_ate', "'aguardando_pagamento' then 1 when 'parado_arte' then 2 else 3", "interval '72 hours'", 'lock_timeout',
  ]) if (!sql.includes(marca.toLowerCase())) falhas.push(`fila Ligar agora (migrations 079 a 081): falta a regra ${marca}`)
  if (!/revoke all on function public\.ligar_agora_listar\(\) from public, anon/.test(sql) || !/alter table public\.ligacao_fila_acoes enable row level security/.test(sql)) falhas.push('fila Ligar agora: precisa de RLS e sem execute para anon')
  const ctxFn = sql.slice(sql.indexOf('create or replace function public.frete_manual_contexto'), sql.indexOf('revoke all on function public.frete_manual_contexto'))
  const retorno = ctxFn.slice(ctxFn.lastIndexOf('return jsonb_build_object('))
  if (!ctxFn || /custo|unit_cost|piso|fornecedor|margem/.test(retorno)) falhas.push('frete manual: o contexto não pode devolver custo, piso, fornecedor nem margem')
  const t = ler('supabase/tests/lote_c_fila_ligar_agora.sql')
  for (const marca of ['rollback;', 'higiene: ', 'prioridade 1', 'prioridade 2', 'prioridade 3', 'snooze vencido', 'frete: contexto']) if (!t.includes(marca)) falhas.push(`teste SQL do Lote C precisa cobrir "${marca}"`)
  // prioridade e apresentação (funções puras)
  const linha = { item_principal: 'Cartão de visita', quantidade: 500, itens: 2, total: 331.06, etapa: 'aguardando_pagamento', horas_parado: 3, titulo: null, ligacoes: 1 }
  const r = lig.resumoLigacao(linha)
  if (!r.includes('500x Cartão de visita') || !r.includes('(+1 item)') || !r.includes('331,06') || !r.includes('Aguardando pagamento') || !r.includes('há 3 h') || !r.includes('já ligou 1x')) falhas.push(`resumo da ligação fora do padrão: ${r}`)
  if (lig.telHref('553184891672') !== 'tel:+553184891672' || lig.telHref('3184891672') !== 'tel:+553184891672') falhas.push('tel: precisa discar em E.164 com 55')
  if (lig.tempoParado(0.4) !== 'há 24 min' || lig.tempoParado(30) !== 'há 30 h' || lig.tempoParado(72) !== 'há 3 dias') falhas.push('tempoParado fora do padrão')
  const ordem = lig.CATEGORIAS_LIGACAO.map((c) => c.value).join(',')
  if (ordem !== 'aguardando_pagamento,parado_arte,orcamento_quente') falhas.push('ordem de prioridade das categorias mudou')
  const g = lig.agruparPorCategoria([{ ...linha, categoria: 'orcamento_quente', order_id: 'a' }, { ...linha, categoria: 'aguardando_pagamento', order_id: 'b' }] as never)
  if (g.aguardando_pagamento.length !== 1 || g.orcamento_quente.length !== 1 || g.parado_arte.length !== 0) falhas.push('agruparPorCategoria separou errado')
  // frete manual: CEP, resumo e motivos
  if (!fr.cepValido('30160-040') || fr.cepValido('3016004') || fr.cepFormatado('30160040') !== '30160-040') falhas.push('CEP do frete manual mal tratado')
  const res = { ok: true, endereco: { cep: '33903403', logradouro: null, bairro: 'Centro', cidade: 'Ribeirão das Neves', uf: 'MG' }, frete_gratis: false, regiao_central: false, pedido_minimo: 150, valor_considerado: 331.06, falta_para_frete_gratis: 20,
    opcoes: [{ tipo: 'retirada', nome: 'Retirada agendada no centro de BH', valor: 0, prazo_dias: null, gratis: true }, { tipo: 'aplicativo', nome: 'Entrega por aplicativo', valor: null, prazo_dias: null, gratis: false, a_combinar: true }, { tipo: 'pac', nome: 'PAC (Correios)', valor: 18.5, prazo_dias: 6, gratis: false }],
    correios: { disponivel: true, motivo: null, origem_pacote: 'padrao' } }
  const txt = fr.resumoFrete(res as never)
  if (!txt.includes('33903-403') || !txt.includes('Grátis') || !txt.includes('A combinar') || !txt.includes('R$') || !txt.includes('até 6 dias úteis') || !txt.includes('Faltam')) falhas.push(`resumo do frete fora do padrão: ${txt}`)
  if (/custo|piso|margem|fornecedor|rua rio de janeiro/i.test(txt)) falhas.push('resumo do frete vazou dado interno')
  // Edge Function: motor real, login do atendente, nada inventado sem token
  const ef = ler('supabase/functions/frete-manual/index.ts')
  for (const marca of ['requireStaff', "rpc('verificar_frete_conversa'", 'SUPERFRETE_TOKEN', "'a_confirmar'", 'corpoSuperFrete', 'juntarPacotes']) if (!ef.includes(marca)) falhas.push(`frete-manual precisa de ${marca}`)
  if (!/\[functions\.frete-manual\]\s*verify_jwt = true/.test(ler('supabase/config.toml'))) falhas.push('frete-manual precisa de verify_jwt = true no config.toml')
  // Telas
  const pag = ler('src/pages/LigarAgora.tsx')
  for (const marca of ['telHref', 'Liguei, retornar depois', 'Reativado', 'Descartar', 'Abrir conversa', 'useRegistrarLigacao']) if (!pag.includes(marca)) falhas.push(`tela Ligar agora precisa de ${marca}`)
  if (!ler('src/App.tsx').includes('/ligar-agora') || !ler('src/components/Layout.tsx').includes("'/ligar-agora'")) falhas.push('Ligar agora precisa de rota e item de menu')
  const fb = ler('src/features/inbox/FreteBotao.tsx')
  for (const marca of ['frete_manual_contexto', "'frete-manual'", 'Copiar resumo', 'Calcular frete', 'resumoFrete']) if (!fb.includes(marca)) falhas.push(`FreteBotao precisa de ${marca}`)
  if (!ler('src/features/inbox/ChatPanel.tsx').includes('<FreteBotao')) falhas.push('ChatPanel precisa exibir o botão Calcular frete')
  // não mexe no WF2 nem nos workflows do n8n
  for (const f of readdirSync(n8n)) if (/ligar_agora|frete_manual|frete-manual/.test(readFileSync(join(n8n, f), 'utf8'))) falhas.push(`${f}: o Lote C não toca nos workflows do n8n`)
}

// Lote D (16/12/2026): convite de avaliação no Google 7 dias depois da entrega, um por cliente para sempre
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m = ler('supabase/migrations/20261231000082_lote_d_avaliacao_google_pos_entrega.sql')
  if (!/lock_timeout/.test(m)) falhas.push('Lote D: migration sem lock_timeout')
  for (const marca of ['telefone_chave text not null unique', 'avaliacao_chave', 'avaliacao_convite_chave', 'avaliacao_bloqueio', 'avaliacao_google_proximo', 'avaliacao_google_confirmar', 'avaliacao_google_falhar',
    'menos_de_7_dias', 'fora_da_janela', 'ja_convidado', 'optout', "'luto'", 'reclamacao_aberta', 'cancelado_estornado_excluido', "'teste'", 'marketing_sem_consentimento',
    "'link_confirmado', false", "'ligado', false", 'avaliacao-google-disparo', '*/15 12-20 * * 1-6', "'pos_venda_avaliacao', 'avaliacao_google_pos_entrega'", 'template_nao_aprovado', 'fora_do_horario']) {
    if (!m.includes(marca)) falhas.push(`Lote D: migration sem ${marca}`)
  }
  if (/pos_venda_avaliacao['"]?\s*;/.test(ler('supabase/migrations/20261231000082_lote_d_avaliacao_google_pos_entrega.sql').replace(/'pos_venda_avaliacao', 'avaliacao_google_pos_entrega'/g, ''))) falhas.push('Lote D: não pode religar o template antigo pos_venda_avaliacao')
  const ef = ler('supabase/functions/avaliacao-google/index.ts')
  for (const marca of ['CRON_SECRET', 'avaliacao_google_proximo', 'avaliacao_google_confirmar', 'avaliacao_google_falhar', 'r.codigo == null']) if (!ef.includes(marca)) falhas.push(`Lote D: avaliacao-google sem ${marca}`)
  if (!/\[functions\.avaliacao-google\]\s*\nverify_jwt = false/.test(ler('supabase/config.toml'))) falhas.push('Lote D: avaliacao-google precisa de verify_jwt = false (só o cron chama, com x-cron-secret)')
  if (/https:\/\/g\.page\//.test(ef) || /https:\/\/g\.page\//.test(ler('supabase/functions/_shared/templates.ts'))) falhas.push('Lote D: o link do Google fica só em app_settings.avaliacao_google, nunca no código')
  if (!ler('supabase/functions/_shared/templates.ts').includes("'avaliacao_google_pos_entrega'") || !ler('src/lib/templates-oficiais.ts').includes("'avaliacao_google_pos_entrega'")) falhas.push('Lote D: template avaliacao_google_pos_entrega fora da lista oficial')
  const m83 = ler('supabase/migrations/20261231000083_lote_d_link_oficial_avaliacao.sql')
  if (!/lock_timeout/.test(m83) || !m83.includes('https://g.page/r/CZ6eNNGjdgO4EBM/review') || !m83.includes("'link_confirmado', true") || !m83.includes('VOLTEI5,link_avaliacao')) falhas.push('Lote D: migration 083 do link oficial incompleta')
  if (!ler('supabase/tests/lote_d_avaliacao_google.sql').includes('raise exception')) falhas.push('Lote D: teste SQL sumiu ou perdeu o rollback')
  for (const f of readdirSync(n8n)) if (/avaliacao_google|avaliacao-google/.test(readFileSync(join(n8n, f), 'utf8'))) falhas.push(`${f}: o Lote D não toca nos workflows do n8n`)
}
// Recesso de fim de ano 2026 (18/12/2026): 24/12, 25/12, 31/12 e 01/01 fechados, fonte única em holidays
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m84 = ler('supabase/migrations/20261231000084_recesso_fim_de_ano_2026.sql')
  for (const marca of ["lock_timeout = '5s'", "'2026-12-24'", "'2026-12-31'", 'on conflict (day) do nothing', 'public.is_business_day', 'private.prospeccao_horario_comercial', 'from public.holidays h where h.day = v_loc::date', 'empresa-recesso-fim-de-ano-2026', '04/01/2027', 'resposta_pronta', 'revisar = false']) {
    if (!m84.includes(marca)) falhas.push(`migration do recesso de fim de ano perdeu "${marca}"`)
  }
  if (/delete\s+from\s+public\.holidays|drop\s+table/i.test(m84)) falhas.push('recesso: a migration precisa ser aditiva')
  // 25/12 e 01/01 já são feriado desde a Etapa 7 (fonte única do cálculo de prazo)
  const m07 = ler('supabase/migrations/20261028000007_prazo_entrega.sql')
  for (const dia of ["'2026-12-25'", "'2027-01-01'"]) if (!m07.includes(dia)) falhas.push(`holidays perdeu ${dia}`)
  const t84 = ler('supabase/tests/recesso_fim_de_ano_2026.sql')
  for (const marca of ["'2026-12-28'", "'2027-01-04'", 'RECESSO OK', 'add_business_days']) if (!t84.includes(marca)) falhas.push(`teste SQL do recesso perdeu "${marca}"`)
  // nenhum cálculo paralelo de dia útil no front da loja nem no /pagar: a data de pronto sempre vem do banco
  for (const f of ['ecommerce/lib/pagar.ts', 'ecommerce/lib/vitrine.ts']) if (/add_business|isBusinessDay|diasUteis\(/i.test(ler(f))) falhas.push(`${f}: calcula dia útil por conta própria (use a data do banco)`)
}
// Felicitação de fim de ano 2026 + limpeza do recesso em 04/01/2027 (migration 085)
{
  const ler = (f: string) => readFileSync(join(raiz, f), 'utf8')
  const m85 = ler('supabase/migrations/20261231000085_felicitacao_fim_de_ano_e_limpeza_recesso.sql')
  if (!/lock_timeout/.test(m85)) falhas.push('felicitação: migration sem lock_timeout')
  if (/drop\s+table|delete\s+from\s+public\./i.test(m85)) falhas.push('felicitação: a migration precisa ser aditiva')
  for (const marca of ['private.recesso_limpar', "date '2027-01-04'", "slug = 'empresa-recesso-fim-de-ano-2026' and ativo", 'cron.unschedule', 'recesso-fim-de-ano-limpeza',
    'felicitacao_fim_ano_envios', 'telefone_chave text not null unique', 'felicitacao_candidatos', 'felicitacao_bloqueio', 'felicitacao_proximo', 'felicitacao_confirmar', 'felicitacao_falhar',
    "'ligado', true", "'data', '2026-12-23'", "'hora_inicio', '16:00'", "'hora_fim', '17:45'", "'por_minuto', 25", 'felicitacao-fim-de-ano-2026', "'* 19-20 23 12 *'",
    'fora_da_janela', 'template_nao_aprovado', 'cadencia', 'desligado', 'sem_pedido_pago', "'optout'", "'luto'", 'reclamacao_aberta', 'ja_enviado', 'prospeccao_variantes_tel', 'avaliacao_chave', 'fu_nome', '131049']) {
    if (!m85.includes(marca)) falhas.push(`felicitação: migration sem ${marca}`)
  }
  const ef = ler('supabase/functions/felicitacao-fim-de-ano/index.ts')
  for (const marca of ['CRON_SECRET', 'felicitacao_proximo', 'felicitacao_confirmar', 'felicitacao_falhar', 'r.codigo == null', 'statusTemplate', 'erroPermanente', '130429']) if (!ef.includes(marca)) falhas.push(`felicitação: função sem ${marca}`)
  if (!/\[functions\.felicitacao-fim-de-ano\]\s*\nverify_jwt = false/.test(ler('supabase/config.toml'))) falhas.push('felicitação: precisa de verify_jwt = false (só o cron chama, com x-cron-secret)')
  const tpl = "{ name: 'felicitacao_fim_de_ano_2026', language: 'pt_BR', category: 'MARKETING', vars: 1 }"
  if (!ler('supabase/functions/_shared/templates.ts').includes(tpl) || !ler('src/lib/templates-oficiais.ts').includes(tpl)) falhas.push('felicitação: template fora da lista oficial')
  // texto aprovado pelo dono: sem venda, sem PARAR, com acentuação
  const corpo = m85.slice(m85.indexOf('$t$') + 3, m85.indexOf('$t$', m85.indexOf('$t$') + 3))
  if (!corpo.startsWith('Olá, {{1}}!') || !corpo.includes('confiança') || !corpo.includes('ótimos') || !corpo.includes('você') || !corpo.includes('04/01/2027')) falhas.push('felicitação: texto do template fora do aprovado pelo dono')
  if (/parar|desconto|promo|compre|oferta|pre[çc]o|R\$/i.test(corpo)) falhas.push('felicitação: o texto não pode ter venda nem instrução de PARAR')
  // ajustes do dono (086): reclamação aberta e needs_human não bloqueiam mais; consentimento none e opted_in entram
  const m86 = ler('supabase/migrations/20261231000086_felicitacao_ajustes_dono.sql')
  if (!/lock_timeout/.test(m86)) falhas.push('felicitação 086: migration sem lock_timeout')
  if (/needs_human|reclamacao_aberta|reclama\|defeito/.test(m86.replace(/^--.*$/gm, ''))) falhas.push('felicitação 086: a função não pode mais bloquear por reclamação nem needs_human')
  for (const marca of ["'optout'", "'luto'", "'teste'", "'sem_pedido_pago'", "'ja_enviado'", 'exigir_optin']) if (!m86.includes(marca)) falhas.push(`felicitação 086: sem ${marca}`)
  if (/exigir_optin['"]?\s*[:,]\s*true|"exigir_optin":true/.test(m86)) falhas.push('felicitação 086: exigir_optin segue false (opted_in e none)')
  // a função só aceita o cron do banco: segredo interno no header, comparado inteiro
  if (!/sent\.length !== cronSecret\.length \|\| sent !== cronSecret/.test(ef) || !/x-cron-secret/.test(ef) || !m85.includes("'x-cron-secret'")) falhas.push('felicitação: a função precisa validar x-cron-secret igual ao enviado pelo cron')
  const t85 = ler('supabase/tests/felicitacao_fim_de_ano_e_recesso.sql')
  for (const marca of ['FELICITACAO OK', 'raise exception', "'2027-01-04 03:00:00+00'", 'fora_da_janela', 'template_nao_aprovado', 'ja_enviado', 'recesso_limpar']) if (!t85.includes(marca)) falhas.push(`felicitação: teste SQL perdeu "${marca}"`)
  for (const f of readdirSync(n8n)) if (/felicitacao_fim|felicitacao-fim/.test(readFileSync(join(n8n, f), 'utf8'))) falhas.push(`${f}: a felicitação não toca nos workflows do n8n`)
}
if (falhas.length) { console.error('FALHOU contratos:\n- ' + falhas.join('\n- ')); process.exit(1) }
console.log(`OK: contratos (${rpcs.size} RPCs e ${edges.size} Edge Functions do n8n conferidas, prompt sem instruções conflitantes)`)
