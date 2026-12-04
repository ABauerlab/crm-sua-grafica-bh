-- Campanha de Dezembro 2026: preço promocional de kit no montar_orcamento (sempre com a trava de lucro)
-- e a oferta do anúncio no contexto da Laura. Catálogo fictício do seed; nada de dado real.
-- Rode depois das migrations: supabase/tests/rodar-local.sh supabase/tests/campanha_dezembro_kits.sql   (desfaz tudo no fim)
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare
  v_skus text[]; v_ct uuid; v_cv uuid; v_o jsonb; v_soma numeric; v_base numeric; v_promo numeric; v_kit uuid;
  v_orc uuid; v_ctx jsonb; v_of jsonb; n int := 0;
  pr public.parametros_comerciais%rowtype;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  perform set_config('request.jwt.claim.role', 'service_role', true);
  select * into pr from public.parametros_comerciais where id = 1;

  -- os 6 kits nascem com preço promocional, prazo e vigência de dezembro; os antigos saíram do ar
  perform pg_temp.chk((select count(*) from public.kits_comerciais where campanha = 'dez26' and ativo
                        and preco_promocional is not null and promo_inicio = date '2026-12-01' and promo_fim = date '2026-12-31') = 6,
    '6 kits da campanha de dezembro cadastrados com preço promocional e vigência');
  perform pg_temp.chk((select preco_promocional from public.kits_comerciais where slug = 'dez26-kit-5-crachas-cordoes') = 189.90
                      and (select prazo_cliente_dias from public.kits_comerciais where slug = 'dez26-kit-5-crachas-cordoes') = 4,
    'kit crachá + cordão: R$ 189,90 e 4 dias úteis');
  perform pg_temp.chk(not exists (select 1 from public.kits_comerciais where ativo and slug in
      ('kit-negocio-local-1-comeco-rapido', 'kit-negocio-local-2-essencial-local', 'kit-negocio-local-3-empreendedor',
       'kit-empreendedor-pro-1-000-cartoes-300g-4x0-2-500-panfletos-10x14-90g-4x0')),
    'kits antigos com nome parecido desativados');
  perform pg_temp.chk((select count(*) from public.anuncios_produtos where campanha = 'dez26' and ativo) = 4,
    '4 anúncios da campanha em anuncios_produtos');
  perform pg_temp.chk(not exists (select 1 from public.anuncios_produtos where campanha = 'dez26'
                                   and (private.anuncio_texto_precos(abertura) ~ '(SKU|custo|fornecedor)'
                                        or private.anuncio_texto_precos(abertura) ~ '[A-Z]{2,}[0-9]{2,}')),
    'aberturas sem SKU, custo nem fornecedor');

  -- kit de teste com 2 SKUs fictícios do seed
  select array_agg(sku) into v_skus from (select sku from public.catalogo where vendavel and active and custo > 0 and preco_venda > 0
                                            order by md5(sku) limit 2) x;
  insert into public.contacts (wa_id, name) values ('5531900000371', 'Cliente Kit') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento) values (v_ct, true, 'ia') returning id into v_cv;
  v_o := public.montar_orcamento(v_ct, (select jsonb_agg(jsonb_build_object('sku', s, 'quantidade', 1)) from unnest(v_skus) s),
                                 jsonb_build_object('conversation_id', v_cv, 'metodo', 'pix', 'arte', 'paga'));
  perform pg_temp.chk(v_o ->> 'status' = 'ok' and v_o -> 'kit_promocional' is null, 'sem kit cadastrado o orçamento sai pela planilha');
  select sum(quantidade * preco_unitario) into v_soma from public.orcamento_itens where orcamento_id = (v_o ->> 'orcamento_id')::uuid;
  select sum(ceil(c.custo * pr.multiplicador_piso * 100) / 100) into v_base from public.catalogo c where c.sku = any (v_skus);
  v_promo := round(greatest(v_base + 1, v_soma - 5), 2);

  insert into public.kits_comerciais (slug, nome, prazo_cliente_dias, preco_referencia, preco_promocional, promo_inicio, promo_fim, campanha, ativo)
  values ('teste-kit-dez', 'Kit Teste', 3, v_promo, v_promo, v_hoje - 1, v_hoje + 1, 'teste', true) returning id into v_kit;
  insert into public.kits_comerciais_itens (kit_id, ordem, sku, pacotes, unidades_por_pacote)
    select v_kit, row_number() over (), c.sku, 1, c.quantidade from public.catalogo c where c.sku = any (v_skus);

  -- outro contato para não reaproveitar o orçamento anterior
  insert into public.contacts (wa_id, name) values ('5531900000372', 'Cliente Kit 2') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento) values (v_ct, true, 'ia') returning id into v_cv;
  v_o := public.montar_orcamento(v_ct, (select jsonb_agg(jsonb_build_object('sku', s, 'quantidade', 1)) from unnest(v_skus) s),
                                 jsonb_build_object('conversation_id', v_cv, 'metodo', 'pix', 'arte', 'paga'));
  v_orc := (v_o ->> 'orcamento_id')::uuid;
  if v_promo < v_soma - 0.005 and v_promo >= v_base then
    n := 1;
    perform pg_temp.chk(coalesce((v_o -> 'kit_promocional' ->> 'aplicado')::boolean, false)
                        and (select sum(quantidade * preco_unitario) from public.orcamento_itens where orcamento_id = v_orc) = v_promo,
      format('kit vigente: itens somam exatamente o preço do kit (%s, planilha %s)', v_promo, v_soma));
    perform pg_temp.chk((select kit_promocional_id from public.orcamentos where id = v_orc) = v_kit, 'orçamento guarda o kit aplicado');
    perform pg_temp.chk(public.validar_margem(v_orc) ->> 'status' = 'ok', 'orçamento com kit passa em validar_margem');
    perform pg_temp.chk(not exists (select 1 from public.orcamento_itens i join public.catalogo c on c.sku = i.sku
                                     where i.orcamento_id = v_orc and i.quantidade * i.preco_unitario < c.custo * i.quantidade * pr.multiplicador_piso - 0.005),
      'nenhuma linha do kit abaixo de custo x 1,5');
    perform pg_temp.chk(not (v_o::text ~* 'desconto') or (v_o -> 'kit_promocional' ->> 'orientacao') ~* 'fale em desconto',
      'resposta não oferece desconto');
  end if;
  perform pg_temp.chk(n = 1, 'catálogo de teste permitiu montar um kit abaixo da planilha e acima do piso');

  -- kit vencido não vale
  update public.kits_comerciais set promo_fim = v_hoje - 1 where id = v_kit;
  insert into public.contacts (wa_id, name) values ('5531900000373', 'Cliente Kit 3') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento) values (v_ct, true, 'ia') returning id into v_cv;
  v_o := public.montar_orcamento(v_ct, (select jsonb_agg(jsonb_build_object('sku', s, 'quantidade', 1)) from unnest(v_skus) s),
                                 jsonb_build_object('conversation_id', v_cv, 'metodo', 'pix', 'arte', 'paga'));
  perform pg_temp.chk(v_o -> 'kit_promocional' is null
                      and (select sum(quantidade * preco_unitario) from public.orcamento_itens where orcamento_id = (v_o ->> 'orcamento_id')::uuid) = v_soma,
    'kit fora da vigência: volta o preço da planilha');

  -- preço abaixo de custo x 1,5 nunca é aplicado
  update public.kits_comerciais set promo_fim = v_hoje + 1, preco_promocional = round(v_base - 1, 2) where id = v_kit;
  insert into public.contacts (wa_id, name) values ('5531900000374', 'Cliente Kit 4') returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled, modo_atendimento) values (v_ct, true, 'ia') returning id into v_cv;
  v_o := public.montar_orcamento(v_ct, (select jsonb_agg(jsonb_build_object('sku', s, 'quantidade', 1)) from unnest(v_skus) s),
                                 jsonb_build_object('conversation_id', v_cv, 'metodo', 'pix', 'arte', 'paga'));
  perform pg_temp.chk(v_o -> 'kit_promocional' is null
                      and (select sum(quantidade * preco_unitario) from public.orcamento_itens where orcamento_id = (v_o ->> 'orcamento_id')::uuid) = v_soma,
    'kit abaixo do piso: trava mantém o preço da planilha');

  -- oferta do anúncio no contexto da Laura
  update public.kits_comerciais set preco_promocional = v_promo where id = v_kit;
  update public.anuncios_produtos set ad_id = 'TESTE_AD_DEZ26', kit_ids = array[v_kit],
         abertura = 'Oi! O kit sai por {kit:teste-kit-dez}.', regras = 'Regra do anúncio.' where campanha = 'dez26' and criativo = 'kit_loja_delivery';
  update public.conversations set last_referral = jsonb_build_object('source_id', 'TESTE_AD_DEZ26', 'headline', 'Kit') where id = v_cv;
  v_ctx := public.agente_contexto(v_cv);
  v_of := v_ctx -> 'oferta_anuncio';
  perform pg_temp.chk(v_of is not null and (v_of ->> 'abertura_sugerida') like '%R$%' and (v_of ->> 'abertura_sugerida') not like '%{kit:%',
    'agente_contexto entrega a oferta do anúncio com o preço vindo do banco');
  perform pg_temp.chk(jsonb_array_length(v_of -> 'kits') = 1 and (v_of -> 'kits' -> 0 ->> 'preco')::numeric = v_promo,
    'oferta lista o kit com o preço promocional');
  perform pg_temp.chk(v_ctx ? 'contato' and v_ctx ? 'abertura', 'contexto anterior preservado');
end $$;

do $$
declare v_f text; v_n int; v_t int;
begin
  select count(*), string_agg(case when not ok then n || ': ' || nome end, E'\n') into v_t, v_f from _t;
  select count(*) into v_n from _t where not ok;
  if v_n > 0 then raise exception E'TESTES FALHARAM (% de %):\n%', v_n, v_t, v_f; end if;
  raise exception 'OK: % testes passaram', v_t;
end $$;
rollback;
