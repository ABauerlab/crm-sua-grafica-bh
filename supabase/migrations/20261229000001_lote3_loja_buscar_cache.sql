-- Busca vazia da vitrine (listagem sem termo) agregava 20 mil linhas a cada chamada (~5 s). Passa a sair de um cache por categoria,
-- recalculado de hora em hora; sem cache ou com cache velho (mais de 3 h) a conta ao vivo segue como reserva. Com termo nada muda.
do $do$
declare v_def text;
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'loja_buscar_calcular') then
    select pg_get_functiondef('public.loja_buscar(text,integer,text)'::regprocedure) into v_def;
    if position('loja_cache' in v_def) = 0 then
      execute replace(v_def, 'FUNCTION public.loja_buscar(', 'FUNCTION private.loja_buscar_calcular(');
    end if;
  end if;
end $do$;
revoke all on function private.loja_buscar_calcular(text, integer, text) from public, anon, authenticated;

create or replace function public.loja_buscar(p_termo text default null, p_limite integer default 12, p_categoria text default null)
 returns jsonb language plpgsql stable security definer set search_path to ''
as $f$
declare v_lim integer := least(greatest(coalesce(p_limite, 12), 1), 48); v_c jsonb;
begin
  if cardinality(private.loja_palavras_busca(p_termo)) = 0 then
    select c.valor into v_c from private.loja_cache c
     where c.chave = 'buscar:' || coalesce(p_categoria, '') and c.atualizado_em > now() - interval '3 hours';
    if v_c is not null then
      return jsonb_build_object('total', v_c -> 'total',
        'produtos', coalesce((select jsonb_agg(t.x order by t.i) from jsonb_array_elements(v_c -> 'produtos') with ordinality t(x, i) where t.i <= v_lim), '[]'::jsonb));
    end if;
  end if;
  return private.loja_buscar_calcular(p_termo, p_limite, p_categoria);
end;
$f$;

create or replace function private.loja_buscar_cache_atualizar()
 returns integer language plpgsql security definer set search_path to '' set statement_timeout to '100s'
as $f$
declare r record; n integer := 0;
begin
  insert into private.loja_cache (chave, valor, atualizado_em) values ('buscar:', private.loja_buscar_calcular(null, 48, null), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = excluded.atualizado_em;
  n := 1;
  for r in select distinct e.categoria_slug cat from public.ecommerce_products e where e.ativo and e.categoria_slug is not null loop
    insert into private.loja_cache (chave, valor, atualizado_em) values ('buscar:' || r.cat, private.loja_buscar_calcular(null, 48, r.cat), now())
    on conflict (chave) do update set valor = excluded.valor, atualizado_em = excluded.atualizado_em;
    n := n + 1;
  end loop;
  delete from private.loja_cache where chave like 'buscar:%' and atualizado_em < now() - interval '2 days';
  return n;
end;
$f$;
revoke all on function private.loja_buscar_cache_atualizar() from public, anon, authenticated;

select private.loja_buscar_cache_atualizar();

do $do$
begin
  begin perform cron.unschedule('loja-buscar-cache'); exception when others then null; end;
  perform cron.schedule('loja-buscar-cache', '25 * * * *', $c$select private.loja_buscar_cache_atualizar()$c$);
end $do$;
