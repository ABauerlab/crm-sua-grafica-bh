-- Lote B: as listas de reativação deixam de esconder (ou mandar sem link) pedido em aguardando pagamento só porque orders.payment_link está
-- vazio. O link vem do token do pedido (private.link_pagar_url). Aditiva e idempotente; o corpo é o mesmo das listas anteriores.
set lock_timeout = '5s';

create or replace function public.pagamentos_pendentes_reativar_listar()
returns table(order_id uuid, conversation_id uuid, number integer, contact_name text, wa_id text, stage text, title text, total numeric, payment_link text, motivo_perda text, marketing_consent text, janela_aberta boolean, created_at timestamptz, dias_aberto integer, ultima_reativacao_em timestamptz, idade_horas numeric, proativa_hoje boolean, total_reativacoes integer, lembrete_params jsonb)
language sql stable set search_path to 'public', 'private' as $function$
  with base as (
    select
      o.id as oid, o.conversation_id as cid, o.number as num, c.name as cname, c.wa_id as wa, o.stage as stg, o.title as ttl,
      coalesce(f.total, 0) as tot, coalesce(o.payment_link, case when o.checkout_token is not null then 'https://suagraficabh.com.br/pagar/' || o.checkout_token end) as plink, o.motivo_perda as mperda, c.marketing_consent as mk,
      ((conv.last_inbound_at is not null and conv.last_inbound_at + interval '24 hours' > now())
        or (conv.ad_window_until is not null and conv.ad_window_until > now())) as janela,
      o.created_at as criado, (current_date - o.created_at::date)::int as dias, ult.enviado_em as ult, ult.n as nrea,
      coalesce((select extract(epoch from (now() - coalesce(oc.pdf_enviado_em, oc.criado_em))) / 3600
                  from public.orcamentos oc where oc.order_id = o.id order by oc.criado_em desc limit 1),
               extract(epoch from (now() - o.created_at)) / 3600)::numeric as idade,
      private.proativas_hoje(o.contact_id) >= 1 as hoje,
      private.lembrete_params_do_pedido(o.id) as lembrete,
      row_number() over (partition by o.contact_id order by case o.stage when 'aguardando_pagamento' then 0 when 'cotando' then 1 else 2 end, o.created_at desc) as rn
    from public.orders o
    join public.contacts c on c.id = o.contact_id
    join public.conversations conv on conv.id = o.conversation_id
    left join public.order_financials f on f.order_id = o.id
    left join lateral (select max(r.enviado_em) as enviado_em, count(*)::int as n from public.reativacoes_enviadas r where r.order_id = o.id) ult on true
    where private.is_staff()
      and o.conversation_id is not null and o.excluido_em is null and o.cancelado_em is null and o.arquivado_em is null
      and o.created_at::date < current_date
      and not coalesce(c.optout, false) and c.marketing_consent <> 'opted_out'
      and not private.contato_ja_pagou(o.contact_id)
      and (
        (o.stage = 'aguardando_pagamento' and o.payment_status = 'pendente' and (o.payment_link is not null or o.checkout_token is not null))
        or (o.stage = 'cotando' and exists (select 1 from public.orcamentos oc where oc.order_id = o.id and oc.status in ('enviado', 'expirado')))
        or (o.stage = 'perdido')
      )
  )
  select oid, cid, num, cname, wa, stg, ttl, tot, plink, mperda, mk, janela, criado, dias, ult, round(idade, 1), hoje, coalesce(nrea, 0), lembrete
    from base where rn = 1 order by criado asc;
$function$;

create or replace function public.reativar_hoje_listar()
returns table(conversation_id uuid, contact_name text, wa_id text, last_inbound_at timestamptz, order_id uuid, number integer, stage text, title text, total numeric, payment_link text, laura_hoje boolean, perfil text)
language sql stable security definer set search_path to 'public', 'private' as $function$
  select conv.id, c.name, c.wa_id, conv.last_inbound_at, ao.id, ao.number, ao.stage, ao.title, coalesce(f.total, 0), coalesce(ao.payment_link, case when ao.checkout_token is not null then 'https://suagraficabh.com.br/pagar/' || ao.checkout_token end),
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
$function$;
