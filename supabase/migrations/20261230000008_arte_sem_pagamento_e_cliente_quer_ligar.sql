-- Prompt 1 (30/11/2026): (1) pausa o cron da prévia automática de arte; (2) etapa "Arte s/ Pagamento" no Kanban com fluxo
-- da Laura e alerta de alta gravidade; (3) alerta de alta gravidade quando o cliente quer ligar. Aditiva e idempotente.
-- Reverter: restaurar o check de orders_stage_check sem arte_sem_pagamento, drop trigger messages_arte_sem_pagamento e
-- messages_cliente_quer_ligar, cron.alter_job(previa-arte-processar, active := true).

-- 1) cron da prévia automática desligado (o código histórico fica)
do $$
begin
  if exists (select 1 from cron.job where jobname = 'previa-arte-processar') then
    perform cron.alter_job((select jobid from cron.job where jobname = 'previa-arte-processar'), active := false);
  end if;
end $$;

-- 2) etapa nova no pedido
alter table public.orders drop constraint if exists orders_stage_check;
alter table public.orders add constraint orders_stage_check
  check (stage = any (array['novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'pago', 'arte', 'prova', 'producao', 'pronto', 'entregue', 'recompra', 'perdido']));

alter table public.orders add column if not exists arte_sem_pagamento_pedida_em timestamptz;
alter table public.orders add column if not exists arte_sem_pagamento_em timestamptz;

-- limite de tempo da etapa no Kanban (horas), sem sobrescrever o que o dono já salvou
update public.app_settings
   set value = jsonb_set(value, '{stage_limit_hours}', jsonb_build_object('arte_sem_pagamento', 4) || coalesce(value -> 'stage_limit_hours', '{}'::jsonb))
 where key = 'kanban';

-- quem está em Arte s/ Pagamento ainda pode pagar (vai para Pago) e ainda pode ser substituído como pedido não pago
do $$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('private.confirmar_pagamento'::regproc);
  if position('arte_sem_pagamento' in v_def) = 0 then
    v_novo := replace(v_def, 'stage in (''novo'', ''cotando'', ''aguardando_pagamento'')', 'stage in (''novo'', ''cotando'', ''arte_sem_pagamento'', ''aguardando_pagamento'')');
    if v_novo = v_def then raise exception 'confirmar_pagamento mudou: ajuste a migration'; end if;
    execute v_novo;
  end if;
  v_def := pg_get_functiondef('private.pedido_substituir'::regproc);
  if position('arte_sem_pagamento' in v_def) = 0 then
    v_novo := replace(v_def, 'stage not in (''novo'', ''cotando'', ''aguardando_pagamento'')', 'stage not in (''novo'', ''cotando'', ''arte_sem_pagamento'', ''aguardando_pagamento'')');
    if v_novo = v_def then raise exception 'pedido_substituir mudou: ajuste a migration'; end if;
    execute v_novo;
  end if;
end $$;

-- 3) categorias de alerta (preferências em Configurações > Notificações)
create or replace function private.alerta_categoria(p_tipo text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_tipo = 'pedido_pago' then 'pedido_pago'
    when p_tipo = 'novo_lead' then 'novo_lead'
    when p_tipo = 'arte_sem_pagamento' then 'arte_sem_pagamento'
    when p_tipo = 'cliente_quer_ligar' then 'cliente_quer_ligar'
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
           'arte_sem_pagamento', jsonb_build_object('push', true, 'whatsapp', true, 'fura_silencio', true),
           'cliente_quer_ligar', jsonb_build_object('push', true, 'whatsapp', true, 'fura_silencio', true))
         || coalesce(value -> 'tipos', '{}'::jsonb))
 where key = 'notificacoes';

-- 4) mover o pedido para Arte s/ Pagamento: etapa, IA em modo humano e alerta alto (uma vez por pedido)
create or replace function private.arte_sem_pagamento_mover(p_order uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o record; v_nome text; v_base text := coalesce(private.notif_cfg() ->> 'url_base', 'https://crm.suagraficabh.com.br');
begin
  select * into o from public.orders where id = p_order for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'pedido_inexistente'); end if;
  if o.payment_status = 'aprovado' or coalesce(o.payment_manual, false) or o.paid_at is not null then
    return jsonb_build_object('ok', false, 'motivo', 'ja_pago');
  end if;
  if o.stage not in ('novo', 'cotando', 'aguardando_pagamento', 'arte_sem_pagamento') then
    return jsonb_build_object('ok', false, 'motivo', 'etapa_invalida');
  end if;
  if o.stage <> 'arte_sem_pagamento' then
    update public.orders set stage = 'arte_sem_pagamento', arte_sem_pagamento_em = coalesce(arte_sem_pagamento_em, now()) where id = p_order;
  end if;
  if o.conversation_id is not null then
    update public.conversations
       set modo_atendimento = 'humano', ai_handled = false, attendant_changed_at = now(), attendant_change_reason = 'Arte sem pagamento'
     where id = o.conversation_id;
  end if;
  select coalesce(nullif(trim(name), ''), 'Cliente sem nome') into v_nome from public.contacts where id = o.contact_id;
  perform public.alerta_criar('arte_sem_pagamento', 'alta', o.contact_id, o.conversation_id, p_order,
    'Cliente combinou valor e pediu a arte antes de pagar; já enviou o material. Crie a arte (IA pausada).',
    jsonb_build_object('url', case when o.conversation_id is not null then v_base || '/inbox/' || o.conversation_id::text else v_base || '/kanban?pedido=' || p_order::text end,
                       'url_pedido', v_base || '/kanban?pedido=' || p_order::text, 'pedido', o.number, 'cliente', v_nome),
    'arte_sem_pagamento:' || p_order::text);
  return jsonb_build_object('ok', true, 'movido', true, 'pedido', o.number);
end;
$$;
revoke execute on function private.arte_sem_pagamento_mover(uuid) from public, anon, authenticated;

-- 5) ferramenta da Laura: abre a exceção só com orçamento combinado (etapa Cotando ou Aguardando pagamento)
create or replace function public.arte_sem_pagamento_abrir(p_conversation uuid, p_orcamento uuid default null, p_material text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o record; v_material boolean; v_r jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select od.* into o
    from public.orders od
   where od.conversation_id = p_conversation and od.excluido_em is null
     and od.stage in ('cotando', 'aguardando_pagamento', 'arte_sem_pagamento')
     and (p_orcamento is null or od.id = (select order_id from public.orcamentos where id = p_orcamento))
   order by od.created_at desc limit 1;
  if not found then
    return jsonb_build_object('ok', false, 'motivo', 'sem_orcamento_combinado',
      'orientacao', 'Ainda não ofereça a exceção. Primeiro combine produto, quantidade e valor (orçamento enviado) e só então, se o cliente travar no pagamento ou pedir para ver a arte antes de pagar, volte a esta ferramenta.');
  end if;
  if o.stage = 'arte_sem_pagamento' then
    return jsonb_build_object('ok', true, 'status', 'ja_na_fila', 'orientacao', 'A equipe de arte já está com o pedido. Diga que um responsável continua por aqui e não peça nada de novo.');
  end if;
  update public.orders set arte_sem_pagamento_pedida_em = coalesce(arte_sem_pagamento_pedida_em, now()) where id = o.id;
  -- material já enviado: o modelo informa "sim", ou há imagem/documento do cliente depois da criação do orçamento
  v_material := lower(coalesce(p_material, '')) in ('sim', 'true', 's', '1')
    or exists (select 1 from public.messages m
                where m.conversation_id = p_conversation and m.direction = 'in' and m.type in ('image', 'document')
                  and m.created_at > o.created_at);
  if v_material then
    v_r := private.arte_sem_pagamento_mover(o.id);
    return jsonb_build_object('ok', coalesce((v_r ->> 'ok')::boolean, false), 'status', 'movido',
      'orientacao', 'Diga que abriu a exceção, que a equipe de arte já recebeu o material e que um responsável continua o atendimento por aqui. Não peça mais nada, não prometa prazo nem valor novo.');
  end if;
  return jsonb_build_object('ok', true, 'status', 'aguardando_briefing',
    'orientacao', 'Explique de forma natural que vamos abrir uma exceção na produção para montar a arte antes do pagamento e envie, em uma mensagem clara, exatamente: "Para o nosso time de arte criar a sua arte, envie logo abaixo todas as informações que você deseja no material (logo, textos, telefone/WhatsApp, serviços e cores de preferência)." Não prometa prazo. Quando o cliente responder, o sistema passa para a equipe sozinho.');
end;
$$;
revoke execute on function public.arte_sem_pagamento_abrir(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.arte_sem_pagamento_abrir(uuid, uuid, text) to service_role;

-- 6) a resposta do cliente com o briefing (arquivo ou texto longo) move o card e pausa a IA antes de a Laura responder
create or replace function private.trg_arte_sem_pagamento_briefing() returns trigger
language plpgsql security definer set search_path = '' as $$
declare o record;
begin
  if new.direction <> 'in' then return new; end if;
  begin
    if not (new.type in ('image', 'document') or (new.type = 'text' and length(btrim(coalesce(new.body, ''))) >= 40)) then return new; end if;
    select od.* into o from public.orders od
     where od.conversation_id = new.conversation_id and od.excluido_em is null
       and od.arte_sem_pagamento_pedida_em is not null and od.arte_sem_pagamento_em is null
       and od.stage in ('novo', 'cotando', 'aguardando_pagamento')
       and od.payment_status is distinct from 'aprovado'
       and new.created_at > od.arte_sem_pagamento_pedida_em
     order by od.created_at desc limit 1;
    if found then perform private.arte_sem_pagamento_mover(o.id); end if;
  exception when others then
    raise warning 'arte sem pagamento não movida: %', sqlerrm;
  end;
  return new;
end;
$$;
drop trigger if exists messages_arte_sem_pagamento on public.messages;
create trigger messages_arte_sem_pagamento after insert on public.messages
  for each row execute function private.trg_arte_sem_pagamento_briefing();

-- 7) cliente quer ligar: alerta alto (uma vez a cada 15 min por conversa); a Laura responde pelo prompt
create or replace function private.msg_quer_ligar(p_texto text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p_texto, '') ~* '(me\s+lig[ae]r?\y|me\s+liguem?\y|me\s+telefon|(pode|posso|poderia|vou|quero|queria|gostaria\s+de|preciso|prefiro|d[aá]\s+pra|consigo)\s+(te\s+|lhe\s+|voc[eê]s?\s+)?lig(ar|o)\y|lig(ar|o)\s+(pra|para|ai|aí|a[ií]\s+pra|pro?\s+voc|na\s+gr[aá]fica|a[ií])|(qual|me\s+(passa|manda|d[aá])|tem)\s+.{0,25}(telefone|n[uú]mero|contato)\s+.{0,20}(lig|fixo|telefon)|(falar|conversar|resolver)\s+(por|no|pelo|via|numa|em)\s+(telefone|liga[cç][aã]o|voz|chamada)|(chamada|liga[cç][aã]o)\s+(de\s+)?(voz|v[ií]deo|telef)|telefone\s+(fixo|de\s+voc[eê]s|da\s+gr[aá]fica)|n[uú]mero\s+(fixo|para\s+ligar|pra\s+ligar))';
$$;

create or replace function private.trg_cliente_quer_ligar() returns trigger
language plpgsql security definer set search_path = '' as $$
declare v_ct uuid; v_wa text; v_dono text; v_nome text; v_base text := coalesce(private.notif_cfg() ->> 'url_base', 'https://crm.suagraficabh.com.br');
begin
  if new.direction <> 'in' or new.type <> 'text' then return new; end if;
  begin
    if not private.msg_quer_ligar(new.body) then return new; end if;
    if exists (select 1 from public.alertas where tipo = 'cliente_quer_ligar' and conversation_id = new.conversation_id and criado_em > now() - interval '15 minutes') then return new; end if;
    select cv.contact_id, c.wa_id, coalesce(nullif(trim(c.name), ''), 'Cliente sem nome') into v_ct, v_wa, v_nome
      from public.conversations cv join public.contacts c on c.id = cv.contact_id where cv.id = new.conversation_id;
    if v_ct is null then return new; end if;
    select whatsapp_dono into v_dono from public.agente_config where id = 1;
    if v_wa is not distinct from v_dono then return new; end if;
    perform public.alerta_criar('cliente_quer_ligar', 'alta', v_ct, new.conversation_id, null,
      'Cliente quer falar por ligação. Retorne ou ligue para ele.',
      jsonb_build_object('url', v_base || '/inbox/' || new.conversation_id::text, 'cliente', v_nome,
                         'previa', left(regexp_replace(coalesce(new.body, ''), '\s+', ' ', 'g'), 80)));
  exception when others then
    raise warning 'alerta cliente_quer_ligar não criado: %', sqlerrm;
  end;
  return new;
end;
$$;
drop trigger if exists messages_cliente_quer_ligar on public.messages;
create trigger messages_cliente_quer_ligar after insert on public.messages
  for each row execute function private.trg_cliente_quer_ligar();
