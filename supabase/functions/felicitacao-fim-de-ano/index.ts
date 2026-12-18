import { corsHeaders, json, requireEnv, serviceClient } from '../_shared/http.ts'
import { enviarTemplate, statusTemplate, type WaEnv } from '../_shared/wapp.ts'
import { corpoTemplate, erroPermanente } from '../_shared/proativo.ts'

// Felicitação de Natal e Ano-Novo 2026/2027: UMA mensagem, só em 23/12/2026 (16:00 a 17:45 de Brasília), só para quem já pagou pedido.
// Só o cron do banco chama (x-cron-secret). TODAS as regras ficam no banco (felicitacao_proximo): interruptor, data e hora,
// template APPROVED, cadência por minuto, higiene (opt-out, luto, teste, reclamação) e 1 envio por telefone para sempre.
// Aqui só se envia e se registra. Erro de rede é ambíguo (a Meta pode ter aceitado) e por isso NUNCA reenvia: vira "desistido".
// 131049 (limite de marketing por pessoa) desiste daquele telefone e a fila segue; 130429 (vazão) para a rodada e tenta no minuto seguinte.
const POR_RODADA_TETO = 30
const ESPERA_MS = 1400
const PARA_RODADA = [130429, 131048, 368, 130472, 190]

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)

  const cronSecret = Deno.env.get('CRON_SECRET')
  const sent = req.headers.get('x-cron-secret')
  if (!cronSecret || !sent || sent.length !== cronSecret.length || sent !== cronSecret) return json({ error: 'Não autorizado.' }, 401)
  const env = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID', 'WHATSAPP_WABA_ID') as WaEnv | null
  if (!env) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)

  const db = serviceClient()
  const { data: cfgRow } = await db.from('app_settings').select('value').eq('key', 'felicitacao_fim_ano_2026').maybeSingle()
  const cfg = (cfgRow?.value ?? {}) as { por_minuto?: number; template?: string }
  const porRodada = Math.min(Math.max(Number(cfg.por_minuto ?? 25) || 25, 1), POR_RODADA_TETO)
  const template = cfg.template ?? 'felicitacao_fim_de_ano_2026'

  let enviados = 0
  let falhas = 0
  let motivo: string | null = null
  let sincronizou = false
  for (let i = 0; i < porRodada; i++) {
    let { data, error } = await db.rpc('felicitacao_proximo')
    if (error) { motivo = 'erro_banco'; break }
    let p = data as { ok?: boolean; motivo?: string; envio_id?: string; wa_id?: string; template?: string; variaveis?: string[] } | null
    // template ainda não aprovado no cache: confere na Meta uma vez e tenta de novo; se continuar pendente, aborta com zero envios
    if (p?.motivo === 'template_nao_aprovado' && !sincronizou) {
      sincronizou = true
      const st = await statusTemplate(env, db, template)
      if (st === 'APPROVED') {
        ;({ data, error } = await db.rpc('felicitacao_proximo'))
        if (error) { motivo = 'erro_banco'; break }
        p = data as typeof p
      } else {
        console.error(`Felicitação de fim de ano ABORTADA: template ${template} está ${st ?? 'sem consulta'} na Meta. Zero envios.`)
      }
    }
    if (!p?.ok || !p.envio_id || !p.wa_id || !p.template) { motivo = p?.motivo ?? 'sem_candidato'; break }
    const vars = (p.variaveis ?? []).map((v) => String(v))

    const r = await enviarTemplate(env, p.wa_id, p.template, vars)
    if (!r.ok) {
      falhas++
      // sem código da Meta = a requisição pode ter chegado: não reenviar
      const permanente = r.codigo == null || erroPermanente(r.codigo)
      await db.rpc('felicitacao_falhar', { p_envio: p.envio_id, p_codigo: r.codigo ?? null, p_permanente: permanente })
      if (r.codigo != null && PARA_RODADA.includes(r.codigo)) { motivo = `meta_${r.codigo}`; break }
      continue // inclui 131049: só aquele telefone desiste e a fila segue
    }
    const { data: tpl } = await db.from('templates_cache').select('body').eq('name', p.template).eq('language', 'pt_BR').maybeSingle()
    const corpo = corpoTemplate(tpl?.body as string | null, vars, vars.join(' '))
    const { error: cfErr } = await db.rpc('felicitacao_confirmar', { p_envio: p.envio_id, p_wa_message_id: r.wa_message_id ?? null, p_corpo: corpo })
    if (cfErr) {
      // enviou, mas o registro falhou: marca como enviado para a trava de 1 por telefone continuar valendo
      console.error('Felicitação enviada, mas falhou ao registrar:', cfErr.message)
      await db.from('felicitacao_fim_ano_envios').update({ status: 'enviado', enviado_em: new Date().toISOString(), wa_message_id: r.wa_message_id ?? null }).eq('id', p.envio_id)
    }
    enviados++
    await new Promise((ok) => setTimeout(ok, ESPERA_MS))
  }
  return json({ ok: true, enviados, falhas, motivo })
})
