#!/usr/bin/env node
/*
 * Gera o catálogo oficial em PDF da Sua Gráfica BH (public/catalogo/Catalogo_Sua_Grafica_BH.pdf).
 *
 *   node scripts/catalogo/gerar-catalogo-pdf.cjs            -> gera o PDF
 *   node scripts/catalogo/gerar-catalogo-pdf.cjs --png DIR  -> gera também um PNG por página (conferência visual)
 *
 * Identidade: Brandkit v1.0 (símbolo CMY, Inter Black, paleta de src/lib/brand.ts). A Inter vai embutida a partir dos
 * arquivos estáticos de fontes/ (OFL): fonte variável ou OTF do sistema viraria Type 3 no PDF, ruim em alguns leitores.
 * Fotos: mockups limpos do bucket PÚBLICO loja-produtos (lista em fotos.json, só nomes de hash).
 * Sem preço, sem custo, sem SKU e sem qualquer menção à origem dos produtos: é a vitrine institucional.
 * As fotos são reduzidas no próprio Chromium (canvas -> JPEG) para o arquivo ficar leve no celular.
 */
const fs = require('node:fs')
const path = require('node:path')
const { chromium } = require('playwright')

const RAIZ = path.resolve(__dirname, '..', '..')
const SAIDA = path.join(RAIZ, 'public', 'catalogo', 'Catalogo_Sua_Grafica_BH.pdf')
const BASE_FOTOS = 'https://bhlosshvwmlyzhbghsrc.supabase.co/storage/v1/object/public/loja-produtos/'
const FOTOS = JSON.parse(fs.readFileSync(path.join(__dirname, 'fotos.json'), 'utf8'))

const WHATS = '(31) 97561-8243'
const WHATS_LINK = 'https://wa.me/5531975618243?text=' + encodeURIComponent('Oi! Vi o catálogo e quero um orçamento.')
const SITE = 'suagraficabh.com.br'
const INSTA = '@suagraficabh'

// Paleta do Brandkit (igual a src/lib/brand.ts)
const C = { cyan: '#00A6D6', magenta: '#E6007E', yellow: '#FFD500', ink: '#171717', blue: '#1F2A86', green: '#0E8A3E', red: '#E3061E', gray: '#A7A7A7' }

/* ---------------------------------------------------------------- conteúdo */
const FAMILIAS = [
  {
    id: 'cartoes', cor: C.cyan, titulo: 'Cartões de Visita e Mini Cartões',
    chamada: 'O primeiro contato com a sua marca, do clássico ao premium.',
    fotos: [['cartao_metalizado', 'Hot stamping'], ['cartao_classico', 'Clássico'], ['cartao_kraft', 'Kraft'], ['cartao_fidelidade', 'Fidelidade']],
    grupos: [
      ['Papéis', ['Couchê 250g', 'Couchê 300g', 'Kraft', 'Reciclato', 'Papéis especiais (perolizado, texturizado, linho)']],
      ['Acabamentos', ['Verniz localizado', 'Hot stamping (dourado, prata, rosé)', 'Laminação fosca ou brilho', 'Sem verniz', 'Cantos arredondados', 'Corte especial']],
      ['Modelos', ['Cartão de visita tradicional', 'Mini cartão', 'Cartão europeu', 'Cartão duplo (dobrado)', 'Cartão fidelidade', 'PVC branco, transparente e cristal', 'Cartão de agradecimento', 'Tag de embalagem']],
    ],
  },
  {
    id: 'papelaria', dica: 'Kit da empresa: cartão, timbrado, envelope e pasta com a mesma identidade passam muito mais confiança.', cor: C.magenta, titulo: 'Papelaria Corporativa',
    chamada: 'Tudo o que a sua empresa usa no dia a dia, com a sua identidade.',
    fotos: [['pasta', 'Pastas'], ['timbrado', 'Papel timbrado'], ['bloco_vias', 'Talões com vias'], ['agenda', 'Agendas']],
    grupos: [
      ['Escritório', ['Pastas com bolsa', 'Papel timbrado', 'Envelopes (ofício, saco e meio saco)', 'Blocos de anotação', 'Receituários', 'Carimbos', 'Capas de carnê', 'Projeto arquitetônico (A0 a A3)']],
      ['Talões e formulários', ['Talões de 1, 2 e 3 vias', 'Pedidos e orçamentos', 'Recibos e notas', 'Comandas', 'Numeração sequencial', 'Picote para destacar']],
      ['Cadernos e encadernação', ['Cadernos personalizados', 'Agendas', 'Planners', 'Apostilas', 'Wire-o ou grampo', 'Capa dura ou flexível']],
    ],
  },
  {
    id: 'divulgacao', dica: 'Para panfletagem, papel mais leve rende mais unidades. Para entregar na mão, prefira papel mais encorpado.', cor: C.yellow, titulo: 'Divulgação e Impressos Promocionais',
    chamada: 'Para espalhar a sua marca pela cidade e encher a sua loja.',
    fotos: [['folder', 'Folders'], ['flyer', 'Flyers'], ['revista', 'Revistas'], ['ima', 'Ímãs de geladeira']],
    grupos: [
      ['Distribuição', ['Panfletos', 'Flyers', 'Folders (1, 2 ou 3 dobras)', 'Filipetas', 'Mini panfletos', 'Cartazes', 'Encartes e jornais de oferta']],
      ['Editorial', ['Revistas', 'Catálogos de produtos', 'Livretos', 'Cardápios de evento']],
      ['Lembrança da marca', ['Postais', 'Marcadores de página', 'Ímãs de geladeira', 'Calendários de mesa e parede', 'Folhinhas', 'Ventarolas']],
    ],
  },
  {
    id: 'adesivos', cor: C.green, titulo: 'Adesivos, Rótulos e Etiquetas',
    chamada: 'Do lacre do delivery ao rótulo do seu produto na prateleira.',
    fotos: [['adesivo_vinil', 'Adesivo em cartela'], ['rotulo', 'Rótulos'], ['bobina', 'Rótulos em bobina'], ['dtf_uv', 'DTF UV']],
    grupos: [
      ['Corte especial', ['Papel', 'Vinil', 'Transparente', 'Metalizado', 'Holográfico', 'Vinil invertido (para vidro)', 'Resinado (efeito gota)']],
      ['Rótulos e etiquetas', ['Rótulos em bobina', 'Rótulos para frios e congelados', 'Etiquetas redondas e retangulares', 'Lacre de segurança', 'Etiqueta termocolante (tecido)']],
      ['Grandes formatos', ['Adesivo por metro quadrado', 'Blackout', 'Automotivo', 'Microperfurado (vitrine)', 'Adesivo de piso', 'DTF UV (copos, canecas e brindes)', 'DTF têxtil (camisetas)']],
    ],
  },
  {
    id: 'visual', dica: 'Wind banner e roll up são leves, desmontam em minutos e vão com você para qualquer feira ou evento.', cor: C.cyan, titulo: 'Comunicação Visual',
    chamada: 'Grandes formatos para fachada, evento, feira e ponto de venda.',
    fotos: [['wind_banner', 'Wind banner'], ['roll_up', 'Roll up'], ['bandeira', 'Bandeiras'], ['placa', 'Placas']],
    grupos: [
      ['Lonas e banners', ['Banners com bastão e cordão', 'Faixas', 'Lona front light', 'Lona back light', 'Lona perfurada', 'Lona texturizada', 'Pôsteres']],
      ['Estruturas', ['Wind banner (bandeira de vento)', 'Roll up', 'X-banner', 'Backdrop', 'Cavalete', 'Bandeiras de mão, mesa e mastro']],
      ['Placas e sinalização', ['Placas em PVC', 'Placas em PS', 'Placas de polionda', 'Placa imobiliária', 'Sinalização interna', 'Letra caixa']],
    ],
  },
  {
    id: 'pdv', dica: 'Display e wobbler funcionam melhor perto do caixa e da prateleira do produto em promoção.', cor: C.magenta, titulo: 'Ponto de Venda (PDV)',
    chamada: 'Chame a atenção na hora em que o cliente decide a compra.',
    fotos: [['display', 'Display recortado'], ['totem', 'Totem de polionda'], ['splash', 'Splash de gôndola'], ['display_mesa', 'Display de mesa']],
    grupos: [
      ['Na loja', ['Totens de polionda', 'Displays de chão e de mesa', 'Displays recortados (tamanho real)', 'Móbiles', 'Wobblers', 'Splash de gôndola', 'Stopper e faixa de gôndola']],
      ['No balcão', ['Display de mesa em L', 'Porta-folhetos', 'Placa de QR Code (Pix e cardápio)', 'Adesivo de vitrine', 'Cobre-caixa e cobre-placa']],
    ],
  },
  {
    id: 'restaurantes', cor: C.yellow, titulo: 'Restaurantes, Lojas, Caixas e Embalagens',
    chamada: 'Cardápio, embalagem e delivery com a cara do seu negócio.',
    fotos: [['papel_hamburguer', 'Papel para hambúrguer'], ['embalagem_delivery', 'Delivery'], ['cinta', 'Cintas e caixas'], ['tag', 'Tags']],
    grupos: [
      ['Restaurante e bar', ['Cardápios em couchê', 'Cardápios em PVC', 'Cardápios plastificados', 'Cardápios com wire-o', 'Comandas', 'Forro de bandeja', 'Porta-copos', 'Display de mesa']],
      ['Delivery', ['Embalagens para delivery', 'Papel para hambúrguer', 'Caixa de pizza e de fatia', 'Lacre de segurança', 'Cinta para pote de sorvete', 'Adesivo para embalagem']],
      ['Loja e presente', ['Caixas personalizadas', 'Cintas para embalagem', 'Tags de roupa', 'Solapas', 'Sacolas de papel e plásticas', 'Papel de presente']],
    ],
  },
  {
    id: 'eventos', dica: 'Crachá + cordão personalizado deixam a equipe e os convidados identificados com a sua marca.', cor: C.green, titulo: 'Eventos, Identificação e Festas',
    chamada: 'Do congresso ao aniversário: identificação, convite e decoração.',
    fotos: [['painel_festa', 'Painéis de festa'], ['cordao', 'Cordões'], ['credencial', 'Credenciais'], ['convite', 'Convites']],
    grupos: [
      ['Identificação', ['Crachás em PVC', 'Cordões personalizados', 'Credenciais', 'Pulseiras de identificação', 'Ingressos de segurança', 'Crachá magnético']],
      ['Eventos', ['Convites', 'Certificados', 'Backdrops', 'Rifas', 'Porta-copos', 'Urnas personalizadas', 'Bandeirolas']],
      ['Festas', ['Linha completa para festas', 'Painéis redondos e retangulares', 'Caixinhas e forminhas', 'Topos e tags', 'Cilindros e capas de mesa']],
    ],
  },
  {
    id: 'brindes', dica: 'Brinde útil fica com o cliente por anos. Copo térmico, squeeze e caneta estão entre os mais pedidos.', cor: C.cyan, titulo: 'Brindes Corporativos',
    chamada: 'Presentes úteis que deixam a sua marca na mão do cliente.',
    fotos: [['copo_termico', 'Copos térmicos'], ['squeeze', 'Squeezes'], ['caneta', 'Canetas'], ['chaveiro', 'Chaveiros']],
    grupos: [
      ['Copos e garrafas', ['Canecas', 'Copos térmicos', 'Copos long drink', 'Copos twister', 'Taças', 'Squeezes e garrafas']],
      ['Escritório e dia a dia', ['Canetas', 'Lápis e giz de cera', 'Chaveiros', 'Abridores', 'Mousepads', 'Pen cards', 'Réguas e blocos adesivos']],
      ['Lazer e casa', ['Tapetes e capachos', 'Baralhos', 'Porta-copos', 'Almofadas', 'Estojos e nécessaires', 'Sacochilas']],
    ],
  },
  {
    id: 'foto', dica: 'Fotolivro, canvas e quadro são presentes que emocionam. Camisetas para equipe, evento ou família.', cor: C.magenta, titulo: 'Foto Produtos e Vestuário',
    chamada: 'Memórias e uniformes com acabamento de primeira.',
    fotos: [['canvas', 'Quadros em canvas'], ['quadro', 'Quadros'], ['camiseta', 'Camisetas'], ['dtf_textil', 'Estampa DTF']],
    grupos: [
      ['Foto produtos', ['Fotolivros', 'Quadros em canvas', 'Quadros em MDF', 'Fotos estilo polaroid', 'Foto cubo', 'Quadros decorativos']],
      ['Vestuário', ['Camisetas DTG (impressão digital)', 'Camisetas em silk', 'Camisetas dry fit', 'Uniformes e abadás', 'Aventais e viseiras', 'Bonés']],
    ],
  },
]

const ACABAMENTOS = [
  ['verniz', 'Verniz localizado', 'Brilho com relevo só onde você quer destacar: logo, nome ou detalhe.'],
  ['hot', 'Hot stamping', 'Película metálica (dourado, prata, rosé) aplicada a quente. Visual de luxo.'],
  ['lamfosca', 'Laminação fosca', 'Toque aveludado e elegante, protege contra umidade e desgaste.'],
  ['lambrilho', 'Laminação brilho', 'Cores mais vivas e superfície lisa, resistente ao manuseio.'],
  ['corte', 'Corte especial', 'O impresso no formato que você quiser: redondo, recortado, com aba.'],
  ['furo', 'Furo', 'Para pendurar tags, calendários, crachás e etiquetas.'],
  ['vinco', 'Vinco', 'Marca a dobra sem rachar o papel. Ideal para folders e caixas.'],
  ['dobra', 'Dobra', 'Folders e convites já dobrados, prontos para entregar.'],
  ['ilhos', 'Ilhós', 'Argolas de metal em banners e lonas para fixar com segurança.'],
  ['wireo', 'Wire-o', 'Espiral de metal que deixa cadernos, agendas e cardápios abrindo 360°.'],
  ['numeracao', 'Numeração', 'Talões, rifas e ingressos numerados em sequência.'],
  ['picote', 'Picote', 'Linha pontilhada para destacar canhotos, cupons e ingressos.'],
]

/* ---------------------------------------------------------------- peças de layout */
const esc = (s) => String(s).replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')

function simbolo(tam = 64, id = 's') {
  return `<svg width="${tam}" height="${Math.round(tam * 320.75 / 335.76)}" viewBox="0 0 335.76 320.75" aria-hidden="true">
  <defs><clipPath id="${id}c"><circle cx="112" cy="112" r="100"/></clipPath><clipPath id="${id}m"><circle cx="224" cy="112" r="100"/></clipPath></defs>
  <circle cx="112" cy="112" r="100" fill="${C.cyan}"/><circle cx="224" cy="112" r="100" fill="${C.magenta}"/><circle cx="168" cy="208.995" r="100" fill="${C.yellow}"/>
  <g clip-path="url(#${id}c)"><circle cx="224" cy="112" r="100" fill="${C.blue}"/><circle cx="168" cy="208.995" r="100" fill="${C.green}"/></g>
  <g clip-path="url(#${id}m)"><circle cx="168" cy="208.995" r="100" fill="${C.red}"/></g>
  <g clip-path="url(#${id}c)"><g clip-path="url(#${id}m)"><circle cx="168" cy="208.995" r="100" fill="${C.ink}"/></g></g></svg>`
}

function logo(claro = true, tam = 40, id = 'l') {
  return `<div class="logo ${claro ? 'claro' : ''}">${simbolo(tam, id)}<span class="logo-txt"><b>SUA GRÁFICA</b> BH<sup>®</sup></span></div>`
}

function icone(tipo) {
  const s = (inner) => `<svg viewBox="0 0 48 48" width="40" height="40" fill="none" stroke="${C.ink}" stroke-width="2.4" stroke-linecap="round" stroke-linejoin="round">${inner}</svg>`
  switch (tipo) {
    case 'verniz': return s(`<rect x="6" y="12" width="36" height="24" rx="3"/><path d="M15 24l5-6 5 6-5 6z" fill="${C.cyan}" stroke="none"/><path d="M30 18l2 4 4 1-3 3 1 4-4-2-4 2 1-4-3-3 4-1z" fill="${C.yellow}" stroke="none"/>`)
    case 'hot': return s(`<rect x="6" y="12" width="36" height="24" rx="3"/><rect x="12" y="20" width="24" height="8" rx="2" fill="#D4AF37" stroke="none"/>`)
    case 'lamfosca': return s(`<rect x="8" y="10" width="32" height="28" rx="3"/><path d="M8 16h32M8 22h32M8 28h32M8 34h32" stroke="${C.gray}" stroke-width="1.4"/>`)
    case 'lambrilho': return s(`<rect x="8" y="10" width="32" height="28" rx="3"/><path d="M14 32L30 14M20 34l14-16" stroke="${C.cyan}"/>`)
    case 'corte': return s(`<path d="M24 6c8 0 16 6 16 16 0 6-4 10-8 12l-8 8-8-8c-4-2-8-6-8-12 0-10 8-16 16-16z" stroke-dasharray="4 3"/>`)
    case 'furo': return s(`<path d="M12 8h20l8 8v24H12z"/><circle cx="20" cy="16" r="3.5" fill="${C.magenta}" stroke="none"/>`)
    case 'vinco': return s(`<path d="M6 14l18 6 18-6v22l-18 6-18-6z"/><path d="M24 20v22" stroke="${C.magenta}"/>`)
    case 'dobra': return s(`<path d="M6 12l12 4v24L6 36zM18 16l12-4v24l-12 4zM30 12l12 4v24l-12-4z"/>`)
    case 'ilhos': return s(`<rect x="4" y="12" width="40" height="24" rx="2"/><circle cx="10" cy="18" r="3"/><circle cx="38" cy="18" r="3"/><circle cx="10" cy="30" r="3"/><circle cx="38" cy="30" r="3"/>`)
    case 'wireo': return s(`<rect x="14" y="6" width="28" height="36" rx="2"/><path d="M10 11h8M10 17h8M10 23h8M10 29h8M10 35h8" stroke="${C.cyan}"/>`)
    case 'numeracao': return s(`<rect x="6" y="12" width="36" height="24" rx="3"/><text x="24" y="29" text-anchor="middle" font-family="InterCat" font-weight="800" font-size="12" fill="${C.ink}" stroke="none">0001</text>`)
    case 'picote': return s(`<rect x="6" y="12" width="36" height="24" rx="3"/><path d="M30 12v24" stroke-dasharray="2 3" stroke="${C.magenta}"/>`)
    default: return ''
  }
}

function iconeDif(t) {
  const p = {
    raio: '<path d="M13 2L4 14h7l-1 8 9-12h-7z"/>',
    pino: '<path d="M12 22s7-7 7-12a7 7 0 1 0-14 0c0 5 7 12 7 12z"/><circle cx="12" cy="10" r="2.5"/>',
    caminhao: '<path d="M2 6h11v10H2zM13 10h4l4 4v2h-8z"/><circle cx="6" cy="18" r="2"/><circle cx="17" cy="18" r="2"/>',
    cartao: '<rect x="2" y="5" width="20" height="14" rx="2"/><path d="M2 10h20M6 15h4"/>',
  }[t]
  return `<svg viewBox="0 0 24 24" width="24" height="24" fill="none" stroke="${C.ink}" stroke-width="2" stroke-linecap="round" stroke-linejoin="round">${p}</svg>`
}

const rodape = (n, escuro = false) => `
  <footer class="rodape ${escuro ? 'escuro' : ''}">
    <span class="rod-cta"><span class="dot"></span>Orçamento na hora no WhatsApp <b>${WHATS}</b></span>
    <span class="rod-num">${String(n).padStart(2, '0')}</span>
  </footer>`

function paginaFamilia(f, i, n, fotos) {
  const [principal, ...outras] = f.fotos
  const foto = (k) => fotos[k] ? `<img src="${fotos[k]}" alt="">` : ''
  const grupos = f.grupos.map(([g, itens]) => `
    <div class="grupo"><h3>${esc(g)}</h3><ul class="chips">${itens.map((x) => `<li>${esc(x)}</li>`).join('')}</ul></div>`).join('')
  return `
  <section class="pagina familia" style="--cor:${f.cor}">
    <header class="fam-topo">
      <span class="fam-num">${String(i + 1).padStart(2, '0')}</span>
      <div><h2>${esc(f.titulo)}</h2><p class="fam-chamada">${esc(f.chamada)}</p></div>
    </header>
    <div class="fotos">
      <figure class="foto-grande">${foto(principal[0])}<figcaption>${esc(principal[1])}</figcaption></figure>
      <div class="fotos-peq">${outras.map(([k, leg]) => `<figure>${foto(k)}<figcaption>${esc(leg)}</figcaption></figure>`).join('')}</div>
    </div>
    <div class="grupos">${grupos}</div>
    ${f.dica ? `<p class="dica dica-fam"><b>Dica:</b> ${esc(f.dica)}</p>` : ''}
    ${rodape(n)}
  </section>`
}

/* ---------------------------------------------------------------- páginas */
function montarHtml(fotos) {
  const N_INI = 3 // capa, índice, acabamentos
  const capaFotos = ['cartao_metalizado', 'copo_termico', 'wind_banner', 'painel_festa', 'rotulo', 'adesivo_vinil']
  const capa = `
  <section class="pagina capa">
    <div class="capa-bolhas"><span class="b c"></span><span class="b m"></span><span class="b y"></span></div>
    <div class="capa-topo">${logo(true, 46, 'capa')}</div>
    <div class="capa-mosaico">${capaFotos.map((k, i) => `<div class="tile t${i}">${fotos[k] ? `<img src="${fotos[k]}" alt="">` : ''}</div>`).join('')}</div>
    <div class="capa-texto">
      <p class="capa-kicker">Catálogo de</p>
      <h1>Impressos e<br>Personalizados</h1>
      <p class="capa-sub">Mais de <b>5.000 opções</b> para destacar a sua marca.</p>
      <p class="capa-local"><span class="pin"></span>Belo Horizonte e Região Metropolitana · Envio para todo o Brasil</p>
    </div>
    <div class="capa-faixa"><span style="background:${C.cyan}"></span><span style="background:${C.magenta}"></span><span style="background:${C.yellow}"></span><span style="background:#fff"></span></div>
  </section>`

  const indice = `
  <section class="pagina indice">
    <header class="sec-topo"><p class="kicker">Neste catálogo</p><h2>Tudo o que a sua marca precisa, em um só lugar</h2></header>
    <p class="intro">A <b>Sua Gráfica BH</b> é uma gráfica rápida no coração de BH. Você escolhe o produto e a gente cuida da impressão, do acabamento e da entrega. Orçamento na hora, direto no WhatsApp.</p>
    <ol class="lista-indice">
      ${FAMILIAS.map((f, i) => `
      <li style="--cor:${f.cor}">
        <span class="ind-thumb">${fotos[f.fotos[0][0]] ? `<img src="${fotos[f.fotos[0][0]]}" alt="">` : ''}</span>
        <span class="ind-txt"><b>${esc(f.titulo)}</b><small>${esc(f.grupos.map((g) => g[0]).join(' · '))}</small></span>
        <span class="ind-pag">${String(N_INI + i + 1).padStart(2, '0')}</span>
      </li>`).join('')}
    </ol>
    <p class="ind-extra">Acabamentos na página <b>03</b> · Como pedir na página <b>${String(N_INI + FAMILIAS.length + 1).padStart(2, '0')}</b></p>
    ${rodape(2)}
  </section>`

  const acab = `
  <section class="pagina acabamentos">
    <header class="sec-topo"><p class="kicker">Legenda</p><h2>Acabamentos que fazem a diferença</h2></header>
    <p class="intro">Combine o papel certo com o acabamento certo e o seu impresso sai com cara de marca grande. Na dúvida, a gente indica o melhor para o seu uso.</p>
    <div class="grade-acab">${ACABAMENTOS.map(([k, t, d]) => `<div class="acab">${icone(k)}<div><b>${esc(t)}</b><p>${esc(d)}</p></div></div>`).join('')}</div>
    ${rodape(3)}
  </section>`

  const familias = FAMILIAS.map((f, i) => paginaFamilia(f, i, N_INI + i + 1, fotos)).join('')

  const nComo = N_INI + FAMILIAS.length + 1
  const passos = [
    ['Chame no WhatsApp', `Fale com a gente pelo ${WHATS} e conte o que você precisa: produto, quantidade e prazo.`],
    ['Orçamento na hora', 'Você recebe o valor, o prazo e o orçamento em PDF na mesma conversa, sem cadastro.'],
    ['Arte do seu jeito', 'Mande a sua arte pronta ou peça a criação. Você aprova tudo antes de imprimir.'],
    ['Pagamento fácil', 'Pix na hora ou cartão em até 2x sem juros, por um link seguro.'],
    ['Produção ágil', 'Seu pedido entra na fila assim que a arte é aprovada e o pagamento confirmado.'],
    ['Retire ou receba', 'Retirada agendada na Praça Sete, entrega em BH e Região Metropolitana ou envio para todo o Brasil.'],
  ]
  const como = `
  <section class="pagina como">
    <header class="sec-topo"><p class="kicker">Como pedir</p><h2>Do orçamento à entrega em 6 passos</h2></header>
    <ol class="passos">${passos.map(([t, d], i) => `<li><span class="passo-n" style="background:${[C.cyan, C.magenta, C.yellow, C.cyan, C.magenta, C.yellow][i]}">${i + 1}</span><div><b>${esc(t)}</b><p>${esc(d)}</p></div></li>`).join('')}</ol>
    <div class="dica"><b>Não achou o que procura?</b> Este catálogo mostra os mais pedidos. Temos milhares de formatos, papéis e acabamentos: pergunte que a gente encontra.</div>
    ${rodape(nComo)}
  </section>`

  const contra = `
  <section class="pagina contracapa">
    <div class="capa-bolhas"><span class="b c"></span><span class="b m"></span><span class="b y"></span></div>
    <div class="contra-topo">${logo(true, 46, 'contra')}</div>
    <h2>Por que pedir na <span>Sua Gráfica BH</span></h2>
    <ul class="difs">
      <li><span class="ic" style="background:${C.cyan}">${iconeDif('raio')}</span><div><b>Produção ágil</b><p>Prazos curtos e acompanhamento do pedido pelo WhatsApp.</p></div></li>
      <li><span class="ic" style="background:${C.magenta}">${iconeDif('pino')}</span><div><b>Retirada grátis na Praça Sete</b><p>Rua Rio de Janeiro, 462, 22º andar, sala 2217, Edifício Helena Passig. Retirada agendada de pedidos prontos.</p></div></li>
      <li><span class="ic" style="background:${C.yellow}">${iconeDif('caminhao')}</span><div><b>Entrega em BH e Região Metropolitana</b><p>E envio para todo o Brasil.</p></div></li>
      <li><span class="ic" style="background:${C.green}">${iconeDif('cartao')}</span><div><b>Pix ou cartão em até 2x sem juros</b><p>Pagamento por link seguro, na hora.</p></div></li>
    </ul>
    <a class="cta" href="${WHATS_LINK}">
      <span class="cta-k">Peça seu orçamento agora</span>
      <span class="cta-num">${WHATS}</span>
      <span class="cta-sub">Toque aqui para chamar no WhatsApp</span>
    </a>
    <p class="redes"><b>${INSTA}</b> · ${SITE}</p>
    <div class="capa-faixa"><span style="background:${C.cyan}"></span><span style="background:${C.magenta}"></span><span style="background:${C.yellow}"></span><span style="background:#fff"></span></div>
  </section>`

  return `<!doctype html><html lang="pt-BR"><head><meta charset="utf-8"><title>Catálogo Sua Gráfica BH</title><style>${FONTES}${CSS}</style></head>
  <body>${capa}${indice}${acab}${familias}${como}${contra}</body></html>`
}

const FONTES = [400, 500, 600, 700, 800, 900].map((w) => `@font-face { font-family: 'InterCat'; font-weight: ${w}; font-style: normal; font-display: block;
  src: url(data:font/woff2;base64,${fs.readFileSync(path.join(__dirname, 'fontes', `inter-latin-${w}-normal.woff2`)).toString('base64')}) format('woff2') }`).join('\n')

/* ---------------------------------------------------------------- estilo (página 540 x 960 px, 9:16, leitura no celular) */
const CSS = `
@page { size: 540px 960px; margin: 0 }
* { box-sizing: border-box; margin: 0; padding: 0 }
html, body { font-family: 'InterCat', sans-serif; color: ${C.ink}; -webkit-print-color-adjust: exact; print-color-adjust: exact }
.pagina { width: 540px; height: 960px; position: relative; overflow: hidden; page-break-after: always; break-after: page; background: #fff; padding: 36px 32px 76px }
.pagina:last-child { page-break-after: auto; break-after: auto }
.logo { display: inline-flex; align-items: center; gap: 12px }
.logo-txt { font-size: 21px; letter-spacing: -.01em; line-height: 1; color: ${C.ink} }
.logo-txt b { font-weight: 900 }
.logo-txt sup { font-size: 9px; font-weight: 500; margin-left: 1px }
.logo.claro .logo-txt { color: #fff }

/* capa e contracapa */
.capa, .contracapa { background: ${C.ink}; color: #fff; padding: 44px 36px 60px }
.capa-bolhas .b { position: absolute; border-radius: 50%; mix-blend-mode: screen; filter: blur(2px); opacity: .9 }
.capa-bolhas .c { width: 420px; height: 420px; background: ${C.cyan}; right: -200px; top: -170px; opacity: .55 }
.capa-bolhas .m { width: 340px; height: 340px; background: ${C.magenta}; right: -120px; top: 70px; opacity: .45 }
.capa-bolhas .y { width: 240px; height: 240px; background: ${C.yellow}; left: -120px; bottom: -150px; opacity: .92; mix-blend-mode: normal }
.capa-topo, .contra-topo { position: relative }
.capa-mosaico { position: relative; height: 380px; margin-top: 28px }
.tile { position: absolute; background: #fff; border-radius: 22px; overflow: hidden; box-shadow: 0 16px 40px rgba(0,0,0,.45) }
.tile img { width: 100%; height: 100%; object-fit: cover; display: block }
.t0 { width: 210px; height: 210px; left: 0; top: 10px; transform: rotate(-5deg) }
.t1 { width: 150px; height: 150px; left: 222px; top: 0; transform: rotate(4deg) }
.t2 { width: 120px; height: 170px; left: 386px; top: 30px; transform: rotate(-3deg) }
.t3 { width: 150px; height: 150px; left: 40px; top: 228px; transform: rotate(3deg) }
.t4 { width: 160px; height: 160px; left: 208px; top: 168px; transform: rotate(-4deg) }
.t5 { width: 130px; height: 130px; left: 380px; top: 216px; transform: rotate(5deg) }
.capa-texto { position: relative; margin-top: 18px }
.capa-kicker { font-size: 15px; font-weight: 700; letter-spacing: .28em; text-transform: uppercase; color: ${C.yellow} }
.capa h1 { font-size: 52px; line-height: 1.02; font-weight: 900; letter-spacing: -.03em; margin-top: 10px }
.capa-sub { font-size: 21px; line-height: 1.3; margin-top: 16px; color: #E9E9E9 }
.capa-sub b { color: #fff }
.capa-local { margin-top: 22px; font-size: 15px; color: #CFCFCF; display: flex; align-items: center; gap: 10px }
.pin { width: 10px; height: 10px; border-radius: 50%; background: ${C.magenta}; flex: none }
.capa-faixa { position: absolute; left: 0; right: 0; bottom: 0; height: 12px; display: flex }
.capa-faixa span { flex: 1 }

/* cabeçalhos de seção */
.sec-topo .kicker { font-size: 13px; font-weight: 800; letter-spacing: .22em; text-transform: uppercase; color: ${C.magenta} }
.sec-topo h2 { font-size: 33px; line-height: 1.08; font-weight: 900; letter-spacing: -.02em; margin-top: 8px }
.intro { font-size: 16px; line-height: 1.45; color: #3A3A3A; margin-top: 12px }

/* índice */
.lista-indice { list-style: none; margin-top: 16px; display: grid; gap: 6px }
.lista-indice li { display: flex; align-items: center; gap: 12px; padding: 5px 12px 5px 5px; border-radius: 12px; background: #F5F6F8; border-left: 6px solid var(--cor) }
.ind-thumb { width: 46px; height: 46px; border-radius: 10px; overflow: hidden; background: #fff; flex: none }
.ind-thumb img { width: 100%; height: 100%; object-fit: cover }
.ind-txt { flex: 1; display: flex; flex-direction: column; gap: 2px }
.ind-txt b { font-size: 15px; font-weight: 800; line-height: 1.15 }
.ind-txt small { font-size: 12px; color: #6A6A6A }
.ind-pag { font-size: 20px; font-weight: 900; color: ${C.ink} }
.ind-extra { margin-top: 10px; font-size: 14px; color: #555 }

/* acabamentos */
.grade-acab { display: grid; grid-template-columns: 1fr 1fr; gap: 8px; margin-top: 16px }
.acab { display: flex; gap: 10px; align-items: flex-start; padding: 10px 11px; border-radius: 14px; background: #F5F6F8 }
.acab svg { flex: none; background: #fff; border-radius: 10px; padding: 4px; width: 46px; height: 46px }
.acab b { font-size: 15px; font-weight: 800; display: block }
.acab p { font-size: 12px; line-height: 1.38; color: #4A4A4A; margin-top: 3px }

/* família */
.fam-topo { display: flex; gap: 14px; align-items: flex-start }
.fam-num { flex: none; width: 54px; height: 54px; border-radius: 16px; background: var(--cor); color: ${C.ink}; font-size: 24px; font-weight: 900; display: flex; align-items: center; justify-content: center }
.fam-topo h2 { font-size: 29px; line-height: 1.06; font-weight: 900; letter-spacing: -.02em }
.fam-chamada { font-size: 15.5px; color: #4A4A4A; margin-top: 6px; line-height: 1.35 }
.fotos { margin-top: 14px; display: grid; gap: 10px }
figure { position: relative; background: #fff; border-radius: 18px; overflow: hidden; border: 1px solid #ECECEC }
figure img { width: 100%; height: 100%; object-fit: contain; display: block }
figcaption { position: absolute; left: 10px; bottom: 10px; background: ${C.ink}; color: #fff; font-size: 12.5px; font-weight: 700; padding: 5px 10px; border-radius: 999px }
.foto-grande { height: 236px }
.foto-grande img { object-fit: contain; padding: 6px }
.fotos-peq { display: grid; grid-template-columns: repeat(3, 1fr); gap: 10px }
.fotos-peq figure { height: 122px }
.fotos-peq img { padding: 4px }
.fotos-peq figcaption { font-size: 11px; padding: 4px 8px; left: 6px; bottom: 6px }
.grupos { margin-top: 12px; display: grid; gap: 9px }
.grupo h3 { font-size: 13px; font-weight: 800; letter-spacing: .16em; text-transform: uppercase; color: #6A6A6A; display: flex; align-items: center; gap: 8px }
.grupo h3::before { content: ''; width: 14px; height: 4px; border-radius: 2px; background: var(--cor) }
.chips { list-style: none; display: flex; flex-wrap: wrap; gap: 5px; margin-top: 6px }
.chips li { font-size: 13px; font-weight: 600; padding: 5px 10px; border-radius: 999px; background: #F2F3F5; color: ${C.ink}; line-height: 1.15 }

/* rodapé */
.rodape { position: absolute; left: 32px; right: 32px; bottom: 24px; display: flex; justify-content: space-between; align-items: center; padding-top: 12px; border-top: 1px solid #E6E6E6; font-size: 13px; color: #555 }
.rodape b { color: ${C.ink} }
.rod-cta { display: flex; align-items: center; gap: 8px }
.dot { width: 9px; height: 9px; border-radius: 50%; background: ${C.green} }
.rod-num { font-weight: 900; font-size: 15px; color: ${C.ink} }

/* como pedir */
.passos { list-style: none; margin-top: 22px; display: grid; gap: 14px }
.passos li { display: flex; gap: 14px; align-items: flex-start }
.passo-n { flex: none; width: 42px; height: 42px; border-radius: 50%; color: ${C.ink}; font-weight: 900; font-size: 19px; display: flex; align-items: center; justify-content: center }
.passos b { font-size: 18px; font-weight: 800 }
.passos p { font-size: 15px; line-height: 1.42; color: #444; margin-top: 3px }
.dica-fam { margin-top: 12px !important; padding: 11px 14px !important; font-size: 13.5px !important; line-height: 1.4 !important; background: #F5F6F8 !important; border-left: 5px solid var(--cor) }
.dica { margin-top: 22px; padding: 16px 18px; border-radius: 16px; background: #FFF7CC; font-size: 15px; line-height: 1.45 }

/* contracapa */
.contracapa h2 { position: relative; margin-top: 34px; font-size: 34px; line-height: 1.08; font-weight: 900; letter-spacing: -.02em }
.contracapa h2 span { color: ${C.yellow} }
.difs { position: relative; list-style: none; margin-top: 22px; display: grid; gap: 14px }
.difs li { display: flex; gap: 14px; align-items: flex-start; background: rgba(255,255,255,.07); border-radius: 16px; padding: 14px }
.difs .ic { flex: none; width: 42px; height: 42px; border-radius: 12px; display: flex; align-items: center; justify-content: center }
.difs b { font-size: 17px; font-weight: 800 }
.difs p { font-size: 14px; line-height: 1.42; color: #D6D6D6; margin-top: 3px }
.cta { position: relative; display: block; margin-top: 22px; background: ${C.green}; color: #fff; text-decoration: none; border-radius: 20px; padding: 18px 20px; text-align: center }
.cta-k { display: block; font-size: 15px; font-weight: 700; letter-spacing: .06em; text-transform: uppercase }
.cta-num { display: block; font-size: 36px; font-weight: 900; letter-spacing: -.01em; margin-top: 4px }
.cta-sub { display: block; font-size: 13px; opacity: .9; margin-top: 2px }
.redes { position: relative; text-align: center; margin-top: 16px; font-size: 16px; color: #E5E5E5 }
`

/* ---------------------------------------------------------------- geração */
async function main() {
  const pngDir = process.argv.includes('--png') ? process.argv[process.argv.indexOf('--png') + 1] : null
  const browser = await chromium.launch()
  const ctx = await browser.newContext()
  const page = await ctx.newPage()

  // reduz cada foto no Chromium (lado maior 560 px, JPEG 0,74): o PDF fica leve e nítido no celular
  await page.setContent('<html><body></body></html>')
  const fotos = {}
  for (const [k, caminho] of Object.entries(FOTOS)) {
    fotos[k] = await page.evaluate(async ({ url, lado }) => {
      const r = await fetch(url)
      if (!r.ok) throw new Error('foto ' + r.status)
      const bmp = await createImageBitmap(await r.blob())
      const esc = Math.min(1, lado / Math.max(bmp.width, bmp.height))
      const cv = document.createElement('canvas')
      cv.width = Math.round(bmp.width * esc); cv.height = Math.round(bmp.height * esc)
      const g = cv.getContext('2d'); g.fillStyle = '#fff'; g.fillRect(0, 0, cv.width, cv.height); g.drawImage(bmp, 0, 0, cv.width, cv.height)
      return cv.toDataURL('image/jpeg', 0.74)
    }, { url: BASE_FOTOS + caminho, lado: 560 })
  }

  await page.setContent(montarHtml(fotos), { waitUntil: 'load' })
  await page.evaluate(() => document.fonts.ready)
  const fontesOk = await page.evaluate(() => [...document.fonts].filter((f) => f.family.includes('InterCat') && f.status === 'loaded').length)
  if (fontesOk < 4) throw new Error('A fonte Inter embutida não carregou')
  // conferência: nada pode passar do rodapé nem sair da página (texto cortado)
  const estouros = await page.evaluate(() => {
    const ruins = []
    document.querySelectorAll('.pagina').forEach((pg, i) => {
      const lim = pg.querySelector('.rodape')?.getBoundingClientRect().top ?? pg.getBoundingClientRect().bottom
      const borda = pg.getBoundingClientRect()
      pg.querySelectorAll('li, p, h1, h2, h3, figure, .dica, .cta, .grupo').forEach((el) => {
        if (el.closest('.rodape') || el.closest('.capa-mosaico')) return
        const r = el.getBoundingClientRect()
        if (r.bottom > lim + 0.5 || r.right > borda.right + 0.5) ruins.push(`página ${i + 1}: ${el.tagName} "${(el.textContent || '').trim().slice(0, 30)}"`)
      })
      pg.querySelectorAll('img').forEach((img) => { if (!img.complete || !img.naturalWidth) ruins.push(`página ${i + 1}: imagem quebrada`) })
    })
    return ruins
  })
  if (estouros.length) throw new Error('Layout com estouro:\n' + estouros.join('\n'))
  fs.mkdirSync(path.dirname(SAIDA), { recursive: true })
  await page.pdf({ path: SAIDA, width: '540px', height: '960px', printBackground: true, preferCSSPageSize: true })

  if (pngDir) {
    fs.mkdirSync(pngDir, { recursive: true })
    await page.setViewportSize({ width: 540, height: 960 })
    const n = await page.locator('.pagina').count()
    for (let i = 0; i < n; i++) await page.locator('.pagina').nth(i).screenshot({ path: path.join(pngDir, `pagina-${String(i + 1).padStart(2, '0')}.png`) })
  }
  await browser.close()
  const kb = Math.round(fs.statSync(SAIDA).size / 1024)
  console.log(`OK: ${path.relative(RAIZ, SAIDA)} (${kb} KB)`)
}

main().catch((e) => { console.error(e); process.exit(1) })
