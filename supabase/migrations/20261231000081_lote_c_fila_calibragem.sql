-- Lote C (calibragem com dados reais): item principal ignora a linha de frete; dentro da categoria o lead fresco (até 72 h) vem antes do antigo. Aditiva e idempotente.
set lock_timeout = '5s';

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
          from public.order_items i where i.order_id = f.oid and i.description !~* '^\s*frete' order by i.created_at, i.id limit 1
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
  select u.cat, u.rk, u.oid, u.cid, u.ctid, u.name, u.wa_id, u.title, u.item_principal, u.qtd::numeric, coalesce(u.n_itens, 0)::integer,
         u.total_pedido, u.stage, u.num_orc, u.desde, round(extract(epoch from (now() - u.desde)) / 3600.0, 1),
         u.ult_cli, u.ult_eq, u.n_lig, u.ua_acao, u.ua_em
    from unica u
   order by u.rk, (u.desde < now() - interval '72 hours'), u.total_pedido desc, u.desde asc;
end;
$$;
revoke all on function public.ligar_agora_listar() from public, anon;
grant execute on function public.ligar_agora_listar() to authenticated, service_role;
