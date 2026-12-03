import { corsHeaders, json, requireServiceRole, requireStaff, serviceClient } from '../_shared/http.ts'
import { provedorTranscricao, transcreverMensagem } from '../_shared/midia.ts'

const UUID = /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/i
const LOTE_MAX = 20

// Lote 5: transcrição de áudio recebido, com a IA ligada ou não. O webhook já transcreve todo áudio em segundo plano;
// esta função é o caminho manual (botão "Transcrever" no CRM) e o reprocessamento dos que ficaram sem texto.
//   POST { message_id, forcar? }        -> transcreve um áudio (atendente logado ou service role)
//   POST { pendentes: n, dias? }        -> (também por x-cron-secret) até 20 áudios recebidos nos últimos `dias` (padrão 30) ainda sem transcrição
// Grava em messages.meta.transcricao (mensagem_gravar_transcricao); o body, lido pelas travas, nunca muda.
Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)

  const db = serviceClient()
  // agendamento/reprocesso pelo banco (x-cron-secret), atendente logado ou service role
  const cronSecret = Deno.env.get('CRON_SECRET')
  const sent = req.headers.get('x-cron-secret')
  const fromCron = !!cronSecret && !!sent && sent.length === cronSecret.length && sent === cronSecret
  if (!fromCron && !(await requireStaff(req, db)) && !(await requireServiceRole(req))) return json({ error: 'Não autorizado.' }, 401)
  if (!provedorTranscricao()) return json({ error: 'Transcrição não configurada no servidor (GROQ_API_KEY ou GEMINI_API_KEY).' }, 500)
  const token = Deno.env.get('WHATSAPP_TOKEN') ?? null

  const input = await req.json().catch(() => ({})) as { message_id?: string; forcar?: boolean; pendentes?: number; dias?: number }

  if (input.message_id) {
    if (!UUID.test(input.message_id)) return json({ error: 'Mensagem inválida.' }, 400)
    const r = await transcreverMensagem(db, input.message_id, token, !!input.forcar)
    if (!r.ok) {
      const motivos: Record<string, string> = {
        nao_e_audio: 'Esta mensagem não é um áudio.',
        audio_indisponivel: 'O áudio não está mais disponível (a Meta guarda por 30 dias).',
        grande_demais: 'Áudio grande demais para transcrever.',
        provedor_falhou: 'O serviço de transcrição não respondeu. Tente de novo em instantes.',
      }
      return json({ error: motivos[r.motivo ?? ''] ?? 'Não foi possível transcrever o áudio.', motivo: r.motivo }, 422)
    }
    return json({ ok: true, texto: r.texto ?? '', motivo: r.motivo ?? null })
  }

  const n = Math.min(Math.max(Number(input.pendentes) || 0, 1), LOTE_MAX)
  const dias = Math.min(Math.max(Number(input.dias) || 30, 1), 60)
  const desde = new Date(Date.now() - dias * 86_400_000).toISOString()
  const { data: lista, error } = await db
    .from('messages')
    .select('id, meta')
    .eq('type', 'audio')
    .eq('direction', 'in')
    .gte('created_at', desde)
    .order('created_at', { ascending: false })
    .limit(200)
  if (error) return json({ error: 'Não foi possível ler os áudios.' }, 500)
  // deno-lint-ignore no-explicit-any
  const fila = (lista ?? []).filter((m: any) => !m.meta?.transcricao && !m.meta?.transcricao_erro).slice(0, n)
  const resultado: Record<string, number> = {}
  for (const m of fila) {
    const r = await transcreverMensagem(db, m.id, token)
    const chave = r.ok ? 'transcritos' : r.motivo ?? 'falha'
    resultado[chave] = (resultado[chave] ?? 0) + 1
  }
  return json({ ok: true, processados: fila.length, ...resultado })
})
