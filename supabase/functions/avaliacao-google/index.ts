import { corsHeaders, json, requireEnv, serviceClient } from '../_shared/http.ts'
import { enviarTemplate, type WaEnv } from '../_shared/wapp.ts'
import { erroPermanente } from '../_shared/proativo.ts'

// Convite de avaliação no Google 7 dias depois da entrega (Lote D). Só o cron do banco chama (x-cron-secret).
// TODAS as regras ficam no banco (avaliacao_google_proximo): interruptor e link confirmados, horário (seg a sáb, 9h às 18h de Brasília),
// template APPROVED, teto do dia, e um convite por cliente para sempre (unicidade do telefone sem o 9). Aqui só se envia e se registra.
// Falha: a Meta recusou com código técnico = até 3 tentativas com espera (1 h, 6 h). Erro de rede é ambíguo (a Meta pode ter aceitado)
// e por isso NUNCA reenvia: o convite vira "desistido" e continua bloqueando o telefone. Sem loop e sem segundo envio.
const MAX_POR_RODADA_TETO = 10

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)

  const cronSecret = Deno.env.get('CRON_SECRET')
  const sent = req.headers.get('x-cron-secret')
  if (!cronSecret || !sent || sent.length !== cronSecret.length || sent !== cronSecret) return json({ error: 'Não autorizado.' }, 401)
  const env = requireEnv('WHATSAPP_TOKEN', 'WHATSAPP_PHONE_NUMBER_ID') as WaEnv | null
  if (!env) return json({ error: 'Integração com o WhatsApp não configurada no servidor.' }, 500)

  const db = serviceClient()
  const { data: cfgRow } = await db.from('app_settings').select('value').eq('key', 'avaliacao_google').maybeSingle()
  const porRodada = Math.min(Math.max(Number((cfgRow?.value as { por_rodada?: number } | null)?.por_rodada ?? 5) || 5, 1), MAX_POR_RODADA_TETO)

  let enviados = 0
  let falhas = 0
  let motivo: string | null = null
  for (let i = 0; i < porRodada; i++) {
    const { data, error } = await db.rpc('avaliacao_google_proximo')
    if (error) { motivo = 'erro_banco'; break }
    const p = data as { ok?: boolean; motivo?: string; convite_id?: string; wa_id?: string; template?: string; variaveis?: string[] } | null
    if (!p?.ok || !p.convite_id || !p.wa_id || !p.template) { motivo = p?.motivo ?? 'sem_candidato'; break }
    const vars = (p.variaveis ?? []).map((v) => String(v))

    const r = await enviarTemplate(env, p.wa_id, p.template, vars)
    if (!r.ok) {
      falhas++
      // sem código da Meta = a requisição pode ter chegado: não reenviar
      const permanente = r.codigo == null || erroPermanente(r.codigo)
      await db.rpc('avaliacao_google_falhar', { p_convite: p.convite_id, p_codigo: r.codigo ?? null, p_permanente: permanente })
      if (r.codigo != null && [130429, 131048, 131049, 131056, 368, 130472, 190].includes(r.codigo)) { motivo = `meta_${r.codigo}`; break }
      continue
    }
    const { data: tpl } = await db.from('templates_cache').select('body').eq('name', p.template).eq('language', 'pt_BR').maybeSingle()
    const corpo = ((tpl?.body as string | null) ?? vars.join(' ')).replace(/\{\{(\d+)\}\}/g, (_m: string, n: string) => vars[Number(n) - 1] ?? '')
    const { error: cfErr } = await db.rpc('avaliacao_google_confirmar', { p_convite: p.convite_id, p_wa_message_id: r.wa_message_id ?? null, p_corpo: corpo })
    if (cfErr) {
      // enviou, mas o registro falhou: marca como enviado para a trava de um convite por cliente continuar valendo
      console.error('Convite de avaliação enviado, mas falhou ao registrar:', cfErr.message)
      await db.from('avaliacao_google_convites').update({ status: 'enviado', enviado_em: new Date().toISOString(), wa_message_id: r.wa_message_id ?? null }).eq('id', p.convite_id)
    }
    enviados++
    await new Promise((ok) => setTimeout(ok, 1500))
  }
  return json({ ok: true, enviados, falhas, motivo })
})
