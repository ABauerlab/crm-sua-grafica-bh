-- 13/12/2026: mapeia os 2 últimos anúncios órfãos (genéricos de cartão de visita) para zerar a lista de anúncios sem produto.
-- Decisão do dono: "Cartão de Visita" (Meta: Cartao Geral) segue o padrão da vitrine do anúncio de cartões 300g de dezembro;
-- "Cartão de Visita Premium" aponta para a linha premium (laminação fosca + verniz localizado e hot stamping).
-- Aditiva e idempotente: não altera preço, piso nem catálogo.
set local lock_timeout = '5s';

-- 1) Cartão de Visita (geral): mesma vitrine do anúncio "GBH | Cartões 300g 4x4 Dez" (SKU padrão e 3 opções)
insert into public.anuncios_produtos (ad_id, ad_nome, sku, familia, skus_oferta, campanha, criativo, abertura, regras, observacao, ativo)
select '120248122019110160', 'GBH | CTWA | Cartao Geral', a.sku, a.familia, a.skus_oferta, a.campanha, null, a.abertura, a.regras,
       'Mapeado em 13/12/2026 (anúncio sem produto ligado): mesma vitrine do anúncio de cartões 300g de dezembro.', true
  from public.anuncios_produtos a
 where a.ad_id = '120248322369220160'
   and not exists (select 1 from public.anuncios_produtos x where x.ad_id = '120248122019110160');

-- 2) Cartão de Visita Premium: linha CVL (laminação fosca + verniz localizado) e hot stamping (CFHF e CHVL)
insert into public.anuncios_produtos (ad_id, ad_nome, sku, familia, skus_oferta, campanha, criativo, regras, observacao, ativo)
select '120248077699210160', 'GBH | CTWA | Cartao Premium', null, 'cartao',
       array['CVL100', 'CVL250', 'CVL500', 'CVL1000', 'CVL3000', 'CVL3000C', 'CVL3000CC', 'CVL3000CCC',
             'CFHF50', 'CFHF100', 'CFHF250', 'CFHF50C', 'CFHF100C', 'CFHF250C', 'CFHF500', 'CFHF1000', 'CFHF1000C', 'CFHF1000C1', 'CFHF1000C2', 'CFHF1000CC',
             'CHVL500', 'CHVL1000', 'CHVL1000C1', 'CHVL1000C2', 'CHVL1000C3', 'CHVL1000C4'],
       'permanente', 'cartao_premium',
       'Anúncio de cartão de visita premium. A oferta tem duas linhas de acabamento: laminação fosca com verniz localizado frente e verso, e hot stamping (detalhe metalizado) com laminação fosca, algumas também com verniz localizado no verso. Pergunte a quantidade e qual acabamento o cliente prefere, procure com buscar_produto (cartão de visita com o acabamento) e cote com montar_orcamento usando o item escolhido. O valor é sempre o que o orçamento devolver e o SKU nunca é citado ao cliente.',
       'Mapeado em 13/12/2026 (anúncio sem produto ligado): linhas premium de cartão de visita.', true
 where not exists (select 1 from public.anuncios_produtos x where x.ad_id = '120248077699210160')
on conflict do nothing;
