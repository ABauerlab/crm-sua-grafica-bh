-- Botão "Reativar de hoje" no Kanban: mensagem personalizada, em texto livre, para as conversas de HOJE com pedido
-- ainda não pago, aproveitando a janela de 24 h aberta. Ninguém é incomodado: pulam perdidos, quem encerrou ou disse
-- que volta, opt-out, quem já pagou (hoje ou antes) e quem já recebeu proativa hoje. Aditiva e idempotente.

-- quem já pagou algum pedido (hoje ou antes)
create or replace function private.contato_ja_pagou(p_contact uuid) returns boolean
language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.orders o
     where o.contact_id = p_contact and o.excluido_em is null and o.cancelado_em is null
       and (o.payment_status = 'aprovado' or o.stage in ('pago', 'arte', 'prova', 'producao', 'pronto', 'entregue', 'recompra'))
       and o.stage <> 'perdido'
  );
$$;
revoke execute on function private.contato_ja_pagou(uuid) from public, anon;
grant execute on function private.contato_ja_pagou(uuid) to authenticated, service_role;

-- trava no servidor (vale para toda reativação manual): encerrado e já pagou nunca recebem
create or replace function public.reativacao_reservar(p_order uuid, p_conversation uuid, p_template text, p_canal text, p_por uuid default null)
 returns jsonb language plpgsql security definer set search_path to ''
as $f$
declare o public.orders%rowtype; v_idade numeric; v_id uuid;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order;
  if not found or o.conversation_id is null or o.conversation_id <> p_conversation then
    return jsonb_build_object('ok', false, 'motivo', 'pedido_inexistente', 'mensagem', 'Pedido não encontrado para esta conversa.');
  end if;
  perform pg_advisory_xact_lock(hashtext('proativa:' || o.contact_id::text));
  if private.contato_bloqueado_proativo(o.contact_id) then
    return jsonb_build_object('ok', false, 'motivo', 'opted_out', 'mensagem', 'Este contato pediu para não receber mensagens. Nenhum envio proativo é permitido.');
  end if;
  if private.contato_ja_pagou(o.contact_id) then
    return jsonb_build_object('ok', false, 'motivo', 'ja_pagou', 'mensagem', 'Este cliente já pagou um pedido. Não enviamos cobrança.');
  end if;
  if private.cliente_encerrado(o.conversation_id) then
    return jsonb_build_object('ok', false, 'motivo', 'cliente_encerrou', 'mensagem', 'O cliente encerrou a conversa ou disse que volta depois. Não vamos incomodar.');
  end if;
  if private.proativas_hoje(o.contact_id) >= 1 then
    return jsonb_build_object('ok', false, 'motivo', 'trava_diaria', 'mensagem', 'Este contato já recebeu uma mensagem proativa hoje. Só 1 por dia, somando follow-ups e reativações.');
  end if;
  if p_template = 'orcamento_pronto' then
    select extract(epoch from (now() - coalesce(oc.pdf_enviado_em, oc.criado_em))) / 3600 into v_idade
      from public.orcamentos oc where oc.order_id = o.id order by oc.criado_em desc limit 1;
    if coalesce(v_idade, extract(epoch from (now() - o.created_at)) / 3600) > 24 then
      return jsonb_build_object('ok', false, 'motivo', 'orcamento_pronto_vencido', 'mensagem', 'O template orcamento_pronto (utilidade) só vale para orçamento com até 24 h. Acima disso, só template de marketing com opt-in.');
    end if;
  end if;
  insert into public.reativacoes_enviadas (order_id, conversation_id, stage, canal, template_name, enviado_por)
  values (o.id, o.conversation_id, o.stage, p_canal, p_template, p_por) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$f$;
revoke execute on function public.reativacao_reservar(uuid, uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.reativacao_reservar(uuid, uuid, text, text, uuid) to service_role;

-- lista: um card por contato, só pedidos de hoje (Brasília), janela aberta, sem pago, sem perdido, sem encerrado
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
       and (o.created_at at time zone 'America/Sao_Paulo')::date = (now() at time zone 'America/Sao_Paulo')::date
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
       and not private.cliente_encerrado(o.conversation_id)
       and private.proativas_hoje(o.contact_id) = 0
       and (o.stage <> 'cotando' or exists (select 1 from public.orcamentos oc where oc.order_id = o.id and oc.status in ('enviado', 'expirado')))
  )
  select oid, cid, num, cname, wa, stg, ttl, tot, plink, criado from base where rn = 1 order by criado asc;
$$;
revoke all on function public.reativar_hoje_listar() from public, anon;
grant execute on function public.reativar_hoje_listar() to authenticated;
