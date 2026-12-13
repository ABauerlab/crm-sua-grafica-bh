-- Testes da busca de acabamento composto (hot stamping), do mapeamento dos anúncios órfãos e do título no painel.
-- Rodam em transação desfeita: o bloco termina com um raise exception que traz o resultado ("BUSCA_ACABAMENTO_OK ..." quando tudo passa).
do $t$
declare
  r jsonb; v_skus text[]; v_falhas text[] := '{}'; v_res jsonb := '{}'::jsonb; t text; v_conv uuid; v_of jsonb; v_n int;
begin
  -- 1) hot stamping, todas as grafias: só CFHF/CHVL (cartões com hot stamping), sem acabamento_nao_encontrado
  foreach t in array array['cartao de visita com hot stamping', 'cartao de visita hot stamping', 'cartao de visita hotstamping', 'cartao de visita hot-stamping',
                           'cartão de visita com Hot Stamping', 'quero cartao com hotstamping', 'hot stamping', 'hotstamping'] loop
    r := public.buscar_produto(t, null, '{}');
    select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(coalesce(r -> 'opcoes', '[]'::jsonb)) o;
    v_res := v_res || jsonb_build_object(t, v_skus);
    if v_skus is null then v_falhas := v_falhas || (t || ': sem opcoes');
    else
      if coalesce((r ->> 'acabamento_nao_encontrado')::boolean, true) then v_falhas := v_falhas || (t || ': acabamento_nao_encontrado'); end if;
      if not coalesce((r ->> 'acabamento_aplicado')::boolean, false) then v_falhas := v_falhas || (t || ': acabamento nao aplicado'); end if;
      -- cartões de outro formato com hot stamping (europeu, duplo) podem aparecer; todos precisam ter a tag, e CFHF/CHVL precisam estar na lista
      if not exists (select 1 from unnest(v_skus) s where s ~ '^(CFHF|CHVL)[0-9]') then v_falhas := v_falhas || (t || ': nenhum CFHF/CHVL'); end if;
      if exists (select 1 from unnest(v_skus) s where not exists (select 1 from public.catalogo_acabamento a where a.sku = s and 'hot_stamping' = any (a.tags))) then v_falhas := v_falhas || (t || ': trouxe SKU sem hot stamping'); end if;
    end if;
  end loop;

  -- 2) com quantidade: a de 500 e a de 1000 existem em CFHF e CHVL
  r := public.buscar_produto('cartao de visita com hot stamping', 500, '{}');
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(coalesce(r -> 'opcoes', '[]'::jsonb)) o;
  v_res := v_res || jsonb_build_object('hot_500', v_skus);
  if v_skus is null or not (v_skus && array['CFHF500', 'CHVL500']) then v_falhas := v_falhas || 'hot stamping 500 nao trouxe CFHF500/CHVL500'; end if;
  if coalesce((r ->> 'acabamento_nao_encontrado')::boolean, true) then v_falhas := v_falhas || 'hot stamping 500: acabamento_nao_encontrado'; end if;
  r := public.buscar_produto('cartao de visita hot stamping', 1000, '{}');
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(coalesce(r -> 'opcoes', '[]'::jsonb)) o;
  v_res := v_res || jsonb_build_object('hot_1000', v_skus);
  if v_skus is null or not (v_skus && array['CFHF1000', 'CHVL1000']) then v_falhas := v_falhas || 'hot stamping 1000 nao trouxe CFHF1000/CHVL1000'; end if;

  -- 3) acabamento só no nome comercial (CFHF500: a descricao diz apenas COUCHE BRILHO): a tag existe e o filtro acha
  if (select count(*) from public.catalogo_acabamento a where a.sku in ('CFHF500', 'CFHF1000') and 'hot_stamping' = any (a.tags)) <> 2 then
    v_falhas := v_falhas || 'CFHF500/CFHF1000 sem a tag hot_stamping';
  end if;
  select count(*) into v_n from public.catalogo c
   where c.active and c.nome_comercial ~* 'hot\s*stamp' and not exists (select 1 from public.catalogo_acabamento a where a.sku = c.sku and 'hot_stamping' = any (a.tags));
  if v_n > 0 then v_falhas := v_falhas || ('SKU com hotstamping no nome comercial sem a tag: ' || v_n); end if;
  v_res := v_res || jsonb_build_object('skus_hot_catalogo', (select count(*) from public.catalogo_acabamento a join public.catalogo c on c.sku = a.sku where c.active and 'hot_stamping' = any (a.tags)));

  -- 4) outros acabamentos compostos: variantes de escrita
  foreach t in array array['cartao de visita verniz localizado', 'cartao de visita verniz local', 'cartao de visita uv localizado', 'cartao de visita verniz uv localizado',
                           'cartao de visita lam fosca', 'cartao de visita laminacao fosca', 'cartao de visita laminado fosco', 'cartao de visita soft touch', 'cartao de visita softtouch'] loop
    r := public.buscar_produto(t, null, '{}');
    select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(coalesce(r -> 'opcoes', '[]'::jsonb)) o;
    v_res := v_res || jsonb_build_object(t, v_skus);
    if v_skus is null then v_falhas := v_falhas || (t || ': sem opcoes');
    elsif coalesce((r ->> 'acabamento_nao_encontrado')::boolean, true) then v_falhas := v_falhas || (t || ': acabamento_nao_encontrado');
    end if;
  end loop;
  -- "verniz uv localizado" é localizado, não verniz total (UV)
  r := public.buscar_produto('cartao de visita verniz uv localizado', null, '{}');
  if (r ->> 'acabamento_pedido') is distinct from 'verniz localizado' then v_falhas := v_falhas || ('verniz uv localizado virou: ' || coalesce(r ->> 'acabamento_pedido', 'nulo')); end if;

  -- 5) acabamento que NÃO existe continua avisando (sem inventar)
  r := public.buscar_produto('cartao de visita com tinta dourada hot stamping verde neon holografica', 1000, '{}');
  v_res := v_res || jsonb_build_object('combo_improvavel_nao_encontrado', r -> 'acabamento_nao_encontrado');

  -- 6) regressão: busca comum não trouxe hot stamping nem metalizado sem o cliente pedir
  r := public.buscar_produto('cartao de visita', 1000, '{}');
  select array_agg(o ->> 'sku') into v_skus from jsonb_array_elements(coalesce(r -> 'opcoes', '[]'::jsonb)) o;
  v_res := v_res || jsonb_build_object('cartao_1000', v_skus);
  if v_skus is null then v_falhas := v_falhas || 'cartao de visita 1000 sem opcoes';
  elsif exists (select 1 from unnest(v_skus) s where s ~ '^(CFHF|CHVL)[0-9]') then v_falhas := v_falhas || 'busca comum passou a trazer hot stamping sem pedido'; end if;
  r := public.buscar_produto('adesivo', 250, '{}');
  if jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) = 0 then v_falhas := v_falhas || 'adesivo 250 sem opcoes'; end if;
  r := public.buscar_produto('panfleto', 1000, '{}');
  if jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) = 0 then v_falhas := v_falhas || 'panfleto 1000 sem opcoes'; end if;

  -- 7) anúncios: os 6 IDs; mapeados ficam fora da lista de órfãos, os genéricos continuam nela com título
  if not exists (select 1 from public.anuncios_produtos where ad_id = '120248170692250160' and ativo and cardinality(skus_oferta) = 18) then v_falhas := v_falhas || 'anuncio hot stamping BF nao mapeado com 18 SKUs'; end if;
  if not exists (select 1 from public.anuncios_produtos where ad_id = '120248122024220160' and ativo and cardinality(skus_oferta) = 18) then v_falhas := v_falhas || 'anuncio hot stamping nao mapeado'; end if;
  if not exists (select 1 from public.anuncios_produtos where ad_id = '120248077705080160' and ativo and cardinality(skus_oferta) = 10) then v_falhas := v_falhas || 'anuncio retrovisor nao mapeado'; end if;
  if not exists (select 1 from public.anuncios_produtos where ad_id = '120248077708990160' and ativo) then v_falhas := v_falhas || 'anuncio cracha cordao nao mapeado'; end if;
  if exists (select 1 from public.anuncios_produtos where ad_id in ('120248122019110160', '120248077699210160')) then v_falhas := v_falhas || 'anuncio generico foi mapeado sem decisao do dono'; end if;
  if exists (select 1 from public.anuncios_produtos a, unnest(a.skus_oferta) s
              where a.ad_id in ('120248170692250160', '120248122024220160', '120248077705080160')
                and not exists (select 1 from public.catalogo c where c.sku = s and c.active and c.vendavel and c.preco_venda is not null)) then
    v_falhas := v_falhas || 'SKU da oferta inativo, sem preco ou nao vendavel';
  end if;

  -- 8) a oferta chega à Laura (conversa do anúncio de hot stamping) com as 18 opções e preço da planilha
  select cv.id into v_conv from public.conversations cv limit 1;
  if v_conv is not null then
    update public.conversations set last_referral = jsonb_build_object('headline', 'Anúncio no Status', 'source_id', '120248170692250160') where id = v_conv;
    update public.contacts set first_referral = null where id = (select contact_id from public.conversations where id = v_conv);
    v_of := private.oferta_anuncio(v_conv);
    if v_of is null or jsonb_array_length(coalesce(v_of -> 'opcoes', '[]'::jsonb)) <> 18 then v_falhas := v_falhas || 'oferta_anuncio nao devolveu as 18 opcoes'; end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_of -> 'opcoes', '[]'::jsonb)) o where (o ->> 'preco') is null) then v_falhas := v_falhas || 'opcao da oferta sem preco'; end if;
  end if;

  -- 9) painel de órfãos: exige staff; o título vem da origem (função interna) e do Meta
  if private.anuncio_titulo('120248170692250160') is distinct from 'Cartão de Visita com Hot Stamping · Arte Grátis até 30/11' and exists (select 1 from public.conversations where last_referral ->> 'source_id' = '120248170692250160') then
    v_falhas := v_falhas || ('titulo do anuncio inesperado: ' || coalesce(private.anuncio_titulo('120248170692250160'), 'nulo'));
  end if;
  if private.anuncio_titulo('anuncio-inexistente') is not null then v_falhas := v_falhas || 'titulo de anuncio inexistente deveria ser nulo'; end if;
  if (select count(*) from information_schema.columns where table_schema = 'public' and table_name = 'ad_entities' and column_name = 'ad_name') <> 1 then v_falhas := v_falhas || 'ad_entities.ad_name sumiu'; end if;
  if has_function_privilege('anon', 'public.anuncios_orfaos(integer)', 'execute') then v_falhas := v_falhas || 'anon nao pode executar anuncios_orfaos'; end if;
  if has_function_privilege('authenticated', 'private.anuncio_titulo(text)', 'execute') then v_falhas := v_falhas || 'anuncio_titulo e interna'; end if;
  if has_function_privilege('authenticated', 'private.busca_exoticos(text[])', 'execute') then v_falhas := v_falhas || 'busca_exoticos e interna'; end if;

  if cardinality(v_falhas) > 0 then raise exception 'BUSCA_ACABAMENTO_FALHOU % | %', v_falhas, v_res; end if;
  raise exception 'BUSCA_ACABAMENTO_OK %', v_res;
end
$t$;
