import { corsHeaders, json, serviceClient } from '../_shared/http.ts'
import { enviarProspeccao } from '../_shared/prospeccao-envio.ts'

// Disparo automático controlado da prospecção. Só o agendamento do banco chama (x-cron-secret), de segunda a sexta, a cada 5 minutos.
// Cada execução envia no máximo UM expositor e só quando o banco libera (prospeccao_auto_proximo): interruptor ligado, template
// aprovado, horário comercial, intervalo mínimo entre envios, teto diário, circuito aberto e celular válido. O envio em si passa pelas
// mesmas travas do botão de 1 clique (_shared/prospeccao-envio.ts). Os workflows do n8n continuam sem nenhum envio.
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)

  const cronSecret = Deno.env.get('CRON_SECRET')
  const sent = req.headers.get('x-cron-secret')
  if (!cronSecret || !sent || sent.length !== cronSecret.length || sent !== cronSecret) return json({ error: 'Não autorizado.' }, 401)

  const db = serviceClient()
  const { data, error } = await db.rpc('prospeccao_auto_proximo')
  if (error) return json({ error: 'Não foi possível consultar a fila de prospecção.' }, 500)
  const p = data as { ok?: boolean; motivo?: string; expositor_id?: string } | null
  if (!p?.ok || !p.expositor_id) return json({ ok: true, enviado: false, motivo: p?.motivo ?? 'sem_candidato' })

  const r = await enviarProspeccao(db, p.expositor_id, null)
  return json({ ok: r.status === 200, enviado: r.status === 200, ...(r.status === 200 ? {} : { motivo: String(r.body.code ?? r.body.meta_code ?? 'recusado') }) })
})
