-- Lote 3: dois acertos na busca, achados nos testes do atalho de SKU.
--  * calcular_preco recebe o número de LOTES (a busca base chama com 1); o atalho de SKU e a conclusão dos gêmeos
--    passavam a quantidade do lote (ex.: 1000) e multiplicavam o preço por mil. Agora usam 1.
--  * Os gêmeos acrescentados não podem furar o filtro de acabamento: com filtro ou anúncio ativo só entra gêmeo com as mesmas tags.
create or replace function private.buscar_sku_exato(p_sku text, p_qtd integer)
 returns jsonb language plpgsql stable security definer set search_path to ''
as $f$
declare c public.catalogo%rowtype; pr jsonb; o jsonb; v_exata boolean; v_vend boolean;
begin
  select * into c from public.catalogo where sku = p_sku;
  if not found then return jsonb_build_object('ok', true, 'opcoes', '[]'::jsonb, 'orientacao', 'nao_encontrado_chamar_dono_alta'); end if;
  v_exata := p_qtd is null or p_qtd = c.quantidade;
  pr := public.calcular_preco(c.sku, 1, '{}'::jsonb);
  v_vend := c.status_venda = 'vender' and c.active and coalesce((pr ->> 'ok')::boolean, false) and coalesce((pr ->> 'lucro_ok')::boolean, false);
  o := jsonb_strip_nulls(jsonb_build_object(
    'sku', c.sku, 'quantidade', c.quantidade, 'vendavel', v_vend, 'quantidade_exata', v_exata,
    'preco', case when v_vend then (pr ->> 'preco_total')::numeric end,
    'descricao_curta', concat_ws(' ', c.categoria, c.descricao, c.cores, c.tamanho_mm)));
  o := private.buscar_enriquecer_opcao(o);
  return jsonb_build_object('ok', true, 'busca_por_sku', true, 'opcoes', jsonb_build_array(o), 'orientacao', null,
    'quantidade_pedida', p_qtd, 'quantidade_pedida_existe', v_exata, 'oferecer_mais_proxima', false,
    'orientacao_quantidade', case when not v_exata then 'Busca por código: o preço e a quantidade são os do próprio item (' || c.quantidade || ' un.), não a quantidade pedida.' end);
end;
$f$;

create or replace function private.buscar_completar_gemeos(p_ops jsonb, p_tags text[])
 returns jsonb language plpgsql stable set search_path to ''
as $f$
declare o jsonb; g record; pr jsonb; extra jsonb := '[]'::jsonb;
begin
  for o in select value from jsonb_array_elements(p_ops) loop
    continue when not coalesce((o ->> 'sku_gemeo')::boolean, false);
    for g in
      select c.sku, c.quantidade, concat_ws(' ', c.categoria, c.descricao, c.cores, c.tamanho_mm) as descr
        from public.catalogo_gemeos gm0
        join public.catalogo_gemeos gm on gm.grupo = gm0.grupo and gm.sku <> gm0.sku
        join public.catalogo c on c.sku = gm.sku
       where gm0.sku = o ->> 'sku' and c.status_venda = 'vender' and c.active
         and (p_tags is null or exists (select 1 from public.catalogo_acabamento ca where ca.sku = c.sku and ca.tags @> p_tags))
         and not exists (select 1 from jsonb_array_elements(p_ops || extra) x where x ->> 'sku' = c.sku)
       order by c.sku limit 3
    loop
      pr := public.calcular_preco(g.sku, 1, '{}'::jsonb);
      continue when not coalesce((pr ->> 'ok')::boolean, false) or not coalesce((pr ->> 'lucro_ok')::boolean, false) or (pr ->> 'preco_total') is null;
      extra := extra || jsonb_build_array(private.buscar_enriquecer_opcao(jsonb_build_object(
        'sku', g.sku, 'preco', (pr ->> 'preco_total')::numeric, 'quantidade', g.quantidade, 'vendavel', true,
        'quantidade_exata', true, 'descricao_curta', g.descr)));
    end loop;
  end loop;
  return p_ops || extra;
end;
$f$;
revoke execute on function private.buscar_completar_gemeos(jsonb, text[]) from public, anon, authenticated;

do $do$
declare v_def text;
  v_old text := 'private.buscar_completar_gemeos(v_ops); /* gemeos_completar */';
  v_new text := 'private.buscar_completar_gemeos(v_ops, case when cardinality(v_exp) > 0 and not v_nao then v_exp end); /* gemeos_completar */';
begin
  select pg_get_functiondef('public.buscar_produto(text, integer, jsonb)'::regprocedure) into v_def;
  if position('v_exp end); /* gemeos_completar */' in v_def) > 0 then return; end if;
  if position(v_old in v_def) = 0 then raise exception 'wrapper: chamada dos gêmeos não encontrada'; end if;
  execute replace(v_def, v_old, v_new);
end $do$;
drop function if exists private.buscar_completar_gemeos(jsonb);
revoke execute on function public.buscar_produto(text, integer, jsonb) from public, anon;
grant execute on function public.buscar_produto(text, integer, jsonb) to authenticated, service_role;
