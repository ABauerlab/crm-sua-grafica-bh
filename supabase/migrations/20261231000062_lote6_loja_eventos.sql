-- Lote 6: funil próprio da loja (loja_eventos) e resumo da aba E-commerce do CRM.
-- Eventos de navegação sem dado pessoal: só sessão anônima, tipo, produto, valor e URL sem query. Não dependem do consentimento do Pixel
-- (não identificam ninguém); com consentimento, reaproveitam o event_id do Pixel/CAPI. Aditiva e idempotente.
set lock_timeout = '5s';

create table if not exists public.loja_eventos (
  id bigint generated always as identity primary key,
  event_id text not null,
  tipo text not null check (tipo in ('page_view', 'add_to_cart', 'begin_checkout', 'purchase')),
  sessao text not null,
  url text,
  ref text,
  valor numeric(12, 2),
  pedido_id uuid references public.orders (id) on delete set null,
  is_teste boolean not null default false,
  criado_em timestamptz not null default now()
);
create unique index if not exists loja_eventos_event_id_uq on public.loja_eventos (event_id);
create index if not exists loja_eventos_tipo_data_idx on public.loja_eventos (tipo, criado_em desc);
create index if not exists loja_eventos_sessao_idx on public.loja_eventos (sessao, criado_em desc);
create index if not exists loja_eventos_pedido_idx on public.loja_eventos (pedido_id) where pedido_id is not null;

alter table public.loja_eventos enable row level security;
drop policy if exists loja_eventos_staff_ler on public.loja_eventos;
create policy loja_eventos_staff_ler on public.loja_eventos for select to authenticated using (private.is_staff());
revoke all on public.loja_eventos from public, anon, authenticated;
grant select on public.loja_eventos to authenticated;

-- Registro público (anon): só page_view, add_to_cart e begin_checkout; purchase nasce no banco. Limite por sessão e global.
create or replace function public.loja_evento_registrar(p_evento jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_tipo text := p_evento ->> 'tipo';
  v_id text := left(p_evento ->> 'event_id', 80);
  v_sessao text := p_evento ->> 'sessao';
  v_valor numeric;
begin
  if v_tipo not in ('page_view', 'add_to_cart', 'begin_checkout') then return jsonb_build_object('ok', false, 'erro', 'tipo_invalido'); end if;
  if v_id is null or v_id !~ '^[A-Za-z0-9._:-]{8,80}$' then return jsonb_build_object('ok', false, 'erro', 'event_id_invalido'); end if;
  if v_sessao is null or v_sessao !~ '^[a-zA-Z0-9-]{16,64}$' then return jsonb_build_object('ok', false, 'erro', 'sessao_invalida'); end if;
  if (select count(*) from public.loja_eventos e where e.sessao = v_sessao and e.criado_em > now() - interval '1 hour') >= 300
     or (select count(*) from public.loja_eventos e where e.criado_em > now() - interval '1 minute') >= 600 then
    return jsonb_build_object('ok', false, 'erro', 'limite');
  end if;
  begin v_valor := least(greatest((p_evento ->> 'valor')::numeric, 0), 1000000); exception when others then v_valor := null; end;
  insert into public.loja_eventos (event_id, tipo, sessao, url, ref, valor)
  values (v_id, v_tipo, v_sessao, left(split_part(split_part(coalesce(p_evento ->> 'url', ''), '?', 1), '#', 1), 300),
          nullif(left(regexp_replace(coalesce(p_evento ->> 'ref', ''), '[^0-9a-f]', '', 'g'), 12), ''), v_valor)
  on conflict (event_id) do nothing;
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.loja_evento_registrar(jsonb) from public;
grant execute on function public.loja_evento_registrar(jsonb) to anon, authenticated, service_role;

-- Marca os eventos de um pedido de teste (sessões do carrinho ligado ao pedido) para fora das métricas.
create or replace function private.loja_eventos_marcar_teste(p_pedido uuid, p_teste boolean)
returns integer language plpgsql security definer set search_path = '' as $$
declare v_n integer;
begin
  update public.loja_eventos e set is_teste = p_teste
   where e.pedido_id = p_pedido
      or e.sessao in (select c.sessao from public.carrinhos_abandonados c where c.pedido_id = p_pedido and c.sessao is not null);
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function private.loja_eventos_marcar_teste(uuid, boolean) from public, anon, authenticated;

-- Purchase nasce no banco quando o pedido do site é pago. Nunca bloqueia o pagamento (falha vira aviso).
create or replace function private.loja_evento_purchase()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_sessao text; v_event text; v_total numeric;
begin
  begin
    if new.payment_status = 'aprovado' and old.payment_status is distinct from 'aprovado' and new.origin_label in ('site', 'ecommerce') then
      select c.sessao into v_sessao from public.carrinhos_abandonados c where c.pedido_id = new.id and c.sessao is not null order by c.atualizado_em desc limit 1;
      select m.event_id into v_event from public.meta_eventos m where m.pedido_id = new.id and m.event_name = 'Purchase' order by m.id desc limit 1;
      select f.total into v_total from public.order_financials f where f.order_id = new.id;
      insert into public.loja_eventos (event_id, tipo, sessao, ref, valor, pedido_id, is_teste)
      values (coalesce(v_event, 'purchase-' || new.id::text), 'purchase', coalesce(v_sessao, 'pedido-' || replace(new.id::text, '-', '')), null, v_total, new.id, coalesce(new.teste, false))
      on conflict (event_id) do nothing;
    end if;
  exception when others then raise warning 'loja_evento_purchase: %', sqlerrm; end;
  return null;
end $$;
revoke all on function private.loja_evento_purchase() from public, anon, authenticated;
drop trigger if exists orders_zz_loja_evento_purchase on public.orders;
create trigger orders_zz_loja_evento_purchase after update of payment_status on public.orders
  for each row execute function private.loja_evento_purchase();

create or replace function private.loja_evento_teste_sincronizar()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  begin perform private.loja_eventos_marcar_teste(new.id, new.teste); exception when others then raise warning 'loja_evento_teste: %', sqlerrm; end;
  return null;
end $$;
revoke all on function private.loja_evento_teste_sincronizar() from public, anon, authenticated;
drop trigger if exists orders_loja_evento_teste on public.orders;
create trigger orders_loja_evento_teste after update of teste on public.orders
  for each row when (new.origin_label in ('site', 'ecommerce') and new.teste is distinct from old.teste)
  execute function private.loja_evento_teste_sincronizar();

-- Resumo da aba E-commerce. Fora: eventos de teste, pedidos de teste e carrinhos de contato de teste.
create or replace function public.ecommerce_resumo(p_de timestamptz default now() - interval '30 days', p_ate timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_vis int; v_car int; v_chk int; v_pag int; v_fat numeric; v_ab jsonb; v_pedidos int;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select count(distinct e.sessao) filter (where e.tipo = 'page_view'),
         count(distinct e.sessao) filter (where e.tipo = 'add_to_cart'),
         count(distinct e.sessao) filter (where e.tipo = 'begin_checkout'),
         count(distinct e.pedido_id) filter (where e.tipo = 'purchase'),
         coalesce(sum(e.valor) filter (where e.tipo = 'purchase'), 0)
    into v_vis, v_car, v_chk, v_pag, v_fat
    from public.loja_eventos e
   where e.criado_em >= p_de and e.criado_em < p_ate and not e.is_teste;
  select count(*) into v_pedidos from public.orders o
   where o.origin_label in ('site', 'ecommerce') and not coalesce(o.teste, false) and o.excluido_em is null and o.created_at >= p_de and o.created_at < p_ate;
  select coalesce(jsonb_agg(x order by x.atualizado_em desc), '[]'::jsonb) into v_ab from (
    select c.id, c.nome, c.whatsapp, c.total, c.status, c.atualizado_em, c.avisado_em,
           coalesce(jsonb_array_length(case when jsonb_typeof(c.itens) = 'array' then c.itens else '[]'::jsonb end), 0) as qtd_itens
      from public.carrinhos_abandonados c
     where c.status in ('aberto', 'avisado') and c.atualizado_em >= p_de and c.atualizado_em < p_ate
       and not exists (select 1 from public.contacts k where k.is_teste and right(k.wa_id, 10) = right(c.whatsapp, 10))
     order by c.atualizado_em desc limit 50) x;
  return jsonb_build_object(
    'de', p_de, 'ate', p_ate, 'visitas', v_vis, 'carrinhos', v_car, 'checkouts', v_chk, 'pagos', v_pag, 'faturamento', v_fat, 'pedidos_criados', v_pedidos,
    'conversao', case when v_vis > 0 then round(v_pag::numeric * 100 / v_vis, 2) else 0 end,
    'abandonados_total', (select count(*) from public.carrinhos_abandonados c where c.status in ('aberto', 'avisado') and c.atualizado_em >= p_de and c.atualizado_em < p_ate),
    'abandonados', v_ab);
end $$;
revoke all on function public.ecommerce_resumo(timestamptz, timestamptz) from public, anon;
grant execute on function public.ecommerce_resumo(timestamptz, timestamptz) to authenticated, service_role;
