-- Trava de valor confirmado (08/12/2026): o PDF e o link só saem para o orçamento cujo TOTAL foi dito ao cliente em texto
-- e depois confirmado. Caso Rodrigo Dunes: duas opções (R$ 144,99 e R$ 181,42), o cliente escolheu a primeira e saiu
-- cobrança de outro valor (R$ 131,99). Aditiva e idempotente; usada por gerar_pdf_orcamento e gerar_link_pagamento.

create or replace function private.valor_br(p numeric)
returns text language sql immutable set search_path = '' as $$
  select 'R$ ' || replace(replace(replace(to_char(p, 'FM999G999G990D00'), ',', '#'), '.', ','), '#', '.');
$$;
revoke all on function private.valor_br(numeric) from public, anon;

-- O total do orçamento foi citado em texto pela Laura nas últimas 12 h?
create or replace function private.total_foi_citado(p_conversation uuid, p_total numeric)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.messages m
     where m.conversation_id = p_conversation and m.direction = 'out' and m.deleted_at is null
       and m.created_at > now() - interval '12 hours'
       and regexp_replace(coalesce(m.body, ''), '\s+', ' ', 'g') ilike '%' || private.valor_br(p_total) || '%');
$$;
revoke all on function private.total_foi_citado(uuid, numeric) from public, anon;

create or replace function public.orcamento_valor_confirmado(p_orcamento uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
declare o record; v_outros integer; v_lista text;
begin
  select id, conversation_id, total, status into o from public.orcamentos where id = p_orcamento;
  if not found or o.conversation_id is null or coalesce(o.total, 0) <= 0 then return jsonb_build_object('permitido', true); end if;
  select count(*), string_agg(private.valor_br(x.total), ' e ' order by x.criado_em)
    into v_outros, v_lista
    from public.orcamentos x
   where x.conversation_id = o.conversation_id and x.id <> o.id and x.total > 0 and x.total <> o.total
     and x.status in ('rascunho', 'enviado') and x.criado_em > now() - interval '12 hours';
  if not private.total_foi_citado(o.conversation_id, o.total) then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
      values (o.conversation_id, 'sistema', 'valor_nao_confirmado_bloqueado', jsonb_build_object('orcamento', p_orcamento, 'total', o.total, 'outros', v_outros), 'bloqueado', 'public.orcamento_valor_confirmado');
    return jsonb_build_object('permitido', false, 'motivo', 'valor_nao_confirmado',
      'orientacao', 'PARE: o valor deste orçamento (' || private.valor_br(o.total) || ') ainda não foi dito ao cliente em texto. Diga o valor total e a opção exata e pergunte: "Então fica a opção X no valor de ' || private.valor_br(o.total) || ', posso fechar?". Só depois do sim chame gerar_pdf_orcamento de novo. Não diga ao cliente que houve bloqueio.');
  end if;
  if v_outros > 0 then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
      values (o.conversation_id, 'sistema', 'varias_opcoes_confirmar_valor', jsonb_build_object('orcamento', p_orcamento, 'total', o.total, 'outros', v_lista), 'aviso', 'public.orcamento_valor_confirmado');
  end if;
  return jsonb_build_object('permitido', true, 'outros_valores', coalesce(v_lista, ''));
end;
$function$;
revoke all on function public.orcamento_valor_confirmado(uuid) from public, anon;
grant execute on function public.orcamento_valor_confirmado(uuid) to service_role;

-- Encaixa a trava no ponto único que PDF e link já consultam.
create or replace function public.orcamento_arte_primeiro(p_orcamento uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare o record; v_conf boolean; v_ver boolean; v_val jsonb;
begin
  select oc.id, oc.conversation_id, oc.order_id, oc.criado_em into o from public.orcamentos oc where oc.id = p_orcamento;
  if not found or o.conversation_id is null then return jsonb_build_object('permitido', true); end if;
  if o.order_id is not null and exists (select 1 from public.order_art_previews p where p.order_id = o.order_id) then
    return jsonb_build_object('permitido', true);
  end if;
  v_val := public.orcamento_valor_confirmado(p_orcamento);
  if not (v_val ->> 'permitido')::boolean then return v_val; end if;
  v_conf := private.cliente_confirmou_pedido(o.conversation_id, null);
  v_ver := private.cliente_quer_ver_arte_antes(o.conversation_id);
  if v_conf then return jsonb_build_object('permitido', true, 'motivo', 'cliente_confirmou'); end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'envio_antes_da_confirmacao_bloqueado', jsonb_build_object('orcamento', p_orcamento, 'quer_ver_arte', v_ver), 'bloqueado', 'public.orcamento_arte_primeiro');
  if v_ver then
    return jsonb_build_object('permitido', false, 'motivo', 'quer_ver_arte_antes',
      'orientacao', 'O cliente pediu para VER a arte antes de pagar: diga o valor total em texto (o da ferramenta), peça o material (logo, textos, telefone, cores) uma única vez e chame abrir_arte_sem_pagamento com o orcamento_id. Não envie PDF nem link agora.');
  end if;
  return jsonb_build_object('permitido', false, 'motivo', 'aguardando_confirmacao',
    'orientacao', 'FECHAMENTO HÍBRIDO: o cliente ainda não confirmou produto, quantidade e opção. Diga o valor total em texto (o da ferramenta) e pergunte de forma objetiva se pode fechar assim. Quando ele confirmar, chame gerar_pdf_orcamento de novo: o PDF e o link saem juntos e a arte vem depois no MESMO link.');
end;
$function$;
