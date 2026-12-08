-- Orçamento que se corrige sozinho (08/12/2026, decisão do dono: nada de trava que para a venda).
-- A conferência "o total bate com a opção que o cliente escolheu?" passa para dentro de montar_orcamento, ANTES de a Laura falar
-- o valor. Quando não bate, a própria ferramenta devolve o que fazer (SKUs das opções oferecidas) e a Laura refaz na mesma rodada.
-- No PDF e no link a regra continua como rede de segurança, mas sempre com o caminho de volta. A exigência extra de "confirmar
-- depois de citar o valor" foi retirada: o fechamento híbrido já cuida da confirmação e o cliente pode confirmar de qualquer jeito.

-- Confere o total do orçamento com os valores oferecidos antes da escolha do cliente. Nunca bloqueia: só descreve.
create or replace function private.valor_oferecido_conferir(p_orcamento uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
declare
  o record; v_choice record; v_prev record; v_q numeric[]; v_ok boolean; v_cand jsonb;
begin
  select id, conversation_id, total, subtotal, frete_valor, criado_em into o from public.orcamentos where id = p_orcamento;
  if not found or o.conversation_id is null or coalesce(o.total, 0) <= 0 then return jsonb_build_object('ok', true); end if;

  select m.id, m.created_at, m.body into v_choice from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
     and m.created_at < o.criado_em + interval '1 minute' and m.created_at > o.criado_em - interval '12 hours'
   order by m.created_at desc limit 1;
  if not found or not private.msg_confirma_pedido(regexp_replace(coalesce(v_choice.body, ''), '^\[[áa]udio\]\s*', '')) then
    return jsonb_build_object('ok', true);
  end if;

  select m.body into v_prev from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'out' and m.deleted_at is null
     and m.created_at < v_choice.created_at and m.created_at > v_choice.created_at - interval '12 hours'
     and cardinality(private.valores_citados(m.body)) > 0
   order by m.created_at desc limit 1;
  if not found then return jsonb_build_object('ok', true); end if;

  v_q := private.valores_citados(v_prev.body);
  v_ok := exists (select 1 from unnest(v_q) q
                  where abs(q - o.total) < 0.01 or abs(q - coalesce(o.subtotal, o.total)) < 0.01
                     or abs(q - (o.total - coalesce(o.frete_valor, 0))) < 0.01);
  if v_ok then return jsonb_build_object('ok', true); end if;

  -- SKUs que a busca devolveu nas últimas rodadas e cujo preço é um dos valores oferecidos
  select coalesce(jsonb_agg(jsonb_build_object('valor', t.preco_venda, 'sku', t.sku, 'descricao', t.descricao) order by t.preco_venda, t.sku), '[]'::jsonb)
    into v_cand
    from (select distinct c.sku, c.preco_venda, left(c.descricao, 60) descricao
            from public.agente_execucoes e
            cross join lateral jsonb_array_elements_text(to_jsonb(e.skus_vistos)) s(sku)
            join public.catalogo c on c.sku = s.sku
           where e.conversation_id = o.conversation_id and e.iniciado_em > o.criado_em - interval '12 hours' and e.iniciado_em < o.criado_em
             and exists (select 1 from unnest(v_q) q where abs(q - c.preco_venda) < 0.01)) t;
  return jsonb_build_object('ok', false, 'total', o.total, 'oferecido', to_jsonb(v_q), 'candidatos', v_cand);
end;
$function$;
revoke all on function private.valor_oferecido_conferir(uuid) from public, anon;

create or replace function private.valor_oferecido_texto(p_chk jsonb)
returns text language sql immutable set search_path = '' as $$
  select 'O cliente acabou de escolher uma das opções que você ofereceu ('
    || coalesce((select string_agg(private.valor_br(x::numeric), ' e ' order by x::numeric) from jsonb_array_elements_text(p_chk -> 'oferecido') x), '')
    || '), mas este orçamento saiu ' || private.valor_br((p_chk ->> 'total')::numeric) || ', que é de outro produto ou acabamento. '
    || case when jsonb_array_length(p_chk -> 'candidatos') > 0
         then 'SKUs das opções oferecidas: '
           || (select string_agg(private.valor_br((c ->> 'valor')::numeric) || ' = ' || (c ->> 'sku') || ' (' || coalesce(c ->> 'descricao', '') || ')', '; ')
                 from jsonb_array_elements(p_chk -> 'candidatos') c) || '. '
         else '' end
    || 'Refaça montar_orcamento agora com o SKU da opção que o cliente escolheu, na mesma rodada, e só então cite o valor. '
    || 'Se ficou dúvida de qual opção ele quis, pergunte citando o valor de cada uma. '
    || 'Se a opção escolhida não puder ser montada, explique a diferença com clareza e confirme com o cliente antes de seguir.';
$$;
revoke all on function private.valor_oferecido_texto(jsonb) from public, anon;

-- PDF e link: rede de segurança, sempre com o caminho de volta.
create or replace function public.orcamento_valor_confirmado(p_orcamento uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare c jsonb; o record;
begin
  c := private.valor_oferecido_conferir(p_orcamento);
  if coalesce((c ->> 'ok')::boolean, true) then return jsonb_build_object('permitido', true); end if;
  select conversation_id into o from public.orcamentos where id = p_orcamento;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'valor_diferente_do_oferecido_bloqueado',
            jsonb_build_object('orcamento', p_orcamento, 'total', c -> 'total', 'oferecido', c -> 'oferecido', 'candidatos', c -> 'candidatos'), 'bloqueado', 'public.orcamento_valor_confirmado');
  return jsonb_build_object('permitido', false, 'motivo', 'valor_diferente_do_oferecido',
    'orientacao', 'Antes de enviar PDF ou link: ' || private.valor_oferecido_texto(c) || ' Não diga ao cliente que houve bloqueio.');
end;
$function$;
revoke all on function public.orcamento_valor_confirmado(uuid) from public, anon;
grant execute on function public.orcamento_valor_confirmado(uuid) to service_role;

-- montar_orcamento passa a conferir a escolha do cliente e a devolver a correção junto com o resultado.
do $$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'private' and p.proname = 'montar_orcamento_pre_valor') then
    alter function public.montar_orcamento(uuid, jsonb, jsonb) set schema private;
    alter function private.montar_orcamento(uuid, jsonb, jsonb) rename to montar_orcamento_pre_valor;
  end if;
end $$;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_res jsonb; v_chk jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  v_res := private.montar_orcamento_pre_valor(p_contact, p_itens, p_opcoes);
  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' and (v_res ->> 'orcamento_id') is not null then
    v_chk := private.valor_oferecido_conferir((v_res ->> 'orcamento_id')::uuid);
    if not coalesce((v_chk ->> 'ok')::boolean, true) then
      insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
        select o.conversation_id, 'sistema', 'valor_diferente_do_oferecido_avisado',
               jsonb_build_object('orcamento', o.id, 'total', v_chk -> 'total', 'oferecido', v_chk -> 'oferecido', 'candidatos', v_chk -> 'candidatos'), 'aviso', 'public.montar_orcamento'
          from public.orcamentos o where o.id = (v_res ->> 'orcamento_id')::uuid and o.conversation_id is not null;
      v_res := v_res || jsonb_build_object('aviso_valor', 'ATENÇÃO, NÃO cite este total ainda. ' || private.valor_oferecido_texto(v_chk));
    end if;
  end if;
  return v_res;
end;
$function$;
revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;
