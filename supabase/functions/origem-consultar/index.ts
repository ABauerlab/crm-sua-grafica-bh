import { corsHeaders, json, requireOwnerOrServer, serviceClient } from '../_shared/http.ts'

// Consulta ao vivo de um SKU na origem logada (Chrome persistente na VPS). Dono, service role (n8n) ou x-cron-secret.
// Entrada: { sku, quantidade?, conversation_id?, limite_ms?, forcar? }.
// Lote 4: lê primeiro o cache de origem_consultas (até 6 h, responde em menos de 1 s); sem cache, consulta a VPS e devolve
// acabamentos[] com nome, dias adicionais e PREÇO DE VENDA calculado no banco (public.origem_opcoes). Nunca devolve custo,
// nome do fornecedor, endereço da origem nem URL de imagem.
// Sem resposta a tempo: devolve status "a_confirmar" (a Laura diz "vou confirmar com a produção") e alerta o dono.
// Modo (app_settings.origem.modo): 'observar' (só registra) ou 'atualizar' (custo e prazo SÓ SOBEM no catálogo; queda apenas registra).

const ORIENTACAO_CONFIRMAR =
  'Não negue o acabamento, o corte nem a medida. Diga ao cliente, de forma natural, que vai confirmar com a produção e já retorna. Não cite valor nem prazo desse acabamento. O dono já foi avisado.'

type Corpo = { sku?: unknown; quantidade?: unknown; conversation_id?: unknown; limite_ms?: unknown; forcar?: unknown }

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)
  const db = serviceClient()
  const cronSecret = Deno.env.get('CRON_SECRET') ?? ''
  const enviado = req.headers.get('x-cron-secret') ?? ''
  const porCron = cronSecret.length > 0 && enviado.length === cronSecret.length && enviado === cronSecret
  if (!porCron && !(await requireOwnerOrServer(req, db))) return json({ error: 'Não autorizado.' }, 401)

  let corpo: Corpo = {}
  try { corpo = (await req.json()) as Corpo } catch { return json({ error: 'Corpo inválido.' }, 400) }
  const sku = String(corpo.sku ?? '').trim().toUpperCase()
  if (!/^[A-Z0-9\-_]{2,40}$/.test(sku)) return json({ error: 'Informe o sku.' }, 400)
  const qtdNum = Number(corpo.quantidade)
  const quantidade = Number.isFinite(qtdNum) && qtdNum > 0 ? Math.round(qtdNum) : null
  const conversa = /^[0-9a-f-]{36}$/i.test(String(corpo.conversation_id ?? '')) ? String(corpo.conversation_id) : null
  const limiteNum = Number(corpo.limite_ms)
  const limite = Math.min(60000, Math.max(5000, Number.isFinite(limiteNum) && limiteNum > 0 ? limiteNum : 60000))
  const inicio = Date.now()

  const { data: cfgRow } = await db.from('app_settings').select('value').eq('key', 'origem').maybeSingle()
  const cfg = (cfgRow?.value ?? {}) as { modo?: string; validade_cache_horas?: number }
  const modo = String(cfg.modo ?? 'observar')
  const horasCache = Number(cfg.validade_cache_horas) > 0 ? Number(cfg.validade_cache_horas) : 6

  const opcoes = async (maxHoras: number) => {
    const { data } = await db.rpc('origem_opcoes', { p_sku: sku, p_quantidade: quantidade, p_max_horas: maxHoras })
    return (data ?? null) as Record<string, unknown> | null
  }
  // Sem leitura ao vivo: usa a última leitura de até 3 dias; sem nenhuma, "vou confirmar com a produção" + alerta ao dono.
  const semConsulta = async (motivo: string) => {
    const antigo = await opcoes(72)
    if (antigo?.ok) return json({ ...antigo, status: 'ok', fonte: 'cache_antigo', aviso: 'Leitura de até 3 dias atrás: confirme com a produção antes de prometer prazo do acabamento.' })
    if (conversa) await db.rpc('origem_consulta_falhou_alertar', { p_conversation: conversa, p_sku: sku, p_motivo: motivo })
    return json({ ok: false, status: 'a_confirmar', motivo, acabamentos: [], orientacao: ORIENTACAO_CONFIRMAR })
  }

  // 1) Cache de até 6 h: responde na hora
  if (corpo.forcar !== true) {
    const cache = await opcoes(horasCache)
    if (cache?.ok) return json({ ...cache, status: 'ok', fonte: 'cache' })
    if (cache?.motivo === 'sku_inexistente') return json({ ok: false, status: 'sku_inexistente', acabamentos: [], orientacao: 'SKU inexistente: use o código exato de buscar_produto.' })
  }

  const { data: seg } = await db.from('app_segredos').select('chave, valor').in('chave', ['origem_api_url', 'origem_api_token'])
  const url = seg?.find((s) => s.chave === 'origem_api_url')?.valor
  const token = seg?.find((s) => s.chave === 'origem_api_token')?.valor
  if (!url || !token) return await semConsulta('origem_nao_configurada')

  // Sem sessão logada na VPS: não espera
  const { data: sess } = await db.from('origem_sessao').select('logado').eq('id', true).maybeSingle()
  if (sess?.logado !== true) return await semConsulta('sessao_expirada')

  const { data: info } = await db.rpc('origem_caminho_do_sku', { p_sku: sku })
  if (!info?.ok) return await semConsulta(String(info?.motivo ?? 'sem_pagina_mapeada'))

  // 2) Consulta ao vivo com o tempo que sobrou (o despachante do n8n corta em 20 s)
  let dados: Record<string, unknown> | null = null
  const restante = Math.max(2000, limite - (Date.now() - inicio) - 1500)
  const ctl = new AbortController()
  const t = setTimeout(() => ctl.abort(), restante)
  try {
    const res = await fetch(`${url}/consultar`, { method: 'POST', headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json' }, body: JSON.stringify({ caminho: info.caminho }), signal: ctl.signal })
    const j = await res.json().catch(() => ({}))
    if (!res.ok || !j.ok) {
      await db.rpc('origem_registrar', { p_sku: sku, p_caminho: info.caminho, p_status: 'erro', p_custo: info.custo, p_detalhe: { erro: j.error ?? `http_${res.status}` } })
      return await semConsulta(j.error === 'sessao_expirada' ? 'sessao_expirada' : 'origem_indisponivel')
    }
    dados = j
  } catch (e) {
    const tempo = (e as Error).name === 'AbortError'
    console.error('Falha ao consultar a origem:', tempo ? 'tempo esgotado' : (e as Error).message)
    return await semConsulta(tempo ? 'tempo_esgotado' : 'origem_indisponivel')
  } finally {
    clearTimeout(t)
  }

  // 3) Aplica a leitura ao catálogo (custo e prazo só sobem; tamanho final de embalagens é gravado) e registra a consulta
  const aplicar = modo === 'atualizar'
  const { data: res } = await db.rpc('origem_aplicar', { p_sku: sku, p_dados: dados, p_aplicar: aplicar })
  const status = String(res?.status ?? 'inconclusivo')
  const imagens = ((dados?.imagens as { src: string }[] | undefined) ?? []).map((i) => i.src)
  const foto = imagens.find((u) => u.toUpperCase().includes(sku)) ?? null
  await db.rpc('origem_registrar', {
    p_sku: sku, p_caminho: info.caminho, p_status: status, p_custo: Number(info.custo),
    p_detalhe: { custo_origem: res?.custo_origem, aplicado: res?.aplicado, motivo: res?.motivo, prazo_origem: res?.prazo_origem, prazo_catalogo: res?.prazo_catalogo, tamanho_final: res?.tamanho_final,
      ficha: dados?.ficha, valor_servico: dados?.valor_servico, acabamentos: dados?.acabamentos, quantidades: dados?.quantidades, foto_url: foto, imagens: imagens.slice(0, 12), cache: dados?.cache },
  })

  // 4) Resposta: acabamentos com preço de venda do banco. Sem custo, sem endereço da origem, sem URL de imagem.
  const agora = await opcoes(1)
  if (!agora?.ok) return await semConsulta('leitura_sem_opcoes')
  return json({ ...agora, status: 'ok', fonte: 'ao_vivo', conferencia: status, custo_atualizado: res?.aplicado === true, tamanho_final: res?.tamanho_final ?? null, tem_foto: !!foto })
})
