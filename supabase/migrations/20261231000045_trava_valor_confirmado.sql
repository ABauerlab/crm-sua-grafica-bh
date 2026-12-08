-- Trava de valor confirmado (08/12/2026): o PDF e o link só saem para o orçamento cujo TOTAL foi dito ao cliente em texto
-- e depois confirmado. Caso Rodrigo Dunes: duas opções (R$ 144,99 e R$ 181,42), o cliente escolheu a primeira e saiu
-- cobrança de outro valor (R$ 131,99). Aditiva e idempotente; usada por gerar_pdf_orcamento e gerar_link_pagamento.

create or replace function private.valor_br(p numeric)
returns text language sql immutable set search_path = '' as $$
  select 'R$ ' || replace(replace(replace(to_char(p, 'FM999G999G990D00'), ',', '#'), '.', ','), '#', '.');
$$;
revoke all on function private.valor_br(numeric) from public, anon;

-- Valores em reais citados num texto ("R$ 1.234,56" -> 1234.56).
create or replace function private.valores_citados(p_texto text)
returns numeric[] language sql immutable set search_path = '' as $$
  select coalesce(array_agg(replace(replace(m[1], '.', ''), ',', '.')::numeric), '{}')
    from regexp_matches(coalesce(p_texto, ''), 'R\$\s*([0-9][0-9.]*,[0-9]{2})', 'g') m;
$$;
revoke all on function private.valores_citados(text) from public, anon;

-- Trava de valor (08/12/2026). Duas regras, valem para QUALQUER orçamento:
--  1) ESCOLHA x OFERTA: se o cliente escolheu/confirmou ("pode ser a primeira") logo depois de a Laura citar valores, o total do
--     orçamento montado tem de ser um desses valores. Senão o orçamento é de outro produto (caso Rodrigo: ofereceu R$ 144,99
--     e R$ 181,42, montou um cartão simples de R$ 131,99). Bloqueia e manda confirmar com o cliente ou chamar o dono.
--  2) CONFIRMAÇÃO DO VALOR: o PDF e o link só saem se o total foi dito ao cliente em texto E o cliente confirmou DEPOIS disso.
create or replace function public.orcamento_valor_confirmado(p_orcamento uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  o record; v_choice record; v_prev record; v_q numeric[]; v_cite timestamptz; v_ok boolean; v_lista text;
begin
  select id, conversation_id, total, subtotal, frete_valor, criado_em into o from public.orcamentos where id = p_orcamento;
  if not found or o.conversation_id is null or coalesce(o.total, 0) <= 0 then return jsonb_build_object('permitido', true); end if;

  -- 1) escolha do cliente x valores oferecidos
  select m.id, m.created_at into v_choice from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
     and m.created_at < o.criado_em and m.created_at > o.criado_em - interval '12 hours'
   order by m.created_at desc limit 1;
  if found and exists (select 1 from public.messages x where x.id = v_choice.id
        and private.msg_confirma_pedido(regexp_replace(coalesce(x.body, ''), '^\[[áa]udio\]\s*', ''))) then
    select m.id, m.body into v_prev from public.messages m
     where m.conversation_id = o.conversation_id and m.direction = 'out' and m.deleted_at is null
       and m.created_at < v_choice.created_at and m.created_at > v_choice.created_at - interval '12 hours'
       and cardinality(private.valores_citados(m.body)) > 0
     order by m.created_at desc limit 1;
    if found then
      v_q := private.valores_citados(v_prev.body);
      v_ok := exists (select 1 from unnest(v_q) q
                      where abs(q - o.total) < 0.01 or abs(q - coalesce(o.subtotal, o.total)) < 0.01
                         or abs(q - (o.total - coalesce(o.frete_valor, 0))) < 0.01);
      if not v_ok then
        select string_agg(private.valor_br(q), ' e ' order by q) into v_lista from unnest(v_q) q;
        insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
          values (o.conversation_id, 'sistema', 'valor_diferente_do_oferecido_bloqueado',
                  jsonb_build_object('orcamento', p_orcamento, 'total', o.total, 'oferecido', v_q), 'bloqueado', 'public.orcamento_valor_confirmado');
        return jsonb_build_object('permitido', false, 'motivo', 'valor_diferente_do_oferecido',
          'orientacao', 'PARE. NÃO envie PDF nem link. Você ofereceu ' || v_lista || ' e o cliente escolheu uma dessas opções, mas este orçamento saiu '
            || private.valor_br(o.total) || ', que é de outro produto ou acabamento. Refaça montar_orcamento com o SKU EXATO da opção que o cliente escolheu '
            || '(o que buscar_produto devolveu para ela). Se o cliente deixou dúvida de qual opção quis, pergunte qual das opções vale, citando o valor de cada uma. '
            || 'Se mesmo assim o valor não bater com o que foi oferecido, chame o dono (chamar_dono). Não diga ao cliente que houve bloqueio.');
      end if;
    end if;
  end if;

  -- 2) o valor foi dito ao cliente e ele confirmou depois
  select max(m.created_at) into v_cite from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'out' and m.deleted_at is null
     and m.created_at > now() - interval '12 hours'
     and (o.total = any (private.valores_citados(m.body)));
  v_ok := v_cite is not null and exists (
    select 1 from public.messages m
     where m.conversation_id = o.conversation_id and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
       and m.created_at > v_cite
       and private.msg_confirma_pedido(regexp_replace(coalesce(m.body, ''), '^\[[áa]udio\]\s*', '')));
  if not v_ok then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
      values (o.conversation_id, 'sistema', 'valor_nao_confirmado_bloqueado',
              jsonb_build_object('orcamento', p_orcamento, 'total', o.total, 'citado', v_cite is not null), 'bloqueado', 'public.orcamento_valor_confirmado');
    return jsonb_build_object('permitido', false, 'motivo', 'valor_nao_confirmado',
      'orientacao', 'PARE. NÃO envie PDF nem link ainda. O cliente precisa confirmar o valor exato: diga a opção e o valor total (' || private.valor_br(o.total)
        || ') e pergunte objetivamente "fica a opção X no valor de ' || private.valor_br(o.total) || ', posso fechar?". Só depois do sim do cliente a esse valor chame gerar_pdf_orcamento de novo. '
        || 'Não diga ao cliente que houve bloqueio.');
  end if;
  return jsonb_build_object('permitido', true);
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
