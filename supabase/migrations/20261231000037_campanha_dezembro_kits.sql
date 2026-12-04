-- Campanha de Dezembro 2026: 6 kits com preço promocional, 4 anúncios novos ligados em anuncios_produtos
-- e a oferta do anúncio entregue à Laura pelo contexto.
-- Aditiva e idempotente. O preço do kit continua passando por validar_margem (custo x 1,5 por item e no
-- conjunto, lucro bruto mínimo e piso duro): se a trava recusar, o orçamento fica com o preço da planilha.

-- 1) Colunas novas -------------------------------------------------------------------------------
alter table public.kits_comerciais add column if not exists preco_promocional numeric(12,2);
alter table public.kits_comerciais add column if not exists promo_inicio date;
alter table public.kits_comerciais add column if not exists promo_fim date;
alter table public.kits_comerciais add column if not exists campanha text;
alter table public.kits_comerciais add column if not exists descricao_cliente text;

alter table public.anuncios_produtos add column if not exists campanha text;
alter table public.anuncios_produtos add column if not exists criativo text;
alter table public.anuncios_produtos add column if not exists kit_ids uuid[] not null default '{}';
alter table public.anuncios_produtos add column if not exists skus_oferta text[] not null default '{}';
alter table public.anuncios_produtos add column if not exists abertura text;
alter table public.anuncios_produtos add column if not exists regras text;
create unique index if not exists anuncios_produtos_campanha_criativo_uk
  on public.anuncios_produtos (campanha, criativo) where campanha is not null and criativo is not null;

alter table public.orcamentos add column if not exists kit_promocional_id uuid references public.kits_comerciais(id);

-- 2) Os 6 kits oficiais ----------------------------------------------------------------------------
do $$
declare
  k jsonb; v_id uuid; it jsonb; i int;
  v_kits jsonb := $j$[
    {"slug":"dez26-kit-comeco-rapido","nome":"Kit Começo Rápido","preco":149.90,"prazo":2,
     "desc":"100 cartões de visita + 100 panfletos, frente colorida (4x0)",
     "chave":"kit começo rápido, kit divulgação, cartão + panfleto, começar, pouca quantidade",
     "itens":[["SP40100C",1],["PD801",1]]},
    {"slug":"dez26-kit-essencial-local","nome":"Kit Essencial Local","preco":249.90,"prazo":3,
     "desc":"500 cartões de visita + 1.000 panfletos + 250 adesivos, frente colorida (4x0)",
     "chave":"kit essencial local, kit divulgação, cartão + panfleto + adesivo, loja de bairro",
     "itens":[["SP40500C",1],["PA65G6C",1],["EAD240",1]]},
    {"slug":"dez26-kit-empreendedor-pro","nome":"Kit Empreendedor Pro","preco":339.90,"prazo":3,
     "desc":"1.000 cartões de visita + 1.000 panfletos + 500 adesivos, frente colorida (4x0)",
     "chave":"kit empreendedor pro, kit divulgação, milheiro de cartão, panfleto e adesivo",
     "itens":[["SP40500C1",1],["PA65G6C",1],["EAD480",1]]},
    {"slug":"dez26-kit-loja-delivery","nome":"Kit Loja & Delivery","preco":159.90,"prazo":3,
     "desc":"250 adesivos + 100 cartões de agradecimento",
     "chave":"kit loja e delivery, adesivo de embalagem, cartão de agradecimento, delivery, ifood",
     "itens":[["EAD240",1],["POSP025C",1]]},
    {"slug":"dez26-kit-loja-delivery-bopp","nome":"Kit Loja & Delivery BOPP","preco":179.90,"prazo":3,
     "desc":"250 adesivos BOPP (resistentes a geladeira e freezer) + 100 cartões de agradecimento",
     "chave":"kit loja e delivery bopp, adesivo para geladeira, freezer, gelado, pote, marmita",
     "itens":[["ADH02",1],["POSP025C",1]]},
    {"slug":"dez26-kit-5-crachas-cordoes","nome":"Kit 5 Crachás PVC + 5 Cordões Personalizados","preco":189.90,"prazo":4,
     "desc":"5 crachás de PVC + 5 cordões personalizados",
     "chave":"kit crachá e cordão, 5 crachás, cordão personalizado, equipe",
     "itens":[["CRA1445",1],["COR115C",1]]}
  ]$j$::jsonb;
begin
  for k in select * from jsonb_array_elements(v_kits) loop
    insert into public.kits_comerciais (slug, nome, grupo, palavras_chave, prazo_cliente_dias, preco_referencia,
                                        preco_promocional, promo_inicio, promo_fim, campanha, descricao_cliente, ativo)
    values (k ->> 'slug', k ->> 'nome', 'Campanha Dezembro 2026', k ->> 'chave', (k ->> 'prazo')::int, (k ->> 'preco')::numeric,
            (k ->> 'preco')::numeric, date '2026-12-01', date '2026-12-31', 'dez26', k ->> 'desc', true)
    on conflict (slug) do update set
      nome = excluded.nome, grupo = excluded.grupo, palavras_chave = excluded.palavras_chave,
      prazo_cliente_dias = excluded.prazo_cliente_dias, preco_referencia = excluded.preco_referencia,
      preco_promocional = excluded.preco_promocional, promo_inicio = excluded.promo_inicio, promo_fim = excluded.promo_fim,
      campanha = excluded.campanha, descricao_cliente = excluded.descricao_cliente, ativo = true
    returning id into v_id;
    delete from public.kits_comerciais_itens where kit_id = v_id;
    i := 0;
    for it in select * from jsonb_array_elements(k -> 'itens') loop
      i := i + 1;
      insert into public.kits_comerciais_itens (kit_id, ordem, sku, pacotes, unidades_por_pacote)
      select v_id, i, it ->> 0, (it ->> 1)::int, c.quantidade from public.catalogo c where c.sku = it ->> 0;
      if not found then raise warning 'Kit %: SKU % não existe no catálogo (item ignorado)', k ->> 'slug', it ->> 0; end if;
    end loop;
  end loop;
end $$;

-- Kits antigos com nome parecido saem do ar (decisão do dono, 04/12/2026). Nada é apagado.
update public.kits_comerciais set ativo = false
 where slug in ('kit-negocio-local-1-comeco-rapido', 'kit-negocio-local-2-essencial-local', 'kit-negocio-local-3-empreendedor',
                'kit-empreendedor-pro-1-000-cartoes-300g-4x0-2-500-panfletos-10x14-90g-4x0')
   and ativo;

-- 3) Os 4 anúncios novos (ad_id entra quando o anúncio existir no Meta) ----------------------------
-- Na abertura, {kit:<slug>} e {sku:<SKU>} viram o preço vigente do banco (o texto nunca guarda valor fixo).
-- ad_id é obrigatório e único: até o anúncio existir no Meta fica 'pendente:dez26:<criativo>' (nunca casa com um referral).
-- O alvo do anúncio agora pode ser também uma lista de kits ou de SKUs da oferta.
do $$ begin
  if exists (select 1 from pg_constraint where conrelid = 'public.anuncios_produtos'::regclass and conname = 'anuncios_produtos_check') then
    alter table public.anuncios_produtos drop constraint anuncios_produtos_check;
  end if;
  if not exists (select 1 from pg_constraint where conrelid = 'public.anuncios_produtos'::regclass and conname = 'anuncios_produtos_alvo_check') then
    alter table public.anuncios_produtos add constraint anuncios_produtos_alvo_check
      check (sku is not null or kit_id is not null or cardinality(kit_ids) > 0 or cardinality(skus_oferta) > 0);
  end if;
end $$;
insert into public.anuncios_produtos (ad_id, campanha, criativo, ad_nome, sku, familia, kit_ids, skus_oferta, abertura, regras, observacao, ativo)
select 'pendente:dez26:' || v.criativo, 'dez26', v.criativo, v.ad_nome, v.sku, v.familia,
       coalesce((select array_agg(kc.id order by kc.preco_promocional) from public.kits_comerciais kc where kc.slug = any (v.kits)), '{}'),
       v.skus, v.abertura, v.regras, 'Campanha de Dezembro 2026 (04/12/2026).', true
from (values
  ('kits_divulgacao', 'GBH | Kits de Divulgação Dez', null::text, null::text,
   array['dez26-kit-comeco-rapido', 'dez26-kit-essencial-local', 'dez26-kit-empreendedor-pro'], '{}'::text[],
   'Oi! Tudo bem? Aqui é a Laura da Sua Gráfica BH. Os kits de divulgação estão com arte grátis em dezembro: Começo Rápido por {kit:dez26-kit-comeco-rapido}, Essencial Local por {kit:dez26-kit-essencial-local} e Empreendedor Pro por {kit:dez26-kit-empreendedor-pro}. Qual combina mais com o seu negócio?',
   'Os três kits são impressos só na frente (4x0). Se o cliente pedir frente e verso (4x4), explique em uma frase que o preço promocional é do 4x0 e cote o frente e verso pelo catálogo (buscar_produto e montar_orcamento). Para cotar um kit, chame montar_orcamento com os itens do kit: o preço promocional sai de lá.'),
  ('cartoes_300g', 'GBH | Cartões 300g 4x4 Dez', 'SV1200', 'cartao',
   '{}'::text[], array['SV1200', 'CVL1000', 'CFHF500'],
   'Oi! Tudo bem? Aqui é a Laura da Sua Gráfica BH. Os cartões 300g frente e verso estão com arte grátis em dezembro: 1.000 por {sku:SV1200}, a outra opção de 1.000 por {sku:CVL1000} e 500 por {sku:CFHF500}. Qual fica melhor pra você?',
   'Três opções do anúncio, todas 300g frente e verso (4x4). A de 500 unidades tem prazo maior (veja o prazo que o orçamento devolver). Cote sempre com montar_orcamento usando o item escolhido.'),
  ('kit_loja_delivery', 'GBH | Kit Loja & Delivery Dez', null, null,
   array['dez26-kit-loja-delivery', 'dez26-kit-loja-delivery-bopp'], '{}'::text[],
   'Oi! Tudo bem? Aqui é a Laura da Sua Gráfica BH. O Kit Loja & Delivery (250 adesivos + 100 cartões de agradecimento) sai por {kit:dez26-kit-loja-delivery} com arte grátis em dezembro. Vai usar em embalagem que fica na geladeira ou freezer?',
   'Kit padrão em adesivo de papel. Se a embalagem for para geladeira, freezer ou produto gelado, ofereça uma vez a versão BOPP (resistente à umidade), que custa {kit:dez26-kit-loja-delivery-bopp}. Se recusar, não insista.'),
  ('kit_cracha_cordao', 'GBH | 5 Kits Crachá + Cordão Dez', null, 'cracha',
   array['dez26-kit-5-crachas-cordoes'], '{}'::text[],
   'Oi! Tudo bem? Aqui é a Laura da Sua Gráfica BH. Os 5 kits de crachá PVC + cordão personalizado saem por {kit:dez26-kit-5-crachas-cordoes} com arte grátis em dezembro. É pra quantas pessoas da sua equipe?',
   'O preço promocional vale para 5 crachás + 5 cordões. Se o cliente precisar de mais, cote a quantidade pedida pelo catálogo (buscar_produto e montar_orcamento); o prazo é o que o orçamento devolver (o do kit é de 4 dias úteis).')
) as v(criativo, ad_nome, sku, familia, kits, skus, abertura, regras)
on conflict (campanha, criativo) where campanha is not null and criativo is not null do update set
  ad_nome = excluded.ad_nome, sku = excluded.sku, familia = excluded.familia, kit_ids = excluded.kit_ids,
  skus_oferta = excluded.skus_oferta, abertura = excluded.abertura, regras = excluded.regras, ativo = true;

-- 4) Preço promocional do kit no orçamento ----------------------------------------------------------
create or replace function private.kit_promocional_linhas(p_orcamento uuid, p_kit uuid)
returns table (id uuid, q numeric, linha numeric, base numeric, ordem int)
language sql stable security definer set search_path to '' as $$
  -- linha = valor da planilha oficial (preco_venda x pacotes), sem abatimento de combo; base = custo x 1,5
  select distinct on (i.sku) oi.id, oi.quantidade::numeric, coalesce(c.preco_venda * oi.quantidade, oi.quantidade * oi.preco_unitario)::numeric,
         ceil(coalesce(c.custo, 0) * oi.quantidade * pr.multiplicador_piso * 100) / 100, i.ordem
    from public.kits_comerciais_itens i
    join public.orcamento_itens oi on oi.orcamento_id = p_orcamento and oi.sku = i.sku and oi.quantidade = i.pacotes
    left join public.catalogo c on c.sku = i.sku
    cross join public.parametros_comerciais pr
   where i.kit_id = p_kit and pr.id = 1
   order by i.sku, oi.criado_em, oi.id
$$;
revoke all on function private.kit_promocional_linhas(uuid, uuid) from public, anon, authenticated;

create or replace function private.kit_promocional_aplicar(p_orcamento uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  pr public.parametros_comerciais%rowtype;
  o public.orcamentos%rowtype;
  k record; l record;
  v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_atual numeric; v_base numeric; v_peso numeric; v_folga numeric; v_acum numeric; v_n int; v_i int; v_novo numeric;
  v_val jsonb; v_fin jsonb;
begin
  select * into pr from public.parametros_comerciais where id = 1;
  select * into o from public.orcamentos where id = p_orcamento;
  if not found or o.kit_promocional_id is not null then return null; end if;

  for k in
    select kc.* from public.kits_comerciais kc
     where kc.ativo and kc.preco_promocional is not null
       and v_hoje between coalesce(kc.promo_inicio, v_hoje) and coalesce(kc.promo_fim, v_hoje)
       and exists (select 1 from public.kits_comerciais_itens i where i.kit_id = kc.id)
       -- todos os itens do kit estão no orçamento, com a mesma quantidade de pacotes e sem acabamento extra
       and not exists (
         select 1 from public.kits_comerciais_itens i
          where i.kit_id = kc.id
            and not exists (select 1 from public.orcamento_itens oi
                             where oi.orcamento_id = p_orcamento and oi.sku = i.sku and oi.quantidade = i.pacotes
                               and nullif(btrim(coalesce(oi.acabamento, '')), '') is null))
     order by (select count(*) from public.kits_comerciais_itens i where i.kit_id = kc.id) desc, kc.preco_promocional desc
  loop
    select sum(x.linha), sum(x.base), sum(greatest(x.linha - x.base, 0)), count(*) into v_atual, v_base, v_peso, v_n
      from private.kit_promocional_linhas(p_orcamento, k.id) x;
    -- o preço do kit é o preço oficial da combinação na campanha (decisão do dono): vale se ficar abaixo da
    -- planilha e acima de custo x 1,5 em cada linha. Substitui o abatimento automático de combo (kits_agregados).
    if v_n = 0 or k.preco_promocional >= v_atual - 0.005 or k.preco_promocional < v_base then continue; end if;
    v_folga := k.preco_promocional - v_base;

    begin
      v_acum := 0; v_i := 0;
      for l in select * from private.kit_promocional_linhas(p_orcamento, k.id) x order by x.ordem loop
        v_i := v_i + 1;
        if v_i < v_n then
          v_novo := l.base + round(v_folga * case when v_peso > 0 then greatest(l.linha - l.base, 0) / v_peso else 1.0 / v_n end, 2);
        else
          v_novo := k.preco_promocional - v_acum;
        end if;
        v_acum := v_acum + v_novo;
        update public.orcamento_itens set preco_unitario = round(v_novo / l.q, 2) where id = l.id;
      end loop;
      -- o kit promocional substitui o abatimento do kit agregado (não somam)
      update public.orcamentos set kit_agregado_id = null, kit_abatimento = null, kit_promocional_id = k.id where id = p_orcamento;
      v_val := public.validar_margem(p_orcamento);
      if v_val ->> 'status' is distinct from 'ok' then
        raise exception 'kit_promocional_recusado: %', v_val ->> 'motivo';
      end if;
      v_fin := private.orcamento_financeiro(p_orcamento);
      update public.orcamentos
         set custo_total = (v_fin ->> 'custo')::numeric + (v_fin ->> 'extra')::numeric,
             lucro_liquido = (v_fin ->> 'lucro')::numeric,
             margem_liquida_pct = round((v_fin ->> 'lucro')::numeric / nullif((v_fin ->> 'receita')::numeric, 0) * 100, 1)
       where id = p_orcamento;
      perform private.orcamento_agrupar_exibicao(p_orcamento);
      return jsonb_build_object('aplicado', true, 'kit', k.nome, 'kit_id', k.id, 'preco_kit', k.preco_promocional,
                                'preco_sem_kit', round(v_atual, 2), 'prazo_kit_dias_uteis', k.prazo_cliente_dias,
                                'descricao', k.descricao_cliente);
    exception when others then
      raise warning 'kit_promocional_aplicar: % (%)', k.slug, sqlerrm;
      return jsonb_build_object('aplicado', false, 'kit', k.nome, 'motivo', 'trava_de_lucro');
    end;
  end loop;
  return null;
end $$;
revoke all on function private.kit_promocional_aplicar(uuid) from public, anon, authenticated;
grant execute on function private.kit_promocional_aplicar(uuid) to service_role;

-- 5) montar_orcamento ganha a camada do kit promocional (padrão _pre_*) -----------------------------
do $$ begin
  if to_regprocedure('private.montar_orcamento_pre_dez26(uuid,jsonb,jsonb)') is null then
    alter function public.montar_orcamento(uuid, jsonb, jsonb) rename to montar_orcamento_pre_dez26;
    alter function public.montar_orcamento_pre_dez26(uuid, jsonb, jsonb) set schema private;
    revoke all on function private.montar_orcamento_pre_dez26(uuid, jsonb, jsonb) from public, anon, authenticated;
    grant execute on function private.montar_orcamento_pre_dez26(uuid, jsonb, jsonb) to service_role;
  end if;
end $$;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb; v_id uuid; v_kit jsonb; v_itens jsonb;
begin
  r := private.montar_orcamento_pre_dez26(p_contact, p_itens, p_opcoes);
  if jsonb_typeof(r) <> 'object' or r ->> 'status' is distinct from 'ok' then return r; end if;
  begin
    v_id := (r ->> 'orcamento_id')::uuid;
    v_kit := private.kit_promocional_aplicar(v_id);
    if v_kit is null then return r; end if;
    if not coalesce((v_kit ->> 'aplicado')::boolean, false) then
      return r || jsonb_build_object('kit_promocional', v_kit || jsonb_build_object(
        'orientacao', 'O kit promocional não passou na trava de lucro neste orçamento. Use os valores desta resposta e não prometa o preço do kit.'));
    end if;
    select coalesce(jsonb_agg(jsonb_build_object(
             'descricao', i.descricao, 'especificacao', i.especificacao, 'quantidade', i.quantidade,
             'acabamento', i.acabamento, 'area_m2', i.area_m2, 'valor_unitario', i.preco_unitario,
             'valor_total', i.quantidade * i.preco_unitario) order by i.criado_em, i.id), '[]'::jsonb)
      into v_itens from public.orcamento_itens i where i.orcamento_id = v_id;
    r := (r - 'kit') || jsonb_build_object(
      'itens', v_itens,
      'subtotal', (select subtotal from public.orcamentos where id = v_id),
      'total', (select total from public.orcamentos where id = v_id),
      'kit_promocional', (v_kit - 'kit_id') || jsonb_build_object(
        'orientacao', 'Kit da campanha de dezembro: apresente como um kit, pelo nome, com o total desta resposta. Não cite o preço avulso nem fale em desconto.'));
    if jsonb_array_length(v_itens) > 1 then
      r := r || jsonb_build_object('resumo_composto', private.resumo_composto(v_id));
    end if;
    update public.orcamentos set resposta_montar = r - 'reutilizado' where id = v_id and resposta_montar is not null;
  exception when others then
    raise warning 'montar_orcamento dez26: %', sqlerrm;
  end;
  return r;
end $$;
revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;

-- 6) Oferta do anúncio no contexto da Laura ---------------------------------------------------------
create or replace function private.anuncio_texto_precos(p_texto text) returns text
language plpgsql stable security definer set search_path to '' as $$
declare v text := p_texto; m text[];
begin
  if v is null then return null; end if;
  for m in select regexp_matches(p_texto, '\{kit:([a-z0-9-]+)\}', 'g') loop
    v := replace(v, '{kit:' || m[1] || '}',
      coalesce((select private.brl(kc.preco_promocional) from public.kits_comerciais kc where kc.slug = m[1] and kc.ativo), 'consultar'));
  end loop;
  for m in select regexp_matches(p_texto, '\{sku:([A-Z0-9]+)\}', 'g') loop
    v := replace(v, '{sku:' || m[1] || '}',
      coalesce((select private.brl(c.preco_venda) from public.catalogo c where c.sku = m[1] and c.active and c.vendavel), 'consultar'));
  end loop;
  return v;
end $$;
revoke all on function private.anuncio_texto_precos(text) from public, anon, authenticated;

create or replace function private.oferta_anuncio(p_conversation uuid) returns jsonb
language plpgsql stable security definer set search_path to '' as $$
declare a public.anuncios_produtos%rowtype; v_ad text; v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
begin
  select coalesce(cv.last_referral, ct.first_referral) ->> 'source_id' into v_ad
    from public.conversations cv join public.contacts ct on ct.id = cv.contact_id where cv.id = p_conversation;
  if v_ad is null then return null; end if;
  select * into a from public.anuncios_produtos ap where ap.ad_id = v_ad and ap.ativo and ap.campanha is not null limit 1;
  if not found then return null; end if;
  return jsonb_build_object(
    'campanha', a.campanha,
    'abertura_sugerida', private.anuncio_texto_precos(a.abertura),
    'regras', private.anuncio_texto_precos(a.regras),
    'kits', coalesce((select jsonb_agg(jsonb_build_object(
              'nome', kc.nome, 'o_que_vem', kc.descricao_cliente, 'preco', kc.preco_promocional,
              'prazo_dias_uteis', kc.prazo_cliente_dias,
              'itens_para_montar_orcamento', (select jsonb_agg(jsonb_build_object('sku', i.sku, 'quantidade', i.pacotes) order by i.ordem)
                                                from public.kits_comerciais_itens i where i.kit_id = kc.id))
              order by kc.preco_promocional)
            from public.kits_comerciais kc
           where kc.id = any (a.kit_ids) and kc.ativo
             and v_hoje between coalesce(kc.promo_inicio, v_hoje) and coalesce(kc.promo_fim, v_hoje)), '[]'::jsonb),
    'opcoes', coalesce((select jsonb_agg(jsonb_build_object('sku', c.sku, 'quantidade', c.quantidade, 'cores', c.cores,
                                 'gramatura_g', c.gramatura_g, 'preco', c.preco_venda, 'prazo_dias_uteis', c.prazo_cliente_dias)
                                 order by c.preco_venda)
              from public.catalogo c where c.sku = any (a.skus_oferta) and c.active and c.vendavel), '[]'::jsonb),
    'orientacao', 'O cliente veio deste anúncio. Na primeira resposta use a abertura_sugerida com suas palavras (curta, sem textão). O SKU é só para chamar montar_orcamento: nunca cite SKU, custo nem fornecedor. O valor final é sempre o que montar_orcamento devolver.');
end $$;
revoke all on function private.oferta_anuncio(uuid) from public, anon, authenticated;
grant execute on function private.oferta_anuncio(uuid) to service_role;

do $$ begin
  if to_regprocedure('private.agente_contexto_pre_dez26(uuid)') is null then
    alter function public.agente_contexto(uuid) rename to agente_contexto_pre_dez26;
    alter function public.agente_contexto_pre_dez26(uuid) set schema private;
    revoke all on function private.agente_contexto_pre_dez26(uuid) from public, anon, authenticated;
    grant execute on function private.agente_contexto_pre_dez26(uuid) to service_role;
  end if;
end $$;

create or replace function public.agente_contexto(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb := private.agente_contexto_pre_dez26(p_conversation); v_of jsonb;
begin
  if jsonb_typeof(r) <> 'object' then return r; end if;
  begin
    v_of := private.oferta_anuncio(p_conversation);
  exception when others then
    raise warning 'agente_contexto dez26: %', sqlerrm;
  end;
  if v_of is null then return r; end if;
  return r || jsonb_build_object('oferta_anuncio', v_of);
end $$;
revoke all on function public.agente_contexto(uuid) from public, anon, authenticated;
grant execute on function public.agente_contexto(uuid) to service_role;
