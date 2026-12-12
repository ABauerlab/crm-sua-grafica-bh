-- Lote 5 (12/12/2026): financeiro real.
-- competência por lançamento, tipo retirada_socio fora das despesas operacionais, gasto Meta real (ad_daily + ad_manual_spend)
-- sem dupla contagem com a categoria manual "Anúncios", três linhas no resumo e filtro competência/caixa.
-- Aditiva e idempotente.
set lock_timeout = '5s';

-- 1) competência (1º dia do mês) e novo tipo
alter table public.financeiro_lancamentos add column if not exists competencia date;

do $$
begin
  if not exists (select 1 from pg_constraint where conrelid = 'public.financeiro_lancamentos'::regclass and conname = 'financeiro_lancamentos_competencia_check') then
    alter table public.financeiro_lancamentos add constraint financeiro_lancamentos_competencia_check
      check (competencia is null or extract(day from competencia) = 1);
  end if;
  -- tipo: receita | despesa | retirada_socio
  if exists (select 1 from pg_constraint c where c.conrelid = 'public.financeiro_lancamentos'::regclass and c.contype = 'c'
              and pg_get_constraintdef(c.oid) ilike '%tipo%' and pg_get_constraintdef(c.oid) not ilike '%retirada_socio%') then
    alter table public.financeiro_lancamentos drop constraint if exists financeiro_lancamentos_tipo_check;
  end if;
  if not exists (select 1 from pg_constraint c where c.conrelid = 'public.financeiro_lancamentos'::regclass and pg_get_constraintdef(c.oid) ilike '%retirada_socio%') then
    alter table public.financeiro_lancamentos add constraint financeiro_lancamentos_tipo_check
      check (tipo = any (array['receita', 'despesa', 'retirada_socio']));
  end if;
end $$;

-- 2) auditoria das mudanças de classificação
create table if not exists public.financeiro_lancamentos_log (
  id uuid primary key default gen_random_uuid(),
  lancamento_id uuid not null,
  em timestamptz not null default now(),
  por uuid default auth.uid(),
  motivo text,
  antes jsonb not null,
  depois jsonb not null
);
alter table public.financeiro_lancamentos_log enable row level security;
drop policy if exists financeiro_log_admin on public.financeiro_lancamentos_log;
create policy financeiro_log_admin on public.financeiro_lancamentos_log for select to authenticated using (private.is_admin());
revoke all on public.financeiro_lancamentos_log from anon, authenticated;
grant select on public.financeiro_lancamentos_log to authenticated;

-- 3) gatilho: normaliza a competência, converte pró-labore em retirada e audita a mudança
create or replace function private.financeiro_lancamento_normalizar() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  -- pró-labore e distribuição de lucro nunca são despesa operacional
  if new.tipo = 'despesa' and new.categoria ilike 'sal_rios e pr_-labore' then
    new.tipo := 'retirada_socio';
    new.categoria := 'Pró-labore';
  end if;
  new.competencia := coalesce(date_trunc('month', new.competencia::timestamp)::date, date_trunc('month', new.data::timestamp)::date);
  if tg_op = 'UPDATE' then
    if (old.tipo, old.categoria, old.competencia, old.valor, old.data) is distinct from (new.tipo, new.categoria, new.competencia, new.valor, new.data) then
      insert into public.financeiro_lancamentos_log (lancamento_id, motivo, antes, depois)
      values (new.id, nullif(current_setting('app.motivo', true), ''),
              jsonb_build_object('tipo', old.tipo, 'categoria', old.categoria, 'competencia', old.competencia, 'valor', old.valor, 'data', old.data),
              jsonb_build_object('tipo', new.tipo, 'categoria', new.categoria, 'competencia', new.competencia, 'valor', new.valor, 'data', new.data));
    end if;
  end if;
  return new;
end $$;
revoke all on function private.financeiro_lancamento_normalizar() from public, anon, authenticated;

drop trigger if exists financeiro_lancamento_normalizar on public.financeiro_lancamentos;
create trigger financeiro_lancamento_normalizar before insert or update on public.financeiro_lancamentos
  for each row execute function private.financeiro_lancamento_normalizar();

-- 4) preenche o que já existe (competência = mês da data) e reclassifica o pró-labore de R$ 2.000 (auditado)
update public.financeiro_lancamentos set competencia = date_trunc('month', data::timestamp)::date where competencia is null;

select set_config('app.motivo', 'Lote 5: pró-labore deixa de ser despesa operacional; competência novembro (Salário 11/26)', true);
update public.financeiro_lancamentos
   set tipo = 'retirada_socio', categoria = 'Pró-labore', competencia = date '2026-11-01'
 where id = '8a0f0a66-4a35-4ae0-900c-9177d3de91f9' and tipo = 'despesa' and categoria = 'Salários e pró-labore';

-- 5) o saldo do caixa continua descontando as retiradas
do $$
declare v_def text; v_proc text;
begin
  foreach v_proc in array array['public.financeiro_painel()', 'public.financeiro_saldo_manual()'] loop
    v_def := pg_get_functiondef(v_proc::regprocedure);
    if v_def not like '%retirada_socio%' then
      v_def := replace(v_def, 'filter (where tipo = ''despesa'')', 'filter (where tipo in (''despesa'', ''retirada_socio''))');
      execute v_def;
    end if;
  end loop;
end $$;

-- 6) agregado dos lançamentos em um intervalo, com a regra anti dupla contagem dos anúncios
create or replace function private.financeiro_agregado(p_de date, p_ate date, p_base text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_rec numeric; v_desp numeric; v_ret numeric; v_meta numeric; v_man numeric; v_ign numeric; v_fallback numeric; v_meses date[];
begin
  p_base := case when p_base = 'caixa' then 'caixa' else 'competencia' end;
  -- meses com gasto real de anúncios (ad_daily + ad_manual_spend)
  select coalesce(array_agg(mes), array[]::date[]) into v_meses from (
    select mes from (
      select date_trunc('month', day::timestamp)::date mes, spend v from public.ad_daily where day between p_de and p_ate
      union all
      select date_trunc('month', day::timestamp)::date, amount from public.ad_manual_spend where day between p_de and p_ate) q
    group by mes having sum(v) > 0) m;
  select coalesce(sum(spend), 0) into v_meta from public.ad_daily where day between p_de and p_ate;
  select coalesce(sum(amount), 0) into v_man from public.ad_manual_spend where day between p_de and p_ate;

  with l as (
    select tipo, categoria, valor,
           case when p_base = 'competencia' then coalesce(competencia, date_trunc('month', data::timestamp)::date) else date_trunc('month', data::timestamp)::date end ref_mes
      from public.financeiro_lancamentos
     where origem = 'manual'
       and case when p_base = 'competencia'
                then coalesce(competencia, date_trunc('month', data::timestamp)::date) between date_trunc('month', p_de::timestamp)::date and date_trunc('month', p_ate::timestamp)::date
                else data between p_de and p_ate end)
  select coalesce(sum(valor) filter (where tipo = 'receita'), 0),
         coalesce(sum(valor) filter (where tipo = 'despesa'), 0),
         coalesce(sum(valor) filter (where tipo = 'retirada_socio'), 0),
         coalesce(sum(valor) filter (where tipo = 'despesa' and categoria ilike 'an_ncios'
                                       and ref_mes = any (v_meses)), 0),
         coalesce(sum(valor) filter (where tipo = 'despesa' and categoria ilike 'an_ncios'
                                       and not (ref_mes = any (v_meses))), 0)
    into v_rec, v_desp, v_ret, v_ign, v_fallback from l;

  return jsonb_build_object('receitas', v_rec, 'despesas', v_desp - v_ign, 'retiradas', v_ret,
    'anuncios', jsonb_build_object('meta_real', v_meta, 'manual_extra', v_man, 'lancamentos_ignorados', v_ign, 'lancamentos_sem_meta', v_fallback,
                                   'total', v_meta + v_man));
end $$;
revoke all on function private.financeiro_agregado(date, date, text) from public, anon, authenticated;

-- 7) resumo com três linhas (lucro operacional, retiradas, resultado após retiradas) e filtro competência/caixa
create or replace function public.financeiro_resumo(p_de date, p_ate date, p_base text)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_ped jsonb; v_cat jsonb; v_mes jsonb; v_lucro numeric; v_ag jsonb; v_base text; v_oper numeric; v_ret numeric; v_ads numeric;
begin
  if not private.is_admin() then raise exception 'sem_permissao'; end if;
  v_base := case when p_base = 'caixa' then 'caixa' else 'competencia' end;
  select jsonb_build_object('pedidos', count(*), 'faturamento', coalesce(sum(f.total), 0), 'custo', coalesce(sum(f.cost), 0),
         'impostos', coalesce(sum(case when o.nf_emitida then f.tax else 0 end), 0), 'taxas', coalesce(sum(f.fee), 0),
         'lucro', coalesce(sum(f.net_profit + case when o.nf_emitida then 0 else f.tax end), 0),
         'sem_nota', count(*) filter (where not o.nf_emitida))
    into v_ped
    from public.orders o join public.order_financials f on f.order_id = o.id
   where o.payment_status = 'aprovado' and coalesce(o.teste, false) = false
     and (coalesce(o.paid_at, o.created_at) at time zone 'America/Sao_Paulo')::date between p_de and p_ate;
  v_lucro := (v_ped ->> 'lucro')::numeric;
  v_ag := private.financeiro_agregado(p_de, p_ate, v_base);
  v_ads := (v_ag #>> '{anuncios,total}')::numeric;
  -- se o mês não tem gasto real, os lançamentos manuais de Anúncios continuam valendo (já estão nas despesas)
  v_oper := v_lucro + (v_ag ->> 'receitas')::numeric - (v_ag ->> 'despesas')::numeric - v_ads;
  v_ret := (v_ag ->> 'retiradas')::numeric;

  select coalesce(jsonb_agg(jsonb_build_object('categoria', categoria, 'tipo', tipo, 'total', t) order by t desc), '[]'::jsonb)
    into v_cat from (select categoria, tipo, sum(valor) t from public.financeiro_lancamentos
                      where origem = 'manual'
                        and case when v_base = 'competencia'
                                 then coalesce(competencia, date_trunc('month', data::timestamp)::date) between date_trunc('month', p_de::timestamp)::date and date_trunc('month', p_ate::timestamp)::date
                                 else data between p_de and p_ate end
                      group by categoria, tipo) q;

  select coalesce(jsonb_agg(jsonb_build_object('mes', m, 'lucro_pedidos', lp, 'receitas', (a ->> 'receitas')::numeric,
            'despesas', (a ->> 'despesas')::numeric + (a #>> '{anuncios,total}')::numeric, 'retiradas', (a ->> 'retiradas')::numeric) order by m), '[]'::jsonb)
    into v_mes from (
      select to_char(x.mes, 'YYYY-MM') m,
             coalesce((select sum(f.net_profit + case when o.nf_emitida then 0 else f.tax end) from public.orders o join public.order_financials f on f.order_id = o.id
                        where o.payment_status = 'aprovado' and coalesce(o.teste, false) = false
                          and date_trunc('month', (coalesce(o.paid_at, o.created_at) at time zone 'America/Sao_Paulo')) = x.mes), 0) lp,
             private.financeiro_agregado(x.mes::date, (x.mes + interval '1 month - 1 day')::date, v_base) a
        from generate_series(date_trunc('month', p_ate::timestamp) - interval '5 months', date_trunc('month', p_ate::timestamp), interval '1 month') x(mes)) z;

  return jsonb_build_object('base', v_base, 'pedidos', v_ped,
    'manual', jsonb_build_object('receitas', (v_ag ->> 'receitas')::numeric, 'despesas', (v_ag ->> 'despesas')::numeric),
    'anuncios', v_ag -> 'anuncios',
    'categorias', v_cat, 'meses', v_mes,
    'lucro_operacional', v_oper, 'retiradas', v_ret, 'resultado_apos_retiradas', v_oper - v_ret,
    'resultado', v_oper);
end $$;

-- a chamada antiga de 2 argumentos segue valendo (competência)
create or replace function public.financeiro_resumo(p_de date, p_ate date)
returns jsonb language sql stable security definer set search_path = '' as $$
  select public.financeiro_resumo(p_de, p_ate, 'competencia')
$$;

revoke all on function public.financeiro_resumo(date, date, text) from public, anon;
revoke all on function public.financeiro_resumo(date, date) from public, anon;
grant execute on function public.financeiro_resumo(date, date, text) to authenticated, service_role;
grant execute on function public.financeiro_resumo(date, date) to authenticated, service_role;
