-- Correção do "Reativar de hoje": "conversa de hoje" é a que está com a janela de 24 h aberta, não o pedido criado hoje
-- (pedidos de ontem com cliente ativo hoje ficavam de fora). Aditiva e idempotente.

-- lista: um card por contato, conversa de hoje = janela de 24 h aberta (pedido de qualquer data), sem pago, sem perdido
create or replace function public.reativar_hoje_listar()
returns table (order_id uuid, conversation_id uuid, number int, contact_name text, wa_id text, stage text, title text,
               total numeric, payment_link text, created_at timestamptz)
language sql stable security definer set search_path = public, private
as $$
  with base as (
    select o.id as oid, o.conversation_id as cid, o.number as num, c.name as cname, c.wa_id as wa, o.stage as stg,
           o.title as ttl, coalesce(f.total, 0) as tot, o.payment_link as plink, o.created_at as criado,
           row_number() over (partition by o.contact_id order by case o.stage when 'aguardando_pagamento' then 0 when 'arte_sem_pagamento' then 1 else 2 end, o.created_at desc) as rn
      from public.orders o
      join public.contacts c on c.id = o.contact_id
      join public.conversations conv on conv.id = o.conversation_id
      left join public.order_financials f on f.order_id = o.id
     where private.is_staff()
       and o.conversation_id is not null and o.excluido_em is null and o.cancelado_em is null and o.arquivado_em is null
       and coalesce(o.teste, false) = false
       and o.stage in ('cotando', 'arte_sem_pagamento', 'aguardando_pagamento')
       and o.payment_status = 'pendente'
       and (
         (conv.last_inbound_at is not null and conv.last_inbound_at + interval '24 hours' > now())
         or (conv.ad_window_until is not null and conv.ad_window_until > now())
       )
       and c.status_lead <> 'perdido'
       and not coalesce(c.optout, false) and c.marketing_consent <> 'opted_out'
       and not private.contato_ja_pagou(o.contact_id)
       and private.proativas_hoje(o.contact_id) = 0
       and (o.stage <> 'cotando' or exists (select 1 from public.orcamentos oc where oc.order_id = o.id and oc.status in ('enviado', 'expirado')))
  )
  select oid, cid, num, cname, wa, stg, ttl, tot, plink, criado from base where rn = 1 order by criado asc;
$$;
revoke all on function public.reativar_hoje_listar() from public, anon;
grant execute on function public.reativar_hoje_listar() to authenticated;
