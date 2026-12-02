-- Lote 2 do plano de dezembro: anti-spam, número do orçamento nos textos e segurança do banco.
-- 1) reativacao_reservar: 1 proativa por dia por contato também em modo conversa (sem pedido), somando follow-up da Laura
--    e reativação manual; uma reativação manual cancela os follow-ups pendentes do dia daquele contato.
-- 2) Número do ORÇAMENTO (o que o cliente viu no PDF) nos textos ao cliente e nos alertas ao dono.
-- 3) Limpeza do Gabe: orçamento 693 / pedido #486 cancelado; vale o último que ele viu (694 / #487).
-- 4) Segurança: revoke de anon nas funções SECURITY DEFINER que não são da loja/checkout, view com security_invoker,
--    search_path fixo, origem_script só com token.
-- 5) Índices das chaves estrangeiras quentes e remoção de 2 índices duplicados.
-- Idempotente: pode rodar de novo sem efeito colateral.

-- ------------------------------------------------------------------ 1. anti-spam global
create or replace function public.reativacao_reservar(p_order uuid, p_conversation uuid, p_template text, p_canal text, p_por uuid default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare o public.orders%rowtype; v_idade numeric; v_id uuid; v_contact uuid; v_stage text; v_cancelados integer := 0;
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
  if private.reativacoes_hoje(v_contact) >= 1 then
    return jsonb_build_object('ok', false, 'motivo', 'ja_reativado_hoje', 'mensagem', 'Este contato já foi reativado hoje. Só amanhã, com uma nova conversa.');
  end if;
  -- Lote 2: a trava diária vale também sem pedido (modo conversa). Follow-up da Laura + reativação manual = no máximo 1 por dia.
  if private.proativas_hoje(v_contact) >= 1 then
    return jsonb_build_object('ok', false, 'motivo', 'trava_diaria', 'mensagem', 'Este contato já recebeu uma mensagem proativa hoje (follow-up da Laura ou reativação). Só 1 por dia.');
  end if;
  if p_order is not null then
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
  -- Lote 2: o envio manual substitui os follow-ups automáticos que ainda iam sair hoje para este contato.
  update public.followup_fila f set status = 'cancelado', motivo = 'reativacao_manual_no_dia'
   where f.contact_id = v_contact and f.status = 'pendente'
     and (f.agendado_para at time zone 'America/Sao_Paulo')::date <= (now() at time zone 'America/Sao_Paulo')::date;
  get diagnostics v_cancelados = row_count;
  return jsonb_build_object('ok', true, 'id', v_id, 'followups_cancelados', v_cancelados);
end;
$function$;
revoke all on function public.reativacao_reservar(uuid, uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.reativacao_reservar(uuid, uuid, text, text, uuid) to service_role;

-- ------------------------------------------------------------------ 2. número do orçamento
-- Número que o cliente viu (PDF/checkout): último orçamento válido do pedido; sem orçamento, o número do pedido.
create or replace function private.orcamento_numero_do_pedido(p_order uuid)
returns text
language sql
stable
security definer
set search_path to ''
as $function$
  select coalesce(
    (select private.orcamento_numero(q.numero) from public.orcamentos q
      where q.order_id = p_order and q.numero is not null
      order by (q.status in ('enviado', 'pago', 'aceito')) desc, q.criado_em desc limit 1),
    (select 'SG-' || lpad(o.number::text, 4, '0') from public.orders o where o.id = p_order));
$function$;

-- Referência para o dono: "#478 (orçamento SG-0687)", para não confundir o número do pedido com o do orçamento.
create or replace function private.pedido_ref_dono(p_order uuid)
returns text
language sql
stable
security definer
set search_path to ''
as $function$
  select '#' || o.number::text || coalesce(' (orçamento ' || (select private.orcamento_numero(q.numero) from public.orcamentos q
           where q.order_id = o.id and q.numero is not null
           order by (q.status in ('enviado', 'pago', 'aceito')) desc, q.criado_em desc limit 1) || ')', '')
    from public.orders o where o.id = p_order;
$function$;
revoke all on function private.orcamento_numero_do_pedido(uuid) from public, anon;
revoke all on function private.pedido_ref_dono(uuid) from public, anon;

-- Números para as telas de reativação (o template leva o número do orçamento, não o do pedido).
create or replace function public.orcamento_numeros_dos_pedidos(p_orders uuid[])
returns table(order_id uuid, numero text)
language sql
stable
security definer
set search_path to ''
as $function$
  select o.id, private.orcamento_numero_do_pedido(o.id)
    from public.orders o
   where private.is_staff() and o.id = any (p_orders);
$function$;
revoke all on function public.orcamento_numeros_dos_pedidos(uuid[]) from public, anon;
grant execute on function public.orcamento_numeros_dos_pedidos(uuid[]) to authenticated, service_role;

create or replace function public.alertas_varredura()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_cfg jsonb := private.notif_cfg(); r record; v_n integer := 0; v_h_pag integer := coalesce((v_cfg #>> '{limites,horas_pagamento_pendente}')::integer, 6);
  v_h_arte integer := coalesce((v_cfg #>> '{limites,horas_sem_arte}')::integer, 12); v_pref jsonb; v_d jsonb; v_ref text;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  for r in
    select o.id as order_id, o.number, o.contact_id, o.conversation_id, min(p.criado_em) as desde
      from public.orders o join public.pagamentos p on p.order_id = o.id and p.eh_link
     where o.payment_status <> 'aprovado' and not o.teste and o.stage not in ('cancelado', 'perdido', 'entregue')
       and o.excluido_em is null
       and p.criado_em < now() - make_interval(hours => v_h_pag) and p.criado_em > now() - interval '7 days'
     group by o.id, o.number, o.contact_id, o.conversation_id
  loop
    v_ref := private.pedido_ref_dono(r.order_id);
    v_d := public.alerta_criar('pagamento_pendente_demora', 'baixa', r.contact_id, r.conversation_id, r.order_id,
      format('Pedido %s com link de pagamento há mais de %s h sem pagar.', v_ref, v_h_pag), jsonb_build_object('pedido', v_ref), 'pag_pendente:' || r.order_id::text);
    if not coalesce((v_d ->> 'ja_alertado')::boolean, false) then v_n := v_n + 1; end if;
  end loop;
  for r in
    select o.id as order_id, o.number, o.contact_id, o.conversation_id from public.orders o
     where o.payment_status = 'aprovado' and not o.teste and o.art_status = 'aguardando'
       and o.stage not in ('cancelado', 'perdido', 'entregue', 'pronto')
       and o.payment_confirmed_at < now() - make_interval(hours => v_h_arte) and o.payment_confirmed_at > now() - interval '14 days'
  loop
    v_ref := private.pedido_ref_dono(r.order_id);
    v_d := public.alerta_criar('pedido_sem_arte', 'baixa', r.contact_id, r.conversation_id, r.order_id,
      format('Pedido %s pago e sem arte há mais de %s h.', v_ref, v_h_arte), jsonb_build_object('pedido', v_ref), 'sem_arte:' || r.order_id::text);
    if not coalesce((v_d ->> 'ja_alertado')::boolean, false) then v_n := v_n + 1; end if;
  end loop;
  perform public.detectar_padroes_desconto();
  v_pref := coalesce(v_cfg -> 'tipos' -> 'politica_desconto', '{"push":true,"whatsapp":true}'::jsonb);
  update public.alertas set
    status_whatsapp = case when coalesce((v_pref ->> 'whatsapp')::boolean, true) then 'agrupado' else 'desligado' end,
    status_push = case when coalesce((v_pref ->> 'push')::boolean, true) then 'agrupado' else 'desligado' end
  where tipo like 'padrao_desconto%' and status_whatsapp is null and status_push is null;
  return jsonb_build_object('ok', true, 'alertas_criados', v_n);
end;
$function$;

create or replace function public.arte_varredura()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare r record; v_h integer := coalesce((select (value ->> 'horas_novo_alerta')::integer from public.app_settings where key = 'arte'), 4); v_n integer := 0; v_d jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  for r in
    select o.id, o.number, o.contact_id, o.conversation_id, o.arte_fila_em, o.arte_ultimo_alerta_em from public.orders o
     where o.arte_fila_em is not null and o.art_status <> 'aprovada' and o.excluido_em is null and o.stage in ('arte', 'prova')
       and coalesce(o.arte_ultimo_alerta_em, o.arte_fila_em) < now() - make_interval(hours => v_h)
  loop
    v_d := public.alerta_criar('arte_pendente', 'alta', r.contact_id, r.conversation_id, r.id,
      format('Pedido %s está na fila da arte há mais de %s h sem aprovação. Abra a Fila da arte.', private.pedido_ref_dono(r.id), v_h),
      jsonb_build_object('setor', 'arte'), 'arte_pendente:' || r.id::text || ':' || floor(extract(epoch from now()) / (v_h * 3600))::text);
    update public.orders set arte_ultimo_alerta_em = now() where id = r.id;
    v_n := v_n + 1;
  end loop;
  return jsonb_build_object('ok', true, 'alertas', v_n);
end;
$function$;

create or replace function public.pagamento_pos_msg_resultado(p_order uuid, p_status text, p_erro text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare pos public.pagamento_pos%rowtype; v_final text; v_ref text; o public.orders%rowtype;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_status not in ('enviado', 'falhou_temp') then return jsonb_build_object('ok', false, 'motivo', 'status_invalido'); end if;
  select * into pos from public.pagamento_pos where order_id = p_order for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'sem_registro'); end if;
  v_final := case when p_status = 'falhou_temp' and pos.msg_tentativas >= 3 then 'falhou' else p_status end;
  update public.pagamento_pos set msg_status = v_final, msg_erro = left(p_erro, 300),
    concluido_em = case when v_final in ('enviado', 'falhou') then now() else null end where order_id = p_order;
  if v_final in ('enviado', 'falhou') then
    update public.eventos_pagamento set processado_em = now() where id = pos.evento_id;
  end if;
  if v_final = 'falhou' then
    select * into o from public.orders where id = p_order;
    v_ref := private.pedido_ref_dono(o.id);
    perform public.alerta_criar('mensagem_cliente_falhou', 'alta', o.contact_id, o.conversation_id, o.id,
      format('Não consegui avisar o cliente do pedido %s depois de 3 tentativas. Envie a confirmação manualmente.', v_ref), jsonb_build_object('pedido', v_ref), 'msg_cliente_falhou:' || p_order::text);
  end if;
  return jsonb_build_object('ok', true, 'msg_status', v_final);
end;
$function$;

create or replace function private.trg_pagamento_alerta()
returns trigger
language plpgsql
security definer
set search_path to ''
as $function$
declare v_conv uuid; v_contact uuid; v_ref text;
begin
  begin
    if new.order_id is not null then
      select conversation_id, contact_id, private.pedido_ref_dono(id) into v_conv, v_contact, v_ref from public.orders where id = new.order_id;
    end if;
    perform public.alerta_criar('pagamento_problema', 'alta', v_contact, v_conv, new.order_id,
      left(coalesce(new.mensagem, 'Problema no pagamento.'), 280), jsonb_build_object('pedido', v_ref, 'tipo_original', new.tipo), 'pagalerta:' || new.id::text);
  exception when others then
    raise warning 'alerta de pagamento não criado: %', sqlerrm;
  end;
  return new;
end;
$function$;

-- Follow-up da Laura com link ativo: o cliente conhece o número do orçamento (PDF), não o do pedido.
create or replace function private.followup_montar_ad3h(p_fila uuid, p_agora timestamp with time zone default now())
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare f public.followup_fila%rowtype; cv public.conversations%rowtype; ct public.contacts%rowtype; o public.orcamentos%rowtype; ord public.orders%rowtype;
        n text; v_sauda text; v_prod text; v_qtd numeric; v_valor numeric; v_val text; v_num text; v_texto text;
begin
  select * into f from public.followup_fila where id = p_fila;
  if not found then return jsonb_build_object('ok', false, 'acao', 'pular', 'motivo', 'fila_inexistente'); end if;
  if private.fu_teste_ad(p_agora) is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'teste_encerrado'); end if;
  select * into cv from public.conversations where id = f.conversation_id;
  select * into ct from public.contacts where id = f.contact_id;
  if cv.id is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'sem_conversa'); end if;
  if cv.last_inbound_at is not null and cv.last_inbound_at > f.criado_em then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_respondeu'); end if;
  if cv.last_inbound_at is null or cv.last_inbound_at + interval '24 hours' < p_agora then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'janela_fechada'); end if;
  if exists (select 1 from (select m.body from public.messages m where m.conversation_id = cv.id and m.direction = 'in' and m.body is not null and m.deleted_at is null order by m.created_at desc limit 2) z
              where z.body ~* '(n[aã]o,? *(n[aã]o|obrigad[oa]|valeu)|sem interesse|n[aã]o (quero|preciso|tenho interesse|faz sentido)|desist|j[aá] (fechei|resolvi|comprei|contratei)|deixa (pra l[aá]|quieto|assim)|por enquanto n[aã]o|j[aá] tenho (gr[aá]fica|fornecedor))') then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_recusou');
  end if;
  n := private.fu_nome(ct.name);
  v_sauda := coalesce('Oi, ' || n, 'Oi');
  if f.orcamento_id is not null then
    select * into o from public.orcamentos where id = f.orcamento_id;
    if o.id is null or o.status not in ('enviado', 'aceito') then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'orcamento_encerrado'); end if;
    if o.validade_ate is not null and o.validade_ate < p_agora then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'orcamento_vencido'); end if;
    select i.quantidade into v_qtd from public.orcamento_itens i where i.orcamento_id = o.id order by i.criado_em limit 1;
    v_valor := o.total; v_num := private.orcamento_numero(o.numero);
    v_val := case when o.validade_ate is not null then to_char(o.validade_ate at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24"h"') else null end;
    v_prod := coalesce(f.produto, 'seu pedido') || case when v_qtd is not null then ' (' || trim(to_char(v_qtd, 'FM999999990')) || ' un.)' else '' end;
    v_texto := format('%s! Passando pra lembrar do seu orçamento %s: %s, no valor de %s%s. Dá pra pagar no Pix ou no cartão em até 2x sem juros. Posso te mandar o link de pagamento?',
                      v_sauda, v_num, v_prod, private.brl(v_valor), case when v_val is not null then ', válido até ' || v_val else '' end);
  else
    select * into ord from public.orders where id = f.order_id;
    if ord.id is null or ord.payment_status = 'aprovado' then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'pago'); end if;
    if not exists (select 1 from public.pagamentos p where p.order_id = ord.id and p.eh_link and p.link_ativo and p.status = 'pendente' and (p.expira_em is null or p.expira_em > p_agora)) then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'link_inativo');
    end if;
    select total into v_valor from public.order_financials where order_id = ord.id;
    v_texto := format('%s! Passando pra lembrar do seu pedido %s (%s), no valor de %s. Seu link de pagamento continua ativo, com Pix ou cartão em até 2x sem juros. Quer que eu reenvie o link?',
                      v_sauda, private.orcamento_numero_do_pedido(ord.id), coalesce(f.produto, 'pedido'), private.brl(coalesce(v_valor, 0)));
  end if;
  return jsonb_build_object('ok', true, 'acao', 'enviar', 'via', 'livre', 'texto', v_texto, 'template', null, 'params', null,
    'conversation_id', cv.id, 'regra', f.regra_codigo, 'janela_ate', cv.last_inbound_at + interval '24 hours', 'com_condicao', false,
    'simular', 'teste' = any (coalesce(ct.tags, '{}')) or f.teste);
end $function$;

-- ------------------------------------------------------------------ 3. limpeza do Gabe (#486 / orçamento 693)
-- Valeu o último orçamento que ele viu (694, pedido #487). O #486 sai do Kanban com auditoria; o link dele é desativado.
do $$
declare x record; v_motivo constant text := 'Duplicado: 2º orçamento/link enviado pela nova tentativa da Laura; vale o #487 (orçamento SG-0694). Limpeza do Lote 2';
begin
  for x in
    select o.* from public.orders o
     where o.number = 486 and o.excluido_em is null and o.paid_at is null and o.payment_status <> 'aprovado'
       and not coalesce(o.payment_manual, false)
       and exists (select 1 from public.orcamentos q where q.order_id = o.id and q.numero = 693)
       and exists (select 1 from public.orders o2 where o2.number = 487 and o2.contact_id = o.contact_id and o2.excluido_em is null)
  loop
    insert into public.pedidos_auditoria (order_id, numero, acao, motivo, por, pago, resumo)
    values (x.id, x.number, 'excluido', v_motivo, null, false, jsonb_build_object('titulo', x.title, 'etapa', x.stage, 'unificado_em', 487));
    update public.orders set excluido_em = now(), excluido_motivo = v_motivo where id = x.id;
    update public.orcamentos set status = 'cancelado' where order_id = x.id and status in ('rascunho', 'enviado', 'aceito');
    update public.pagamentos set link_ativo = false where order_id = x.id and status <> 'aprovado';
    update public.pedido_avisos set status = 'pulado' where order_id = x.id and status in ('pendente', 'reservado');
    update public.followup_fila set status = 'cancelado', motivo = 'pedido_duplicado_unificado' where order_id = x.id and status in ('pendente', 'reservado');
    insert into public.order_events (order_id, kind, message) values (x.id, 'note', v_motivo);
  end loop;
end $$;

-- ------------------------------------------------------------------ 4. segurança
-- Funções SECURITY DEFINER que o papel anon (chave publicável) não precisa executar.
-- Ficam com anon, de propósito: loja_* (vitrine e checkout do site), meta_evento_registrar (Pixel do site),
-- origem_sessao_registrar e origem_script_obter (serviço do Coolify, ambos conferem token).
do $$
declare r record;
begin
  for r in
    select p.oid::regprocedure as fn from pg_proc p join pg_namespace n on n.oid = p.pronamespace
     where n.nspname = 'public' and p.prosecdef
       and (p.proname in ('agente_chamar_dono', 'agente_saida_base', 'agente_tool_inicio', 'agente_watchdog_reconciliar',
                          'buscar_conhecimento', 'e2e_exportar', 'origem_script')
            or p.proname like 'previa\_arte\_%'
            -- as duas funções de raspagem da origem (gravar_scraping_* e obter_url_*_produto)
            or p.proname like 'gravar\_scraping\_%' or p.proname like 'obter\_url\_%\_produto')
  loop
    execute format('revoke execute on function %s from public, anon', r.fn);
    execute format('grant execute on function %s to service_role', r.fn);
  end loop;
end $$;

-- Funções que só o servidor (n8n com service role, Edge Functions e cron) usa: tirar também de authenticated
-- não é feito aqui para não quebrar telas do CRM; fica para revisão própria.

-- O serviço do Coolify baixa o próprio código com o token da sessão (o mesmo de origem_sessao_registrar).
create or replace function public.origem_script_obter(p_token text)
returns text
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare v_ok text;
begin
  select valor into v_ok from public.app_segredos where chave = 'origem_sessao_token';
  if v_ok is null or p_token is null or p_token is distinct from v_ok then return null; end if;
  return (select valor from public.app_segredos where chave = 'origem_script');
end;
$function$;
revoke all on function public.origem_script_obter(text) from public;
grant execute on function public.origem_script_obter(text) to anon, authenticated, service_role;

alter view if exists public.v_funil_vendas_ia set (security_invoker = true);
revoke all on public.v_funil_vendas_ia from anon;

alter function private.msg_encerra_conversa(text) set search_path to '';
alter function private.msg_so_agradece_base(text) set search_path to '';

-- ------------------------------------------------------------------ 5. índices
create index if not exists followup_fila_conversation_id_idx on public.followup_fila (conversation_id);
create index if not exists followup_fila_orcamento_id_idx on public.followup_fila (orcamento_id);
create index if not exists followup_fila_order_id_idx on public.followup_fila (order_id);
create index if not exists followup_fila_condicao_id_idx on public.followup_fila (condicao_id);
create index if not exists followup_fila_contato_pendente_idx on public.followup_fila (contact_id, agendado_para) where status = 'pendente';
create index if not exists orcamentos_order_id_idx on public.orcamentos (order_id);
create index if not exists orcamentos_conversation_id_idx on public.orcamentos (conversation_id);
create index if not exists orcamentos_origem_id_idx on public.orcamentos (origem_id);
create index if not exists meta_eventos_pedido_id_idx on public.meta_eventos (pedido_id);
create index if not exists alertas_order_id_idx on public.alertas (order_id);
create index if not exists alertas_contact_id_idx on public.alertas (contact_id);
create index if not exists alertas_orcamento_id_idx on public.alertas (orcamento_id);
create index if not exists reativacoes_enviadas_conversation_id_idx on public.reativacoes_enviadas (conversation_id);
create index if not exists eventos_pagamento_order_id_idx on public.eventos_pagamento (order_id);
create index if not exists eventos_pagamento_pagamento_id_idx on public.eventos_pagamento (pagamento_id);
create index if not exists pagamentos_alertas_order_id_idx on public.pagamentos_alertas (order_id);
create index if not exists agente_execucoes_contact_id_idx on public.agente_execucoes (contact_id);
create index if not exists precos_praticados_contact_id_idx on public.precos_praticados (contact_id);
create index if not exists itens_fora_catalogo_conversation_id_idx on public.itens_fora_catalogo (conversation_id);

-- Duplicados idênticos (fica um de cada).
drop index if exists public.idx_catalogo_descricao_trgm;
drop index if exists public.orcamento_itens_orc_idx;
