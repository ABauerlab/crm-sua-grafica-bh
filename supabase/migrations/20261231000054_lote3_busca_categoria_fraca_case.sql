-- Lote 3 / item C (complemento): "photobook capa dura" caía na categoria CAPAS (capa de almofada) porque a palavra
-- "capa" casa com o nome da categoria, e "fotolivro" trazia foto cubo (mais barato). Os cases (só a caixa do
-- photobook) também tomavam as vagas por serem mais baratos.
--  1. Se nenhum item da categoria escolhida pelas palavras tem TODAS as palavras do cliente e outra categoria tem,
--     vale a categoria dos itens que têm todas as palavras.
--  2. Entre as opções, quem tem todas as palavras do cliente vem antes (depois da categoria).
--  3. Case de photobook só aparece se o cliente pedir case, estojo ou caixa.
-- Aditiva e idempotente (marcador /* l3_todas_palavras */).
set lock_timeout = '10s';

do $$
declare
  d text := pg_get_functiondef('private.buscar_produto_base(text,integer,jsonb)'::regprocedure);
  o text;
begin
  if position('/* l3_todas_palavras */' in d) > 0 then return; end if;
  o := d;
  d := replace(d, '  select coalesce(max(score), 0) into v_maxscore from _bp_fam;
',
'  select coalesce(max(score), 0) into v_maxscore from _bp_fam;
  if cardinality(v_cats_ok) > 0 and cardinality(v_toks) > 1 then /* l3_todas_palavras */
    v_cats_full := array(select distinct c.categoria from _bp_fam f join public.catalogo c on c.id = f.id
                          where not exists (select 1 from unnest(v_toks) tk where position(tk in c.especificacao_normalizada) = 0));
    if cardinality(v_cats_full) > 0 and not (v_cats_full && v_cats_ok) then v_cats_ok := v_cats_full; end if;
  end if;
');
  if d = o then raise exception 'buscar_produto_base: v_maxscore não encontrado'; end if;
  o := d;
  d := replace(d, 'v_tam2 text := null;', 'v_tam2 text := null; v_cats_full text[];');
  if d = o then raise exception 'buscar_produto_base: declaração não encontrada'; end if;
  o := d;
  d := replace(d, 'c.nome_comercial, c.tamanho_comercial,
             row_number()',
                  'c.nome_comercial, c.tamanho_comercial,
             not exists (select 1 from unnest(v_toks) tk where position(tk in c.especificacao_normalizada) = 0) as l3_full,
             row_number()');
  if d = o then raise exception 'buscar_produto_base: colunas do cand não encontradas'; end if;
  o := d;
  d := replace(d, 'case when categoria = any (v_cats_ok) then 0 else 1 end /* categoria_primeiro */, ',
                  'case when categoria = any (v_cats_ok) then 0 else 1 end /* categoria_primeiro */, case when l3_full then 0 else 1 end /* l3_full */, ');
  if d = o then raise exception 'buscar_produto_base: ordem categoria_primeiro não encontrada'; end if;
  o := d;
  d := replace(d, 'where not exists (select 1 from unnest(array[''pvc'',',
                  'where not (c.especificacao_normalizada ~ ''(^| )case( |$)'' and v_norm !~ ''(^| )(case|cases|estojo|caixa)( |$)'') /* l3_case */ and not exists (select 1 from unnest(array[''pvc'',');
  if d = o then raise exception 'buscar_produto_base: filtro de material não encontrado'; end if;
  execute d;
end $$;
