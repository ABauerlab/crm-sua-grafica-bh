// Testes locais do checkout próprio (Node >= 22): npm run test:checkout
import assert from 'node:assert/strict'
import { readFileSync } from 'node:fs'
import { corpoPagamento, desafio3ds, desfechoCartao, enderecoMp, documentoValido, emailTecnico, emailValido, lerEntrada, mensagemRecusa, pagouComJuros, resolverPagador, telefoneMp, TOKEN_CHECKOUT, urlCheckout } from '../supabase/functions/_shared/checkout.ts'

// URL e token
assert.equal(urlCheckout('a'.repeat(32)), 'https://suagraficabh.com.br/pagar/' + 'a'.repeat(32))
assert.equal(urlCheckout('b'.repeat(32), 'https://x.com.br/'), 'https://x.com.br/pagar/' + 'b'.repeat(32))
assert.ok(TOKEN_CHECKOUT.test('0123456789abcdef0123456789abcdef'))
assert.ok(!TOKEN_CHECKOUT.test('0123456789ABCDEF0123456789abcdef') && !TOKEN_CHECKOUT.test('curto'))

// CPF e CNPJ
assert.ok(documentoValido('529.982.247-25') && documentoValido('52998224725'))
assert.ok(!documentoValido('529.982.247-24') && !documentoValido('11111111111') && !documentoValido('123'))
assert.ok(documentoValido('58.481.181/0001-03'), 'CNPJ da própria gráfica')
assert.ok(!documentoValido('58.481.181/0001-04') && !documentoValido('') && !documentoValido(null))
assert.ok(emailValido('paulo@exemplo.com') && !emailValido('sem-arroba') && !emailValido('a@b'))

// Entrada do Payment Brick: valor e pagador nunca são lidos do navegador
assert.deepEqual(lerEntrada({ payment_method_id: 'pix' }, 2), { ok: true, tipo: 'pix' })
const cartao = lerEntrada({ token: 'abc12345def', payment_method_id: 'visa', installments: 2, issuer_id: '24' }, 2)
assert.deepEqual(cartao, { ok: true, tipo: 'cartao', cardToken: 'abc12345def', metodo: 'visa', issuer: '24', parcelas: 2 })
assert.equal(lerEntrada({ token: 'abc12345def', payment_method_id: 'visa', installments: 3 }, 2).ok, false, 'acima do limite informado')
assert.equal(lerEntrada({ token: 'abc12345def', payment_method_id: 'visa', installments: 12 }, 12).ok, true, 'até 12x no cartão')
assert.equal(lerEntrada({ token: 'abc12345def', payment_method_id: 'visa', installments: 13 }, 12).ok, false)
assert.equal(lerEntrada({ token: 'abc12345def', payment_method_id: 'visa', installments: 0 }, 2).ok, false)
assert.equal(lerEntrada({ payment_method_id: 'visa', installments: 1 }, 2).ok, false, 'cartão sem token')
assert.equal(lerEntrada({ token: '<script>', payment_method_id: 'visa', installments: 1 }, 2).ok, false)
assert.equal(lerEntrada({ token: 'abc12345def', payment_method_id: 'visa; drop', installments: 1 }, 2).ok, false)
assert.equal(lerEntrada(null, 2).ok, false)

// Corpo do pagamento: valor e referência vêm do banco
const base = {
  valorCents: 23_680, referencia: 'SG-0407', notificationUrl: 'https://x/mp-webhook', itens: [{ description: 'Cartão de visita 500 un', qty: 1, unit_price: 197.8 }, { description: 'Criação de arte', qty: 1, unit_price: 39.9 }],
  pagador: { email: 'Paulo@Exemplo.com', nome: 'Paulo Moreira Silva', documento: '529.982.247-25' },
}
const pix = corpoPagamento({ ...base, entrada: { ok: true, tipo: 'pix' }, expiraPix: new Date('2026-11-19T10:00:00Z') }) as Record<string, any>
assert.equal(pix.transaction_amount, 236.8)
assert.equal(pix.external_reference, 'SG-0407')
assert.equal(pix.payment_method_id, 'pix')
assert.equal(pix.date_of_expiration, '2026-11-19T10:00:00.000+00:00')
assert.equal(pix.payer.email, 'paulo@exemplo.com')
assert.deepEqual(pix.payer.identification, { type: 'CPF', number: '52998224725' })
assert.equal(pix.payer.last_name, 'Moreira Silva')
const soma = pix.additional_info.items.reduce((n: number, i: any) => n + Math.round(i.unit_price * 100) * i.quantity, 0)
assert.equal(soma, 23_680, 'itens fecham no total em centavos')
assert.equal(pix.token, undefined)
const card = corpoPagamento({ ...base, pagador: { ...base.pagador, documento: '58.481.181/0001-03' }, entrada: { ok: true, tipo: 'cartao', cardToken: 'tok12345', metodo: 'master', issuer: '24', parcelas: 2 } }) as Record<string, any>
assert.equal(card.installments, 2)
assert.equal(card.token, 'tok12345')
assert.equal(card.issuer_id, 24)
assert.equal(card.payer.identification.type, 'CNPJ')
assert.equal(card.statement_descriptor, 'SUAGRAFICABH')
assert.ok(!JSON.stringify(card).includes('custo'))

// Lote 10: Pix liberado sem e-mail e sem CPF (e-mail técnico do pedido; identification só quando houver documento)
assert.equal(emailTecnico('SG-0407'), 'pedido.sg0407@suagraficabh.com.br')
assert.ok(emailValido(emailTecnico('SG-0407')))
const semNada = resolverPagador('pix', { name: null, email: null, document: null }, 'SG-0407')
assert.ok(semNada.ok && semNada.tecnico && semNada.pagador.email === 'pedido.sg0407@suagraficabh.com.br' && semNada.pagador.documento === null)
const pixSemDoc = corpoPagamento({ ...base, pagador: (semNada as any).pagador, entrada: { ok: true, tipo: 'pix' } }) as Record<string, any>
assert.equal(pixSemDoc.payment_method_id, 'pix')
assert.equal(pixSemDoc.payer.identification, undefined, 'Pix sem documento não manda identification vazia')
assert.equal(pixSemDoc.payer.email, 'pedido.sg0407@suagraficabh.com.br')
assert.equal(pixSemDoc.transaction_amount, 236.8)
const comCad = resolverPagador('pix', { name: 'Paulo Moreira', email: 'paulo@exemplo.com', document: '52998224725' }, 'SG-0407')
assert.ok(comCad.ok && !comCad.tecnico && comCad.pagador.email === 'paulo@exemplo.com' && comCad.pagador.documento === '52998224725')
const docRuim = resolverPagador('pix', { name: 'Ana', email: 'ruim', document: '123' }, 'SG-0001')
assert.ok(docRuim.ok && docRuim.tecnico && docRuim.pagador.documento === null, 'dado inválido do cadastro não trava o Pix')
// Cartão: usa o CPF do formulário do Mercado Pago quando o cadastro não tem; sem nenhum, recusa com mensagem clara
const cartaoForm = resolverPagador('cartao', { name: 'Ana Souza', email: null, document: null }, 'SG-0001', { email: 'ana@x.com', identification: { type: 'CPF', number: '529.982.247-25' } })
assert.ok(cartaoForm.ok && cartaoForm.pagador.documento === '52998224725' && cartaoForm.pagador.email === 'ana@x.com')
const cartaoSem = resolverPagador('cartao', { name: 'Ana Souza', email: null, document: null }, 'SG-0001', null)
assert.ok(!cartaoSem.ok && /CPF/.test(cartaoSem.mensagem))

// Desfechos e mensagens
assert.equal(desfechoCartao({ status: 'approved' }).status, 'approved')
assert.equal(desfechoCartao({ status: 'in_process' }).status, 'in_process')
const rec = desfechoCartao({ status: 'rejected', status_detail: 'cc_rejected_insufficient_amount' })
assert.equal(rec.status, 'rejected')
assert.match(rec.mensagem, /Saldo ou limite insuficiente/)
assert.match(mensagemRecusa('qualquer_coisa'), /não foi aprovado/)
assert.match(mensagemRecusa('cc_rejected_bad_filled_security_code'), /código de segurança/)

// Lote 3: telefone do WhatsApp vai ao antifraude; recusas novas traduzidas
assert.deepEqual(telefoneMp('5531992829980'), { area_code: '31', number: '992829980' })
assert.deepEqual(telefoneMp('553132232356'), { area_code: '31', number: '32232356' })
assert.equal(telefoneMp('123'), null)
assert.equal(telefoneMp(null), null)
const cardTel = corpoPagamento({ ...base, pagador: { ...base.pagador, documento: '58.481.181/0001-03', telefone: '5531992829980' }, entrada: { ok: true, tipo: 'cartao', cardToken: 'tok12345', metodo: 'master', issuer: '24', parcelas: 1 } }) as Record<string, any>
assert.deepEqual(cardTel.additional_info.payer.phone, { area_code: '31', number: '992829980' })
assert.equal(card.additional_info.payer.phone, undefined, 'sem telefone, sem phone')
assert.match(mensagemRecusa('cc_rejected_high_risk'), /Pix/)
assert.match(mensagemRecusa('cc_rejected_card_type_not_allowed'), /cartão de crédito/)
assert.match(mensagemRecusa('cc_rejected_3ds_challenge'), /confirmação extra/)


// 14/12/2026: campos de alta aprovação do Mercado Pago (antifraude) em todo pagamento
{
  const comEnd = { ...base, pagador: { ...base.pagador, documento: '58.481.181/0001-03', telefone: '5531992829980', endereco: { cep: '30160-040', rua: 'Rua Rio de Janeiro', numero: '462' } } }
  const c = corpoPagamento({ ...comEnd, entrada: { ok: true, tipo: 'cartao', cardToken: 'tok12345', metodo: 'master', issuer: '24', parcelas: 2 } }) as Record<string, any>
  assert.equal(c.statement_descriptor, 'SUAGRAFICABH')
  assert.equal(c.external_reference, 'SG-0407')
  assert.equal(c.installments, 2)
  assert.equal(c.payment_method_id, 'master')
  assert.equal(c.issuer_id, 24)
  assert.equal(c.three_d_secure_mode, 'optional', 'cartão aceita 3DS quando o banco exigir')
  assert.equal(c.payer.identification.type, 'CNPJ')
  assert.ok(c.payer.first_name && c.payer.last_name && c.payer.email)
  assert.deepEqual(c.additional_info.payer.address, { zip_code: '30160040', street_name: 'Rua Rio de Janeiro', street_number: 462 })
  assert.deepEqual(c.additional_info.payer.phone, { area_code: '31', number: '992829980' })
  for (const i of c.additional_info.items) {
    for (const k of ['id', 'title', 'description', 'category_id', 'quantity', 'unit_price']) assert.ok(i[k] !== undefined && i[k] !== '', `item sem ${k}`)
  }
  assert.equal(c.additional_info.items.reduce((n: number, i: any) => n + Math.round(i.unit_price * 100) * i.quantity, 0), 23_680, 'itens fecham com o total')
  const px = corpoPagamento({ ...comEnd, entrada: { ok: true, tipo: 'pix' } }) as Record<string, any>
  assert.equal(px.three_d_secure_mode, undefined, 'Pix não usa 3DS')
  assert.equal(enderecoMp({ cep: '123', rua: 'Rua A', numero: '1' }), null, 'CEP inválido não vai ao antifraude')
  assert.equal(enderecoMp(null), null)
  assert.deepEqual(desafio3ds({ status: 'pending', status_detail: 'pending_challenge', three_ds_info: { external_resource_url: 'https://acs.banco.com/x', creq: 'abc' } }), { url: 'https://acs.banco.com/x', creq: 'abc' })
  assert.equal(desafio3ds({ status: 'pending', status_detail: 'pending_challenge', three_ds_info: { external_resource_url: 'http://inseguro', creq: 'abc' } }), null, '3DS só em https')
  assert.equal(desafio3ds({ status: 'approved' }), null)
  // device fingerprint: o script grava window.MP_DEVICE_SESSION_ID (sem atributo output) e o header segue na criação do pagamento
  const lib = readFileSync(new URL('../ecommerce/lib/pagar.ts', import.meta.url), 'utf8')
  assert.match(lib, /mercadopago\.com\/v2\/security\.js/)
  assert.ok(!/setAttribute\('output'/.test(lib), 'security.js sem output (device_id ficava vazio)')
  assert.match(lib, /MP_DEVICE_SESSION_ID/)
  const cartaoTsx = readFileSync(new URL('../ecommerce/components/pagar/PagamentoCartao.tsx', import.meta.url), 'utf8')
  assert.match(cartaoTsx, /device_id: await lerDeviceId\(\)/, 'o cartão espera o device_id antes de enviar')
  assert.ok(!/setAttribute\('output'/.test(cartaoTsx))
  const proc = readFileSync(new URL('../supabase/functions/checkout-mp-processar/index.ts', import.meta.url), 'utf8')
  assert.match(proc, /X-meli-session-id/)
  assert.match(proc, /bandeira: p\.payment_method_id/, 'recusas registram bandeira, emissor e parcelas para auditoria')
  assert.match(proc, /desafio_3ds/)
  // titularidade do Pix no /pagar
  const site = readFileSync(new URL('../ecommerce/lib/site.ts', import.meta.url), 'utf8')
  assert.match(site, /razaoSocial: '58\.481\.181 João Victor Bauer Rocha Gomes'/)
  assert.match(site, /cnpj: '58\.481\.181\/0001-03'/)
  for (const f of ['Confianca.tsx', 'PagamentoPix.tsx']) {
    assert.match(readFileSync(new URL('../ecommerce/components/pagar/' + f, import.meta.url), 'utf8'), /SITE\.razaoSocial/, `${f} mostra a razão social`)
  }
}

// Juros: total pago maior que o valor do pedido vira alerta
assert.equal(pagouComJuros({ transaction_amount: 100, transaction_details: { total_paid_amount: 100 } }), null)
assert.deepEqual(pagouComJuros({ transaction_amount: 100, transaction_details: { total_paid_amount: 104.5 } }), { juros: 4.5 })
assert.equal(pagouComJuros({}), null)

// Contrato: a página e as funções não carregam dado interno nem a chave secreta
for (const f of ['supabase/functions/checkout-dados/index.ts', 'supabase/functions/checkout-mp-processar/index.ts', 'supabase/functions/_shared/checkout.ts']) {
  const src = readFileSync(new URL('../' + f, import.meta.url), 'utf8')
  assert.ok(!/console\.(log|error)\([^)]*\b(email|documento|nome)\b/.test(src), `${f} não registra dado pessoal`)
}
// Checkout espelha o negociado: lote de 5 un. (qty 1) mostra 5 un. x valor unitário, nunca "1 un."; o total não muda
const pag = readFileSync(new URL('../ecommerce/lib/pagar.ts', import.meta.url), 'utf8')
assert.match(pag, /i\.unidades && i\.unidades > 0 \? i\.unidades/, 'unidadesDoItem prefere as unidades do banco')
const mig = readFileSync(new URL('../supabase/migrations/20261223000001_checkout_unidades_do_cliente.sql', import.meta.url), 'utf8')
assert.match(mig, /unidades_cliente/, 'unidades vêm do orçamento')
const camp = readFileSync(new URL('../supabase/migrations/20261223000002_checkout_campanha_de_volta.sql', import.meta.url), 'utf8')
assert.match(camp, /loja_campanha\(\)/, 'checkout_carregar devolve a campanha')
console.log('test-checkout: ok')
