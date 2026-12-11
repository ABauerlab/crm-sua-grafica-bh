// Lote 11: Inbox estilo WhatsApp Web (avatar, galeria, busca e respostas rápidas): npm run test:inbox
import assert from 'node:assert/strict'
import { abaDaMidia, atalhoValido, corAvatar, CORES_AVATAR, filtrarRespostas, iniciais, inserirResposta, linkWaMe, navegarOcorrencia, normalizar, partesDestacadas, separarGaleria } from '../src/lib/inbox.ts'
import { audioPrecisaConverter, imagemPrecisaNormalizar, medidasAjustadas, nomeJpeg } from '../src/lib/midia-normalizar.ts'

// iniciais e cor do avatar
assert.equal(iniciais('Marcos Barbearia'), 'MB')
assert.equal(iniciais('  júlia   de souza confeitaria '), 'JC')
assert.equal(iniciais('Ana'), 'AN')
assert.equal(iniciais('🎉 Pizzaria Napoli!'), 'PN')
assert.equal(iniciais(null, '5531991110001'), '01')
assert.equal(iniciais('', ''), '#')
assert.equal(corAvatar('c1'), corAvatar('c1'), 'cor estável por contato')
assert.ok(CORES_AVATAR.includes(corAvatar('qualquer') as (typeof CORES_AVATAR)[number]))
assert.ok(new Set(['c1', 'c2', 'c3', 'c4', 'c5', 'c6', 'c7', 'c8'].map(corAvatar)).size > 2, 'cores variadas')

// galeria: só com arquivo, separada por tipo, sem apagadas
const m = (type: string, extra: Record<string, unknown> = {}) => ({ type, media_id: 'x', media_path: null, deleted_at: null, ...extra }) as never
assert.equal(abaDaMidia(m('image')), 'midias')
assert.equal(abaDaMidia(m('video')), 'midias')
assert.equal(abaDaMidia(m('sticker')), 'midias')
assert.equal(abaDaMidia(m('document')), 'documentos')
assert.equal(abaDaMidia(m('audio')), 'audios')
assert.equal(abaDaMidia(m('text')), null)
assert.equal(abaDaMidia(m('image', { media_id: null })), null, 'sem arquivo não entra')
assert.equal(abaDaMidia(m('image', { media_id: null, media_path: 'chat-midias/in/a.jpg' })), 'midias', 'bucket chat-midias (Lote 5)')
assert.equal(abaDaMidia(m('document', { deleted_at: '2026-12-03' })), null, 'apagada no CRM não entra')
const g = separarGaleria([m('image'), m('document'), m('audio'), m('audio'), m('text')])
assert.deepEqual([g.midias.length, g.documentos.length, g.audios.length], [1, 1, 2])

// destaque da busca: sem acento, sem maiúsculas, várias ocorrências, texto original preservado
assert.equal(normalizar('Cartão AÇAÍ'), 'cartao acai')
const p = partesDestacadas('Quero CARTÃO e cartao de visita', 'cartao')
assert.deepEqual(p.filter((x) => x.achou).map((x) => x.t), ['CARTÃO', 'cartao'])
assert.equal(p.map((x) => x.t).join(''), 'Quero CARTÃO e cartao de visita')
assert.deepEqual(partesDestacadas('abc', 'a'), [{ t: 'abc', achou: false }], 'termo de 1 letra não destaca')
assert.deepEqual(partesDestacadas('sem nada', 'zz'), [{ t: 'sem nada', achou: false }])
assert.deepEqual(partesDestacadas('fim: verniz', 'VERNIZ').at(-1), { t: 'verniz', achou: true })

// navegação anterior/próximo dá a volta
assert.equal(navegarOcorrencia(-1, 3, 1), 0)
assert.equal(navegarOcorrencia(-1, 3, -1), 2)
assert.equal(navegarOcorrencia(2, 3, 1), 0)
assert.equal(navegarOcorrencia(0, 3, -1), 2)
assert.equal(navegarOcorrencia(0, 0, 1), -1)

// respostas rápidas
const qr = [
  { id: '1', shortcut: 'retirada', title: 'Endereço do ponto de retirada', body: 'Rua Rio de Janeiro, 462' },
  { id: '2', shortcut: 'pix', title: 'Pix direto sem taxa', body: 'Chave: pagamento@suagraficabh.com.br' },
  { id: '3', shortcut: 'garantia-arte', title: 'Garantia de aprovação da arte', body: 'A produção só começa depois da aprovação.' },
]
assert.equal(filtrarRespostas(qr, '').length, 3)
assert.deepEqual(filtrarRespostas(qr, '/pi').map((x) => x.id), ['2'])
assert.deepEqual(filtrarRespostas(qr, 'endereco').map((x) => x.id), ['1'], 'sem acento')
assert.deepEqual(filtrarRespostas(qr, 'APROVACAO').map((x) => x.id), ['3'])
assert.equal(atalhoValido('/Garantia Arte!'), 'garantia-arte')
assert.equal(atalhoValido('Endereço'), 'endereco')
assert.equal(inserirResposta('', 'Olá'), 'Olá')
assert.equal(inserirResposta('/pix', 'Chave'), 'Chave', 'o "/atalho" digitado é trocado pela resposta')
assert.equal(inserirResposta('Oi Marcos ', 'Chave'), 'Oi Marcos\n\nChave')
assert.equal(linkWaMe('+55 (31) 99111-0001'), 'https://wa.me/5531991110001')

// Lote 3: anexos normalizados antes de subir (erro 131053)
{
  assert.ok(imagemPrecisaNormalizar('image/png'), 'PNG do iPhone vira JPEG')
  assert.ok(imagemPrecisaNormalizar('image/jpeg'))
  assert.ok(imagemPrecisaNormalizar('image/heic'))
  assert.ok(!imagemPrecisaNormalizar('image/webp'), 'figurinha fica como está')
  assert.ok(!imagemPrecisaNormalizar('image/gif'))
  assert.ok(audioPrecisaConverter('audio/mp4'), '.m4a vira MP3')
  assert.ok(audioPrecisaConverter('audio/x-m4a'))
  assert.ok(audioPrecisaConverter('audio/webm'))
  assert.ok(!audioPrecisaConverter('audio/mpeg'))
  assert.ok(!audioPrecisaConverter('audio/ogg; codecs=opus'))
  assert.ok(!audioPrecisaConverter('image/png'))
  assert.deepEqual(medidasAjustadas(4032, 3024), { largura: 2048, altura: 1536 })
  assert.deepEqual(medidasAjustadas(800, 600), { largura: 800, altura: 600 })
  assert.equal(nomeJpeg('IMG_2522.png'), 'IMG_2522.jpg')
}

console.log('OK: Inbox (avatar, galeria, busca, respostas rápidas e anexos normalizados)')
