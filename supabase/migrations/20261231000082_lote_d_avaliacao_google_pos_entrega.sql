-- Lote D (16/12/2026): convite de avaliação no Google 7 dias depois da entrega, UM por cliente para sempre.
-- Aditiva e idempotente. O envio só nasce do cron (Edge Function avaliacao-google, x-cron-secret) e nasce DESLIGADO:
-- app_settings.avaliacao_google.ligado = false e link_confirmado = false até o dono conferir o link oficial.
-- Regras: sem brinde nem desconto em troca da avaliação; template avaliacao_google_pos_entrega (UTILITY, só APPROVED);
-- se a Meta recategorizar para MARKETING, só sai para quem está opted_in. A regra POS_ENTREGA (aviso de entrega 1 dia depois) não muda.
set lock_timeout = '5s';

-- ---------------------------------------------------------------------------------------------------------------
-- 1) Configuração dedicada (o link oficial fica AQUI; nunca no código)
-- ---------------------------------------------------------------------------------------------------------------
insert into public.app_settings (key, value)
values ('avaliacao_google', jsonb_build_object(
  'ligado', false,
  'link', 'https://g.page/r/CZ6eNNGjdgO4EAE/review',
  'link_confirmado', false,
  'template', 'avaliacao_google_pos_entrega',
  'dias_apos_entrega', 7,
  'janela_max_dias', 30,
  'por_rodada', 5,
  'limite_dia', 30))
on conflict (key) do nothing;

-- ---------------------------------------------------------------------------------------------------------------
-- 2) Chave do telefone: sem o 9 depois do DDD (a mesma pessoa chega com e sem o 9)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function private.avaliacao_chave(p_tel text)
returns text language plpgsql immutable set search_path = '' as $$
declare d text := regexp_replace(coalesce(p_tel, ''), '[^0-9]', '', 'g');
begin
  if length(d) = 13 and d like '55%' and substr(d, 5, 1) = '9' then return substr(d, 1, 4) || substr(d, 6); end if;
  return d;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 3) Histórico: UM convite por cliente, para sempre (a unicidade da chave é a trava definitiva)
-- ---------------------------------------------------------------------------------------------------------------
create table if not exists public.avaliacao_google_convites (
  id uuid primary key default gen_random_uuid(),
  telefone_chave text not null unique,
  wa_id text not null,
  contact_id uuid references public.contacts(id) on delete set null,
  order_id uuid references public.orders(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  template text not null,
  status text not null default 'reservado' check (status in ('reservado', 'enviado', 'falha_recuperavel', 'desistido')),
  tentativas smallint not null default 0,
  proxima_tentativa_em timestamptz,
  ultimo_erro_codigo integer,
  wa_message_id text,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz
);
create index if not exists avaliacao_google_convites_dia_idx on public.avaliacao_google_convites (criado_em);
create index if not exists avaliacao_google_convites_contact_idx on public.avaliacao_google_convites (contact_id) where contact_id is not null;
create index if not exists avaliacao_google_convites_order_idx on public.avaliacao_google_convites (order_id) where order_id is not null;
create index if not exists avaliacao_google_convites_conv_idx on public.avaliacao_google_convites (conversation_id) where conversation_id is not null;
create index if not exists avaliacao_google_convites_retry_idx on public.avaliacao_google_convites (proxima_tentativa_em) where status = 'falha_recuperavel';

-- a chave é sempre calculada no banco: ninguém contorna a unicidade mandando uma chave diferente
create or replace function private.avaliacao_convite_chave() returns trigger language plpgsql set search_path = '' as $$
begin
  new.telefone_chave := private.avaliacao_chave(new.wa_id);
  return new;
end $$;
drop trigger if exists avaliacao_convite_chave on public.avaliacao_google_convites;
create trigger avaliacao_convite_chave before insert or update of wa_id on public.avaliacao_google_convites
  for each row execute function private.avaliacao_convite_chave();

alter table public.avaliacao_google_convites enable row level security;
drop policy if exists avaliacao_google_convites_staff_ler on public.avaliacao_google_convites;
create policy avaliacao_google_convites_staff_ler on public.avaliacao_google_convites for select to authenticated using (private.is_staff());
revoke all on public.avaliacao_google_convites from public, anon, authenticated;
grant select on public.avaliacao_google_convites to authenticated;
grant all on public.avaliacao_google_convites to service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- 4) Sinais de problema na mensagem do cliente (defeito, erro, reclamação)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function private.avaliacao_msg_problema(p text)
returns boolean language sql immutable set search_path = '' as $$
  select private.msg_cliente_irritado(p)
      or coalesce(p, '') ~* '(\mdefeit\w*|\merrad[oa]s?\M|\mveio\s+(errad|torto|rasgad|manchad|amassad)\w*|\mmanchad[oa]s?\M|\mamassad[oa]s?\M|\mborrad[oa]s?\M|\mcor(es)?\s+diferente\w*|\mnão\s+gostei\M|\mnao\s+gostei\M|\mprejuízo\M|\mprejuizo\M|\mrefazer\M|\mtrocar\M|\mproblema\M)';
$$;

-- ---------------------------------------------------------------------------------------------------------------
-- 5) Bloqueio: devolve o motivo (ou null se pode convidar). Mesma função na fila, na reserva e nos testes.
--    p_retentativa = true ignora a linha 'falha_recuperavel' do próprio cliente (nova tentativa do mesmo convite).
-- ---------------------------------------------------------------------------------------------------------------
create or replace function private.avaliacao_bloqueio(p_order uuid, p_agora timestamptz default now(), p_retentativa boolean default false)
returns text language plpgsql stable security definer set search_path = '' as $$
declare
  o public.orders%rowtype; ct public.contacts%rowtype;
  cfg jsonb; v_dias int; v_max int; d timestamptz; v text[]; v_cat text; v_ult_inbound timestamptz;
begin
  select value into cfg from public.app_settings where key = 'avaliacao_google';
  v_dias := coalesce((cfg ->> 'dias_apos_entrega')::int, 7);
  v_max := coalesce((cfg ->> 'janela_max_dias')::int, 30);

  select * into o from public.orders where id = p_order;
  if not found then return 'pedido_inexistente'; end if;
  select * into ct from public.contacts where id = o.contact_id;
  if not found or ct.wa_id is null or length(ct.wa_id) < 12 then return 'sem_telefone'; end if;

  if coalesce(o.teste, false) or coalesce(ct.is_teste, false) or 'teste' = any (coalesce(ct.tags, '{}'))
     or exists (select 1 from public.numeros_teste n where private.avaliacao_chave(n.telefone) = private.avaliacao_chave(ct.wa_id)) then
    return 'teste';
  end if;
  if o.stage <> 'entregue' then return 'nao_entregue'; end if;
  if o.cancelado_em is not null or o.estornado_em is not null or o.excluido_em is not null or o.arquivado_em is not null
     or coalesce(o.reembolso_pendente, false) then
    return 'cancelado_estornado_excluido';
  end if;

  d := coalesce(o.delivered_at, o.stage_entered_at);
  if d is null or d > p_agora - make_interval(days => v_dias) then return 'menos_de_7_dias'; end if;
  if d < p_agora - make_interval(days => v_max) then return 'fora_da_janela'; end if;

  v := private.prospeccao_variantes_tel(private.prospeccao_norm_telefone(ct.wa_id));
  if v = '{}' then v := array[ct.wa_id]; end if;

  -- 1 convite por cliente na vida (variante do 9º dígito incluída); reserva já gravada também bloqueia
  if exists (select 1 from public.avaliacao_google_convites c
              where c.telefone_chave = private.avaliacao_chave(ct.wa_id)
                and not (p_retentativa and c.status = 'falha_recuperavel')) then
    return 'ja_convidado';
  end if;
  -- quem já recebeu qualquer pedido de avaliação antes (template antigo ou novo) não recebe de novo
  if exists (select 1 from public.messages m join public.conversations cv on cv.id = m.conversation_id join public.contacts c2 on c2.id = cv.contact_id
              where c2.wa_id = any (v) and m.direction = 'out' and m.template_name in ('pos_venda_avaliacao', 'avaliacao_google_pos_entrega')) then
    return 'ja_convidado';
  end if;

  if exists (select 1 from public.contacts c where c.wa_id = any (v) and (coalesce(c.optout, false) or c.marketing_consent = 'opted_out'))
     or exists (select 1 from public.marketing_suppressions s where s.wa_id = any (v)) then
    return 'optout';
  end if;

  -- se a Meta recategorizar o template como MARKETING, só quem consentiu
  select upper(t.category) into v_cat from public.templates_cache t
   where t.name = coalesce(cfg ->> 'template', 'avaliacao_google_pos_entrega') and t.language = 'pt_BR';
  if v_cat = 'MARKETING' and not exists (select 1 from public.contacts c where c.wa_id = any (v) and c.marketing_consent = 'opted_in') then
    return 'marketing_sem_consentimento';
  end if;

  -- luto, atendimento humano aberto, etiqueta de reclamação e mensagem de problema depois da entrega
  if exists (select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id
              where c.wa_id = any (v) and private.l5_conversa_luto(cv.id)) then
    return 'luto';
  end if;
  if exists (select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id
              where c.wa_id = any (v)
                and (cv.needs_human or exists (select 1 from unnest(coalesce(cv.labels, '{}')) l where l ~* '(reclama|defeito|problema)'))) then
    return 'reclamacao_aberta';
  end if;
  if exists (select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id join public.messages m on m.conversation_id = cv.id
              where c.wa_id = any (v) and m.direction = 'in' and m.deleted_at is null and m.created_at >= d - interval '3 days'
                and private.avaliacao_msg_problema(concat_ws(' ', m.body, m.meta ->> 'transcricao'))) then
    return 'reclamacao_aberta';
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 6) Próximo convite: confere interruptor, link, horário, template e teto; reserva ANTES de falar com a Meta
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.avaliacao_google_proximo(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  cfg jsonb; v_tpl text; v_status text; v_hoje int; v_limite int; v_link text; v_motivo text;
  r record; ct public.contacts%rowtype; v_conv uuid; v_id uuid; v_ped text; v_nome text; v_contagem jsonb := '{}'::jsonb;
  v_loc timestamp;
begin
  if coalesce((select auth.role()), '') <> 'service_role' then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into cfg from public.app_settings where key = 'avaliacao_google';
  if cfg is null or not coalesce((cfg ->> 'ligado')::boolean, false) then return jsonb_build_object('ok', false, 'motivo', 'desligado'); end if;
  v_link := btrim(coalesce(cfg ->> 'link', ''));
  if v_link !~ '^https://' or not coalesce((cfg ->> 'link_confirmado')::boolean, false) then return jsonb_build_object('ok', false, 'motivo', 'sem_link_confirmado'); end if;

  v_loc := p_agora at time zone 'America/Sao_Paulo';
  if extract(isodow from v_loc) not between 1 and 6 or v_loc::time < time '09:00' or v_loc::time >= time '18:00' then
    return jsonb_build_object('ok', false, 'motivo', 'fora_do_horario');
  end if;

  v_tpl := coalesce(cfg ->> 'template', 'avaliacao_google_pos_entrega');
  select status into v_status from public.templates_cache where name = v_tpl and language = 'pt_BR';
  if v_status is distinct from 'APPROVED' then return jsonb_build_object('ok', false, 'motivo', 'template_nao_aprovado', 'status', coalesce(v_status, 'AUSENTE')); end if;

  perform pg_advisory_xact_lock(hashtext('avaliacao_google'));
  -- reserva pendurada (função caiu no meio) NUNCA reenvia: vira desistido e continua bloqueando o telefone
  update public.avaliacao_google_convites set status = 'desistido' where status = 'reservado' and criado_em < p_agora - interval '10 minutes';

  v_limite := coalesce((cfg ->> 'limite_dia')::int, 30);
  select count(*) into v_hoje from public.avaliacao_google_convites
   where (criado_em at time zone 'America/Sao_Paulo')::date = v_loc::date and status in ('enviado', 'reservado', 'falha_recuperavel');
  if v_hoje >= v_limite then return jsonb_build_object('ok', false, 'motivo', 'limite_diario'); end if;

  -- 1º) nova tentativa de convite com falha recuperável já vencida; 2º) pedidos entregues na janela, do mais antigo para o mais novo
  for r in
    select c.order_id, c.id as convite_id, 0 as ord, coalesce(o.delivered_at, o.stage_entered_at) as d
      from public.avaliacao_google_convites c join public.orders o on o.id = c.order_id
     where c.status = 'falha_recuperavel' and c.proxima_tentativa_em <= p_agora
    union all
    select o.id, null, 1, coalesce(o.delivered_at, o.stage_entered_at)
      from public.orders o
     where o.stage = 'entregue' and coalesce(o.teste, false) = false
       and coalesce(o.delivered_at, o.stage_entered_at) between p_agora - make_interval(days => coalesce((cfg ->> 'janela_max_dias')::int, 30))
                                                           and p_agora - make_interval(days => coalesce((cfg ->> 'dias_apos_entrega')::int, 7))
     order by 3, 4
     limit 200
  loop
    v_motivo := private.avaliacao_bloqueio(r.order_id, p_agora, r.convite_id is not null);
    if v_motivo is not null then
      v_contagem := v_contagem || jsonb_build_object(v_motivo, coalesce((v_contagem ->> v_motivo)::int, 0) + 1);
      continue;
    end if;
    select c.* into ct from public.contacts c join public.orders o on o.contact_id = c.id where o.id = r.order_id;
    select id into v_conv from public.conversations where contact_id = ct.id;
    select 'SG-' || lpad(o.number::text, 4, '0') into v_ped from public.orders o where o.id = r.order_id;
    v_nome := coalesce(nullif(btrim(private.fu_nome(ct.name)), ''), 'tudo bem');

    if r.convite_id is not null then
      update public.avaliacao_google_convites set status = 'reservado', criado_em = p_agora where id = r.convite_id and status = 'falha_recuperavel';
      v_id := r.convite_id;
    else
      begin
        insert into public.avaliacao_google_convites (wa_id, telefone_chave, contact_id, order_id, conversation_id, template)
        values (ct.wa_id, '', ct.id, r.order_id, v_conv, v_tpl) returning id into v_id;
      exception when unique_violation then
        v_contagem := v_contagem || jsonb_build_object('ja_convidado', coalesce((v_contagem ->> 'ja_convidado')::int, 0) + 1);
        continue;
      end;
    end if;
    return jsonb_build_object('ok', true, 'convite_id', v_id, 'wa_id', ct.wa_id, 'template', v_tpl,
      'variaveis', jsonb_build_array(left(v_nome, 40), v_ped, v_link));
  end loop;
  return jsonb_build_object('ok', false, 'motivo', 'sem_candidato', 'bloqueados', v_contagem);
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 7) Confirmar (grava no histórico da conversa) e falhar (sem loop de reenvio)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.avaliacao_google_confirmar(p_convite uuid, p_wa_message_id text, p_corpo text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c public.avaliacao_google_convites%rowtype; v_conv uuid; v_now timestamptz := now();
begin
  if coalesce((select auth.role()), '') <> 'service_role' then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into c from public.avaliacao_google_convites where id = p_convite for update;
  if not found then raise exception 'Convite não encontrado.'; end if;
  update public.avaliacao_google_convites
     set status = 'enviado', enviado_em = v_now, wa_message_id = p_wa_message_id, tentativas = tentativas + 1, proxima_tentativa_em = null
   where id = p_convite;
  v_conv := coalesce(c.conversation_id, (select id from public.conversations where contact_id = c.contact_id));
  if v_conv is not null then
    insert into public.messages (conversation_id, wa_message_id, direction, type, body, template_name, status, created_at)
    values (v_conv, p_wa_message_id, 'out', 'template', left(p_corpo, 4000), c.template, 'sent', v_now)
    on conflict do nothing;
    update public.conversations set last_message_at = v_now, last_message_preview = left(p_corpo, 120) where id = v_conv;
    update public.avaliacao_google_convites set conversation_id = v_conv where id = p_convite and conversation_id is null;
  end if;
  return jsonb_build_object('ok', true, 'conversation_id', v_conv);
end $$;

-- Falha antes da entrega: permanente ou 3ª tentativa = desistido (continua bloqueando o telefone); recuperável espera 1 h, depois 6 h.
-- Erro de qualidade/limite do número desliga o interruptor e avisa o dono.
create or replace function public.avaliacao_google_falhar(p_convite uuid, p_codigo integer default null, p_permanente boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare c public.avaliacao_google_convites%rowtype; v_n int; v_status text;
begin
  if coalesce((select auth.role()), '') <> 'service_role' then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into c from public.avaliacao_google_convites where id = p_convite for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if c.status = 'enviado' then return jsonb_build_object('ok', true, 'status', 'enviado'); end if;
  v_n := c.tentativas + 1;
  v_status := case when p_permanente or v_n >= 3 then 'desistido' else 'falha_recuperavel' end;
  update public.avaliacao_google_convites
     set status = v_status, tentativas = v_n, ultimo_erro_codigo = p_codigo,
         proxima_tentativa_em = case when v_status = 'falha_recuperavel' then now() + case v_n when 1 then interval '1 hour' else interval '6 hours' end end
   where id = p_convite;
  if p_codigo in (130429, 131048, 131049, 131056, 368, 130472) then
    update public.app_settings
       set value = value || jsonb_build_object('ligado', false, 'circuito_motivo', 'Meta devolveu o erro ' || p_codigo, 'circuito_em', now())
     where key = 'avaliacao_google';
    begin
      perform public.alerta_criar('avaliacao_google', 'alta', null, null, null,
        'Convite de avaliação no Google desligado: a Meta devolveu o erro ' || p_codigo || ' (qualidade ou limite do número).',
        jsonb_build_object('url', 'https://crm.suagraficabh.com.br/configuracoes'),
        'avaliacao_google:circuito:' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'));
    exception when others then
      raise warning 'Alerta do convite de avaliação falhou: %', sqlerrm;
    end;
  end if;
  return jsonb_build_object('ok', true, 'status', v_status, 'tentativas', v_n);
end $$;

revoke all on function private.avaliacao_chave(text) from public, anon;
revoke all on function private.avaliacao_convite_chave() from public, anon;
revoke all on function private.avaliacao_msg_problema(text) from public, anon;
revoke all on function private.avaliacao_bloqueio(uuid, timestamptz, boolean) from public, anon, authenticated;
revoke all on function public.avaliacao_google_proximo(timestamptz) from public, anon, authenticated;
revoke all on function public.avaliacao_google_confirmar(uuid, text, text) from public, anon, authenticated;
revoke all on function public.avaliacao_google_falhar(uuid, integer, boolean) from public, anon, authenticated;
grant execute on function public.avaliacao_google_proximo(timestamptz) to service_role;
grant execute on function public.avaliacao_google_confirmar(uuid, text, text) to service_role;
grant execute on function public.avaliacao_google_falhar(uuid, integer, boolean) to service_role;
grant execute on function private.avaliacao_bloqueio(uuid, timestamptz, boolean) to service_role;
grant execute on function private.avaliacao_chave(text) to service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- 8) Agendamento: a cada 15 min, segunda a sábado, 09:00 a 17:59 de Brasília (12 a 20 UTC); o banco confere o horário de novo
-- ---------------------------------------------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from cron.job where jobname = 'avaliacao-google-disparo') then
    perform cron.unschedule('avaliacao-google-disparo');
  end if;
  perform cron.schedule(
    'avaliacao-google-disparo',
    '*/15 12-20 * * 1-6',
    $job$
      select net.http_post(
        url := 'https://bhlosshvwmlyzhbghsrc.supabase.co/functions/v1/avaliacao-google',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret' limit 1)
        ),
        body := '{}'::jsonb
      );
    $job$);
end $$;
