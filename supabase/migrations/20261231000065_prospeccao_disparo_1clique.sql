-- Prospecção: disparo de 1 clique (template de marketing aprovado pela Meta) com higienização global,
-- limite diário, entrada da conversa já com a Laura ligada e tratamento do botão "Não tenho interesse".
-- Aditiva e idempotente. O disparo só nasce do botão do operador (Edge Function prospeccao-disparar); os workflows do n8n continuam sem envio.
set lock_timeout = '5s';

-- ---------------------------------------------------------------------------------------------------------------
-- 1) Histórico global de disparos: UM por telefone, para sempre (a unicidade é a trava de duplicidade)
-- ---------------------------------------------------------------------------------------------------------------
create table if not exists public.prospeccao_disparos (
  id uuid primary key default gen_random_uuid(),
  telefone_normalizado text not null unique,
  expositor_id uuid references public.prospeccao_expositores(id) on delete set null,
  evento_id uuid references public.prospeccao_eventos(id) on delete set null,
  contact_id uuid references public.contacts(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  template text not null default 'prospeccao_evento_b2b',
  status text not null default 'reservado' check (status in ('reservado', 'enviado')),
  wa_message_id text,
  por uuid references auth.users(id) on delete set null,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz
);
create index if not exists prospeccao_disparos_dia_idx on public.prospeccao_disparos (criado_em);
create index if not exists prospeccao_disparos_expositor_idx on public.prospeccao_disparos (expositor_id) where expositor_id is not null;
create index if not exists prospeccao_disparos_contact_idx on public.prospeccao_disparos (contact_id) where contact_id is not null;
create index if not exists prospeccao_disparos_evento_idx on public.prospeccao_disparos (evento_id) where evento_id is not null;
create index if not exists prospeccao_disparos_por_idx on public.prospeccao_disparos (por) where por is not null;
create index if not exists prospeccao_disparos_conv_idx on public.prospeccao_disparos (conversation_id) where conversation_id is not null;

alter table public.prospeccao_disparos enable row level security;
drop policy if exists prospeccao_disparos_staff_ler on public.prospeccao_disparos;
create policy prospeccao_disparos_staff_ler on public.prospeccao_disparos for select to authenticated using (private.is_staff());
revoke all on public.prospeccao_disparos from public, anon, authenticated;
grant select on public.prospeccao_disparos to authenticated;
grant all on public.prospeccao_disparos to service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- 2) Trava: devolve o motivo do bloqueio (ou null se pode disparar). Usada na fila e na reserva.
-- ---------------------------------------------------------------------------------------------------------------
create or replace function private.prospeccao_bloqueio_disparo(p_tel text)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v text[];
begin
  if p_tel is null or length(p_tel) < 12 then return 'sem_telefone'; end if;
  v := private.prospeccao_variantes_tel(p_tel);
  if exists (select 1 from public.prospeccao_disparos d where d.telefone_normalizado = any (v) and (d.status = 'enviado' or d.criado_em > now() - interval '10 minutes')) then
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

create or replace function private.prospeccao_bloqueio_texto(p_motivo text) returns text language sql immutable set search_path = '' as $$
  select case p_motivo
    when 'ja_prospectado' then 'Este telefone já recebeu a prospecção (ou está sendo enviada agora). Nunca se repete.'
    when 'optout' then 'Este contato pediu para não receber promoções. Não pode receber prospecção.'
    when 'conversa_ativa' then 'Este telefone já tem conversa recente ou atendimento em andamento. Não é abordagem fria.'
    when 'sem_telefone' then 'Este expositor não tem telefone válido.'
    when 'limite_diario' then 'Limite diário de 20 disparos de prospecção atingido. Volte amanhã.'
    when 'expositor_indisponivel' then 'Este expositor não está mais na fila.'
    else 'Disparo bloqueado.' end;
$$;

create or replace function private.prospeccao_disparos_hoje() returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.prospeccao_disparos
   where (criado_em at time zone 'America/Sao_Paulo')::date = (now() at time zone 'America/Sao_Paulo')::date
     and (status = 'enviado' or criado_em > now() - interval '10 minutes');
$$;

-- ---------------------------------------------------------------------------------------------------------------
-- 3) Reservar (antes de falar com a Meta), confirmar (depois) e cancelar (se a Meta recusar)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.prospeccao_disparo_reservar(p_expositor_id uuid, p_por uuid default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  x public.prospeccao_expositores%rowtype;
  ev public.prospeccao_eventos%rowtype;
  v_motivo text; v_id uuid;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  perform pg_advisory_xact_lock(hashtext('prospeccao_disparo'));
  -- reserva que ficou pendurada (função caiu antes de confirmar) não trava o telefone para sempre
  delete from public.prospeccao_disparos where status = 'reservado' and criado_em < now() - interval '10 minutes';

  select * into x from public.prospeccao_expositores where id = p_expositor_id for update;
  if not found or x.status not in ('fila', 'retentar') then
    return jsonb_build_object('ok', false, 'motivo', 'expositor_indisponivel', 'mensagem', private.prospeccao_bloqueio_texto('expositor_indisponivel'));
  end if;
  select * into ev from public.prospeccao_eventos where id = x.evento_id;
  if ev.data_inicio < (now() at time zone 'America/Sao_Paulo')::date or ev.status in ('ignorado', 'encerrado') then
    return jsonb_build_object('ok', false, 'motivo', 'expositor_indisponivel', 'mensagem', private.prospeccao_bloqueio_texto('expositor_indisponivel'));
  end if;

  v_motivo := private.prospeccao_bloqueio_disparo(x.telefone_normalizado);
  if v_motivo is null and private.prospeccao_disparos_hoje() >= 20 then v_motivo := 'limite_diario'; end if;
  if v_motivo is not null then
    return jsonb_build_object('ok', false, 'motivo', v_motivo, 'mensagem', private.prospeccao_bloqueio_texto(v_motivo));
  end if;

  insert into public.prospeccao_disparos (telefone_normalizado, expositor_id, evento_id, por)
  values (x.telefone_normalizado, x.id, x.evento_id, p_por)
  returning id into v_id;

  return jsonb_build_object('ok', true, 'disparo_id', v_id, 'wa_id', x.telefone_normalizado, 'template', 'prospeccao_evento_b2b',
    'variaveis', jsonb_build_array(left(x.nome_empresa, 60), left(ev.nome, 80), ev.cidade || ', ' || to_char(ev.data_inicio, 'DD/MM')));
end $$;

create or replace function public.prospeccao_disparo_cancelar(p_disparo_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  delete from public.prospeccao_disparos where id = p_disparo_id and status = 'reservado';
  return jsonb_build_object('ok', true);
end $$;

-- Depois do envio: contato (com a origem e o contexto do evento), conversa com a Laura LIGADA, mensagem no chat e funil.
create or replace function public.prospeccao_disparo_confirmar(p_disparo_id uuid, p_wa_message_id text, p_corpo text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  d public.prospeccao_disparos%rowtype;
  x public.prospeccao_expositores%rowtype;
  ev public.prospeccao_eventos%rowtype;
  v_contact uuid; v_conv uuid; v_nota text; v_ctx jsonb; v_now timestamptz := now();
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into d from public.prospeccao_disparos where id = p_disparo_id for update;
  if not found then raise exception 'Disparo não encontrado.'; end if;
  select * into x from public.prospeccao_expositores where id = d.expositor_id;
  select * into ev from public.prospeccao_eventos where id = d.evento_id;

  v_contact := x.contact_id;
  if v_contact is null then
    select c.id into v_contact from public.contacts c
     where c.wa_id = any (private.prospeccao_variantes_tel(x.telefone_normalizado)) order by c.created_at limit 1;
  end if;
  v_nota := 'Prospecção: ' || ev.nome || ' (' || ev.cidade || ', ' || to_char(ev.data_inicio, 'DD/MM/YYYY') || ', '
            || case ev.regiao_mg when 'bh_rmbh' then 'BH/RMBH' else 'interior de MG' end || '). Template enviado em '
            || to_char(v_now at time zone 'America/Sao_Paulo', 'DD/MM/YYYY') || '.';
  if v_contact is null then
    insert into public.contacts (wa_id, name, company, notes, tags, origem_declarada, origem_detalhe, origem_fonte, origem_declarada_em)
    values (x.telefone_normalizado, left(x.nome_empresa, 120), left(x.nome_empresa, 120), v_nota,
            array['prospeccao', ev.regiao_mg], 'outro', left('prospeccao_eventos: ' || ev.nome, 200), 'dono', v_now)
    returning id into v_contact;
  else
    update public.contacts set
      company = coalesce(company, left(x.nome_empresa, 120)),
      notes = case when coalesce(notes, '') = '' then v_nota else notes || E'\n' || v_nota end,
      tags = (select array_agg(distinct t) from unnest(tags || array['prospeccao', ev.regiao_mg]) t),
      origem_detalhe = coalesce(origem_detalhe, left('prospeccao_eventos: ' || ev.nome, 200))
     where id = v_contact;
  end if;

  v_ctx := jsonb_build_object('prospeccao', jsonb_build_object(
    'evento', ev.nome, 'cidade', ev.cidade, 'data_inicio', ev.data_inicio, 'regiao_mg', ev.regiao_mg, 'empresa', x.nome_empresa));
  select id into v_conv from public.conversations where contact_id = v_contact;
  if v_conv is null then
    insert into public.conversations (contact_id, ai_handled, modo_atendimento, collected_data)
    values (v_contact, true, 'ia', v_ctx) returning id into v_conv;
  else
    update public.conversations set modo_atendimento = 'ia', ai_handled = true, needs_human = false,
           collected_data = coalesce(collected_data, '{}'::jsonb) || v_ctx
     where id = v_conv;
  end if;

  insert into public.messages (conversation_id, wa_message_id, direction, type, body, template_name, sent_by, status, meta, created_at)
  values (v_conv, p_wa_message_id, 'out', 'template', left(coalesce(p_corpo, ''), 4000), d.template, d.por, 'sent',
          jsonb_build_object('prospeccao', true, 'evento_id', ev.id), v_now);
  update public.conversations set last_message_at = v_now, last_message_preview = left(coalesce(p_corpo, ''), 120) where id = v_conv;

  update public.prospeccao_disparos set status = 'enviado', enviado_em = v_now, wa_message_id = p_wa_message_id,
         contact_id = v_contact, conversation_id = v_conv where id = d.id;
  update public.prospeccao_expositores set status = 'whatsapp_aberto', contact_id = v_contact, ultima_ligacao_em = coalesce(ultima_ligacao_em, v_now)
   where id = x.id;
  return jsonb_build_object('ok', true, 'contact_id', v_contact, 'conversation_id', v_conv);
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 4) Botão "Não tenho interesse" (o webhook chama; só vale para quem recebeu a prospecção)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.prospeccao_optout_botao(p_wa_id text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v text[]; v_norm text; v_contact uuid; v_mudou boolean := false; n int;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  v_norm := private.prospeccao_norm_telefone(p_wa_id);
  if v_norm is null then return jsonb_build_object('ok', false, 'motivo', 'telefone_invalido'); end if;
  v := private.prospeccao_variantes_tel(v_norm);
  if not exists (select 1 from public.prospeccao_disparos d where d.telefone_normalizado = any (v)) then
    return jsonb_build_object('ok', false, 'motivo', 'nao_e_prospeccao');
  end if;
  select c.id into v_contact from public.contacts c where c.wa_id = any (v) order by c.created_at limit 1;
  if v_contact is not null then
    update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now(), marketing_consent_source = 'whatsapp'
     where id = v_contact and marketing_consent <> 'opted_out';
    get diagnostics n = row_count;
    v_mudou := n > 0;
    update public.followup_fila set status = 'cancelado', motivo = 'optout_prospeccao' where contact_id = v_contact and status = 'pendente';
  end if;
  update public.prospeccao_expositores set status = 'sem_interesse', proxima_tentativa_em = null
   where telefone_normalizado = any (v) and status <> 'sem_interesse';
  return jsonb_build_object('ok', true, 'mudou', v_mudou, 'contact_id', v_contact);
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 5) Fila e funil passam a informar o bloqueio do disparo
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.prospeccao_fila_listar(
  p_filtro text default 'pendentes_hoje', p_evento_id uuid default null, p_busca text default null, p_limite integer default 60)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_busca text := private.prospeccao_norm_texto(p_busca); v_res jsonb; v_lim boolean := private.prospeccao_disparos_hoje() >= 20;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select coalesce(jsonb_agg(to_jsonb(l) order by l.ja_cliente desc, l.dias_ate_evento, l.tentativas, l.nome_empresa), '[]'::jsonb) into v_res
  from (
    select x.id, x.evento_id, x.nome_empresa, x.segmento, x.cidade, x.telefone_principal, x.telefone_normalizado, x.site, x.instagram,
           x.email_comercial, x.gancho_abertura, x.ja_cliente, x.contact_id, x.status, x.tentativas, x.ultima_ligacao_em,
           x.proxima_tentativa_em, e.nome as evento_nome, e.cidade as evento_cidade, e.regiao_mg, e.data_inicio,
           (e.data_inicio - (now() at time zone 'America/Sao_Paulo')::date) as dias_ate_evento,
           (select count(distinct x2.evento_id) from public.prospeccao_expositores x2
             where x2.id <> x.id and x2.evento_id <> x.evento_id and x2.ultima_ligacao_em is not null
               and ((x.telefone_normalizado is not null and x2.telefone_normalizado = x.telefone_normalizado)
                    or private.prospeccao_norm_texto(x2.nome_empresa) = private.prospeccao_norm_texto(x.nome_empresa))) as outros_eventos_ligados,
           coalesce(private.prospeccao_bloqueio_disparo(x.telefone_normalizado), case when v_lim then 'limite_diario' end) as bloqueio_disparo,
           private.prospeccao_bloqueio_texto(coalesce(private.prospeccao_bloqueio_disparo(x.telefone_normalizado), case when v_lim then 'limite_diario' end)) as bloqueio_texto
    from public.prospeccao_expositores x
    join public.prospeccao_eventos e on e.id = x.evento_id
    where x.status in ('fila', 'retentar')
      and (x.proxima_tentativa_em is null or x.proxima_tentativa_em <= now())
      and e.data_inicio >= (now() at time zone 'America/Sao_Paulo')::date
      and e.status not in ('ignorado', 'encerrado')
      and (p_evento_id is null or x.evento_id = p_evento_id)
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'retentativas' or x.status = 'retentar')
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'ja_clientes' or x.ja_cliente)
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'bh_rmbh' or e.regiao_mg = 'bh_rmbh')
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'interior' or e.regiao_mg = 'interior')
      and (coalesce(v_busca, '') = '' or private.prospeccao_norm_texto(x.nome_empresa) like '%' || v_busca || '%'
           or (regexp_replace(coalesce(p_busca, ''), '[^0-9]', '', 'g') <> ''
               and x.telefone_normalizado like '%' || regexp_replace(coalesce(p_busca, ''), '[^0-9]', '', 'g') || '%'))
    order by x.ja_cliente desc, e.data_inicio, x.tentativas, x.nome_empresa
    limit least(greatest(coalesce(p_limite, 60), 1), 200)
  ) l;
  return v_res;
end $$;

create or replace function public.prospeccao_resumo_funil()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_wa int; v_lig int; v_pagos int; v_semana int; v_disp int; v_resp int;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select count(*) into v_wa from public.prospeccao_expositores where status = 'whatsapp_aberto';
  select count(distinct expositor_id) into v_lig from public.prospeccao_ligacoes;
  select count(*) into v_semana from public.prospeccao_ligacoes where ligado_em >= now() - interval '7 days';
  select count(*) into v_disp from public.prospeccao_disparos where status = 'enviado';
  select count(*) into v_resp from public.prospeccao_disparos d
   where d.status = 'enviado' and exists (select 1 from public.messages m where m.conversation_id = d.conversation_id and m.direction = 'in' and m.created_at > d.enviado_em);
  select count(distinct o.id) into v_pagos
    from public.prospeccao_expositores x
    join public.orders o on o.contact_id = x.contact_id
   where x.contact_id is not null
     and (exists (select 1 from public.prospeccao_ligacoes l where l.expositor_id = x.id and l.resultado = 'pediu_whatsapp' and o.paid_at >= l.ligado_em)
          or exists (select 1 from public.prospeccao_disparos d where d.expositor_id = x.id and d.status = 'enviado' and o.paid_at >= d.enviado_em))
     and o.payment_status = 'aprovado' and not coalesce(o.teste, false) and o.paid_at is not null;
  return jsonb_build_object(
    'eventos_novos', (select count(*) from public.prospeccao_eventos where status = 'novo' and data_inicio >= current_date),
    'eventos_aprovados', (select count(*) from public.prospeccao_eventos where status in ('aprovado', 'extraindo', 'pronto')),
    'expositores_fila', (select count(*) from public.prospeccao_expositores x join public.prospeccao_eventos e on e.id = x.evento_id
                          where x.status in ('fila', 'retentar') and e.data_inicio >= current_date and e.status not in ('ignorado', 'encerrado')),
    'ligacoes_semana', v_semana,
    'whatsapp_abertos', v_wa,
    'taxa_conversao_whatsapp', case when v_lig = 0 then 0 else round(v_wa::numeric * 100 / v_lig, 1) end,
    'pedidos_pagos_prospeccao', v_pagos,
    'disparos_total', v_disp,
    'disparos_hoje', private.prospeccao_disparos_hoje(),
    'limite_diario', 20,
    'respostas_disparo', v_resp);
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 6) Permissões (nada para anon/public) e linha do template no cache até a sincronização trazer o status real da Meta
-- ---------------------------------------------------------------------------------------------------------------
do $$
declare f text;
begin
  foreach f in array array[
    'public.prospeccao_disparo_reservar(uuid,uuid)',
    'public.prospeccao_disparo_cancelar(uuid)',
    'public.prospeccao_disparo_confirmar(uuid,text,text)',
    'public.prospeccao_optout_botao(text)',
    'public.prospeccao_fila_listar(text,uuid,text,integer)',
    'public.prospeccao_resumo_funil()'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
  foreach f in array array[
    'private.prospeccao_bloqueio_disparo(text)', 'private.prospeccao_bloqueio_texto(text)', 'private.prospeccao_disparos_hoje()'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

insert into public.templates_cache (name, language, category, status, body, has_opt_out_button)
select 'prospeccao_evento_b2b', 'pt_BR', 'MARKETING', 'PENDING',
       E'Olá, equipe da {{1}}! Tudo bem?\n\nVimos que vocês vão participar da {{2}} ({{3}}) e já estamos atendendo expositores do evento com crachás, cartões de visita, adesivos, folders e sacolas personalizadas.\n\nTemos criação da arte como cortesia e envio rápido para todo o Brasil (com frete grátis no Centro de BH). Se quiser receber nosso catálogo e orçamento para o evento, é só responder por aqui!',
       false
 where not exists (select 1 from public.templates_cache t where t.name = 'prospeccao_evento_b2b' and t.language = 'pt_BR');
