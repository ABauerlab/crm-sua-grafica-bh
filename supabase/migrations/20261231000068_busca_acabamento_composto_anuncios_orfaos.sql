-- 13/12/2026: busca de acabamento composto (hot stamping), mapeamento de anúncios órfãos e título no alerta.
-- Caso: o anúncio "Cartão de Visita com Hot Stamping" trouxe 36 conversas e buscar_produto("cartao de visita com hot stamping")
-- devolveu acabamento_nao_encontrado, mesmo com 18 SKUs ativos (CFHF*, CHVL*).
-- Causas: (1) o regex do acabamento removia só "hot stamp" e deixava "ing" no termo (o mesmo vale para "verniz local" e "holograf");
-- (2) o filtro material_exotico de private.buscar_produto_base descartava todo SKU com "hotstamping" ou "metalizad" quando o termo,
-- já sem a palavra do acabamento, não os continha (por isso o filtro por acabamento zerava e a busca caía no aviso).
-- Aditiva e idempotente. Não altera preço, piso, planilha nem vitrine.
set local lock_timeout = '5s';

-- =====================================================================================
-- 1) Tags de acabamento: regex que consome a palavra inteira e cobre as variantes de escrita
-- =====================================================================================
update public.acabamento_tags set regex = v.regex
  from (values
    ('verniz_localizado', 'verniz\s+(uv\s+)?(local|parcial)\w*|brilho\s+especial|uv\s+(local|parcial)\w*'),
    ('verniz_total', 'verniz\s+(brilhante|uv(?!\s+(local|parcial))|total)|uv\s+total'),
    ('hot_stamping', 'hot\s*stamp\w*'),
    ('laminacao_fosca', 'lam(inacao|inado)?\s+fosc\w*|pelicula\s+fosca|toque\s+aveludado'),
    ('laminacao_brilho', 'lam(inacao|inado)?\s+brilh\w*|pelicula\s+(protetora\s+)?(com\s+)?brilho'),
    ('soft_touch', 'soft\s*touch\w*'),
    ('holografica', 'holograf\w*'),
    ('corte_especial', 'corte\s+especial|bordas?\s+arredondad\w*|cantos?\s+(redondos|arredondados)|corte\s+personalizad\w*|faca\s+especial')
  ) as v(tag, regex)
 where acabamento_tags.tag = v.tag and acabamento_tags.regex is distinct from v.regex;

-- Grafias do cliente trocadas pelo nome oficial ANTES da busca (a ordem importa; ver sinonimos_canonicos da migration de 26/11).
insert into public.sinonimos_canonicos (ordem, padrao, canonico, exige, nota) values
  (70, '\mhot\s*stamp\w*\M', 'hot stamping', null, 'hotstamping, hot-stamping, hot stamp: hot stamping'),
  (71, '\m(verniz\s+)?uv\s+(local|parcial)\w*\M', 'verniz localizado', null, 'uv localizado, verniz uv localizado: verniz localizado'),
  (72, '\mverniz\s+(local|parcial)\w*\M', 'verniz localizado', null, 'verniz local, verniz parcial: verniz localizado'),
  (73, '\mlam(inacao|inado)?\s+fosc[oa]\M', 'laminacao fosca', null, 'lam fosca, laminado fosco: laminação fosca'),
  (74, '\mlam(inacao|inado)?\s+brilh(o|ante)\M', 'laminacao brilho', null, 'lam brilho, laminação brilhante: laminação brilho'),
  (75, '\msoft\s*touch\w*\M', 'soft touch', null, 'softtouch, soft-touch: soft touch')
on conflict (ordem) do update set padrao = excluded.padrao, canonico = excluded.canonico, exige = excluded.exige, nota = excluded.nota;

-- =====================================================================================
-- 2) Tags por SKU também a partir de descricao e nome_comercial (acabamento só no nome comercial não pode sumir)
-- =====================================================================================
create or replace function private.catalogo_acabamento_atualizar()
 returns jsonb language plpgsql security definer set search_path to ''
as $f$
declare v_aca int; v_gem int;
begin
  insert into public.catalogo_acabamento (sku, tags, rotulo, fonte, atualizado_em)
  select x.sku, x.tags, private.acabamento_rotulo(x.tags), x.fonte, now()
    from (
      select c.sku,
             case when p.tags is not null and cardinality(f.tags) = 0 then p.tags
                  else (select coalesce(array_agg(distinct t), '{}') from unnest(f.tags || coalesce(p.tags, '{}')) t) end as tags,
             case when p.tags is not null and cardinality(f.tags) = 0 then 'prefixo' when p.tags is not null then 'ficha+prefixo' else 'ficha' end as fonte
        from public.catalogo c
        left join public.ecommerce_products ep on ep.sku = c.sku
        left join lateral (select ap.tags from public.acabamento_prefixos ap where c.sku ~ ('^' || ap.prefixo || '[0-9]') order by length(ap.prefixo) desc limit 1) p on true
        cross join lateral (select private.acabamento_tags_de(
            btrim(regexp_replace(lower(extensions.unaccent(coalesce(ep.titulo, '') || ' ' || coalesce(ep.ficha ->> 'material', '') || ' ' || coalesce(ep.ficha ->> 'acabamento', '') || ' ' || coalesce(ep.ficha ->> 'observacoes', '')
              || ' ' || coalesce(c.descricao, '') || ' ' || coalesce(c.nome_comercial, ''))), '[^a-z0-9]+', ' ', 'g')),
            btrim(regexp_replace(lower(extensions.unaccent(coalesce(ep.titulo, ''))), '[^a-z0-9]+', ' ', 'g'))) as tags) f
    ) x
  on conflict (sku) do update set tags = excluded.tags, rotulo = excluded.rotulo, fonte = excluded.fonte, atualizado_em = now();
  get diagnostics v_aca = row_count;

  delete from public.catalogo_gemeos;
  insert into public.catalogo_gemeos (sku, grupo, titulos_distintos)
  select c.sku, g.grupo, g.distintos
    from public.catalogo c
    join (
      select c2.categoria, c2.descricao, c2.tamanho_mm, c2.quantidade, c2.cores,
             md5(concat_ws('|', c2.categoria, c2.descricao, c2.tamanho_mm, c2.quantidade::text, c2.cores)) as grupo,
             (count(distinct e2.titulo) = count(*)) as distintos
        from public.catalogo c2 left join public.ecommerce_products e2 on e2.sku = c2.sku
       where c2.status_venda = 'vender' and c2.preco_venda is not null
       group by c2.categoria, c2.descricao, c2.tamanho_mm, c2.quantidade, c2.cores
      having count(*) > 1 and max(c2.preco_venda) / nullif(min(c2.preco_venda), 0) >= 2
    ) g on c.categoria is not distinct from g.categoria and c.descricao is not distinct from g.descricao and c.tamanho_mm is not distinct from g.tamanho_mm
       and c.quantidade is not distinct from g.quantidade and c.cores is not distinct from g.cores
   where c.status_venda = 'vender' and c.preco_venda is not null;
  get diagnostics v_gem = row_count;
  return jsonb_build_object('acabamentos', v_aca, 'gemeos', v_gem);
end;
$f$;
revoke execute on function private.catalogo_acabamento_atualizar() from public, anon, authenticated;

-- =====================================================================================
-- 3) Filtro de material exótico: quando o cliente PEDIU o acabamento, ele não vale como exótico
-- =====================================================================================
create or replace function private.busca_exoticos(p_acab text[])
 returns text[] language sql immutable set search_path to ''
as $f$
  select coalesce(array_agg(x.m order by x.o), '{}')
    from unnest(array['pvc', 'plastico', 'holografica', 'hotstamping', 'kraft', 'metalizad', 'madeira', 'acrilico', 'imantad']) with ordinality x(m, o)
   where not ((x.m in ('hotstamping', 'metalizad') and 'hot_stamping' = any (coalesce(p_acab, '{}')))
           or (x.m = 'holografica' and 'holografica' = any (coalesce(p_acab, '{}'))));
$f$;
revoke execute on function private.busca_exoticos(text[]) from public, anon, authenticated;

do $do$
declare
  v_def text;
  v_old text := $o$array['pvc','plastico','holografica','hotstamping','kraft','metalizad','madeira','acrilico','imantad']$o$;
  v_new text := $n$private.busca_exoticos(v_acab) /* busca_exoticos */$n$;
begin
  select pg_get_functiondef('private.buscar_produto_base(text, integer, jsonb)'::regprocedure) into v_def;
  if position('busca_exoticos' in v_def) > 0 then return; end if;
  if position(v_old in v_def) = 0 then raise exception 'buscar_produto_base: lista de materiais exóticos não encontrada'; end if;
  v_def := replace(v_def, v_old, v_new);
  execute v_def;
end $do$;
revoke execute on function private.buscar_produto_base(text, integer, jsonb) from public, anon, authenticated;

-- Recalcula as tags com os textos novos (a cada 6 h o cron faz o mesmo).
select private.catalogo_acabamento_atualizar();

-- =====================================================================================
-- 4) Anúncios órfãos: mapeamento dos que têm correspondência clara no catálogo
-- =====================================================================================
-- Hot stamping: os 18 SKUs de cartão de visita (CFHF* e CHVL*). Decisão de produto fica no catálogo; aqui só a ligação.
-- Crachá com Cordão (anúncio antigo): mesma oferta do anúncio de dezembro já mapeado, como na migration de 04/12.
-- Retrovisor: a categoria CARTÃO DE RETROVISOR (CRT0001 a CRT0010).
-- Cartão de Visita (geral) e Cartão de Visita Premium NÃO são mapeados: oferta genérica, sem SKU óbvio (decisão do dono).
insert into public.anuncios_produtos (ad_id, ad_nome, sku, familia, skus_oferta, campanha, criativo, regras, observacao, ativo)
select v.ad_id, v.ad_nome, null, 'cartao',
       array['CFHF50', 'CFHF100', 'CFHF250', 'CFHF50C', 'CFHF100C', 'CFHF250C', 'CFHF500', 'CFHF1000', 'CFHF1000C', 'CFHF1000C1', 'CFHF1000C2', 'CFHF1000CC',
             'CHVL500', 'CHVL1000', 'CHVL1000C1', 'CHVL1000C2', 'CHVL1000C3', 'CHVL1000C4'],
       'permanente', v.criativo,
       'Anúncio de cartão de visita com hot stamping (detalhe metalizado). TODAS as opções da oferta têm hot stamping: nunca diga que não existe. Umas levam hot stamping na frente com laminação fosca; outras levam também verniz localizado no verso. Pergunte a quantidade, procure com buscar_produto (cartão de visita hot stamping) e cote com montar_orcamento usando o item escolhido. O valor é sempre o que o orçamento devolver e o SKU nunca é citado ao cliente.',
       'Mapeado em 13/12/2026 (anúncio sem produto ligado). Todas as opções têm hot stamping.', true
  from (values
    ('120248170692250160', 'GBH | CTWA | Cartao Hotstamping BF', 'cartao_hotstamping_bf'),
    ('120248122024220160', 'GBH | CTWA | Cartao Hotstamping', 'cartao_hotstamping')
  ) as v(ad_id, ad_nome, criativo)
on conflict do nothing;

insert into public.anuncios_produtos (ad_id, ad_nome, sku, familia, skus_oferta, campanha, criativo, regras, observacao, ativo)
select '120248077705080160', 'GBH | CTWA | Cartao Retrovisor', null, 'cartao',
       array['CRT0001', 'CRT0002', 'CRT0003', 'CRT0004', 'CRT0005', 'CRT0006', 'CRT0007', 'CRT0008', 'CRT0009', 'CRT0010'],
       'permanente', 'cartao_retrovisor',
       'Anúncio de cartão de visita de retrovisor (peça comprida para pendurar no retrovisor do carro). Pergunte a quantidade, procure com buscar_produto (cartão de retrovisor) e cote com montar_orcamento usando o item escolhido. O valor é sempre o que o orçamento devolver e o SKU nunca é citado ao cliente.',
       'Mapeado em 13/12/2026 (anúncio sem produto ligado). Categoria CARTÃO DE RETROVISOR.', true
on conflict do nothing;

insert into public.anuncios_produtos (ad_id, ad_nome, kit_id, kit_ids, skus_oferta, ativo, campanha, abertura, regras, familia, criativo, observacao)
select '120248077708990160', 'GBH | CTWA | Cracha Cordao', a.kit_id, a.kit_ids, a.skus_oferta, true, a.campanha, a.abertura, a.regras, a.familia, null,
       'Mapeado em 13/12/2026 (anúncio sem produto ligado): mesma oferta do anúncio de crachá com cordão de dezembro.'
  from public.anuncios_produtos a
 where a.ad_id = '120248322371190160'
   and not exists (select 1 from public.anuncios_produtos x where x.ad_id = '120248077708990160');

-- =====================================================================================
-- 5) Título do anúncio no painel e no alerta de anúncio sem produto mapeado
-- =====================================================================================
-- Título vem da origem do contato/conversa (o mais recente que não seja o genérico "Anúncio no Status").
create or replace function private.anuncio_titulo(p_ad text)
 returns text language sql stable security definer set search_path to ''
as $f$
  select x.h from (
    select nullif(btrim(c.last_referral ->> 'headline'), '') h, c.last_message_at t
      from public.conversations c where c.last_referral ->> 'source_id' = p_ad
    union all
    select nullif(btrim(k.first_referral ->> 'headline'), ''), k.created_at
      from public.contacts k where k.first_referral ->> 'source_id' = p_ad
  ) x
  where x.h is not null and x.h not ilike 'an_ncio no status'
  order by x.t desc nulls last limit 1
$f$;
revoke all on function private.anuncio_titulo(text) from public, anon, authenticated;

drop function if exists public.anuncios_orfaos(integer);
create function public.anuncios_orfaos(p_dias integer default 14)
 returns table (ad_id text, conversas bigint, ultima timestamptz, titulo text, nome_meta text)
 language sql stable security definer set search_path to ''
as $f$
  select o.ad_id, o.conversas, o.ultima, private.anuncio_titulo(o.ad_id),
         (select e.ad_name from public.ad_entities e where e.ad_id = o.ad_id limit 1)
    from (
      select c.last_referral ->> 'source_id' as ad_id, count(*) as conversas, max(c.last_message_at) as ultima
        from public.conversations c
       where private.is_staff() and c.last_referral ->> 'source_id' is not null
         and c.last_message_at > now() - make_interval(days => greatest(coalesce(p_dias, 14), 1))
         and not exists (select 1 from public.anuncios_produtos a where a.ad_id = c.last_referral ->> 'source_id')
       group by 1
    ) o
   order by o.ultima desc
$f$;
revoke all on function public.anuncios_orfaos(integer) from public, anon;
grant execute on function public.anuncios_orfaos(integer) to authenticated, service_role;

create or replace function private.anuncio_orfao_vigiar()
 returns integer language plpgsql security definer set search_path to ''
as $f$
declare r record; n integer := 0; v_tit text;
begin
  for r in select c.last_referral ->> 'source_id' ad_id, count(*) conversas, (array_agg(c.id order by c.last_message_at desc))[1] conv
             from public.conversations c
            where c.last_referral ->> 'source_id' is not null and c.last_message_at > now() - interval '3 days'
              and not exists (select 1 from public.anuncios_produtos a where a.ad_id = c.last_referral ->> 'source_id')
            group by 1 loop
    v_tit := private.anuncio_titulo(r.ad_id);
    perform public.alerta_criar('anuncio_orfao', 'baixa', null, r.conv, null,
      'Anúncio sem produto ligado (' || coalesce('"' || v_tit || '" · ', '') || r.ad_id || '): a Laura não sabe o preço oficial. Ligue o anúncio ao kit ou SKU em Campanhas.',
      jsonb_build_object('ad_id', r.ad_id, 'conversas', r.conversas, 'titulo', v_tit), 'anuncio_orfao:' || r.ad_id);
    n := n + 1;
  end loop;
  return n;
end $f$;
revoke all on function private.anuncio_orfao_vigiar() from public, anon, authenticated;
