-- Lote C: fila "Ligar agora" (clientes quentes travados no funil) e contexto do cálculo manual de frete na conversa.
-- Aditiva e idempotente. Não mexe no WF2, nos workflows do n8n nem no atendimento automático da Laura.
set lock_timeout = '5s';

-- 1) Histórico das ações da fila (nada é apagado; a fila só esconde o que já foi tratado) --------------------------------
create table if not exists public.ligacao_fila_acoes (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  conversation_id uuid references public.conversations(id) on delete set null,
  contact_id uuid references public.contacts(id) on delete set null,
  categoria text not null check (categoria in ('aguardando_pagamento', 'parado_arte', 'orcamento_quente')),
  acao text not null check (acao in ('ligou_retornar', 'reativado', 'descartado')),
  adiar_ate timestamptz,
  nota text,
  por uuid,
  criado_em timestamptz not null default now()
);
create index if not exists ligacao_fila_acoes_order_idx on public.ligacao_fila_acoes (order_id, criado_em desc);
alter table public.ligacao_fila_acoes enable row level security;
drop policy if exists ligacao_fila_acoes_staff_select on public.ligacao_fila_acoes;
create policy ligacao_fila_acoes_staff_select on public.ligacao_fila_acoes for select to authenticated using (private.is_staff());
revoke all on public.ligacao_fila_acoes from anon, authenticated;
grant select on public.ligacao_fila_acoes to authenticated;

-- 2) Lista da fila ----------------------------------------------------------------------------------------------------------
-- Categorias (prioridade 1 a 3):
--  aguardando_pagamento: pedido em Aguardando pagamento, não pago, parado há 30 min ou mais.
--  parado_arte: padrão Duarte (orçamento aceito, arte pedida ou prévia pendente, cliente calado há 2 h ou mais).
--  orcamento_quente: orçamento enviado nas últimas 72 h, sem arte pedida, cliente calado há 3 h ou mais.
-- Higiene: pago, perdido, excluído/cancelado/arquivado, teste, opt-out (total ou de promoções), luto, cliente que encerrou,
-- quem pagou nas últimas 24 h, atendente falou com o cliente nas últimas 4 h e itens já tratados na própria fila.
create or replace function public.ligar_agora_listar()
returns table (
  categoria text, prioridade integer, order_id uuid, conversation_id uuid, contact_id uuid, nome text, telefone text,
  titulo text, item_principal text, quantidade numeric, itens integer, total numeric, etapa text, numero_orcamento text,
  parado_desde timestamptz, horas_parado numeric, ultima_msg_cliente timestamptz, ultima_msg_equipe timestamptz,
  ligacoes integer, ultima_acao text, ultima_acao_em timestamptz
)
language plpgsql
stable
security definer
set search_path = ''
as $$
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  return query
  with base as (
    select o.id as oid, o.conversation_id as cid, o.contact_id as ctid, o.title, o.stage,
           coalesce(o.stage_entered_at, o.updated_at, o.created_at) as desde,
           c.name, c.wa_id, cv.last_inbound_at as ult_cli,
           case
             when o.stage = 'aguardando_pagamento' then 'aguardando_pagamento'
             when o.stage = 'arte_sem_pagamento' or (o.arte_sem_pagamento_pedida_em is not null and o.stage in ('novo', 'cotando')) then 'parado_arte'
             when o.stage in ('novo', 'cotando') and exists (
               select 1 from public.orcamentos q
                where q.order_id = o.id and q.status = 'enviado' and coalesce(q.pdf_enviado_em, q.criado_em) > now() - interval '72 hours'
             ) then 'orcamento_quente'
           end as cat
      from public.orders o
      join public.contacts c on c.id = o.contact_id
      join public.conversations cv on cv.id = o.conversation_id
     where o.excluido_em is null and o.cancelado_em is null and o.arquivado_em is null
       and not coalesce(o.teste, false) and not coalesce(c.is_teste, false)
       and o.payment_status is distinct from 'aprovado'
       and o.stage in ('novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento')
       and coalesce(c.status_lead, '') <> 'perdido'
       and not coalesce(c.optout, false)
       and c.marketing_consent is distinct from 'opted_out'
       and not exists (select 1 from public.marketing_suppressions s where s.wa_id = c.wa_id)
  ), filtrada as (
    select b.* from base b
     where b.cat is not null
       and coalesce(b.desde, now()) > now() - interval '10 days'
       and (b.ult_cli is null or b.ult_cli < now() - case b.cat when 'aguardando_pagamento' then interval '30 minutes'
                                                               when 'parado_arte' then interval '2 hours' else interval '3 hours' end)
       and b.desde < now() - interval '30 minutes'
       and not private.l5_conversa_luto(b.cid)
       and not private.cliente_encerrado(b.cid)
       and not exists (select 1 from public.orders p where p.contact_id = b.ctid and p.id <> b.oid and p.excluido_em is null and p.cancelado_em is null
                          and (p.payment_status = 'aprovado' or p.stage in ('pago', 'arte', 'prova', 'producao', 'pronto', 'pronto_envio'))
                          and coalesce(p.paid_at, p.payment_confirmed_at, p.updated_at) > now() - interval '24 hours')
       and not exists (select 1 from public.messages m where m.conversation_id = b.cid and m.direction = 'out' and m.sent_by is not null
                          and m.deleted_at is null and m.created_at > now() - interval '4 hours')
  ), enriquecida as (
    select f.*, it.item_principal, it.qtd, it.n_itens, coalesce(fin.total, 0)::numeric as total_pedido,
           (select q.numero::text from public.orcamentos q where q.order_id = f.oid and q.status <> 'cancelado' order by q.criado_em desc limit 1) as num_orc,
           (select max(m.created_at) from public.messages m where m.conversation_id = f.cid and m.direction = 'out' and m.deleted_at is null) as ult_eq,
           (select count(*)::integer from public.ligacao_fila_acoes a where a.order_id = f.oid and a.acao = 'ligou_retornar') as n_lig,
           ua.acao as ua_acao, ua.criado_em as ua_em, ua.adiar_ate as ua_adiar
      from filtrada f
      left join lateral (
        select i.description as item_principal, i.qty as qtd, count(*) over () as n_itens
          from public.order_items i where i.order_id = f.oid order by i.created_at, i.id limit 1
      ) it on true
      left join public.order_financials fin on fin.order_id = f.oid
      left join lateral (
        select a.acao, a.criado_em, a.adiar_ate from public.ligacao_fila_acoes a where a.order_id = f.oid order by a.criado_em desc limit 1
      ) ua on true
  ), visivel as (
    select e.* from enriquecida e
     where coalesce(e.ua_acao, '') <> 'descartado'
       and (e.ua_adiar is null or e.ua_adiar <= now())
  ), unica as (
    select distinct on (v.ctid) v.*,
           case v.cat when 'aguardando_pagamento' then 1 when 'parado_arte' then 2 else 3 end as rk
      from visivel v
     order by v.ctid, case v.cat when 'aguardando_pagamento' then 1 when 'parado_arte' then 2 else 3 end, v.total_pedido desc, v.desde asc
  )
  select u.cat, u.rk, u.oid, u.cid, u.ctid, u.name, u.wa_id, u.title, u.item_principal, u.qtd, coalesce(u.n_itens, 0)::integer,
         u.total_pedido, u.stage, u.num_orc, u.desde, round(extract(epoch from (now() - u.desde)) / 3600.0, 1),
         u.ult_cli, u.ult_eq, u.n_lig, u.ua_acao, u.ua_em
    from unica u
   order by u.rk, u.total_pedido desc, u.desde asc;
end;
$$;
revoke all on function public.ligar_agora_listar() from public, anon;
grant execute on function public.ligar_agora_listar() to authenticated, service_role;

-- 3) Registro das ações da fila ---------------------------------------------------------------------------------------------
create or replace function public.ligar_agora_registrar(p_order uuid, p_categoria text, p_acao text, p_horas integer default 24, p_nota text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare o public.orders%rowtype; v_adiar timestamptz; v_id uuid;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_acao not in ('ligou_retornar', 'reativado', 'descartado') then
    return jsonb_build_object('ok', false, 'mensagem', 'Ação inválida.');
  end if;
  if p_categoria not in ('aguardando_pagamento', 'parado_arte', 'orcamento_quente') then
    return jsonb_build_object('ok', false, 'mensagem', 'Categoria inválida.');
  end if;
  select * into o from public.orders where id = p_order;
  if not found then return jsonb_build_object('ok', false, 'mensagem', 'Pedido não encontrado.'); end if;
  v_adiar := case p_acao
    when 'ligou_retornar' then now() + make_interval(hours => least(greatest(coalesce(p_horas, 24), 1), 168))
    when 'reativado' then now() + interval '48 hours'
    else null end;
  insert into public.ligacao_fila_acoes (order_id, conversation_id, contact_id, categoria, acao, adiar_ate, nota, por)
  values (o.id, o.conversation_id, o.contact_id, p_categoria, p_acao, v_adiar, left(nullif(trim(coalesce(p_nota, '')), ''), 500), auth.uid())
  returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id, 'adiar_ate', v_adiar);
end;
$$;
revoke all on function public.ligar_agora_registrar(uuid, text, text, integer, text) from public, anon;
grant execute on function public.ligar_agora_registrar(uuid, text, text, integer, text) to authenticated, service_role;

-- 4) Contexto do cálculo manual de frete (itens, valor, CEP salvo e embalagem do pedido ativo da conversa) ---------------------
-- Mesmo critério de public.verificar_frete_conversa para escolher o pedido; a embalagem vem do catálogo (nunca devolve custo nem SKU).
create or replace function public.frete_manual_contexto(p_conversation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_orc record; v_ct record; v_itens jsonb := '[]'::jsonb; v_pacotes jsonb := '[]'::jsonb; v_ok boolean := true;
  v_tem_pedido boolean := false; it record; c record; d numeric[]; v_lotes integer; v_dobras integer;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select ct.name, ct.cep, ct.bairro, ct.municipio, ct.uf into v_ct
    from public.conversations cv join public.contacts ct on ct.id = cv.contact_id where cv.id = p_conversation;
  select o.id, o.numero, o.total, o.status, ord.stage, coalesce(ord.payment_status = 'aprovado', false) as pago
    into v_orc
    from public.orcamentos o left join public.orders ord on ord.id = o.order_id
   where o.conversation_id = p_conversation and o.status <> 'cancelado'
     and (ord.id is null or (ord.excluido_em is null and ord.cancelado_em is null and ord.stage <> 'entregue'))
   order by coalesce(ord.payment_status = 'aprovado', false) desc, o.criado_em desc limit 1;
  if found then
    v_tem_pedido := true;
    for it in select i.sku, greatest(coalesce(i.quantidade, 1), 1) as quantidade from public.orcamento_itens i where i.orcamento_id = v_orc.id and i.sku is not null loop
      v_itens := v_itens || jsonb_build_array(jsonb_build_object('sku', it.sku, 'quantidade', it.quantidade));
      v_lotes := least(it.quantidade, 100)::integer;
      select cat.peso_frete_kg, cat.embalagem_cm, cat.categoria into c from public.catalogo cat where cat.sku = it.sku;
      d := null;
      if c.embalagem_cm ~ '^\s*[0-9]+([.,][0-9]+)?\s*[xX]\s*[0-9]+([.,][0-9]+)?\s*[xX]\s*[0-9]+([.,][0-9]+)?\s*$' then
        select array_agg(replace(x, ',', '.')::numeric order by replace(x, ',', '.')::numeric)
          into d from regexp_split_to_table(regexp_replace(c.embalagem_cm, '\s', '', 'g'), '[xX]') x;
      end if;
      if d is not null and d[3] > 100 and c.categoria = 'CORDÕES' then
        v_dobras := ceil(d[3] / 100)::integer; d := array[d[1] * v_dobras, d[2], ceil(d[3] / v_dobras)];
      end if;
      if d is null or coalesce(c.peso_frete_kg, 0) <= 0 then v_ok := false; continue; end if;
      v_pacotes := v_pacotes || jsonb_build_array(jsonb_build_object(
        'peso_kg', round(c.peso_frete_kg * v_lotes, 3), 'altura_cm', d[1] * v_lotes, 'largura_cm', d[2], 'comprimento_cm', d[3]));
    end loop;
    if jsonb_array_length(v_itens) = 0 then v_ok := false; end if;
  end if;
  return jsonb_build_object(
    'contato', jsonb_build_object('nome', v_ct.name, 'cep', v_ct.cep, 'bairro', v_ct.bairro, 'cidade', v_ct.municipio, 'uf', v_ct.uf),
    'pedido', case when v_tem_pedido then jsonb_build_object('numero', v_orc.numero, 'valor', v_orc.total, 'etapa', v_orc.stage, 'pago', v_orc.pago, 'itens', v_itens) end,
    'pacotes', case when v_tem_pedido and v_ok then v_pacotes end,
    'pacotes_ok', v_tem_pedido and v_ok
  );
end;
$$;
revoke all on function public.frete_manual_contexto(uuid) from public, anon;
grant execute on function public.frete_manual_contexto(uuid) to authenticated, service_role;
