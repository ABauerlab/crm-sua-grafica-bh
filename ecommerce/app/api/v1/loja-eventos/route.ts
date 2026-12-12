import { NextResponse } from 'next/server'
import { limitar, rpc } from '@/lib/api-servidor'

// POST /api/v1/loja-eventos: funil próprio da loja (page_view, add_to_cart, begin_checkout). Sem dado pessoal; o banco valida e limita.
export async function POST(req: Request) {
  if (!limitar(req, 'loja-eventos', 240)) return new NextResponse(null, { status: 204 })
  const b = await req.json().catch(() => null) as Record<string, unknown> | null
  if (!b) return new NextResponse(null, { status: 204 })
  await rpc('loja_evento_registrar', { p_evento: { tipo: b.tipo, event_id: b.event_id, sessao: b.sessao, url: b.url, ref: b.ref, valor: b.valor } })
  return new NextResponse(null, { status: 204 })
}
