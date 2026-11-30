import { NextResponse } from 'next/server'
import { checkout, erro, limitar } from '@/lib/api-servidor'

// POST /api/v1/checkout/create-preference
// { cliente: { whatsapp, nome, email?, documento? }, itens: [{ ref, quantidade }], opcoes: { arte, entrega: 'retirada'|'entrega', cep? } }
// -> { ok, numero, total, prazo, data_prevista, link_pagamento }
export async function POST(req: Request) {
  if (!limitar(req, 'checkout', 5)) return erro(429, 'Muitas tentativas seguidas. Aguarde um minuto.')
  const body = await req.json().catch(() => null)
  if (!body) return erro(400, 'Corpo da requisição inválido.')
  // EMQ da Meta: IP e navegador vêm do próprio pedido, e só com o consentimento que o navegador declarou.
  const corpo = body as Record<string, unknown> & { rastreio?: Record<string, unknown> }
  if (corpo.rastreio && corpo.rastreio.consentimento === true) {
    corpo.rastreio = {
      consentimento: true, fbp: corpo.rastreio.fbp, fbc: corpo.rastreio.fbc, url: corpo.rastreio.url,
      ip: (req.headers.get('x-forwarded-for') ?? '').split(',')[0].trim() || req.headers.get('x-real-ip') || undefined,
      ua: req.headers.get('user-agent') ?? undefined,
    }
  } else delete corpo.rastreio
  const r = await checkout(corpo)
  return NextResponse.json(r.data, { status: r.status, headers: { 'Cache-Control': 'no-store' } })
}
