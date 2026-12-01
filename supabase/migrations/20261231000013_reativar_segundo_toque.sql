-- Reativação em duas abas (janela aberta e janela fechada) e SEGUNDO TOQUE diferente do primeiro:
-- quem já recebeu pagamento_pendente/orcamento_pronto e volta a ser elegível (7 dias) recebe o template de utilidade
-- orcamento_lembrete_pedido (produto, quantidade, valor e validade), SÓ se o orçamento ainda estiver válido.
-- Trava no servidor: lembrete só com orçamento válido e no máximo 2 reativações por pedido. Aditiva e idempotente.

-- orçamento válido mais recente do pedido (status enviado e validade no futuro)
create or replace function private.orcamento_valido_do_pedido(p_order uuid) returns uuid
language sql stable security definer set search_path = '' as $$
  select oc.id from public.orcamentos oc
   where oc.order_id = p_order and oc.status = 'enviado' and oc.validade_ate is not null and oc.validade_ate > now()
   order by oc.criado_em desc limit 1;
$$;
revoke execute on function private.orcamento_valido_do_pedido(uuid) from public, anon;
grant execute on function private.orcamento_valido_do_pedido(uuid) to authenticated, service_role;

-- os 6 parâmetros do orcamento_lembrete_pedido (mesmo formato do follow-up automático); nulo se não houver orçamento válido
create or replace function private.lembrete_params_do_pedido(p_order uuid) returns jsonb
language plpgsql stable security definer set search_path = '' as $$
declare v_oc uuid; o public.orcamentos%rowtype; ct public.contacts%rowtype; v_n integer; v_prod text; v_qtd text;
begin
  v_oc := private.orcamento_valido_do_pedido(p_order);
  if v_oc is null then return null; end if;
  select * into o from public.orcamentos where id = v_oc;
  select c.* into ct from public.contacts c join public.orders ord on ord.contact_id = c.id where ord.id = p_order;
  select count(*) into v_n from public.orcamento_itens where orcamento_id = o.id;
  select left(i.descricao, 80), trim(to_char(i.quantidade, 'FM999999990')) into v_prod, v_qtd
    from public.orcamento_itens i where i.orcamento_id = o.id order by i.criado_em limit 1;
  return jsonb_build_array(
    coalesce(private.fu_nome(ct.name), 'você'), private.orcamento_numero(o.numero),
    coalesce(v_prod, 'seu pedido') || case when v_n > 1 then ' e mais ' || (v_n - 1)::text || ' item(ns)' else '' end,
    case when v_n > 1 then 'conforme o orçamento' else coalesce(v_qtd, 'conforme o orçamento') end,
    private.brl(o.total), to_char(o.validade_ate at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24"h"'));
end;
$$;
revoke execute on function private.lembrete_params_do_pedido(uuid) from public, anon;
grant execute on function private.lembrete_params_do_pedido(uuid) to authenticated, service_role;

-- trava de servidor: regras novas para quem tem pedido (as anteriores continuam)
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
  if p_order is null then
    if private.reativacoes_hoje(v_contact) >= 1 then
      return jsonb_build_object('ok', false, 'motivo', 'ja_reativado_hoje', 'mensagem', 'Este contato já foi reativado hoje. Só amanhã, com uma nova conversa.');
    end if;
  else
    if private.proativas_hoje(v_contact) >= 1 then
      return jsonb_build_object('ok', false, 'motivo', 'trava_diaria', 'mensagem', 'Este contato já recebeu uma mensagem proativa hoje. Só 1 por dia, somando follow-ups e reativações.');
    end if;
    if (select count(*) from public.reativacoes_enviadas r where r.order_id = p_order) >= 2 then
      return jsonb_build_object('ok', false, 'motivo', 'limite_reativacoes', 'mensagem', 'Este pedido já recebeu 2 reativações. Para não incomodar, não enviamos uma terceira.');
    end if;
    if p_template = 'orcamento_lembrete_pedido' and private.orcamento_valido_do_pedido(p_order) is null then
      return jsonb_build_object('ok', false, 'motivo', 'orcamento_vencido', 'mensagem', 'O lembrete de orçamento só vale com o orçamento ainda dentro da validade.');
    end if;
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

-- lista dos pagamentos pendentes: passa a trazer quantas reativações o pedido já recebeu e os parâmetros do lembrete
drop function if exists public.pagamentos_pendentes_reativar_listar();
create or replace function public.pagamentos_pendentes_reativar_listar()
returns table (
  order_id uuid, conversation_id uuid, number int, contact_name text, wa_id text, stage text, title text, total numeric,
  payment_link text, motivo_perda text, marketing_consent text, janela_aberta boolean, created_at timestamptz, dias_aberto int,
  ultima_reativacao_em timestamptz, idade_horas numeric, proativa_hoje boolean, total_reativacoes int, lembrete_params jsonb
)
language sql stable security invoker set search_path = public, private
as $$
  with base as (
    select
      o.id as oid, o.conversation_id as cid, o.number as num, c.name as cname, c.wa_id as wa, o.stage as stg, o.title as ttl,
      coalesce(f.total, 0) as tot, o.payment_link as plink, o.motivo_perda as mperda, c.marketing_consent as mk,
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
        (o.stage = 'aguardando_pagamento' and o.payment_status = 'pendente' and o.payment_link is not null)
        or (o.stage = 'cotando' and exists (select 1 from public.orcamentos oc where oc.order_id = o.id and oc.status in ('enviado', 'expirado')))
        or (o.stage = 'perdido')
      )
  )
  select oid, cid, num, cname, wa, stg, ttl, tot, plink, mperda, mk, janela, criado, dias, ult, round(idade, 1), hoje, coalesce(nrea, 0), lembrete
    from base where rn = 1 order by criado asc;
$$;
revoke all on function public.pagamentos_pendentes_reativar_listar() from public, anon;
grant execute on function public.pagamentos_pendentes_reativar_listar() to authenticated;
