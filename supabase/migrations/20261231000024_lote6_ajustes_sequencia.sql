-- Lote 6 (03/12/2026), ajustes depois da simulação em produção (transação desfeita, nada enviado):
-- 1) O agendador abria ciclo para leads antigos (link ou preço de 30/11 a 02/12) e um T3 "última chamada" sairia como primeiro
--    toque. Agora o ciclo só nasce com a âncora recente (até 2 h), ou seja, para links e preços novos.
-- 2) Sequência obrigatória: T2 não sai com o T1 ainda na fila; T3 só sai se o T2 foi enviado; toque atrasado mais de 24 h é descartado.
-- 3) Produto exato: o item do orçamento traz só o material ("COUCHE BRILHO - 300g"); o texto passa a usar o tipo do catálogo,
--    as unidades da especificação e minúsculas ("1000 cartões de visita couche brilho 300g").
-- Aditiva e idempotente.

create or replace function private.rec_produto(p_orc uuid, p_order uuid, p_max integer default 8)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v_desc text; v_qtd numeric; v_n integer := 0; v_grupo text; v_esp text; v_sku text;
begin
  if p_orc is not null then
    select i.descricao, i.unidades_cliente, i.especificacao, i.sku into v_desc, v_qtd, v_esp, v_sku
      from public.orcamento_itens i where i.orcamento_id = p_orc order by i.criado_em limit 1;
    select count(*) into v_n from public.orcamento_itens where orcamento_id = p_orc;
  end if;
  if v_desc is null and p_order is not null then
    select i.description, case when i.qty > 1 then i.qty end, i.code into v_desc, v_qtd, v_sku from public.order_items i where i.order_id = p_order order by i.created_at limit 1;
    select count(*) into v_n from public.order_items where order_id = p_order;
  end if;
  if v_desc is null then return null; end if;
  if v_qtd is null and v_esp ~ '^\s*[0-9][0-9.]*\s*un' then v_qtd := replace(substring(v_esp from '^\s*([0-9][0-9.]*)'), '.', '')::numeric; end if;
  select coalesce(c.grupo_produto, c.categoria) into v_grupo from public.catalogo c where c.sku = v_sku;
  v_desc := btrim(regexp_replace(regexp_replace(v_desc, '\s+-\s+', ' ', 'g'), '\s+', ' ', 'g'));
  if v_grupo is not null and position(lower(extensions.unaccent(split_part(v_grupo, ' ', 1))) in lower(extensions.unaccent(v_desc))) = 0 then
    v_desc := v_grupo || ' ' || v_desc;
  end if;
  -- o catálogo vem em maiúsculas; no chat fica em minúsculas
  if length(regexp_replace(v_desc, '[^a-zà-ÿ]', '', 'g')) <= 3 then v_desc := lower(v_desc); end if;
  v_desc := regexp_replace(v_desc, '\s*\([0-9.]+ un\)', '', 'gi');
  v_desc := array_to_string((regexp_split_to_array(v_desc, ' '))[1:greatest(p_max, 1)], ' ');
  if v_desc ~ '^[0-9]' or v_qtd is null or v_qtd <= 1 then v_qtd := null; end if;
  return btrim(case when v_qtd is not null then trim(to_char(v_qtd, 'FM999999990')) || ' ' else '' end || v_desc
    || case when v_n > 1 then ' e mais ' || (v_n - 1)::text || ' item(ns)' else '' end);
end $$;
revoke all on function private.rec_produto(uuid, uuid, integer) from public, anon, authenticated;

-- 1) ciclo só para âncora recente
do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef('private.fu_agendar_rec(timestamptz)'::regprocedure) into d;
  if position('lote6_ancora_recente' in d) > 0 then return; end if;
  novo := replace(d, $q$where l.ancora is not null and l.ancora > p_agora - interval '3 days'$q$,
                     $q$where l.ancora is not null and l.ancora > p_agora - interval '2 hours' /* lote6_ancora_recente */$q$);
  novo := replace(novo, $q$and ult.dir = 'out' and ult.criado >= o.criado_em$q$,
                        $q$and ult.dir = 'out' and ult.criado >= o.criado_em and ult.criado > p_agora - interval '2 hours' /* lote6_ancora_recente */$q$);
  if (length(novo) - length(replace(novo, 'lote6_ancora_recente', ''))) / length('lote6_ancora_recente') <> 2 then
    raise exception 'patch fu_agendar_rec (lote 6) não aplicou';
  end if;
  execute novo;
end $mig$;

-- 2) sequência e toque atrasado
do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef('private.followup_montar_rec(uuid,timestamptz)'::regprocedure) into d;
  if position('lote6_sequencia' in d) > 0 then return; end if;
  novo := replace(d, $q$v_qtd text; v_itens integer;$q$, $q$v_qtd text; v_itens integer; v_prev text;$q$);
  novo := replace(novo, $q$  if v_pag then
    if ord.id is null$q$, $q$  if v_toque > 1 and f.ancora_em is not null
     and p_agora > f.ancora_em + make_interval(mins => case v_toque when 2 then 1440 else 2880 end) + interval '24 hours' then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'toque_atrasado');
  end if;
  select x.status into v_prev from public.followup_fila x
   where x.chave = regexp_replace(f.regra_codigo, '[0-9]$', (v_toque - 1)::text) || ':' || split_part(f.chave, ':', 2);
  if v_toque = 2 and v_prev in ('pendente', 'reservado') then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'toque_anterior_na_fila');
  end if;
  if v_toque = 3 and v_prev is distinct from 'enviado' then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'sem_toque_2'); /* lote6_sequencia */
  end if;

  if v_pag then
    if ord.id is null$q$);
  if position('lote6_sequencia' in novo) = 0 or position('v_prev text;' in novo) = 0 then raise exception 'patch followup_montar_rec (lote 6) não aplicou'; end if;
  execute novo;
end $mig$;
