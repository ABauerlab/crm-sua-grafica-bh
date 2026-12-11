-- Lote 3 / item C (ajuste da 054): "photobook 20x25 capa dura" ainda voltava vazio. A lista de palavras usada na 054
-- (v_toks) é montada antes de a medida sair do termo, então "20x25" contava como palavra e nenhum item tinha
-- todas. Passa a usar as palavras do termo já sem a medida e sem números (v_toks_l3).
-- Aditiva e idempotente (marcador /* l3_toks_sem_medida */).
set lock_timeout = '10s';

do $$
declare
  d text := pg_get_functiondef('private.buscar_produto_base(text,integer,jsonb)'::regprocedure);
  o text;
begin
  if position('/* l3_toks_sem_medida */' in d) > 0 then return; end if;
  if position('/* l3_todas_palavras */' in d) = 0 then raise exception 'buscar_produto_base: falta a migration 054'; end if;
  o := d;
  d := replace(d, 'v_cats_full text[];', 'v_cats_full text[]; v_toks_l3 text[];');
  d := replace(d, '  if cardinality(v_cats_ok) > 0 and cardinality(v_toks) > 1 then /* l3_todas_palavras */',
'  v_toks_l3 := array(select tok from regexp_split_to_table(v_norm, '' '') tok where tok <> '''' and not (tok = any (v_stop)) and tok !~ ''[0-9]''); /* l3_toks_sem_medida */
  if cardinality(v_cats_ok) > 0 and cardinality(v_toks_l3) > 1 then /* l3_todas_palavras */');
  d := replace(d, 'from unnest(v_toks) tk where position(tk in c.especificacao_normalizada) = 0', 'from unnest(v_toks_l3) tk where position(tk in c.especificacao_normalizada) = 0');
  if d = o or position('unnest(v_toks) tk' in d) > 0 or position('cardinality(v_toks_l3) > 1' in d) = 0 then
    raise exception 'buscar_produto_base: trechos da 054 não encontrados';
  end if;
  execute d;
end $$;
