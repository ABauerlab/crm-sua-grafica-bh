-- Testes do mapeamento dos 2 últimos anúncios órfãos. Rodam em transação desfeita (raise exception com o resultado).
do $t$
declare
  v_falhas text[] := '{}'; v_res jsonb := '{}'::jsonb; v_conv uuid; v_of jsonb; v_n int; v_ids text[] := array['120248170692250160', '120248122024220160', '120248122019110160', '120248077708990160', '120248077699210160', '120248077705080160'];
begin
  if not exists (select 1 from public.anuncios_produtos where ad_id = '120248122019110160' and ativo and sku = 'SV1200' and skus_oferta = array['SV1200', 'CVL1000', 'CFHF500']) then v_falhas := v_falhas || 'Cartao Geral sem a vitrine SV1200/CVL1000/CFHF500'; end if;
  if not exists (select 1 from public.anuncios_produtos where ad_id = '120248077699210160' and ativo and cardinality(skus_oferta) = 26) then v_falhas := v_falhas || 'Cartao Premium sem os 26 SKUs'; end if;
  if exists (select 1 from public.anuncios_produtos a, unnest(a.skus_oferta) s
              where a.ad_id in ('120248122019110160', '120248077699210160')
                and not exists (select 1 from public.catalogo c where c.sku = s and c.active and c.vendavel and c.preco_venda is not null)) then
    v_falhas := v_falhas || 'SKU da oferta inativo, sem preco ou nao vendavel';
  end if;
  -- os 6 anúncios antes órfãos não aparecem mais na lista nem no alerta (mesma condição de anuncios_orfaos e anuncio_orfao_vigiar)
  select count(*) into v_n from unnest(v_ids) i where not exists (select 1 from public.anuncios_produtos a where a.ad_id = i and a.ativo);
  if v_n > 0 then v_falhas := v_falhas || (v_n || ' dos 6 anuncios ainda sem mapeamento'); end if;
  select count(*) into v_n from public.conversations c
   where c.last_referral ->> 'source_id' = any (v_ids)
     and not exists (select 1 from public.anuncios_produtos a where a.ad_id = c.last_referral ->> 'source_id');
  if v_n > 0 then v_falhas := v_falhas || ('conversas desses anuncios ainda orfas: ' || v_n); end if;
  v_res := v_res || jsonb_build_object('orfaos_total_14d', (select count(distinct c.last_referral ->> 'source_id') from public.conversations c
      where c.last_referral ->> 'source_id' is not null and c.last_message_at > now() - interval '14 days'
        and not exists (select 1 from public.anuncios_produtos a where a.ad_id = c.last_referral ->> 'source_id')));
  -- a oferta chega à Laura nos dois anúncios, com preço
  select cv.id into v_conv from public.conversations cv limit 1;
  if v_conv is not null then
    update public.contacts set first_referral = null where id = (select contact_id from public.conversations where id = v_conv);
    update public.conversations set last_referral = jsonb_build_object('headline', 'Cartão de Visita', 'source_id', '120248122019110160') where id = v_conv;
    v_of := private.oferta_anuncio(v_conv);
    if v_of is null or jsonb_array_length(coalesce(v_of -> 'opcoes', '[]'::jsonb)) <> 3 then v_falhas := v_falhas || 'oferta do Cartao Geral nao devolveu 3 opcoes'; end if;
    update public.conversations set last_referral = jsonb_build_object('headline', 'Cartão de Visita Premium', 'source_id', '120248077699210160') where id = v_conv;
    v_of := private.oferta_anuncio(v_conv);
    if v_of is null or jsonb_array_length(coalesce(v_of -> 'opcoes', '[]'::jsonb)) <> 26 then v_falhas := v_falhas || 'oferta do Cartao Premium nao devolveu 26 opcoes'; end if;
    if exists (select 1 from jsonb_array_elements(coalesce(v_of -> 'opcoes', '[]'::jsonb)) o where (o ->> 'preco') is null) then v_falhas := v_falhas || 'opcao premium sem preco'; end if;
  end if;
  if cardinality(v_falhas) > 0 then raise exception 'ANUNCIOS_GENERICOS_FALHOU % | %', v_falhas, v_res; end if;
  raise exception 'ANUNCIOS_GENERICOS_OK %', v_res;
end
$t$;
