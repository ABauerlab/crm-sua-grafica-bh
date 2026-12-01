-- Decisão do dono (01/12/2026): ARTE PRIMEIRO, PAGAMENTO DEPOIS. Pedir pagamento antes da arte estava fazendo perder venda (caso Anísio).
-- Fluxo: a Laura informa o valor em texto, pede o material e abre a Arte s/ Pagamento; a equipe cria a arte, sobe o PDF no checkout
-- (que move o pedido para Aguardando pagamento e envia o link) e o cliente aprova e paga ali. A Laura só manda PDF e link antes da arte
-- se o cliente PEDIR o link, o PDF ou disser que quer pagar. Aditiva e idempotente.

-- 1) a Laura pode abrir a Arte s/ Pagamento logo depois de montar o orçamento (pedido ainda em "novo")
do $m$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('public.arte_sem_pagamento_abrir(uuid, uuid, text)'::regprocedure);
  if position('''novo'', ''cotando''' in v_def) = 0 then
    v_novo := replace(v_def, 'od.stage in (''cotando'', ''aguardando_pagamento'', ''arte_sem_pagamento'')', 'od.stage in (''novo'', ''cotando'', ''aguardando_pagamento'', ''arte_sem_pagamento'')');
    if v_novo = v_def then raise exception 'arte_sem_pagamento_abrir mudou: ajuste a migration'; end if;
    execute v_novo;
  end if;
end $m$;

-- 2) trava das ferramentas gerar_pdf_orcamento e gerar_link_pagamento: antes da arte só sai PDF/link se o cliente pediu
create or replace function public.orcamento_arte_primeiro(p_orcamento uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o record; v_pediu boolean;
begin
  select oc.id, oc.conversation_id, oc.order_id into o from public.orcamentos oc where oc.id = p_orcamento;
  if not found or o.conversation_id is null then return jsonb_build_object('permitido', true); end if;
  -- arte já subida no checkout deste pedido: pode cobrar
  if o.order_id is not null and exists (select 1 from public.order_art_previews p where p.order_id = o.order_id) then
    return jsonb_build_object('permitido', true);
  end if;
  select exists (
    select 1 from public.messages m
     where m.conversation_id = o.conversation_id and m.direction = 'in' and m.type in ('text', 'audio')
       and m.created_at > now() - interval '12 hours'
       and coalesce(m.body, '') ~* '(\mlink\M|\mpdf\M|\mreenvi\w*|\mquero\s+(pagar|fechar)|\mvou\s+(pagar|fechar)|\mcomo\s+(eu\s+)?(pago|pagar)|\mpagar\s+(agora|j[aá]|hoje)|\mfechar\s+(agora|j[aá]|o\s+pedido))'
  ) into v_pediu;
  if v_pediu then return jsonb_build_object('permitido', true); end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'envio_antes_da_arte_bloqueado', jsonb_build_object('orcamento', p_orcamento), 'bloqueado', 'public.orcamento_arte_primeiro');
  return jsonb_build_object('permitido', false, 'motivo', 'arte_primeiro',
    'orientacao', 'ARTE PRIMEIRO, PAGAMENTO DEPOIS: nao envie PDF nem link e nao peca pagamento agora. Diga o valor total em texto (o da ferramenta), explique que a equipe monta a arte e mostra ao cliente ANTES de ele pagar, peca o material (logo, textos, nomes, fotos) e chame abrir_arte_sem_pagamento com o orcamento_id.');
end;
$$;
revoke all on function public.orcamento_arte_primeiro(uuid) from public, anon, authenticated;
grant execute on function public.orcamento_arte_primeiro(uuid) to service_role;

-- 3) ao subir a arte no checkout, a trava de lucro roda (o orçamento ainda em rascunho vira enviado; o banco recusa prejuízo)
create or replace function public.arte_previa_publicar(p_order uuid, p_paginas jsonb, p_original_path text, p_filename text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o record; v_ver int; v_file uuid; v_n int; v_pg jsonb; v_i int := 0; v_pages jsonb := '[]'::jsonb; v_moveu boolean := false; v_orc uuid; v_m jsonb;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order and excluido_em is null for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'pedido_inexistente'); end if;
  if o.stage not in ('arte_sem_pagamento', 'aguardando_pagamento', 'prova') then
    return jsonb_build_object('ok', false, 'erro', 'etapa_invalida', 'mensagem', 'A prévia só pode ser enviada em Arte s/ Pagamento, Aguardando pagamento ou Prova.');
  end if;
  if jsonb_typeof(p_paginas) <> 'array' then return jsonb_build_object('ok', false, 'erro', 'paginas_invalidas'); end if;
  v_n := jsonb_array_length(p_paginas);
  if v_n < 1 or v_n > 6 then return jsonb_build_object('ok', false, 'erro', 'paginas_invalidas', 'mensagem', 'A prévia aceita de 1 a 6 páginas.'); end if;
  if p_original_path is null or p_original_path not like p_order::text || '/%' then return jsonb_build_object('ok', false, 'erro', 'caminho_invalido'); end if;
  for v_pg in select * from jsonb_array_elements(p_paginas) loop
    v_i := v_i + 1;
    if coalesce(v_pg ->> 'path', '') not like p_order::text || '/%' then return jsonb_build_object('ok', false, 'erro', 'caminho_invalido'); end if;
    v_pages := v_pages || jsonb_build_array(jsonb_build_object('n', v_i, 'rotulo',
      case v_i when 1 then 'Frente' when 2 then 'Verso' else 'Página ' || v_i end, 'path', v_pg ->> 'path'));
  end loop;
  -- trava de lucro antes de liberar o checkout (se quem sobe não for o dono, a conferência não roda aqui e vale a do pagamento)
  select oc.id into v_orc from public.orcamentos oc where oc.order_id = p_order and oc.status = 'rascunho' order by oc.criado_em desc limit 1;
  if v_orc is not null then
    begin
      v_m := public.orcamento_marcar_enviado(v_orc);
      if not coalesce((v_m ->> 'ok')::boolean, false) then
        return jsonb_build_object('ok', false, 'erro', 'trava_de_lucro', 'mensagem', 'Pedido recusado pela trava de lucro. Confira os preços do pedido antes de enviar a arte.');
      end if;
    exception when sqlstate '42501' then
      null;
    end;
  end if;
  select coalesce(max(version), 0) + 1 into v_ver from public.order_art_previews where order_id = p_order;
  insert into public.order_files (order_id, kind, version, path, filename, status)
    values (p_order, 'arte', v_ver, p_original_path, left(coalesce(p_filename, 'arte.pdf'), 200), 'enviada') returning id into v_file;
  insert into public.order_art_previews (order_id, version, pages, original_file_id, created_by)
    values (p_order, v_ver, v_pages, v_file, auth.uid());
  if o.stage = 'arte_sem_pagamento' then
    update public.orders set stage = 'aguardando_pagamento' where id = p_order;
    v_moveu := true;
  end if;
  insert into public.order_events (order_id, kind, message)
    values (p_order, 'art', 'Prévia da arte v' || v_ver || ' publicada no checkout' || case when v_moveu then ' (pedido movido para Aguardando pagamento)' else '' end);
  return jsonb_build_object('ok', true, 'versao', v_ver, 'token', o.checkout_token, 'movido', v_moveu, 'pedido', o.number);
end;
$$;
revoke all on function public.arte_previa_publicar(uuid, jsonb, text, text) from public, anon;
grant execute on function public.arte_previa_publicar(uuid, jsonb, text, text) to authenticated;
