// Lote C: "Calcular frete" dentro da conversa do CRM (atendente logado). Usa o motor real do sistema:
// verificar_frete_conversa (frete grátis nos bairros centrais, entrega local BH/RMBH) e SuperFrete (Correios) para o resto do Brasil.
// Sem SUPERFRETE_TOKEN o envio pelos Correios fica "a confirmar": nunca inventa valor. Logs sem dados pessoais.
import { corsHeaders, json, requireStaff, serviceClient } from '../_shared/http.ts'
import { cepLimpo, corpoSuperFrete, juntarPacotes, lerEnderecoCep, opcoesEnvio, pacoteValido, type Pacote } from '../_shared/loja-frete.ts'

const ORIGEM = Deno.env.get('SUPERFRETE_CEP_ORIGEM') ?? '30160040' // balcão da Praça Sete (endereço público)
const PACOTE_PADRAO: Pacote = { peso_kg: 0.5, altura_cm: 5, largura_cm: 20, comprimento_cm: 30 }

async function buscarCep(db: ReturnType<typeof serviceClient>, cep: string) {
  const { data: c } = await db.from('cep_bairros').select('cep, logradouro, bairro, cidade, uf').eq('cep', cep).maybeSingle()
  if (c) return c
  for (const url of [`https://viacep.com.br/ws/${cep}/json/`, `https://brasilapi.com.br/api/cep/v1/${cep}`]) {
    try {
      const r = await fetch(url, { signal: AbortSignal.timeout(4000) })
      if (!r.ok) continue
      const e = lerEnderecoCep(cep, await r.json())
      if (!e) continue
      await db.from('cep_bairros').upsert({ ...e, fonte: url.includes('viacep') ? 'viacep' : 'brasilapi', atualizado_em: new Date().toISOString() })
      return e
    } catch { /* tenta a próxima fonte */ }
  }
  return null
}

const num = (v: unknown): number | null => { const n = Number(v); return Number.isFinite(n) && n > 0 ? n : null }

Deno.serve(async (req) => {
  if (req.method === 'OPTIONS') return new Response('ok', { headers: corsHeaders })
  if (req.method !== 'POST') return json({ error: 'Método não permitido.' }, 405)
  const db = serviceClient()
  if (!(await requireStaff(req, db))) return json({ error: 'Não autorizado.' }, 401)

  const body = await req.json().catch(() => null) as {
    conversation_id?: string; cep?: string; valor?: number; peso_g?: number
    itens?: { sku?: string; quantidade?: number }[]; pacotes?: Pacote[]
  } | null
  const cep = cepLimpo(body?.cep)
  if (!cep) return json({ error: 'CEP inválido. Digite os 8 números.' }, 400)
  const endereco = await buscarCep(db, cep)
  if (!endereco) return json({ error: 'Não encontramos esse CEP. Confira os números.' }, 404)

  const itens = Array.isArray(body?.itens) ? body!.itens!.slice(0, 20).map((i) => ({ sku: String(i?.sku ?? ''), quantidade: Math.max(1, Math.trunc(Number(i?.quantidade ?? 1))) })).filter((i) => i.sku) : []
  const valor = num(body?.valor)
  const { data: base, error } = await db.rpc('verificar_frete_conversa', {
    p_conversation: body?.conversation_id ?? null, p_cep_ou_bairro: cep, p_itens: itens, p_valor_pedido: valor, p_pacote_arte: false,
  })
  if (error) { console.error('frete-manual: motor falhou', error.code); return json({ error: 'Não foi possível calcular o frete agora.' }, 500) }
  const f = (base ?? {}) as Record<string, any>

  type Op = { tipo: string; nome: string; valor: number | null; prazo_dias: number | null; gratis: boolean; a_combinar?: boolean; obs?: string }
  const opcoes: Op[] = []
  const central = f.frete_gratis === true
  opcoes.push({ tipo: 'retirada', nome: 'Retirada agendada no centro de BH', valor: 0, prazo_dias: null, gratis: true })
  if (central) opcoes.push({ tipo: 'entrega_local', nome: 'Entrega grátis na região central (horário comercial)', valor: 0, prazo_dias: null, gratis: true })
  else if ((f.opcoes ?? []).some((o: { tipo?: string }) => o.tipo === 'uber')) {
    const ref = Number((f.opcoes as { tipo: string; valor_cliente?: number }[]).find((o) => o.tipo === 'uber')?.valor_cliente ?? 0)
    opcoes.push({ tipo: 'aplicativo', nome: 'Entrega por aplicativo (moto ou carro)', valor: null, prazo_dias: null, gratis: false, a_combinar: true, obs: ref > 0 ? `valor de referência R$ ${ref.toFixed(2).replace('.', ',')}, combinado na hora da entrega` : 'valor combinado na hora da entrega' })
  }

  // Correios pelo SuperFrete (mesmo corpo e mesmas regras da loja)
  const correios = { disponivel: false, motivo: null as string | null, origem_pacote: 'padrao' as 'pedido' | 'padrao' | 'manual' }
  const token = Deno.env.get('SUPERFRETE_TOKEN')
  let pacote: Pacote
  if (Array.isArray(body?.pacotes) && body!.pacotes!.length) { pacote = juntarPacotes(body!.pacotes!.slice(0, 20)); correios.origem_pacote = 'pedido' }
  else if (num(body?.peso_g)) { pacote = juntarPacotes([{ ...PACOTE_PADRAO, peso_kg: num(body?.peso_g)! / 1000 }]); correios.origem_pacote = 'manual' }
  else pacote = juntarPacotes([PACOTE_PADRAO])
  if (!token) correios.motivo = 'a_confirmar'
  else if (!pacoteValido(pacote)) correios.motivo = 'pacote_grande'
  else {
    try {
      const r = await fetch('https://api.superfrete.com/api/v0/calculator', {
        method: 'POST', signal: AbortSignal.timeout(8000),
        headers: { Authorization: `Bearer ${token}`, 'Content-Type': 'application/json', Accept: 'application/json', 'User-Agent': Deno.env.get('SUPERFRETE_USER_AGENT') ?? 'SuaGraficaBH CRM' },
        body: JSON.stringify(corpoSuperFrete(ORIGEM, cep, pacote)),
      })
      if (!r.ok) { console.error('frete-manual: SuperFrete respondeu', r.status); correios.motivo = 'indisponivel' }
      else {
        const lista = opcoesEnvio(await r.json().catch(() => null))
        for (const o of lista) opcoes.push({ tipo: o.servico, nome: o.nome, valor: o.valor, prazo_dias: o.prazo_dias, gratis: false })
        correios.disponivel = lista.length > 0
        if (!lista.length) correios.motivo = 'indisponivel'
      }
    } catch { console.error('frete-manual: SuperFrete sem resposta'); correios.motivo = 'indisponivel' }
  }

  return json({
    ok: true,
    endereco: { cep, logradouro: endereco.logradouro, bairro: endereco.bairro, cidade: endereco.cidade, uf: endereco.uf },
    frete_gratis: central,
    regiao_central: f.regiao_central === true,
    pedido_minimo: num(f.pedido_minimo), valor_considerado: valor, falta_para_frete_gratis: num(f.falta_para_frete_gratis),
    pedido_da_conversa: f.pedido_da_conversa ?? null,
    opcoes, correios,
  })
})
