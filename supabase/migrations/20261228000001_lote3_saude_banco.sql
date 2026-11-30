-- Lote 3 da Auditoria 360 (26/11/2026): saúde do banco, extrato financeiro e busca por SKU exato.
-- Itens #9, #10 e #17 e o atalho de SKU do buscar_produto. Aditiva e idempotente.

-- =====================================================================================
-- 1) Statement timeouts: a origem real era a vitrine pública (papel anon, limite de 3 s), não os crons.
--    loja_arvore() (menu do site, chamada em toda página) leva ~5,5 s para calcular; loja_buscar e loja_sku_lista
--    estouravam junto, na mesma janela de pico. O menu agora sai de um cache gravado de madrugada.
-- =====================================================================================
create table if not exists private.loja_cache (
  chave text primary key,
  valor jsonb not null,
  atualizado_em timestamptz not null default now()
);

do $do$
declare v_def text;
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'loja_arvore_calcular') then
    select pg_get_functiondef('public.loja_arvore()'::regprocedure) into v_def;
    if position('loja_cache' in v_def) = 0 then
      execute replace(v_def, 'FUNCTION public.loja_arvore()', 'FUNCTION private.loja_arvore_calcular()');
    end if;
  end if;
end $do$;
revoke all on function private.loja_arvore_calcular() from public, anon, authenticated;

create or replace function private.loja_arvore_cache_atualizar()
 returns void language plpgsql security definer set search_path to '' set statement_timeout to '90s'
as $f$
begin
  insert into private.loja_cache (chave, valor, atualizado_em) values ('arvore', private.loja_arvore_calcular(), now())
  on conflict (chave) do update set valor = excluded.valor, atualizado_em = excluded.atualizado_em;
end;
$f$;
revoke all on function private.loja_arvore_cache_atualizar() from public, anon, authenticated;

create or replace function public.loja_arvore()
 returns jsonb language sql stable security definer set search_path to ''
as $f$
  select coalesce((select c.valor from private.loja_cache c where c.chave = 'arvore'), private.loja_arvore_calcular());
$f$;

select private.loja_arvore_cache_atualizar();

-- Rotinas pesadas do catálogo e do cache da loja na madrugada (06h e 09h UTC = 03h e 06h em BH), com limite próprio
do $do$
declare v_id bigint;
begin
  select jobid into v_id from cron.job where jobname = 'loja-atributos';
  if v_id is not null then
    perform cron.alter_job(v_id, schedule := '7 6,9 * * *',
      command := $c$set statement_timeout = '120s'; select private.loja_dedup_se_mudou(); select private.loja_atributos_atualizar(); select private.loja_arvore_cache_atualizar()$c$);
  end if;
  select jobid into v_id from cron.job where jobname = 'loja-facetas-home';
  if v_id is not null then
    perform cron.alter_job(v_id, schedule := '12 6,9 * * *', command := $c$set statement_timeout = '120s'; select private.loja_facetas_cache_atualizar()$c$);
  end if;
end $do$;

-- =====================================================================================
-- 2) pg_net: o padrão de 5 s gerava falso timeout (a função segue rodando no servidor). Sobe para 15 s;
--    mp-extrato-sync (leitura de até 10 páginas do Mercado Pago) usa 60 s.
-- =====================================================================================
do $do$
declare r record; v_cmd text;
begin
  for r in select jobid, jobname, command from cron.job where command ilike '%net.http_post%' loop
    v_cmd := r.command;
    if v_cmd ~* 'timeout_milliseconds\s*:=\s*5000\y' then
      v_cmd := regexp_replace(v_cmd, 'timeout_milliseconds\s*:=\s*5000\y', 'timeout_milliseconds := 15000', 'i');
    elsif v_cmd !~* 'timeout_milliseconds' then
      v_cmd := regexp_replace(v_cmd, 'url\s*:=', 'timeout_milliseconds := ' || case when r.jobname = 'mp-extrato-sync' then '60000' else '15000' end || ', url :=');
    end if;
    if v_cmd is distinct from r.command then perform cron.alter_job(r.jobid, command := v_cmd); end if;
  end loop;
end $do$;

-- =====================================================================================
-- 3) Extrato do Mercado Pago: volta a rodar, 2x por dia fora do pico (03h20 e 20h20 em BH; leitura dos últimos 3 dias).
--    mp_movimentos tem chave primária em mp_payment_id: reler nunca duplica lançamento.
-- =====================================================================================
do $do$
declare v_id bigint;
begin
  select jobid into v_id from cron.job where jobname = 'mp-extrato-sync';
  if v_id is not null then perform cron.alter_job(v_id, schedule := '20 6,23 * * *', active := true); end if;
end $do$;

-- =====================================================================================
-- 4) buscar_produto: atalho determinístico para código de SKU exato (COM0013, ROLLUP001, CVL1000, PA65G6).
--    A busca textual não muda em nada. O preço vem de calcular_preco (com a trava de lucro) e a opção traz o diferencial.
-- =====================================================================================
create or replace function private.buscar_sku_exato(p_sku text, p_qtd integer)
 returns jsonb language plpgsql stable security definer set search_path to ''
as $f$
declare c public.catalogo%rowtype; pr jsonb; o jsonb; v_exata boolean; v_vend boolean;
begin
  select * into c from public.catalogo where sku = p_sku;
  if not found then return jsonb_build_object('ok', true, 'opcoes', '[]'::jsonb, 'orientacao', 'nao_encontrado_chamar_dono_alta'); end if;
  v_exata := p_qtd is null or p_qtd = c.quantidade;
  pr := public.calcular_preco(c.sku, c.quantidade, '{}'::jsonb);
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
revoke all on function private.buscar_sku_exato(text, integer) from public, anon, authenticated;

do $do$
declare v_def text;
  v_old text := 'return private.buscar_produto_base(p_termo, p_quantidade, v_filtros);';
  v_new text := 'return private.buscar_sku_exato(upper(btrim(p_termo)), p_quantidade); /* sku_exato */';
begin
  select pg_get_functiondef('public.buscar_produto(text, integer, jsonb)'::regprocedure) into v_def;
  if position('sku_exato' in v_def) > 0 then return; end if;
  if position(v_old in v_def) = 0 then raise exception 'wrapper: atalho de SKU não encontrado'; end if;
  execute replace(v_def, v_old, v_new);
end $do$;
revoke execute on function public.buscar_produto(text, integer, jsonb) from public, anon;
grant execute on function public.buscar_produto(text, integer, jsonb) to authenticated, service_role;
