// Checkout próprio (/pagar/<token>): regras puras. Sem APIs de Deno, para rodar também nos testes em Node.
import { buildItems } from './mp.ts'

export const CHECKOUT_BASE_PADRAO = 'https://suagraficabh.com.br'
export const TOKEN_CHECKOUT = /^[0-9a-f]{32}$/

export const urlCheckout = (token: string, base: string = CHECKOUT_BASE_PADRAO): string => `${base.replace(/\/+$/, '')}/pagar/${token}`

/** CPF ou CNPJ com dígitos verificadores corretos (só números ou com pontuação). */
export function documentoValido(valor: string | null | undefined): boolean {
  const d = String(valor ?? '').replace(/\D/g, '')
  if (/^(\d)\1+$/.test(d)) return false
  if (d.length === 11) {
    const dv = (n: number) => {
      let s = 0
      for (let i = 0; i < n; i++) s += Number(d[i]) * (n + 1 - i)
      const r = (s * 10) % 11
      return r === 10 ? 0 : r
    }
    return dv(9) === Number(d[9]) && dv(10) === Number(d[10])
  }
  if (d.length === 14) {
    const dv = (n: number) => {
      const pesos = n === 12 ? [5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2] : [6, 5, 4, 3, 2, 9, 8, 7, 6, 5, 4, 3, 2]
      const s = pesos.reduce((acc, p, i) => acc + p * Number(d[i]), 0)
      const r = s % 11
      return r < 2 ? 0 : 11 - r
    }
    return dv(12) === Number(d[12]) && dv(13) === Number(d[13])
  }
  return false
}

export const emailValido = (v: string | null | undefined): boolean => /^[^@\s]+@[^@\s]+\.[^@\s]+$/.test(String(v ?? '').trim()) && String(v).length <= 160

export interface FormBrick {
  token?: unknown
  issuer_id?: unknown
  payment_method_id?: unknown
  installments?: unknown
}

export type Entrada =
  | { ok: true; tipo: 'pix' }
  | { ok: true; tipo: 'cartao'; cardToken: string; metodo: string; issuer: string | null; parcelas: number }
  | { ok: false; mensagem: string }

/**
 * Lê só o que importa do payload do Payment Brick. O valor, a referência e o pagador NUNCA vêm daqui.
 * Parcelas acima do limite sem juros são recusadas (nunca arredondadas em silêncio).
 */
export function lerEntrada(form: FormBrick | null | undefined, maxParcelas: number): Entrada {
  const metodo = String(form?.payment_method_id ?? '')
  if (metodo === 'pix') return { ok: true, tipo: 'pix' }
  const cardToken = typeof form?.token === 'string' ? form.token : ''
  if (!cardToken || !/^[A-Za-z0-9_-]{8,128}$/.test(cardToken)) return { ok: false, mensagem: 'Não conseguimos ler os dados do cartão. Confira e tente de novo.' }
  if (!/^[a-z0-9_]{2,30}$/.test(metodo)) return { ok: false, mensagem: 'Forma de pagamento inválida.' }
  const parcelas = Number(form?.installments ?? 1)
  if (!Number.isInteger(parcelas) || parcelas < 1) return { ok: false, mensagem: 'Número de parcelas inválido.' }
  if (parcelas > maxParcelas) return { ok: false, mensagem: `Parcelamos em até ${maxParcelas}x no cartão.` }
  const issuer = form?.issuer_id != null && /^\d{1,10}$/.test(String(form.issuer_id)) ? String(form.issuer_id) : null
  return { ok: true, tipo: 'cartao', cardToken, metodo, issuer, parcelas }
}

export interface EnderecoPagador { cep: string; rua: string; numero: string | null }
export interface Pagador { email: string; nome: string; documento: string | null; telefone?: string | null; endereco?: EnderecoPagador | null }

/** Endereço do cadastro no formato do antifraude (additional_info.payer.address). Sem CEP válido de 8 dígitos e rua, não envia nada. */
export function enderecoMp(e: EnderecoPagador | null | undefined): { zip_code: string; street_name: string; street_number?: number } | null {
  const cep = String(e?.cep ?? '').replace(/\D/g, '')
  const rua = String(e?.rua ?? '').trim()
  if (cep.length !== 8 || rua.length < 3) return null
  const n = Number(String(e?.numero ?? '').replace(/\D/g, ''))
  return { zip_code: cep, street_name: rua.slice(0, 80), ...(Number.isInteger(n) && n > 0 && n < 1_000_000 ? { street_number: n } : {}) }
}

/** Lote 3: telefone do WhatsApp (55 + DDD + número) no formato do antifraude do Mercado Pago. */
export function telefoneMp(waId: string | null | undefined): { area_code: string; number: string } | null {
  const d = String(waId ?? '').replace(/\D/g, '')
  const m = /^55(\d{2})(\d{8,9})$/.exec(d)
  return m ? { area_code: m[1], number: m[2] } : null
}

/** Domínio do e-mail técnico usado no Pix quando o cliente ainda não informou o e-mail (Lote 10, aprovado pelo dono em 02/12). */
export const DOMINIO_EMAIL_TECNICO = 'suagraficabh.com.br'

/** E-mail técnico por pedido (ex.: pedido.sg0123@suagraficabh.com.br). Só entra no payer do Mercado Pago, nunca no cadastro do cliente. */
export const emailTecnico = (referencia: string): string =>
  `pedido.${referencia.toLowerCase().replace(/[^a-z0-9]/g, '') || 'checkout'}@${DOMINIO_EMAIL_TECNICO}`

export interface ContatoPagador { name: string | null; email: string | null; document: string | null }
export interface PayerBrick { email?: unknown; identification?: { type?: unknown; number?: unknown } | null }

export type PagadorResolvido = { ok: true; pagador: Pagador; tecnico: boolean } | { ok: false; mensagem: string }

/**
 * Lote 10: quem paga. Pix NUNCA exige e-mail nem CPF (usa o que já houver no cadastro; sem e-mail, o técnico do pedido).
 * Cartão usa o cadastro e, no que faltar, o e-mail e o documento que o próprio formulário do Mercado Pago coletou;
 * sem documento válido em nenhum dos dois, o cartão é recusado com mensagem clara (o antifraude precisa do CPF do titular).
 */
export function resolverPagador(tipo: 'pix' | 'cartao', contato: ContatoPagador | null, referencia: string, payer?: PayerBrick | null): PagadorResolvido {
  const nomeCad = String(contato?.name ?? '').trim()
  const nome = nomeCad.length >= 3 ? nomeCad : 'Cliente Sua Gráfica BH'
  const emailCad = emailValido(contato?.email) ? String(contato!.email) : null
  const docCad = documentoValido(contato?.document) ? String(contato!.document).replace(/\D/g, '') : null
  if (tipo === 'pix') {
    return { ok: true, pagador: { nome, email: emailCad ?? emailTecnico(referencia), documento: docCad }, tecnico: !emailCad }
  }
  const emailForm = emailValido(payer?.email as string) ? String(payer!.email) : null
  const docFormBruto = String(payer?.identification?.number ?? '').replace(/\D/g, '')
  const docForm = documentoValido(docFormBruto) ? docFormBruto : null
  const documento = docCad ?? docForm
  if (!documento) return { ok: false, mensagem: 'Informe o CPF do titular do cartão para continuar.' }
  const email = emailCad ?? emailForm
  return { ok: true, pagador: { nome, email: email ?? emailTecnico(referencia), documento }, tecnico: !email }
}

export function pagadorMp(p: Pagador) {
  const partes = p.nome.trim().split(/\s+/)
  const doc = String(p.documento ?? '').replace(/\D/g, '')
  return {
    email: p.email.trim().toLowerCase(),
    first_name: partes[0],
    last_name: partes.slice(1).join(' ') || partes[0],
    ...(doc.length === 11 || doc.length === 14 ? { identification: { type: doc.length === 14 ? 'CNPJ' : 'CPF', number: doc } } : {}),
  }
}

export interface DadosCobranca {
  valorCents: number
  referencia: string
  notificationUrl: string
  pagador: Pagador
  itens: { description: string; qty: number; unit_price: number }[]
  entrada: Extract<Entrada, { ok: true }>
  expiraPix?: Date
}

/** Corpo de POST /v1/payments. Valor e referência vêm do banco; itens ajudam o antifraude (taxa de aprovação). */
export function corpoPagamento(d: DadosCobranca): Record<string, unknown> {
  const pag = pagadorMp(d.pagador)
  const base: Record<string, unknown> = {
    transaction_amount: d.valorCents / 100,
    description: `Pedido ${d.referencia} - Sua Gráfica BH`,
    external_reference: d.referencia,
    notification_url: d.notificationUrl,
    statement_descriptor: 'SUAGRAFICABH',
    payer: { email: pag.email, first_name: pag.first_name, last_name: pag.last_name, ...(pag.identification ? { identification: pag.identification } : {}) },
    additional_info: {
      items: buildItems(d.itens, d.valorCents).map((i) => ({ id: i.id, title: i.title, description: i.description, category_id: i.category_id, quantity: i.quantity, unit_price: i.unit_price })),
      payer: { first_name: pag.first_name, last_name: pag.last_name, ...(telefoneMp(d.pagador.telefone) ? { phone: telefoneMp(d.pagador.telefone) } : {}), ...(enderecoMp(d.pagador.endereco) ? { address: enderecoMp(d.pagador.endereco) } : {}) },
    },
  }
  if (d.entrada.tipo === 'pix') {
    return { ...base, payment_method_id: 'pix', ...(d.expiraPix ? { date_of_expiration: d.expiraPix.toISOString().replace('Z', '+00:00') } : {}) }
  }
  return {
    ...base,
    token: d.entrada.cardToken,
    installments: d.entrada.parcelas,
    payment_method_id: d.entrada.metodo,
    // 3DS só quando o banco exigir: reduz recusa por risco (cc_rejected_high_risk / 3ds); o desafio abre num quadro na própria tela
    three_d_secure_mode: 'optional',
    ...(d.entrada.issuer ? { issuer_id: Number(d.entrada.issuer) } : {}),
  }
}

/** Texto amigável para o cliente quando o cartão é recusado. */
export function mensagemRecusa(statusDetail: string | null | undefined): string {
  switch (statusDetail) {
    case 'cc_rejected_insufficient_amount': return 'Saldo ou limite insuficiente neste cartão. Tente outro cartão ou pague no Pix.'
    case 'cc_rejected_bad_filled_card_number':
    case 'cc_rejected_bad_filled_date':
    case 'cc_rejected_bad_filled_security_code':
    case 'cc_rejected_bad_filled_other': return 'Confira os dados do cartão (número, validade e código de segurança) e tente de novo.'
    case 'cc_rejected_call_for_authorize': return 'O banco precisa autorizar este pagamento. Fale com o banco, use outro cartão ou pague no Pix.'
    case 'cc_rejected_card_disabled': return 'Este cartão está desabilitado. Ative-o no banco, use outro cartão ou pague no Pix.'
    case 'cc_rejected_high_risk': return 'Por segurança, este cartão não foi aprovado. Pague no Pix ou tente outro cartão.'
    case 'cc_rejected_other_reason': return 'O banco não autorizou este pagamento no cartão. Libere a compra no app do seu banco e tente de novo, use outro cartão ou pague no Pix, que aprova na hora.'
    case 'cc_rejected_duplicated_payment': return 'Já recebemos uma tentativa igual a esta. Confira se não houve cobrança ou use outro cartão.'
    case 'cc_rejected_max_attempts': return 'Muitas tentativas com este cartão. Use outro cartão ou pague no Pix.'
    case 'cc_rejected_invalid_installments': return 'Este cartão não aceita esse parcelamento. Tente à vista ou outro cartão.'
    case 'cc_rejected_card_type_not_allowed': return 'Este tipo de cartão não é aceito aqui (use um cartão de crédito). Tente outro cartão ou pague no Pix.'
    case 'cc_rejected_blacklist': return 'Este cartão não pode ser usado nesta compra. Use outro cartão ou pague no Pix.'
    case 'cc_rejected_3ds_challenge':
    case 'cc_rejected_3ds_mandatory': return 'O banco pediu uma confirmação extra que não foi concluída. Tente de novo, use outro cartão ou pague no Pix.'
    case 'cc_amount_rate_limit_exceeded': return 'Este cartão chegou ao limite de compras por agora. Use outro cartão ou pague no Pix.'
    default: return 'O cartão não foi aprovado. Libere a compra no app do banco e tente de novo, use outro cartão ou pague no Pix, que aprova na hora.'
  }
}

export type DesfechoCartao = { status: 'approved' | 'in_process' | 'rejected'; mensagem: string }

/** Desafio 3DS devolvido pelo Mercado Pago (status pending_challenge): a tela abre o quadro do banco com a URL e o creq. */
export function desafio3ds(p: Record<string, any>): { url: string; creq: string } | null {
  if (p.status_detail !== 'pending_challenge') return null
  const url = String(p.three_ds_info?.external_resource_url ?? '')
  const creq = String(p.three_ds_info?.creq ?? '')
  return /^https:\/\//.test(url) && creq ? { url, creq } : null
}

export function desfechoCartao(p: Record<string, any>): DesfechoCartao {
  if (p.status === 'approved') return { status: 'approved', mensagem: 'Pagamento aprovado!' }
  if (p.status === 'in_process' || p.status === 'pending' || p.status === 'authorized') {
    return { status: 'in_process', mensagem: 'Estamos analisando o pagamento. Assim que confirmar, avisamos no seu WhatsApp.' }
  }
  return { status: 'rejected', mensagem: mensagemRecusa(p.status_detail) }
}

/** Cliente pagou parcelado com juros (a conta do Mercado Pago não está com 2x sem juros): total pago maior que o valor do pedido. */
export function pagouComJuros(p: Record<string, any>): { juros: number } | null {
  const total = Number(p.transaction_details?.total_paid_amount)
  const valor = Number(p.transaction_amount)
  if (!Number.isFinite(total) || !Number.isFinite(valor)) return null
  const juros = Math.round((total - valor) * 100) / 100
  return juros > 0.01 ? { juros } : null
}

