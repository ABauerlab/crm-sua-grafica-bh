-- Lote B (16/12/2026): reativação com link /pagar sempre válido e falha assíncrona da Meta na prospecção. Aditiva e idempotente.
-- 1) private.link_pagar_url: endereço /pagar do pedido a partir do token (nunca depende de orders.payment_link, que pode estar vazio).
-- 2) public.link_pagar_renovar_para_envio: renova (ou cria) o link ativo pelo mesmo valor, com a trava de lucro, ANTES de qualquer
--    mensagem que leve o link. Usado pelo CRM (reativar, janela aberta, botão Link da Inbox) e pelos follow-ups.
-- 3) reativa3_preparar: todos os caminhos renovam o link antes de montar a mensagem; "sem_link" só quando o pedido não tem token;
--    se a trava de lucro recusar o valor, nada é enviado ("link_indisponivel").
-- 4) followup_montar: lembretes com link (PAG_*, F3, F4...) renovam o link antes de montar; se o valor não passa na trava, pula.
-- 5) Prospecção: a Meta pode recusar DEPOIS do envio (status failed no webhook, ex. 131049). prospeccao_disparos ganha o status
--    'falhou': a vaga do dia volta, o telefone segue bloqueado para novo disparo e erro de qualidade abre o disjuntor.
set lock_timeout = '5s';

-- 1) URL do /pagar -------------------------------------------------------------------------------------------------------
create or replace function private.link_pagar_url(p_order uuid)
returns text language sql stable security definer set search_path = '' as $$
  select case when o.checkout_token is not null and o.checkout_token ~ '^[0-9a-f]{32}$'
              then 'https://suagraficabh.com.br/pagar/' || o.checkout_token end
    from public.orders o where o.id = p_order;
$$;
revoke all on function private.link_pagar_url(uuid) from public, anon, authenticated;

-- 2) Renovar o link antes de enviar ---------------------------------------------------------------------------------------
create or replace function public.link_pagar_renovar_para_envio(p_order uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o public.orders%rowtype; g jsonb; v_url text; v_total numeric; v_exp timestamptz;
begin
  if not (private.is_staff() or private.dono_ou_servidor()) then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order;
  if not found or o.excluido_em is not null or o.cancelado_em is not null then return jsonb_build_object('ok', false, 'motivo', 'pedido_indisponivel'); end if;
  if o.payment_status = 'aprovado' then return jsonb_build_object('ok', false, 'motivo', 'ja_pago'); end if;
  v_url := private.link_pagar_url(o.id);
  if v_url is null then return jsonb_build_object('ok', false, 'motivo', 'sem_link'); end if;
  g := public.checkout_link_garantir(o.id, private.checkout_modo_atual(o.id));
  if coalesce((g ->> 'ok')::boolean, false) is not true then
    return jsonb_build_object('ok', false, 'motivo', case when g ->> 'motivo' = 'trava_lucro' then 'link_indisponivel' else coalesce(g ->> 'motivo', 'link_indisponivel') end,
                              'mensagem', 'O valor atual deste pedido não passa na trava de lucro. Refaça o orçamento antes de enviar o link.');
  end if;
  if o.payment_link is distinct from v_url and (o.payment_link is null or o.payment_link !~ '/pagar/') then
    update public.orders set payment_link = v_url where id = o.id;
  end if;
  select coalesce(f.total, 0) into v_total from public.order_financials f where f.order_id = o.id;
  select max(p.expira_em) into v_exp from public.pagamentos p where p.order_id = o.id and p.eh_link and p.link_ativo;
  return jsonb_build_object('ok', true, 'link', v_url, 'total', v_total, 'expira_em', v_exp);
end $$;
revoke all on function public.link_pagar_renovar_para_envio(uuid) from public, anon;
grant execute on function public.link_pagar_renovar_para_envio(uuid) to authenticated, service_role;

-- 3) reativa3_preparar: link sempre renovado, qualquer caminho -----------------------------------------------------------
create or replace function public.reativa3_preparar(p_order uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  o public.orders%rowtype; ct public.contacts%rowtype; cv public.conversations%rowtype; orc public.orcamentos%rowtype; pr public.parametros_comerciais%rowtype;
  v_janela boolean; v_opt boolean; v_ja boolean; v_aplicar boolean := false; v_num text; v_nome text; v_link text;
  v_gross numeric; v_cost numeric; v_antes numeric; v_novo numeric; v_desc numeric; v_lucro_antes numeric; v_lucro_depois numeric;
  v_valida timestamptz; v_modo text; v_g jsonb; v_chk jsonb; v_texto text; v_tpl text; v_vars jsonb; v_cat text; v_cond uuid; v_val text; v_tax numeric; v_fee numeric;
begin
  if not (private.is_staff() or private.dono_ou_servidor()) then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found or o.excluido_em is not null or o.cancelado_em is not null then return jsonb_build_object('ok', false, 'motivo', 'pedido_indisponivel'); end if;
  if o.payment_status = 'aprovado' or coalesce(o.payment_manual, false) then return jsonb_build_object('ok', false, 'motivo', 'ja_pago'); end if;
  if o.stage <> 'aguardando_pagamento' then return jsonb_build_object('ok', false, 'motivo', 'fora_de_aguardando_pagamento'); end if;
  select * into ct from public.contacts where id = o.contact_id;
  select * into cv from public.conversations where id = o.conversation_id;
  if cv.id is null then return jsonb_build_object('ok', false, 'motivo', 'sem_conversa'); end if;
  perform pg_advisory_xact_lock(hashtext('proativa:' || o.contact_id::text));
  if private.contato_bloqueado_proativo(o.contact_id) then return jsonb_build_object('ok', false, 'motivo', 'opted_out'); end if;
  if private.contato_ja_pagou(o.contact_id) then return jsonb_build_object('ok', false, 'motivo', 'ja_pagou'); end if;
  if private.reativacoes_hoje(o.contact_id) >= 1 then return jsonb_build_object('ok', false, 'motivo', 'ja_reativado_hoje'); end if;
  if private.proativas_hoje(o.contact_id) >= 1 then return jsonb_build_object('ok', false, 'motivo', 'trava_diaria'); end if;
  if (select count(*) from public.reativacoes_enviadas r where r.order_id = o.id) >= 2 then return jsonb_build_object('ok', false, 'motivo', 'limite_reativacoes'); end if;
  -- Lote B: o link vem SEMPRE do token do pedido (o payment_link pode estar vazio ou ser um link antigo)
  v_link := coalesce(private.link_pagar_url(o.id), o.payment_link, (select p.link from public.pagamentos p where p.order_id = o.id and p.eh_link and p.link_ativo order by p.criado_em desc limit 1));
  if v_link is null then return jsonb_build_object('ok', false, 'motivo', 'sem_link'); end if;

  select * into orc from public.orcamentos x where x.order_id = o.id and x.status in ('rascunho', 'enviado', 'aceito') and coalesce(x.modo, 'padrao') <> 'comparativo' order by x.criado_em desc limit 1;
  v_num := coalesce(case when orc.id is not null then private.orcamento_numero(orc.numero) end, private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0'));
  v_nome := private.fu_nome(ct.name);
  v_janela := (cv.last_inbound_at is not null and cv.last_inbound_at + interval '24 hours' > now()) or coalesce(cv.ad_window_until, '-infinity'::timestamptz) > now();
  v_opt := coalesce(ct.marketing_consent, 'none') = 'opted_in';
  v_ja := o.reativa3_aplicada_em is not null or exists (select 1 from public.condicoes_especiais c join public.orcamentos x on x.id = c.orcamento_id
                                                       where x.order_id = o.id and c.gatilho = 'REATIVA_3' and c.resultado <> 'cancelada');
  select total into v_antes from public.order_financials where order_id = o.id;

  if not v_ja then
    if v_janela then v_aplicar := true;
    elsif v_opt and exists (select 1 from public.templates_cache t where t.name = 'condicao_especial_orcamento' and t.status = 'APPROVED') then v_aplicar := true;
    end if;
  end if;

  if v_aplicar then
    if coalesce(o.discount_pct, 0) > 0 or (orc.id is not null and coalesce(orc.desconto_valor, 0) > 0) then return jsonb_build_object('ok', false, 'motivo', 'pedido_ja_tem_desconto'); end if;
    select * into pr from public.parametros_comerciais where id = 1;
    select coalesce(sum(qty * unit_price), 0), coalesce(sum(qty * unit_cost), 0) into v_gross, v_cost from public.order_items where order_id = o.id;
    v_novo := round(v_gross * 0.97, 2);
    v_desc := round(v_antes - v_novo, 2);
    if v_gross <= 0 or v_cost <= 0 then return jsonb_build_object('ok', false, 'motivo', 'sem_custo_para_conferir'); end if;
    v_tax := o.tax_pct; v_fee := o.payment_fee_pct;
    if v_novo - v_cost < pr.lucro_bruto_minimo or v_novo < round(v_cost * pr.multiplicador_piso, 2)
       or round(v_novo * (1 - (v_tax + v_fee) / 100), 2) < v_cost then
      return jsonb_build_object('ok', false, 'motivo', 'abaixo_do_piso', 'mensagem', 'O desconto de 3% deixaria o pedido abaixo do piso. Nenhuma condição foi aplicada.');
    end if;
    v_valida := now() + interval '72 hours';
    v_modo := private.checkout_modo_atual(o.id);
    begin
      v_lucro_antes := (select net_profit from public.order_financials where order_id = o.id);
      update public.orders set discount_pct = 3 where id = o.id;
      if orc.id is not null then
        update public.orcamentos set desconto_valor = coalesce(desconto_valor, 0) + v_desc where id = orc.id;
        v_chk := public.validar_margem(orc.id);
        if coalesce(v_chk ->> 'status', 'ok') <> 'ok' and private.checkout_trava_lucro(o.id) is not null then raise exception 'Condição recusada pela trava de lucro.' using errcode = 'P0001'; end if;
      end if;
      v_g := public.checkout_link_garantir(o.id, v_modo);
      if coalesce((v_g ->> 'ok')::boolean, false) is not true then raise exception 'Condição recusada: %', coalesce(v_g ->> 'motivo', 'link') using errcode = 'P0001'; end if;
      update public.pagamentos set expira_em = greatest(coalesce(expira_em, v_valida), v_valida) where order_id = o.id and eh_link and link_ativo;
      v_lucro_depois := (select net_profit from public.order_financials where order_id = o.id);
      if orc.id is not null then
        insert into public.condicoes_especiais (orcamento_id, contact_id, degrau, gatilho, tipo, valor, texto_curto, valida_ate, resultado, desconto_reais,
                                                pct_anterior_pedido, pct_aplicado_pedido, link_pagamento, lucro_liquido_antes, lucro_liquido_depois)
        values (orc.id, o.contact_id, 4, 'REATIVA_3', 'desconto', v_desc, 'desconto único de 3% (' || private.brl(v_desc) || ')', v_valida, 'oferecida', v_desc, 0, 3, v_link, v_lucro_antes, v_lucro_depois)
        returning id into v_cond;
      end if;
      update public.orders set reativa3_aplicada_em = now(), reativa3_valida_ate = v_valida where id = o.id;
    exception when others then
      if sqlerrm like 'Desconto recusado%' or sqlerrm like 'Condição recusada%' or sqlstate in ('P0001', '23514') then
        return jsonb_build_object('ok', false, 'motivo', 'abaixo_do_piso', 'mensagem', sqlerrm);
      end if;
      raise;
    end;
    v_ja := true;
  else
    -- Lote B: sem desconto novo, o link também é renovado antes de a mensagem sair (o /pagar nunca chega vencido)
    v_g := public.checkout_link_garantir(o.id, private.checkout_modo_atual(o.id));
    if coalesce((v_g ->> 'ok')::boolean, false) is not true then
      return jsonb_build_object('ok', false, 'motivo', 'link_indisponivel',
        'mensagem', 'O valor atual deste pedido não passa na trava de lucro. Refaça o orçamento antes de enviar o link.');
    end if;
  end if;

  if o.payment_link is null or o.payment_link !~ '/pagar/' then update public.orders set payment_link = v_link where id = o.id; end if;
  update public.orders set reativa3_em = coalesce(reativa3_em, now()) where id = o.id;
  select total into v_novo from public.order_financials where order_id = o.id;
  v_val := to_char(coalesce(v_valida, o.reativa3_valida_ate) at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24"h"');

  if v_janela then
    if v_aplicar then
      v_texto := format('%s! Consegui uma condição única pra você: 3%% de desconto no orçamento %s, que sai de %s por %s. Vale até %s e é só pagar no mesmo link: %s Dá pra pagar no Pix, que cai na hora, ou no cartão em até 2x sem juros. Posso te ajudar a finalizar?',
                        coalesce('Oi, ' || v_nome, 'Oi'), v_num, private.brl(v_antes), private.brl(v_novo), v_val, v_link);
    elsif v_ja then
      v_texto := format('%s! O orçamento %s segue com a condição de 3%% que combinamos, no valor de %s, no mesmo link: %s Posso te ajudar a finalizar?', coalesce('Oi, ' || v_nome, 'Oi'), v_num, private.brl(v_novo), v_link);
    else
      v_texto := format('%s! Seu orçamento %s está reservado no mesmo link: %s Dá pra pagar no Pix ou no cartão em até 2x sem juros. Posso te ajudar a finalizar?', coalesce('Oi, ' || v_nome, 'Oi'), v_num, v_link);
    end if;
    return jsonb_build_object('ok', true, 'via', 'livre', 'texto', v_texto, 'template', null, 'variaveis', null, 'desconto_aplicado', v_aplicar, 'ja_aplicado', v_ja and not v_aplicar,
                              'total_antes', v_antes, 'total_novo', v_novo, 'order_id', o.id, 'link', v_link);
  end if;
  if v_aplicar then
    v_tpl := 'condicao_especial_orcamento';
    v_vars := jsonb_build_array(coalesce(v_nome, 'tudo bem'), v_num, '3% de desconto: de ' || private.brl(v_antes) || ' por ' || private.brl(v_novo), v_val);
  else
    v_tpl := 'pagamento_pendente';
    v_vars := jsonb_build_array(coalesce(v_nome, 'tudo bem'), v_num, v_link);
    select upper(t.category) into v_cat from public.templates_cache t where t.name = v_tpl and t.status = 'APPROVED';
    if v_cat is distinct from 'UTILITY' then return jsonb_build_object('ok', false, 'motivo', 'template_indisponivel'); end if;
  end if;
  return jsonb_build_object('ok', true, 'via', 'template', 'texto', null, 'template', v_tpl, 'variaveis', v_vars, 'desconto_aplicado', v_aplicar, 'ja_aplicado', v_ja and not v_aplicar,
                            'total_antes', v_antes, 'total_novo', v_novo, 'order_id', o.id, 'link', v_link);
end $$;

-- 4) Follow-ups com link renovam antes de montar --------------------------------------------------------------------------
create or replace function public.followup_montar(p_fila uuid, p_agora timestamp with time zone default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_ord uuid; v_g jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if exists (select 1 from public.followup_fila where id = p_fila and regra_codigo in ('AQUECE_2M', 'BOM_DIA_9H')) then
    return private.followup_montar_aquece(p_fila, p_agora);
  end if;
  -- Lote B: pedido em aberto que já tem link: renova o /pagar pelo mesmo valor (trava de lucro) antes de a mensagem levar o link
  select oc.order_id into v_ord from public.followup_fila f join public.orcamentos oc on oc.id = f.orcamento_id where f.id = p_fila;
  if v_ord is not null and exists (select 1 from public.orders o where o.id = v_ord and o.payment_status is distinct from 'aprovado'
        and o.cancelado_em is null and o.excluido_em is null and o.checkout_token is not null
        and (o.payment_link is not null or exists (select 1 from public.pagamentos p where p.order_id = o.id and p.eh_link))) then
    begin
      v_g := public.checkout_link_garantir(v_ord, private.checkout_modo_atual(v_ord));
    exception when others then
      v_g := jsonb_build_object('ok', false, 'motivo', 'erro');
    end;
    if v_g ->> 'motivo' = 'trava_lucro' then
      insert into public.agent_logs (actor, action, detail, result, workflow)
      values ('sistema', 'followup_link_indisponivel', jsonb_build_object('fila', p_fila, 'order_id', v_ord), 'bloqueado', 'public.followup_montar');
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'link_indisponivel');
    end if;
  end if;
  return private.followup_montar_pre_l4(p_fila, p_agora);
end $$;

-- 5) Prospecção: falha assíncrona da Meta ------------------------------------------------------------------------------------
alter table public.prospeccao_disparos add column if not exists erro_codigo integer;
alter table public.prospeccao_disparos add column if not exists falhou_em timestamptz;
do $$
declare c record;
begin
  for c in select conname from pg_constraint where conrelid = 'public.prospeccao_disparos'::regclass and contype = 'c'
              and pg_get_constraintdef(oid) ilike '%status%' and pg_get_constraintdef(oid) ilike '%reservado%' and pg_get_constraintdef(oid) not ilike '%falhou%' loop
    execute format('alter table public.prospeccao_disparos drop constraint %I', c.conname);
  end loop;
  if not exists (select 1 from pg_constraint where conrelid = 'public.prospeccao_disparos'::regclass and conname = 'prospeccao_disparos_status_ck') then
    alter table public.prospeccao_disparos add constraint prospeccao_disparos_status_ck check (status in ('reservado', 'enviado', 'falhou'));
  end if;
end $$;

-- um telefone com disparo que a Meta recusou depois NUNCA recebe um segundo disparo (a vaga do dia volta, a trava de telefone fica)
create or replace function private.prospeccao_bloqueio_disparo(p_tel text)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v text[];
begin
  if p_tel is null or length(p_tel) < 12 then return 'sem_telefone'; end if;
  v := private.prospeccao_variantes_tel(p_tel);
  if exists (select 1 from public.prospeccao_disparos d where d.telefone_normalizado = any (v) and (d.status in ('enviado', 'falhou') or d.criado_em > now() - interval '10 minutes')) then
    return 'ja_prospectado';
  end if;
  if exists (select 1 from public.contacts c where c.wa_id = any (v) and c.optout)
     or exists (select 1 from public.marketing_suppressions s where s.wa_id = any (v)) then
    return 'optout';
  end if;
  if exists (
    select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id
     where c.wa_id = any (v)
       and (cv.needs_human or coalesce(cv.last_message_at, cv.created_at) > now() - interval '14 days')) then
    return 'conversa_ativa';
  end if;
  return null;
end $$;

create or replace function public.prospeccao_disparo_falha_meta(p_wa_message_id text, p_codigo integer)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare d public.prospeccao_disparos%rowtype; v_qual boolean;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into d from public.prospeccao_disparos where wa_message_id = p_wa_message_id and status = 'enviado' for update;
  if not found then return jsonb_build_object('ok', true, 'ignorado', true); end if;
  update public.prospeccao_disparos set status = 'falhou', erro_codigo = p_codigo, falhou_em = now() where id = d.id;
  -- número sem WhatsApp: inválido; outros erros: volta para a fila de ligações (não recebe novo WhatsApp automático)
  update public.prospeccao_expositores
     set status = case when p_codigo = 131026 then 'invalido' else 'retentar' end,
         proxima_tentativa_em = case when p_codigo = 131026 then null else coalesce(proxima_tentativa_em, now()) end
   where id = d.expositor_id and status = 'whatsapp_aberto';
  v_qual := p_codigo in (130429, 131048, 131049, 131056, 368, 130472);
  if v_qual then
    perform private.prospeccao_circuito_abrir('A Meta recusou um disparo depois do envio (erro ' || p_codigo || ': qualidade ou limite).');
  end if;
  return jsonb_build_object('ok', true, 'disparo_id', d.id, 'circuito_aberto', v_qual);
end $$;
revoke all on function public.prospeccao_disparo_falha_meta(text, integer) from public, anon;
grant execute on function public.prospeccao_disparo_falha_meta(text, integer) to authenticated, service_role;

-- o disparo de hoje que a Meta recusou depois (131049) é registrado como falhou; o disjuntor NÃO é aberto retroativamente
update public.prospeccao_disparos d
   set status = 'falhou', erro_codigo = 131049, falhou_em = now()
 where d.status = 'enviado'
   and exists (select 1 from public.messages m where m.wa_message_id = d.wa_message_id and m.status = 'failed' and m.error like '131049%');
update public.prospeccao_expositores x set status = 'retentar', proxima_tentativa_em = coalesce(x.proxima_tentativa_em, now())
 where x.status = 'whatsapp_aberto' and exists (select 1 from public.prospeccao_disparos d where d.expositor_id = x.id and d.status = 'falhou');
