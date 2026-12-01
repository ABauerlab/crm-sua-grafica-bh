-- "Reativar de hoje" por CONVERSA: todo cliente com a janela de 24 h aberta (conversou hoje), tenha pedido ou não
-- (muitos só pediram orçamento). Ficam de fora: perdido, opt-out, quem já pagou algum pedido (hoje ou antes),
-- quem já recebeu mensagem proativa hoje e números de teste. Aditiva e idempotente.

-- o histórico de reativações passa a aceitar conversa sem pedido
alter table public.reativacoes_enviadas alter column order_id drop not null;

-- trava de servidor: com ou sem pedido. Sem pedido (p_order nulo) vale a conversa e o contato dela.
create or replace function public.reativacao_reservar(p_order uuid, p_conversation uuid, p_template text, p_canal text, p_por uuid default null)
 returns jsonb language plpgsql security definer set search_path to ''
as $f$
declare o public.orders%rowtype; v_idade numeric; v_id uuid; v_contact uuid; v_stage text;
begin
  if coalesce(auth.role(), '') <> 'service_role' then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_order is null then
    select cv.contact_id into v_contact from public.conversations cv where cv.id = p_conversation;
    if v_contact is null then
      return jsonb_build_object('ok', false, 'motivo', 'conversa_inexistente', 'mensagem', 'Conversa não encontrada.');
    end if;
    if exists (select 1 from public.contacts c where c.id = v_contact and c.status_lead = 'perdido') then
      return jsonb_build_object('ok', false, 'motivo', 'perdido', 'mensagem', 'Este contato está marcado como perdido. Não enviamos reativação.');
    end if;
    v_stage := 'conversa';
  else
    select * into o from public.orders where id = p_order;
    if not found or o.conversation_id is null or o.conversation_id <> p_conversation then
      return jsonb_build_object('ok', false, 'motivo', 'pedido_inexistente', 'mensagem', 'Pedido não encontrado para esta conversa.');
    end if;
    v_contact := o.contact_id;
    v_stage := o.stage;
  end if;
  perform pg_advisory_xact_lock(hashtext('proativa:' || v_contact::text));
  if private.contato_bloqueado_proativo(v_contact) then
    return jsonb_build_object('ok', false, 'motivo', 'opted_out', 'mensagem', 'Este contato pediu para não receber mensagens. Nenhum envio proativo é permitido.');
  end if;
  if private.contato_ja_pagou(v_contact) then
    return jsonb_build_object('ok', false, 'motivo', 'ja_pagou', 'mensagem', 'Este cliente já pagou um pedido. Não enviamos cobrança.');
  end if;
  if private.proativas_hoje(v_contact) >= 1 then
    return jsonb_build_object('ok', false, 'motivo', 'trava_diaria', 'mensagem', 'Este contato já recebeu uma mensagem proativa hoje. Só 1 por dia, somando follow-ups e reativações.');
  end if;
  if p_template = 'orcamento_pronto' and p_order is not null then
    select extract(epoch from (now() - coalesce(oc.pdf_enviado_em, oc.criado_em))) / 3600 into v_idade
      from public.orcamentos oc where oc.order_id = o.id order by oc.criado_em desc limit 1;
    if coalesce(v_idade, extract(epoch from (now() - o.created_at)) / 3600) > 24 then
      return jsonb_build_object('ok', false, 'motivo', 'orcamento_pronto_vencido', 'mensagem', 'O template orcamento_pronto (utilidade) só vale para orçamento com até 24 h. Acima disso, só template de marketing com opt-in.');
    end if;
  end if;
  insert into public.reativacoes_enviadas (order_id, conversation_id, stage, canal, template_name, enviado_por)
  values (p_order, p_conversation, v_stage, p_canal, p_template, p_por) returning id into v_id;
  return jsonb_build_object('ok', true, 'id', v_id);
end;
$f$;
revoke execute on function public.reativacao_reservar(uuid, uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.reativacao_reservar(uuid, uuid, text, text, uuid) to service_role;

-- lista: um card por conversa com janela aberta. Se houver pedido em aberto (não pago), vem junto para personalizar.
drop function if exists public.reativar_hoje_listar();
create or replace function public.reativar_hoje_listar()
returns table (conversation_id uuid, contact_name text, wa_id text, last_inbound_at timestamptz,
               order_id uuid, number int, stage text, title text, total numeric, payment_link text)
language sql stable security definer set search_path = public, private
as $$
  select conv.id, c.name, c.wa_id, conv.last_inbound_at, ao.id, ao.number, ao.stage, ao.title, coalesce(f.total, 0), ao.payment_link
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
   where private.is_staff()
     and (
       (conv.last_inbound_at is not null and conv.last_inbound_at + interval '24 hours' > now())
       or (conv.ad_window_until is not null and conv.ad_window_until > now())
     )
     and c.status_lead <> 'perdido'
     and not coalesce(c.optout, false) and c.marketing_consent <> 'opted_out'
     and not private.contato_ja_pagou(c.id)
     and private.proativas_hoje(c.id) = 0
     and not exists (select 1 from public.numeros_teste n where right(n.telefone, 10) = right(c.wa_id, 10))
   order by conv.last_inbound_at asc nulls last;
$$;
revoke all on function public.reativar_hoje_listar() from public, anon;
grant execute on function public.reativar_hoje_listar() to authenticated;
