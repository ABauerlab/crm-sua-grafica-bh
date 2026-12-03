-- Lote Extra 1 (03/12/2026): catálogo enriquecido + cultura "proibido perder venda" + Laura consultiva.
-- Aditiva e idempotente. Os dados vêm da área privada de carga (private.lx1_stage), preenchida fora do repositório
-- a partir dos CSVs do dono (preços, tags de uso, sinônimos e kits). Custo, piso e fornecedor não entram aqui.
--
-- O que muda:
--  1) catalogo_uso: formato popular (A3/A4/A5/A6...) e tags de uso por SKU (pode_molhar, pode_escrever, producao_expressa_2d...).
--  2) termos_categoria: termo popular -> categoria do catálogo (a busca refaz filtrando a categoria quando a 1ª opção vem de outra).
--  3) sinonimos_canonicos: papelão/totem de chão -> polionda, "só frente" -> 4x0, "meia folha" -> a5 etc.
--  4) pivos_tecnicos: alternativas técnicas (credencial em PS, folder A4 pequena tiragem, tag de mala em PVC, postal, totem de polionda).
--  5) kits_comerciais / kits_comerciais_itens: combos prontos por SKU (as 7 regras de kits_agregados ficam intactas).
--  6) buscar_produto ganha a camada "lx1": restrição de uso, prazo expresso, formato popular, quantidade abaixo do mínimo
--     ("Fazemos sim"), tiragem vizinha, preço unitário, pivôs, kits, nunca dizer "não fazemos" e aviso de conversa com 2+ produtos.
--  7) traduzir_especificacao: polionda, PS, ACM e MDF deixam de ser descritos como "papel".
--  8) oferecer_condicao_especial: sem margem, orienta alternativa mais econômica e alerta o dono em ticket grande.
--  9) cliente_chamou_joao: alerta alto e pausa da IA só quando o cliente chama o João Victor pelo nome.
-- 10) Aviso do cordão (Lote 3) com a linguagem comercial nova, mantendo o cálculo pelo lote real.

-- 1) Uso por SKU -------------------------------------------------------------------------------------------------
create table if not exists public.catalogo_uso (
  sku text primary key,
  formato_popular text,
  tags text[] not null default '{}',
  cores_traduzido text,
  atualizado_em timestamptz not null default now()
);
alter table public.catalogo_uso enable row level security;
revoke all on public.catalogo_uso from anon, authenticated;
create index if not exists catalogo_uso_tags_gin on public.catalogo_uso using gin (tags);

do $m$
begin
  if to_regclass('private.lx1_stage') is not null then
    insert into public.catalogo_uso as u (sku, formato_popular, tags, cores_traduzido, atualizado_em)
    select c.sku, nullif(split_part(s.linha, '|', 2), ''),
           array(select t from unnest(string_to_array(split_part(s.linha, '|', 3), ' ')) t where t <> ''),
           nullif(split_part(s.linha, '|', 4), ''), now()
      from private.lx1_stage s
      join public.catalogo c on c.sku = split_part(s.linha, '|', 1)
     where s.tipo = 'tags'
    on conflict (sku) do update set formato_popular = excluded.formato_popular, tags = excluded.tags,
      cores_traduzido = excluded.cores_traduzido, atualizado_em = now();
  end if;
end $m$;

-- 2) Termo popular -> categoria -------------------------------------------------------------------------------------
create table if not exists public.termos_categoria (
  termo text primary key,
  categoria text not null,
  nota text
);
alter table public.termos_categoria enable row level security;
revoke all on public.termos_categoria from anon, authenticated;

do $m$
begin
  if to_regclass('private.lx1_stage') is not null then
    insert into public.termos_categoria (termo, categoria, nota)
    select distinct on (t.termo) t.termo, t.categoria, t.nota
      from (select private.norm_busca(x) termo, s.linha::jsonb ->> 'canonico' categoria, s.linha::jsonb ->> 'nota' nota
              from private.lx1_stage s cross join lateral unnest(string_to_array(s.linha::jsonb ->> 'padrao', '|')) x
             where s.tipo = 'sin' and (s.linha::jsonb ->> 'canonico') !~ '^(formato:|tags:|prazo)') t
     where length(t.termo) >= 3
       and exists (select 1 from public.catalogo c where c.categoria = t.categoria and c.active)
     order by t.termo
    on conflict (termo) do nothing;
  end if;
end $m$;

-- 3) Sinônimos de texto (mesmo formato das 8 regras que já existem) --------------------------------------------------
insert into public.sinonimos_canonicos (ordem, padrao, canonico, exige, nota)
select v.ordem, v.padrao, v.canonico, null, v.nota
  from (values
    (70, '\m(totem|totens|display|displays)\s+(de\s+)?(papelao|chao)\M', 'totens polionda', 'Lote Extra 1: totem de chão / estilo papelão = totem de polionda'),
    (71, '\mpapelao\M', 'polionda', 'Lote Extra 1: papelão (leigo) = polionda'),
    (72, '\m(so|apenas)\s+(na\s+)?frente\M', '4x0', 'Lote Extra 1: só frente = 4x0'),
    (73, '\muma\s+face\M', '4x0', 'Lote Extra 1: uma face = 4x0'),
    (74, '\mdupla\s+face\M', 'frente e verso', 'Lote Extra 1: dupla face = frente e verso'),
    (75, '\m(meia\s+folha|tamanho\s+a5)\M', 'a5', 'Lote Extra 1: meia folha = A5'),
    (76, '\m(folha\s+a4|tamanho\s+a4)\M', 'a4', 'Lote Extra 1: folha A4 = A4'),
    (77, '\mtamanho\s+a6\M', 'a6', 'Lote Extra 1: tamanho A6'),
    (78, '\m(folha\s+grande|tamanho\s+a3)\M', 'a3', 'Lote Extra 1: folha grande = A3 (tabloide é categoria própria)')
  ) v(ordem, padrao, canonico, nota)
 where not exists (select 1 from public.sinonimos_canonicos s where s.padrao = v.padrao);

-- 4) Pivôs técnicos --------------------------------------------------------------------------------------------------
create table if not exists public.pivos_tecnicos (
  id text primary key,
  padrao text not null,
  qtd_max integer,
  termo_busca text not null,
  filtros jsonb not null default '{}'::jsonb,
  rotulo text not null,
  orientacao text not null,
  ativo boolean not null default true
);
alter table public.pivos_tecnicos enable row level security;
revoke all on public.pivos_tecnicos from anon, authenticated;

insert into public.pivos_tecnicos (id, padrao, qtd_max, termo_busca, filtros, rotulo, orientacao) values
  ('credencial_micro', '\m(credencia(l|is)|cracha(s)? (de |para )?evento)\M', 19, 'placa psai 10x15', '{}',
   'Credencial em PS rígido 10x15',
   'Pouca credencial (ou artes diferentes): ofereça a Credencial em PS rígido 10x15 na quantidade exata, com cordão se quiser. Furo especial: confira em consultar_opcoes_fornecedor.'),
  ('folder_pequena_tiragem', '\m(folder(s)?|folheto(s)? dobrado(s)?|folha a4 (com )?dobra|folha a4 dobrada|mala direta)\M', 999, 'cardapio', '{"tamanho": "210 x 300"}',
   'Folder A4 em pequena tiragem',
   'Folder abaixo de 1.000 unidades: ofereça o Folder A4 em pequena tiragem (linha de cardápio A4, a partir de 1 unidade). Nunca diga que folder só a partir de 1.000.'),
  ('tag_mala', '\m(identificador(es)?|tag(s)?|etiqueta(s)?|identificacao) (de )?(mala|malas|bagagem)\M', null, 'cracha pvc', '{}',
   'Cartão de Identificação de Mala em PVC Rígido',
   'Identificador de mala: ofereça o Cartão de Identificação de Mala em PVC Rígido (0,75 mm, com furo, resiste à água). Não chame de crachá. Upsell leve: capa de mala.'),
  ('cartao_agradecimento', '\mcart(ao|oes|aozinho|oezinhos)\s+(de\s+)?(agradecimento|boas festas|natal|obrigad[oa])\M', null, 'postal', '{}',
   'Postal (cartão de agradecimento ou boas festas)',
   'Cartão de agradecimento ou boas festas: ofereça Postal (9x10 ou 10x15) ou Mini Cartão.'),
  ('totem_papelao', '\m(papelao|polionda|totem de chao|display de chao|totem chao|totens polionda)\M', null, 'totens polionda', '{}',
   'Totem de chão em polionda (o "papelão" plástico, leve e firme)',
   'Totem de chão estilo papelão = totem de polionda. Nunca diga que não fazemos: ofereça o tamanho mais próximo do pedido.')
on conflict (id) do nothing;

-- 5) Kits comerciais -------------------------------------------------------------------------------------------------
create table if not exists public.kits_comerciais (
  id uuid primary key default gen_random_uuid(),
  slug text not null unique,
  nome text not null,
  grupo text,
  palavras_chave text,
  prazo_cliente_dias integer,
  preco_referencia numeric(12,2),
  kit_agregado_id uuid references public.kits_agregados(id),
  ativo boolean not null default true,
  criado_em timestamptz not null default now()
);
create table if not exists public.kits_comerciais_itens (
  id uuid primary key default gen_random_uuid(),
  kit_id uuid not null references public.kits_comerciais(id) on delete cascade,
  ordem integer not null,
  sku text not null,
  pacotes integer not null check (pacotes > 0),
  unidades_por_pacote integer not null check (unidades_por_pacote > 0),
  unique (kit_id, ordem)
);
alter table public.kits_comerciais enable row level security;
alter table public.kits_comerciais_itens enable row level security;
revoke all on public.kits_comerciais, public.kits_comerciais_itens from anon, authenticated;
do $p$ begin
  if not exists (select 1 from pg_policies where tablename = 'kits_comerciais' and policyname = 'kits_comerciais_staff_le') then
    create policy kits_comerciais_staff_le on public.kits_comerciais for select to authenticated using (private.is_staff());
  end if;
  if not exists (select 1 from pg_policies where tablename = 'kits_comerciais_itens' and policyname = 'kits_comerciais_itens_staff_le') then
    create policy kits_comerciais_itens_staff_le on public.kits_comerciais_itens for select to authenticated using (private.is_staff());
  end if;
end $p$;
grant select on public.kits_comerciais, public.kits_comerciais_itens to authenticated;

do $m$
declare k jsonb; v_id uuid; v_skus text[]; v_qtds text[]; i int; v_slug text; v_ag uuid;
begin
  if to_regclass('private.lx1_stage') is null then return; end if;
  for k in select s.linha::jsonb from private.lx1_stage s where s.tipo = 'kits' loop
    v_slug := private.slugify(k ->> 'nome_kit');
    if exists (select 1 from public.kits_comerciais where slug = v_slug) then continue; end if;
    select id into v_ag from public.kits_agregados where slug = case
      when k ->> 'grupo' ~* 'Combo Completo' then 'cracha-cordao-porta'
      when k ->> 'grupo' ~* 'Roller Clip' then 'cracha-porta'
      when k ->> 'grupo' ~* 'Crach. \+ Cord' then 'cracha-cordao'
      when k ->> 'grupo' ~* 'Credenciamento' then 'credencial-cordao'
      when k ->> 'nome_kit' ~* 'Papelaria Corporativa' then 'papelaria-corporativa'
      when k ->> 'grupo' ~* 'Brindes' then 'boas-vindas-corporativo'
      when k ->> 'grupo' ~* 'Divulga' and k ->> 'skus_componentes' !~ '\+.*\+' then 'cartao-panfleto'
    end;
    insert into public.kits_comerciais (slug, nome, grupo, palavras_chave, prazo_cliente_dias, preco_referencia, kit_agregado_id)
    values (v_slug, k ->> 'nome_kit', k ->> 'grupo', k ->> 'palavras_chave_uso', nullif(k ->> 'prazo_cliente_dias', '')::int,
            nullif(k ->> 'preco_venda_sugerido', '')::numeric, v_ag)
    returning id into v_id;
    v_skus := array(select upper(btrim(x)) from unnest(string_to_array(k ->> 'skus_componentes', '+')) x);
    v_qtds := array(select btrim(x) from unnest(string_to_array(k ->> 'quantidades_componentes', '|')) x);
    for i in 1 .. cardinality(v_skus) loop
      insert into public.kits_comerciais_itens (kit_id, ordem, sku, pacotes, unidades_por_pacote)
      values (v_id, i, private.sku_planilha(v_skus[i]),
              coalesce((regexp_match(v_qtds[i], '^([0-9]+)x'))[1]::int, 1),
              coalesce((regexp_match(v_qtds[i], '\(([0-9]+) un'))[1]::int, 1));
    end loop;
  end loop;
end $m$;

-- Situação de cada kit com custo e preço ATUAIS do banco (só staff). Preço do kit = maior entre a referência,
-- custo x 1,5 e custo + lucro bruto mínimo; o valor final do pedido continua vindo do montar_orcamento.
create or replace function private.kit_comercial_avaliar(p_kit uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare k record; v_custo numeric := 0; v_inval text[] := '{}'; it record; pr public.parametros_comerciais%rowtype; v_preco numeric;
begin
  select * into pr from public.parametros_comerciais where id = 1;
  select * into k from public.kits_comerciais where id = p_kit;
  if not found then return null; end if;
  for it in select i.sku, i.pacotes, c.custo, c.active, c.vendavel, c.preco_venda
              from public.kits_comerciais_itens i left join public.catalogo c on c.sku = i.sku where i.kit_id = p_kit order by i.ordem loop
    if it.custo is null or not coalesce(it.active, false) or not coalesce(it.vendavel, false) or it.preco_venda is null then
      v_inval := array_append(v_inval, it.sku);
    else
      v_custo := v_custo + it.custo * it.pacotes;
    end if;
  end loop;
  v_preco := private.teto_90(greatest(coalesce(k.preco_referencia, 0), ceil(v_custo * pr.multiplicador_piso * 100) / 100, v_custo + pr.lucro_bruto_minimo));
  return jsonb_build_object('skus_invalidos', to_jsonb(v_inval), 'preco_kit', v_preco,
    'lucro_bruto', round(v_preco - v_custo, 2), 'ok', cardinality(v_inval) = 0 and v_preco - v_custo >= pr.lucro_bruto_minimo - 0.005);
end $$;
revoke all on function private.kit_comercial_avaliar(uuid) from public, anon, authenticated;

create or replace view public.kits_comerciais_status with (security_invoker = true) as
select k.id, k.slug, k.nome, k.grupo, k.ativo, ka.slug as regra_kit_agregado,
       (a ->> 'ok')::boolean as ok, (a ->> 'preco_kit')::numeric as preco_kit, (a ->> 'lucro_bruto')::numeric as lucro_bruto,
       a -> 'skus_invalidos' as skus_invalidos
  from public.kits_comerciais k
  left join public.kits_agregados ka on ka.id = k.kit_agregado_id
  cross join lateral (select case when private.is_admin() or private.dono_ou_servidor() then private.kit_comercial_avaliar(k.id) end a) z;
revoke all on public.kits_comerciais_status from anon;

-- Kit que não passa na validação (SKU inválido ou lucro abaixo do mínimo) fica inativo.
update public.kits_comerciais k set ativo = false
 where k.ativo and not coalesce((private.kit_comercial_avaliar(k.id) ->> 'ok')::boolean, false);

-- 6) Produtos citados na conversa (aviso de 2+ produtos) ------------------------------------------------------------
create table if not exists public.conversa_produtos (
  id bigserial primary key,
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  categoria text not null,
  termo text,
  criado_em timestamptz not null default now()
);
create index if not exists conversa_produtos_conv_idx on public.conversa_produtos (conversation_id, criado_em desc);
alter table public.conversa_produtos enable row level security;
revoke all on public.conversa_produtos from anon, authenticated;

-- 7) Especificação em palavras: material rígido não é "papel" -------------------------------------------------------
create or replace function private.traduzir_especificacao(p_cores text, p_gramatura integer, p_tamanho text, p_material text)
returns text language plpgsql immutable set search_path = '' as $$
declare v_base text := private.traduzir_especificacao(p_cores, null, p_tamanho); v_m text := upper(coalesce(p_material, '')); v_gram text; v_mat text;
begin
  /* lx1_material_rigido */
  if v_m ~ 'POLIONDA|PSAI|POLIESTIRENO|(^|[^A-Z])PS([^A-Z]|$)|(^|[^A-Z])ACM([^A-Z]|$)|(^|[^A-Z])MDF([^A-Z]|$)' then
    v_mat := case
      when v_m ~ 'POLIONDA' then 'chapa de polionda (plástico ondulado leve e firme, tipo papelão plástico)'
      when v_m ~ 'PSAI|POLIESTIRENO|(^|[^A-Z])PS([^A-Z]|$)' then 'placa de PS rígido'
      when v_m ~ '(^|[^A-Z])ACM([^A-Z]|$)' then 'placa de ACM (alumínio composto)'
      else 'MDF' end;
    return concat_ws(', ', v_mat, nullif(v_base, ''));
  end if;
  if v_m ~ 'BOPP|PVC|VINIL|PET|PLASTIC|ACETATO|POLIETILENO|ADESIV|ETIQUETA|LONA|BANNER|TECIDO|ACRILIC' then
    v_mat := case
      when v_m ~ 'PVC' then 'material em PVC (plástico resistente à água)'
      when v_m ~ 'BOPP' and v_m ~ 'TRANSPARENTE' then 'adesivo BOPP transparente (plástico resistente à água)'
      when v_m ~ 'BOPP' then 'adesivo BOPP (plástico resistente à água)'
      when v_m ~ 'VINIL' then 'adesivo de vinil (resistente à água)'
      when v_m ~ 'LONA' then 'lona'
      when v_m ~ 'ACRILIC' then 'acrílico'
      when v_m ~ 'ADESIV' then 'adesivo em papel'
      else null end;
    return concat_ws(', ', v_mat, nullif(v_base, ''));
  end if;
  if p_gramatura is not null and p_gramatura > 0 then
    v_gram := case when p_gramatura < 120 then 'papel fino' when p_gramatura < 200 then 'papel médio' when p_gramatura < 250 then 'papel firme' else 'papel grosso e firme' end || ' (' || p_gramatura || 'g)';
  end if;
  return concat_ws(', ', nullif(v_base, ''), v_gram);
end;
$$;

-- 8) buscar_produto: camada lx1 ------------------------------------------------------------------------------------
do $m$
begin
  if to_regprocedure('private.buscar_produto_pre_lx1(text, integer, jsonb)') is null then
    alter function public.buscar_produto(text, integer, jsonb) rename to buscar_produto_pre_lx1;
    alter function public.buscar_produto_pre_lx1(text, integer, jsonb) set schema private;
  end if;
end $m$;
revoke all on function private.buscar_produto_pre_lx1(text, integer, jsonb) from public, anon, authenticated;

create or replace function private.lx1_opcao_categoria(o jsonb) returns text
language sql stable set search_path = '' as $$ select c.categoria from public.catalogo c where c.sku = o ->> 'sku' $$;

create or replace function public.buscar_produto(p_termo text, p_quantidade integer default null, p_filtros jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  v_f jsonb := case when jsonb_typeof(p_filtros) = 'object' then p_filtros else '{}'::jsonb end;
  v_qtd integer := nullif(p_quantidade, 0);
  v_norm text := private.norm_busca(p_termo);
  v_termo text := p_termo;
  r jsonb; r2 jsonb; v_ops jsonb; v_cat text; v_tc text; v_tag text; v_mats text[]; v_mat text; v_exp boolean := false;
  v_tams text[]; v_tam text; v_a text; v_tentativas int := 0; o jsonb; v_lote jsonb; v_min jsonb; v_un numeric;
  v_viz record; v_pv jsonb; pv record; v_pivos jsonb := '[]'::jsonb; v_kits jsonb; v_conv uuid; v_cats text[];
  v_rem int := 0; v_orient text[] := '{}';
begin
  if not private.atendente_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_termo is not null and exists (select 1 from public.catalogo c where c.sku = upper(btrim(p_termo))) then
    return private.buscar_produto_pre_lx1(p_termo, p_quantidade, v_f);
  end if;

  /* lx1_restricao_uso: tira as palavras de uso do termo e filtra pelo material */
  if v_norm ~ '(pode molhar|molha|a prova d ?agua|prova de agua|freezer|geladeira|congelad|umid|impermeavel|chuva)' then
    v_tag := 'pode_molhar'; v_mats := array['bopp', 'vinil', 'pvc', 'lona'];
  elsif v_norm ~ '(escrever|escreve|anotar|anotacao|(pra|para|pode|da pra) carimbar)' then
    v_tag := 'pode_escrever'; v_mats := array['apergaminhado', 'offset', 'supremo', 'sulfite'];
  end if;
  v_exp := v_norm ~ '(urgente|pra ontem|para ontem|essa semana|esta semana|rapido|expresso|pra amanha|para amanha|hoje)';
  if v_tag is not null or v_exp then
    v_termo := btrim(regexp_replace(v_norm,
      '(que )?(pode molhar|molha|a prova d ?agua|prova de agua|freezer|geladeira|congelados?|umido|umidade|impermeavel|chuva|pode escrever|escrever( de caneta| com caneta)?|escreve( de caneta| com caneta)?|da pra carimbar|pode carimbar|carimbar|anotar|anotacao|espaco para anotar|urgente|pra ontem|para ontem|essa semana|esta semana|rapido|expresso|pra amanha|para amanha|hoje|pra|para|que|vai|ir)( |$)', ' ', 'g'));
    if length(v_termo) < 3 then v_termo := p_termo; end if;
  end if;

  r := private.buscar_produto_pre_lx1(v_termo, p_quantidade, v_f);
  if jsonb_typeof(r) <> 'object' or coalesce((r ->> 'busca_por_sku')::boolean, false) then return r; end if;

  /* lx1_termo_categoria: termo popular conhecido e 1ª opção de outra categoria -> refaz filtrando a categoria */
  select t.categoria into v_tc from public.termos_categoria t
   where (' ' || v_norm || ' ') like ('% ' || t.termo || ' %') order by length(t.termo) desc limit 1;
  if v_tc is not null and nullif(v_f ->> 'categoria', '') is null
     and coalesce(private.lx1_opcao_categoria(r -> 'opcoes' -> 0), '') <> v_tc then
    r2 := private.buscar_produto_pre_lx1(v_termo, p_quantidade, v_f || jsonb_build_object('categoria', v_tc)); v_tentativas := v_tentativas + 1;
    if jsonb_array_length(coalesce(r2 -> 'opcoes', '[]'::jsonb)) = 0 then
      r2 := private.buscar_produto_pre_lx1(private.norm_busca(v_tc), p_quantidade, v_f); v_tentativas := v_tentativas + 1;
    end if;
    if private.lx1_opcao_categoria(r2 -> 'opcoes' -> 0) = v_tc then r := r2 || jsonb_build_object('categoria_do_termo', v_tc); end if;
  end if;

  /* lx1_formato_popular: A3/A4/A5/A6 sem resultado tenta as medidas reais */
  v_a := (regexp_match(v_norm, '(^| )(a[3-6])( |$)'))[2];
  if v_a is not null and jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) = 0 and nullif(v_f ->> 'tamanho', '') is null then
    v_tams := case v_a when 'a3' then array['300 x 420', '280 x 400', '300 x 400', '330 x 480']
                       when 'a4' then array['200 x 280', '210 x 300', '210 x 297', '280 x 200']
                       when 'a5' then array['140 x 200', '150 x 200', '150 x 210', '148 x 210']
                       else array['100 x 140', '100 x 150', '105 x 150'] end;
    foreach v_tam in array v_tams loop
      exit when v_tentativas >= 4;
      r2 := private.buscar_produto_pre_lx1(regexp_replace(v_termo, '(^| )a[3-6]( |$)', ' ', 'g'), p_quantidade, v_f || jsonb_build_object('tamanho', v_tam));
      v_tentativas := v_tentativas + 1;
      if jsonb_array_length(coalesce(r2 -> 'opcoes', '[]'::jsonb)) > 0 then r := r2 || jsonb_build_object('formato_popular', upper(v_a), 'medida_real', v_tam); exit; end if;
    end loop;
  end if;

  /* lx1_restricao_uso: mantém só opções que atendem; se nenhuma, busca pelo material */
  if v_tag is not null then
    select count(*) into v_rem from jsonb_array_elements(coalesce(r -> 'opcoes', '[]'::jsonb)) x(o)
     where not private.lx1_atende_uso(x.o ->> 'sku', v_tag, v_mats);
    if v_rem > 0 then
      select coalesce(jsonb_agg(x.o order by x.i), '[]'::jsonb) into v_ops from jsonb_array_elements(r -> 'opcoes') with ordinality x(o, i)
       where private.lx1_atende_uso(x.o ->> 'sku', v_tag, v_mats);
      if jsonb_array_length(v_ops) = 0 then
        foreach v_mat in array v_mats loop
          exit when v_tentativas >= 5;
          r2 := private.buscar_produto_pre_lx1(v_termo || ' ' || v_mat, p_quantidade, v_f); v_tentativas := v_tentativas + 1;
          select coalesce(jsonb_agg(x.o order by x.i), '[]'::jsonb) into v_ops from jsonb_array_elements(coalesce(r2 -> 'opcoes', '[]'::jsonb)) with ordinality x(o, i)
           where private.lx1_atende_uso(x.o ->> 'sku', v_tag, v_mats);
          if jsonb_array_length(v_ops) > 0 then r := r2; exit; end if;
        end loop;
      end if;
      r := jsonb_set(r, '{opcoes}', v_ops);
    end if;
    r := r || jsonb_build_object('restricao_uso', jsonb_build_object('pedido', v_tag, 'atendida', jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) > 0,
      'opcoes_removidas', v_rem));
    v_orient := array_append(v_orient, case when v_tag = 'pode_molhar'
      then 'Vai molhar/gelar: ofereça só as opções abaixo (BOPP, vinil, PVC ou lona). Nunca papel comum.'
      else 'Precisa escrever/carimbar: ofereça só as opções abaixo (apergaminhado, offset ou supremo). Nunca couchê com verniz ou laminação.' end);
  end if;

  /* lx1_expresso: produção de até 2 dias primeiro */
  if v_exp and jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) > 1 then
    select jsonb_agg(x.o order by (coalesce((x.o ->> 'prazo_dias_uteis')::int, 99) <= 2) desc, x.i) into v_ops
      from jsonb_array_elements(r -> 'opcoes') with ordinality x(o, i);
    r := jsonb_set(r, '{opcoes}', v_ops) || jsonb_build_object('expresso', jsonb_build_object('pedido', true,
      'opcoes_ate_2_dias', (select count(*) from jsonb_array_elements(v_ops) e where coalesce((e ->> 'prazo_dias_uteis')::int, 99) <= 2)));
    v_orient := array_append(v_orient, 'Cliente tem pressa: ofereça primeiro as opções de produção em até 2 dias úteis; o prazo exato vem de montar_orcamento.');
  end if;

  v_ops := coalesce(r -> 'opcoes', '[]'::jsonb);

  /* lx1_preco_unitario: acima de 5 unidades */
  if jsonb_array_length(v_ops) > 0 then
    select jsonb_agg(case when coalesce((x.o ->> 'quantidade')::int, 1) > 5 and (x.o ->> 'preco') is not null
                          then x.o || jsonb_build_object('preco_unitario', round((x.o ->> 'preco')::numeric / (x.o ->> 'quantidade')::numeric, 2)) else x.o end order by x.i)
      into v_ops from jsonb_array_elements(v_ops) with ordinality x(o, i);
    r := jsonb_set(r, '{opcoes}', v_ops);
  end if;

  /* lx1_pivos: alternativas técnicas (no máximo 2 opções cada) */
  for pv in select * from public.pivos_tecnicos p where p.ativo and v_norm ~ p.padrao and (p.qtd_max is null or v_qtd is null or v_qtd <= p.qtd_max) loop
    exit when v_tentativas >= 6;
    r2 := private.buscar_produto_pre_lx1(pv.termo_busca, p_quantidade, pv.filtros); v_tentativas := v_tentativas + 1;
    if jsonb_array_length(coalesce(r2 -> 'opcoes', '[]'::jsonb)) > 0 then
      v_pivos := v_pivos || jsonb_build_array(jsonb_build_object('rotulo', pv.rotulo, 'orientacao', pv.orientacao,
        'opcoes', (select jsonb_agg(x.o) from (select o2 o from jsonb_array_elements(r2 -> 'opcoes') o2 limit 2) x)));
    end if;
  end loop;
  if jsonb_array_length(v_pivos) > 0 then
    r := r || jsonb_build_object('pivos', v_pivos);
    if jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) = 0 then
      r := jsonb_set(r, '{opcoes}', v_pivos -> 0 -> 'opcoes') || jsonb_build_object('orientacao', null, 'opcoes_do_pivo', v_pivos -> 0 ->> 'rotulo');
    end if;
  end if;

  /* lx1_abaixo_do_minimo: "Fazemos sim as X unidades!" pelo valor do menor lote */
  if v_qtd is not null and v_qtd >= 1 and not coalesce((r ->> 'quantidade_pedida_existe')::boolean, false) and jsonb_array_length(v_ops) > 0 then
    v_lote := case when jsonb_typeof(r -> 'alternativa_lote_maior') = 'object' and (r -> 'alternativa_lote_maior' ->> 'quantidade')::int > v_qtd
                   then r -> 'alternativa_lote_maior' end;
    if v_lote is null and not exists (select 1 from jsonb_array_elements(v_ops) x(o) where (x.o ->> 'quantidade')::int = v_qtd) then
      select x.o into v_lote from jsonb_array_elements(v_ops) x(o) where (x.o ->> 'quantidade')::int > v_qtd
       order by (x.o ->> 'quantidade')::int, (x.o ->> 'preco')::numeric limit 1;
    end if;
    if v_lote is not null then
      r := r || jsonb_build_object('abaixo_do_minimo', jsonb_build_object('pedida', v_qtd, 'sku', v_lote ->> 'sku', 'lote', (v_lote ->> 'quantidade')::int,
               'preco', (v_lote ->> 'preco')::numeric),
        'orientacao_quantidade', case when jsonb_array_length(v_pivos) > 0
            then 'Antes do lote, ofereça a alternativa "' || (v_pivos -> 0 ->> 'rotulo') || '" (pivos), que sai na quantidade exata. Se ele preferir o produto original: ' else '' end
          || 'Fazemos sim as ' || v_qtd || ' unidades! O valor é R$ ' || private.fmt_reais_at((v_lote ->> 'preco')::numeric)
          || ' (mesmo valor do lote de produção de ' || (v_lote ->> 'quantidade') || '). Comente de forma leve, sem empurrar, que pelo mesmo valor ele pode levar até '
          || (v_lote ->> 'quantidade') || ' se quiser reserva. NUNCA diga que não fazemos nem "só a partir de". No montar_orcamento use o SKU ' || (v_lote ->> 'sku')
          || ', quantidade 1 e unidades ' || v_qtd || ' (ou ' || (v_lote ->> 'quantidade') || ' se ele quiser o lote todo).');
    end if;
  end if;

  /* lx1_tiragem_vizinha: a próxima tiragem da mesma família com unidade bem mais barata */
  if v_qtd is not null and coalesce((r ->> 'quantidade_pedida_existe')::boolean, false) and jsonb_array_length(v_ops) > 0 and r -> 'abaixo_do_minimo' is null then
    select c2.sku, c2.quantidade, (public.calcular_preco(c2.sku, 1, '{}'::jsonb) ->> 'preco_total')::numeric preco into v_viz
      from public.catalogo c1 join public.catalogo c2 on c2.categoria = c1.categoria and c2.descricao = c1.descricao
       and c2.cores is not distinct from c1.cores and c2.tamanho_mm is not distinct from c1.tamanho_mm
     where c1.sku = v_ops -> 0 ->> 'sku' and c2.quantidade > c1.quantidade and c2.active and c2.vendavel and c2.preco_venda is not null
     order by c2.quantidade limit 1;
    if v_viz.sku is not null and v_viz.preco is not null then
      v_un := (v_ops -> 0 ->> 'preco')::numeric / greatest((v_ops -> 0 ->> 'quantidade')::numeric, 1);
      if v_viz.preco / v_viz.quantidade <= v_un * 0.75 then
        r := r || jsonb_build_object('tiragem_vizinha', jsonb_build_object('sku', v_viz.sku, 'quantidade', v_viz.quantidade, 'preco', v_viz.preco,
          'preco_unitario', round(v_viz.preco / v_viz.quantidade, 2), 'economia_unitaria_pct', round((1 - (v_viz.preco / v_viz.quantidade) / v_un) * 100)));
        v_orient := array_append(v_orient, 'Depois do valor pedido, cite em 1 linha a tiragem_vizinha (custo-benefício bem melhor por unidade), sem empurrar.');
      end if;
    end if;
  end if;

  /* lx1_kits: combos prontos quando o termo fala em kit ou em 2 produtos */
  select jsonb_agg(z.k) into v_kits from (
    select jsonb_build_object('kit', k.nome, 'prazo_cliente_dias', k.prazo_cliente_dias,
             'itens', (select jsonb_agg(jsonb_build_object('sku', i.sku, 'quantidade', i.pacotes, 'unidades', i.pacotes * i.unidades_por_pacote) order by i.ordem)
                         from public.kits_comerciais_itens i where i.kit_id = k.id)) k
      from public.kits_comerciais k
     where k.ativo and (v_norm ~ '(^| )(kit|combo|conjunto)( |$)' or v_norm ~ ' (e|com|mais|\+) ')
       and (select count(*) from unnest(string_to_array(private.norm_busca(k.nome), ' ')) w
             where length(w) >= 5 and (' ' || v_norm || ' ') like '% ' || left(w, 5) || '%') >= 2
     order by (select count(*) from unnest(string_to_array(private.norm_busca(k.nome), ' ')) w
                where length(w) >= 5 and (' ' || v_norm || ' ') like '% ' || left(w, 5) || '%') desc,
              abs(coalesce((regexp_match(k.nome, '\(([0-9]+) un\)'))[1]::int, 0) - coalesce(v_qtd, 0))
     limit 2) z;
  if v_kits is not null then
    r := r || jsonb_build_object('kits_sugeridos', v_kits);
    v_orient := array_append(v_orient, 'Pedido de 2+ itens: há kit pronto (kits_sugeridos). Cote chamando montar_orcamento com os itens do kit; o valor vem só de lá.');
  end if;

  /* lx1_nunca_nao */
  if jsonb_array_length(coalesce(r -> 'opcoes', '[]'::jsonb)) = 0 then
    r := r || jsonb_build_object('orientacao_sem_produto', 'NUNCA diga que não fazemos. Consulte consultar_opcoes_fornecedor; se não houver, diga exatamente "Vou confirmar com a produção se conseguimos fazer sob medida e já te retorno" e chame chamar_dono (alta).');
  end if;

  /* lx1_multi_produto */
  if (v_f ->> 'conversation_id') ~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then
    v_conv := (v_f ->> 'conversation_id')::uuid;
    v_cat := private.lx1_opcao_categoria(r -> 'opcoes' -> 0);
    if v_cat is not null and exists (select 1 from public.conversations where id = v_conv) then
      insert into public.conversa_produtos (conversation_id, categoria, termo) values (v_conv, v_cat, left(p_termo, 120));
    end if;
    select array_agg(distinct cp.categoria) into v_cats from public.conversa_produtos cp
     where cp.conversation_id = v_conv and cp.criado_em > now() - interval '72 hours';
    if cardinality(v_cats) >= 2 then
      r := r || jsonb_build_object('produtos_na_conversa', to_jsonb(v_cats));
      v_orient := array_append(v_orient, 'A conversa já tem mais de um produto. Se a mensagem do cliente for curta ou ambígua ("quanto fica?", "pode fazer"), confirme em 1 frase curta a qual item ele se refere antes de orçar ou fechar.');
    end if;
  end if;

  if cardinality(v_orient) > 0 then r := r || jsonb_build_object('orientacao_consultiva', array_to_string(v_orient, ' ')); end if;
  return r;
end;
$function$;
revoke all on function public.buscar_produto(text, integer, jsonb) from public, anon;
grant execute on function public.buscar_produto(text, integer, jsonb) to authenticated, service_role;

create or replace function private.lx1_atende_uso(p_sku text, p_tag text, p_mats text[]) returns boolean
language sql stable set search_path = '' as $$
  select coalesce((select p_tag = any (u.tags) from public.catalogo_uso u where u.sku = p_sku), false)
      or coalesce((select c.especificacao_normalizada ~ ('(' || array_to_string(p_mats, '|') || ')') from public.catalogo c where c.sku = p_sku), false)
$$;
revoke all on function private.lx1_atende_uso(text, text, text[]) from public, anon, authenticated;

-- 9) Condição especial sem margem: nunca perder a venda no seco ----------------------------------------------------
do $m$
begin
  if to_regprocedure('private.oferecer_condicao_especial_pre_lx1(uuid, text)') is null then
    alter function public.oferecer_condicao_especial(uuid, text) rename to oferecer_condicao_especial_pre_lx1;
    alter function public.oferecer_condicao_especial_pre_lx1(uuid, text) set schema private;
  end if;
end $m$;
revoke all on function private.oferecer_condicao_especial_pre_lx1(uuid, text) from public, anon, authenticated;

create or replace function public.oferecer_condicao_especial(p_orcamento uuid, p_gatilho text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb; o record;
begin
  r := private.oferecer_condicao_especial_pre_lx1(p_orcamento, p_gatilho);
  if jsonb_typeof(r) = 'object' and r ->> 'tipo' = 'sem_condicao'
     and coalesce(r ->> 'motivo', '') not in ('orcamento_nao_encontrado', 'gatilho_invalido', 'orcamento_ainda_nao_enviado', 'orcamento_encerrado', 'orcamento_vencido') then
    select ob.total, cv.id conv, cv.contact_id into o from public.orcamentos ob left join public.conversations cv on cv.id = ob.conversation_id where ob.id = p_orcamento;
    r := r || jsonb_build_object('orientacao_sem_margem',
      'Sem desconto possível neste orçamento. Nunca recuse seco nem invente desconto: valorize o que já vale (arte grátis em dezembro, 2x sem juros, Pix, frete grátis na região central) e ofereça uma alternativa mais econômica (papel, acabamento ou tiragem menor) chamando buscar_produto.'
      || case when coalesce(o.total, 0) >= 500 then ' Ticket grande: o dono já foi avisado; diga que vai ver uma condição com o responsável e retorna.' else '' end);
    if coalesce(o.total, 0) >= 500 and o.conv is not null then
      perform public.alerta_criar('agente_chamado', 'alta', o.contact_id, o.conv, null,
        'Cliente quer desconto em orçamento de R$ ' || o.total || ' e a política não tem mais margem. Avaliar condição antes de perder a venda.',
        jsonb_build_object('orcamento_id', p_orcamento, 'motivo', r ->> 'motivo'), 'sem_margem:' || p_orcamento::text, null);
    end if;
  end if;
  return r;
end $$;
revoke all on function public.oferecer_condicao_especial(uuid, text) from public, anon;
grant execute on function public.oferecer_condicao_especial(uuid, text) to authenticated, service_role;

-- 10) Cliente chamou o João Victor ---------------------------------------------------------------------------------
create or replace function private.cliente_chamou_joao(p_texto text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(private.norm_busca(p_texto), '') ~ (
    '((falar|fala|falo|chama|chamar|chame|passa|passar|passe|quero|queria|cade|cadê|tem como|preciso|aguardo|esperando|manda|mande|pede|pedir|cad[eê])( (com|pro|pra|o|ao|para))*( o)? jo(a|ã)o)'
    || '|(^ *(oi |ola |bom dia |boa tarde |boa noite )?jo(a|ã)o( vi(c)?tor)? *$)'
    || '|(jo(a|ã)o vi(c)?tor)')
$$;

create or replace function private.lx1_joao_pausar_apos_resposta() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.direction = 'out' and new.sent_by is null then
    update public.conversations set needs_human = true, collected_data = collected_data - 'joao_pausar_em'
     where id = new.conversation_id and collected_data ? 'joao_pausar_em';
  end if;
  return new;
end $$;
drop trigger if exists lx1_joao_pausar on public.messages;
create trigger lx1_joao_pausar after insert on public.messages for each row execute function private.lx1_joao_pausar_apos_resposta();

do $m$
begin
  if to_regprocedure('private.agente_entrada_pre_lx1(uuid, boolean)') is null then
    alter function public.agente_entrada(uuid, boolean) rename to agente_entrada_pre_lx1;
    alter function public.agente_entrada_pre_lx1(uuid, boolean) set schema private;
  end if;
end $m$;
revoke all on function private.agente_entrada_pre_lx1(uuid, boolean) from public, anon, authenticated;

create or replace function public.agente_entrada(p_message uuid, p_teste boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_conv uuid; v_txt text; v_cd jsonb;
begin
  r := private.agente_entrada_pre_lx1(p_message, p_teste);
  if not coalesce((r ->> 'processar')::boolean, false) or r ->> 'conversation_id' is null then return r; end if;
  v_conv := (r ->> 'conversation_id')::uuid;
  begin
    select collected_data into v_cd from public.conversations where id = v_conv;
    /* rede de segurança: se a resposta curta não saiu em 3 min, pausa assim mesmo */
    if v_cd ? 'joao_pausar_em' and (v_cd ->> 'joao_pausar_em')::timestamptz < now() - interval '3 minutes' then
      update public.conversations set needs_human = true, collected_data = collected_data - 'joao_pausar_em' where id = v_conv;
    end if;
    select coalesce(m.meta ->> 'transcricao', m.body) into v_txt from public.messages m where m.id = p_message;
    if private.cliente_chamou_joao(v_txt) then
      perform public.alerta_criar('cliente_chamou_joao', 'alta', (r ->> 'contact_id')::uuid, v_conv, null,
        'Cliente chamou o João Victor pelo nome. A IA responde uma frase e pausa (needs_human).',
        jsonb_build_object('mensagem_id', p_message), 'joao:' || p_message::text, null);
      update public.conversations set collected_data = coalesce(collected_data, '{}'::jsonb) || jsonb_build_object('joao_pausar_em', now()) where id = v_conv;
      r := r || jsonb_build_object('cliente_chamou_joao', true,
        'orientacao_joao', 'O cliente chamou o João Victor. Responda SÓ uma frase curta e simpática dizendo que vai passar pro João Victor assumir e que ele já responde. Não chame ferramentas, não faça perguntas, não cite valores.');
    end if;
  exception when others then
    raise warning 'agente_entrada lx1: %', sqlerrm;
  end;
  return r;
end $$;
revoke all on function public.agente_entrada(uuid, boolean) from public, anon, authenticated;
grant execute on function public.agente_entrada(uuid, boolean) to service_role;

-- A orientação chega ao WF2 pelo contexto (agente_contexto), que o WF2 já recebe a cada rodada.
do $m$
begin
  if to_regprocedure('private.agente_contexto_pre_lx1(uuid)') is null then
    alter function public.agente_contexto(uuid) rename to agente_contexto_pre_lx1;
    alter function public.agente_contexto_pre_lx1(uuid) set schema private;
  end if;
end $m$;
revoke all on function private.agente_contexto_pre_lx1(uuid) from public, anon, authenticated;

create or replace function public.agente_contexto(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_cd jsonb;
begin
  r := private.agente_contexto_pre_lx1(p_conversation);
  if jsonb_typeof(r) <> 'object' or r ? 'erro' then return r; end if;
  select collected_data into v_cd from public.conversations where id = p_conversation;
  if coalesce(v_cd, '{}'::jsonb) ? 'joao_pausar_em' then
    r := r || jsonb_build_object('cliente_chamou_joao', true,
      'orientacao_joao', 'O cliente chamou o João Victor pelo nome. Responda SÓ uma frase curta e simpática dizendo que vai passar pro João Victor assumir e que ele já responde. Não chame ferramentas, não faça perguntas, não cite valores. Depois desta resposta a IA pausa.');
  end if;
  return r;
end $$;
revoke all on function public.agente_contexto(uuid) from public, anon, authenticated;
grant execute on function public.agente_contexto(uuid) to service_role;

create or replace function private.alerta_categoria(p_tipo text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_tipo = 'pedido_pago' then 'pedido_pago'
    when p_tipo = 'novo_lead' then 'novo_lead'
    when p_tipo = 'arte_sem_pagamento' then 'arte_sem_pagamento'
    when p_tipo = 'cliente_quer_ligar' then 'cliente_quer_ligar'
    when p_tipo = 'cliente_chamou_joao' then 'cliente_chamou_joao'
    when p_tipo = 'cliente_enviou_arte' then 'cliente_enviou_arte'
    when p_tipo = 'cliente_quer_ver_arte' then 'cliente_quer_ver_arte'
    when p_tipo = 'nova_mensagem_humano' then 'nova_mensagem_humano'
    when p_tipo = 'pagamento_pendente_demora' then 'pagamento_pendente'
    when p_tipo = 'pedido_sem_arte' then 'pedido_sem_arte'
    when p_tipo like 'padrao_desconto%' then 'politica_desconto'
    when p_tipo = 'resumo' then 'resumo'
    when p_tipo = 'pagamento_problema' then 'pagamento_problema'
    when p_tipo = 'erro_workflow' then 'erro_sistema'
    when p_tipo = 'pedido_fora_das_regras' then 'pedido_regras'
    when p_tipo = 'orcamento_valor_alto' then 'orcamento_valor_alto'
    when p_tipo in ('origem_sessao_expirada', 'origem_sessao_voltou', 'origem_custo_atualizado', 'origem_divergencia') then 'origem_fornecedor'
    else 'atencao_agente' end;
$$;

update public.app_settings
   set value = jsonb_set(value, '{tipos,cliente_chamou_joao}', '{"push": true, "whatsapp": true, "fura_silencio": true}'::jsonb, true)
 where key = 'notificacoes' and not (value -> 'tipos' ? 'cliente_chamou_joao');

-- 11) Cordão: mesmo cálculo pelo lote real, linguagem comercial nova ------------------------------------------------
do $m$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('public.montar_orcamento(uuid, jsonb, jsonb)'::regprocedure);
  if position('lx1_cordao_fazemos_sim' in v_def) > 0 then return; end if;
  v_novo := replace(v_def,
    $a$format('O cordão é vendido em lotes de %s unidades: para %s unidades o orçamento saiu com %s (%s lote(s)). Diga isso ao cliente com clareza%s.',
          cl.quantidade, v_un, v_aj, v_lotes, case when v_outros is not null then ' (lotes deste modelo: ' || v_outros || ')' else '' end)$a$,
    $b$/* lx1_cordao_fazemos_sim */ format('Diga "Fazemos sim as %s unidades!". O cordão é produzido em lotes de %s, então o valor é o do lote (%s unidades, %s lote(s)); comente de forma leve que, pelo mesmo valor, ele recebe as %s e fica com reserva. Nunca diga que não fazemos%s.',
          v_un, cl.quantidade, v_aj, v_lotes, v_aj, case when v_outros is not null then ' (lotes deste modelo: ' || v_outros || ')' else '' end)$b$);
  if v_novo = v_def then raise notice 'montar_orcamento: texto do aviso de cordão não encontrado; nada alterado'; return; end if;
  execute v_novo;
end $m$;

-- 12) Quantidade abaixo do pacote: cobra o valor do pacote e registra as unidades EXATAS pedidas ------------------
-- (cordão continua pela regra do Lote 3: produzido e entregue em lotes fechados)
do $m$
begin
  if to_regprocedure('private.montar_orcamento_pre_lx1(uuid, jsonb, jsonb)') is null then
    alter function public.montar_orcamento(uuid, jsonb, jsonb) rename to montar_orcamento_pre_lx1;
    alter function public.montar_orcamento_pre_lx1(uuid, jsonb, jsonb) set schema private;
  end if;
end $m$;
revoke all on function private.montar_orcamento_pre_lx1(uuid, jsonb, jsonb) from public, anon, authenticated;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb; v_id uuid; it jsonb; v_sku text; v_un int; v_lote int; v_cat text; v_row uuid; v_aj jsonb := '[]'::jsonb; a jsonb; i int;
begin
  r := private.montar_orcamento_pre_lx1(p_contact, p_itens, p_opcoes);
  if jsonb_typeof(r) <> 'object' or r ->> 'status' is distinct from 'ok' or jsonb_typeof(p_itens) <> 'array' then return r; end if;
  v_id := (r ->> 'orcamento_id')::uuid;
  begin
    for it in select * from jsonb_array_elements(p_itens) loop
      v_sku := upper(btrim(it ->> 'sku'));
      v_un := case when coalesce(it ->> 'unidades', '') ~ '^\s*[0-9]+\s*$' then (it ->> 'unidades')::int end;
      select c.quantidade, c.categoria into v_lote, v_cat from public.catalogo c where c.sku = v_sku;
      if v_un is null or v_un < 1 or v_lote is null or v_un >= v_lote or coalesce(v_cat, '') ~* 'cord' then continue; end if;
      select oi.id into v_row from public.orcamento_itens oi
       where oi.orcamento_id = v_id and oi.sku = v_sku and oi.quantidade = 1 and coalesce(oi.unidades_cliente, v_lote) = v_lote order by oi.id limit 1;
      if v_row is null then continue; end if;
      update public.orcamento_itens set unidades_cliente = v_un,
             especificacao = case when especificacao like v_lote || ' un.%' then v_un || substr(especificacao, length(v_lote::text) + 1) else especificacao end,
             nota_interna = format('Cliente pediu %s un. Cobrado o pacote de produção de %s (valor fechado); entregar as %s pedidas (ou o pacote todo, se ele quiser).', v_un, v_lote, v_un)
       where id = v_row;
      v_aj := v_aj || jsonb_build_array(jsonb_build_object('sku', v_sku, 'lote', v_lote, 'unidades', v_un));
    end loop;
    if jsonb_array_length(v_aj) > 0 then
      perform private.orcamento_agrupar_exibicao(v_id);
      for a in select * from jsonb_array_elements(v_aj) loop
        for i in 0 .. jsonb_array_length(r -> 'itens') - 1 loop
          if (r -> 'itens' -> i ->> 'unidades')::int = (a ->> 'lote')::int
             and coalesce(r -> 'itens' -> i ->> 'especificacao', '') like (a ->> 'lote') || ' un.%' then
            r := jsonb_set(r, array['itens', i::text, 'unidades'], a -> 'unidades');
            r := jsonb_set(r, array['itens', i::text, 'especificacao'],
                   to_jsonb((a ->> 'unidades') || substr(r -> 'itens' -> i ->> 'especificacao', length(a ->> 'lote') + 1)));
            exit;
          end if;
        end loop;
      end loop;
      r := r || jsonb_build_object('abaixo_do_pacote', v_aj,
        'aviso_pacote', 'Fazemos sim! O valor é o do pacote de produção (fechado), e o pedido sai com as unidades que o cliente pediu. Comente de forma leve que, pelo mesmo valor, ele pode levar o pacote todo se quiser reserva.');
    end if;
  exception when others then
    raise warning 'montar_orcamento lx1: %', sqlerrm;
  end;
  return r;
end $$;
revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;
