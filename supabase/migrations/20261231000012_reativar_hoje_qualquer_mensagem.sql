-- "Reativar de hoje": conversa de hoje = QUALQUER mensagem (do cliente ou nossa, inclusive follow-up da Laura) desde 00:00
-- de Brasília, com a janela de 24 h ainda aberta. Antes exigia que o cliente tivesse escrito hoje e deixava de fora quem
-- escreveu ontem à noite e a Laura chamou hoje (leads quentes, como Italo e Gabe). Aditiva e idempotente.
drop function if exists public.reativar_hoje_listar();
create or replace function public.reativar_hoje_listar()
returns table (conversation_id uuid, contact_name text, wa_id text, last_inbound_at timestamptz,
               order_id uuid, number int, stage text, title text, total numeric, payment_link text, laura_hoje boolean, perfil text)
language sql stable security definer set search_path = public, private
as $$
  select conv.id, c.name, c.wa_id, conv.last_inbound_at, ao.id, ao.number, ao.stage, ao.title, coalesce(f.total, 0), ao.payment_link,
         (private.proativas_hoje(c.id) > 0),
         left(
           coalesce(
             nullif(concat_ws(' · ',
               nullif(btrim(c.company), ''),
               nullif(btrim(regexp_replace(coalesce((regexp_match(conv.summary, 'Produto:[[:space:]]*([^' || chr(10) || ']+)'))[1], ''), '[.[:space:]]+$', '')), ''),
               nullif(btrim(regexp_replace(coalesce((regexp_match(conv.summary, 'Status:[[:space:]]*([^' || chr(10) || ']+)'))[1], ''), '[.[:space:]]+$', '')), '')
             ), ''),
             nullif(concat_ws(' · ', nullif(btrim(c.company), ''), nullif(btrim(ao.title), '')), ''),
             'Escreveu: "' || nullif(btrim(ult.corpo), '') || '"',
             'Chamou hoje, sem detalhes ainda'
           ), 150)
    from public.conversations conv
    join public.contacts c on c.id = conv.contact_id
    left join lateral (
      select o.* from public.orders o
       where o.contact_id = c.id and o.conversation_id = conv.id and o.excluido_em is null and o.cancelado_em is null and o.arquivado_em is null
         and coalesce(o.teste, false) = false and o.payment_status = 'pendente'
         and o.stage in ('cotando', 'arte_sem_pagamento', 'aguardando_pagamento')
         and (o.stage <> 'cotando' or exists (select 1 from public.orcamentos oc where oc.order_id = o.id and oc.status in ('enviado', 'expirado')))
       order by case o.stage when 'aguardando_pagamento' then 0 when 'arte_sem_pagamento' then 1 else 2 end, o.created_at desc
       limit 1
    ) ao on true
    left join public.order_financials f on f.order_id = ao.id
    left join lateral (
      select left(m.body, 90) as corpo from public.messages m
       where m.conversation_id = conv.id and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null and nullif(btrim(m.body), '') is not null
       order by m.created_at desc limit 1
    ) ult on true
   where private.is_staff()
     and (
       (conv.last_inbound_at is not null and conv.last_inbound_at + interval '24 hours' > now())
       or (conv.ad_window_until is not null and conv.ad_window_until > now())
     )
     and exists (
       select 1 from public.messages mh
        where mh.conversation_id = conv.id and mh.deleted_at is null
          and (mh.created_at at time zone 'America/Sao_Paulo')::date = (now() at time zone 'America/Sao_Paulo')::date
     )
     and c.status_lead <> 'perdido'
     and not coalesce(c.optout, false) and c.marketing_consent <> 'opted_out'
     and not private.contato_ja_pagou(c.id)
     and private.reativacoes_hoje(c.id) = 0
     and not exists (select 1 from public.numeros_teste n where right(n.telefone, 10) = right(c.wa_id, 10))
   order by conv.last_inbound_at asc nulls last;
$$;
revoke all on function public.reativar_hoje_listar() from public, anon;
grant execute on function public.reativar_hoje_listar() to authenticated;
