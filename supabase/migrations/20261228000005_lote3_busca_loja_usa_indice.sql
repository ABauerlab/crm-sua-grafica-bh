-- Lote 3: causa real dos statement timeouts da vitrine (papel anon, limite de 3 s).
-- "busca like all (array[...])" não usa o índice trigram e varre as 20 mil linhas (3,9 s); com LIKE simples vira 40 ms.
-- Soma condições LIKE simples das 3 primeiras palavras (resultado idêntico, o like all continua valendo) em loja_buscar,
-- loja_sku_lista e loja_facetas_sku. Idempotente (marca: coalesce(v_palavras[1], '')).
do $do$
declare r record; v_def text; v_novo text;
begin
  for r in
    select p.oid::regprocedure as fn
      from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prosrc ~ 'busca like all \(array\(select ''%'' \|\| w \|\| ''%'' from unnest\(v_palavras\) w\)\)'
  loop
    v_def := pg_get_functiondef(r.fn);
    if position($m$coalesce(v_palavras[1], '')$m$ in v_def) > 0 then continue; end if;
    v_novo := regexp_replace(v_def,
      '([a-z]+)\.busca like all \(array\(select ''%'' \|\| w \|\| ''%'' from unnest\(v_palavras\) w\)\)',
      '\1.busca like all (array(select ''%'' || w || ''%'' from unnest(v_palavras) w)) and \1.busca like ''%'' || coalesce(v_palavras[1], '''') || ''%'' and \1.busca like ''%'' || coalesce(v_palavras[2], '''') || ''%'' and \1.busca like ''%'' || coalesce(v_palavras[3], '''') || ''%''',
      'g');
    if v_novo <> v_def then execute v_novo; end if;
  end loop;
end $do$;
