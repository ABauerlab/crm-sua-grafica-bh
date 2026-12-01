-- Prompt 3 (01/12/2026): pontas soltas da arte antes do pagamento.
-- (1) Alerta alto quando o cliente MANDA arte/imagem/documento antes de pagar (cliente_enviou_arte).
-- (2) Alerta alto quando o cliente pede para VER como a arte vai ficar (cliente_quer_ver_arte).
-- (3) A prévia automática /previa/<token> não existe mais: previa_arte_criar devolve erro e a trava de saída
--     remove qualquer frase com esse link antes de chegar ao cliente.
-- Aditiva e idempotente. Reverter: drop trigger messages_arte_alertas; renomear as funções *_historico de volta.

-- 1) a função histórica da prévia deixa de gerar link
do $$
begin
  if to_regprocedure('public.previa_arte_criar_historico(uuid)') is null then
    alter function public.previa_arte_criar(uuid) rename to previa_arte_criar_historico;
  end if;
end $$;
revoke all on function public.previa_arte_criar_historico(uuid) from public, anon, authenticated;

create or replace function public.previa_arte_criar(p_orcamento uuid) returns jsonb
language sql immutable set search_path = '' as $$
  select jsonb_build_object('ok', false, 'erro', 'previa_desativada',
    'mensagem', 'A prévia automática foi desativada. A arte é conferida pelo cliente no link de pagamento (/pagar), subida pela equipe.');
$$;
revoke all on function public.previa_arte_criar(uuid) from public, anon, authenticated;
grant execute on function public.previa_arte_criar(uuid) to service_role;

-- 2) trava de saída: frase com link /previa/ é removida (promessa:* é "soft", só a frase cai)
do $$
begin
  if to_regprocedure('private.saida_travas_extra_pre_previa(uuid,text)') is null then
    alter function private.saida_travas_extra(uuid, text) rename to saida_travas_extra_pre_previa;
  end if;
end $$;

create or replace function private.saida_travas_extra(p_execucao uuid, p_texto text) returns text[]
language plpgsql security definer set search_path = '' as $$
declare r text[];
begin
  r := private.saida_travas_extra_pre_previa(p_execucao, p_texto);
  if coalesce(p_texto, '') ~* '(suagraficabh\.com\.br)?/previa/[0-9a-f]{8,}' then
    r := array_append(coalesce(r, '{}'::text[]), 'promessa:link_previa');
  end if;
  return coalesce(r, '{}'::text[]);
end;
$$;
revoke all on function private.saida_travas_extra(uuid, text) from public, anon, authenticated;
revoke all on function private.saida_travas_extra_pre_previa(uuid, text) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function private.saida_travas_extra(uuid, text) to service_role;
    grant execute on function private.saida_travas_extra_pre_previa(uuid, text) to service_role;
  end if;
end $$;

-- 3) categorias de alerta
create or replace function private.alerta_categoria(p_tipo text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_tipo = 'pedido_pago' then 'pedido_pago'
    when p_tipo = 'novo_lead' then 'novo_lead'
    when p_tipo = 'arte_sem_pagamento' then 'arte_sem_pagamento'
    when p_tipo = 'cliente_quer_ligar' then 'cliente_quer_ligar'
    when p_tipo = 'cliente_enviou_arte' then 'cliente_enviou_arte'
    when p_tipo = 'cliente_quer_ver_arte' then 'cliente_quer_ver_arte'
    when p_tipo = 'nova_mensagem_humano' then 'nova_mensagem_humano'
    when p_tipo = 'pagamento_pendente_demora' then 'pagamento_pendente'
    when p_tipo = 'pedido_sem_arte' then 'pedido_sem_arte'
    when p_tipo like 'padrao_desconto%' then 'politica_desconto'
    when p_tipo = 'resumo' then 'resumo'
    when p_tipo = 'pagamento_problema' then 'pagamento_problema'
    when p_tipo = 'erro_workflow' then 'erro_sistema'
    when p_tipo = 'pedido_fora_das_regras' then 'pedido_regras'
    when p_tipo = 'orcamento_valor_alto' then 'orcamento_valor_alto'
    else 'atencao_agente' end;
$$;

update public.app_settings
   set value = jsonb_set(value, '{tipos}',
         jsonb_build_object(
           'cliente_enviou_arte', jsonb_build_object('push', true, 'whatsapp', true, 'fura_silencio', true),
           'cliente_quer_ver_arte', jsonb_build_object('push', true, 'whatsapp', true, 'fura_silencio', true))
         || coalesce(value -> 'tipos', '{}'::jsonb))
 where key = 'notificacoes';

-- 4) detector de "quero ver como fica"
create or replace function private.msg_quer_ver_arte(p_texto text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_texto, '') ~* '(pr[eé]via|mock-?up|(mostr|ver|vej|mand|envi|saber)\w*.{0,30}como\s+(vai\s+|ia\s+|iria\s+|v[aã]o\s+)?fic(a|aria|ar|ou)|como\s+(vai\s+|iria\s+|ia\s+)?ficar\s+(a|na|com)\s+(minha\s+)?arte|ver\s+(a|essa|minha|nossa|uma)\s+arte|prova\s+(da|de)\s+arte|(antes\s+de\s+(pagar|imprimir|fechar)).{0,40}(ver|mostr|enviar|mandar)|(ver|mostr\w*|mand\w*).{0,30}(layout|modelo\s+pronto|como\s+ficou))';
$$;

-- 5) gatilho das mensagens do cliente
create or replace function private.trg_arte_alertas() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_ct uuid; v_wa text; v_dono text; v_nome text; v_ord uuid; v_stage text; v_num int; v_pago boolean;
        v_base text := coalesce(private.notif_cfg() ->> 'url_base', 'https://crm.suagraficabh.com.br');
        v_tipo text; v_msg text;
begin
  if new.direction <> 'in' then return new; end if;
  begin
    if new.type in ('image', 'document') then
      v_tipo := 'cliente_enviou_arte';
      v_msg := 'Cliente mandou imagem ou arquivo antes de pagar (arte ou referência). Confira e, se for arte, suba o PDF no checkout do pedido.';
    elsif new.type = 'text' and private.msg_quer_ver_arte(new.body) then
      v_tipo := 'cliente_quer_ver_arte';
      v_msg := 'Cliente quer ver como a arte vai ficar. Monte a prévia e suba o PDF no checkout do pedido.';
    else
      return new;
    end if;
    if exists (select 1 from public.alertas where tipo = v_tipo and conversation_id = new.conversation_id
               and criado_em > now() - case when v_tipo = 'cliente_enviou_arte' then interval '60 minutes' else interval '30 minutes' end) then
      return new;
    end if;
    select cv.contact_id, c.wa_id, coalesce(nullif(trim(c.name), ''), 'Cliente sem nome') into v_ct, v_wa, v_nome
      from public.conversations cv join public.contacts c on c.id = cv.contact_id where cv.id = new.conversation_id;
    if v_ct is null then return new; end if;
    select whatsapp_dono into v_dono from public.agente_config where id = 1;
    if v_wa is not distinct from v_dono then return new; end if;
    -- só antes do pagamento; em Arte s/ Pagamento o alerta próprio já existe
    select exists (select 1 from public.orders o where o.conversation_id = new.conversation_id and o.excluido_em is null
                    and o.payment_status = 'aprovado' and o.stage in ('pago', 'arte', 'prova', 'producao')) into v_pago;
    if v_pago then return new; end if;
    select o.id, o.stage, o.number into v_ord, v_stage, v_num from public.orders o
     where o.conversation_id = new.conversation_id and o.excluido_em is null and o.payment_status is distinct from 'aprovado'
     order by o.created_at desc limit 1;
    if v_stage = 'arte_sem_pagamento' then return new; end if;
    perform public.alerta_criar(v_tipo, 'alta', v_ct, new.conversation_id, v_ord, v_msg,
      jsonb_build_object('url', v_base || '/inbox/' || new.conversation_id::text,
                         'url_pedido', case when v_ord is not null then v_base || '/kanban?pedido=' || v_ord::text end,
                         'pedido', v_num, 'cliente', v_nome));
  exception when others then
    raise warning 'alerta de arte não criado: %', sqlerrm;
  end;
  return new;
end;
$$;
revoke all on function private.trg_arte_alertas() from public, anon, authenticated;
drop trigger if exists messages_arte_alertas on public.messages;
create trigger messages_arte_alertas after insert on public.messages
  for each row execute function private.trg_arte_alertas();
