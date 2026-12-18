-- Fim de ano 2026 (18/12/2026). Aditiva e idempotente.
-- Frente 1: em 04/01/2027 (Brasília) o trecho "empresa-recesso-fim-de-ano-2026" da base da Laura é desativado sozinho.
-- Frente 2: felicitação única de Natal e Ano-Novo por WhatsApp (template MARKETING felicitacao_fim_de_ano_2026), SÓ em 23/12/2026
--           entre 16:00 e 17:45 de Brasília, só para quem já pagou pedido, sem venda, 1 envio por telefone para sempre.
-- Regras no banco: interruptor, janela, template APPROVED, cadência por minuto, reserva antes de falar com a Meta e unicidade do telefone.
set lock_timeout = '5s';

-- ---------------------------------------------------------------------------------------------------------------
-- 1) FRENTE 1: limpeza automática do recesso
-- ---------------------------------------------------------------------------------------------------------------
create or replace function private.recesso_limpar(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_dia date := (p_agora at time zone 'America/Sao_Paulo')::date; v_n int := 0; v_job text; v_cron text[] := '{}';
begin
  -- antes de 04/01/2027 (Brasília) não faz nada
  if v_dia < date '2027-01-04' then return jsonb_build_object('ok', true, 'acao', 'aguardando', 'dia', v_dia); end if;
  -- idempotente: se já está inativo (ou nem existe), não altera nada
  update public.conhecimento set ativo = false where slug = 'empresa-recesso-fim-de-ano-2026' and ativo;
  get diagnostics v_n = row_count;
  -- o recesso e a felicitação acabaram: os agendamentos se removem (o da limpeza por último)
  foreach v_job in array array['felicitacao-fim-de-ano-2026', 'recesso-fim-de-ano-limpeza'] loop
    begin
      if exists (select 1 from cron.job where jobname = v_job) then
        perform cron.unschedule(v_job);
        v_cron := v_cron || v_job;
      end if;
    exception when others then
      raise warning 'Limpeza do recesso: não consegui remover o agendamento %: %', v_job, sqlerrm;
    end;
  end loop;
  return jsonb_build_object('ok', true, 'acao', 'limpo', 'desativados', v_n, 'agendamentos_removidos', to_jsonb(v_cron));
end $$;
revoke all on function private.recesso_limpar(timestamptz) from public, anon, authenticated;
grant execute on function private.recesso_limpar(timestamptz) to service_role;

-- todo dia 00:10 de Brasília (03:10 UTC); só atua a partir de 04/01/2027 e depois se remove
do $$
begin
  if exists (select 1 from cron.job where jobname = 'recesso-fim-de-ano-limpeza') then
    perform cron.unschedule('recesso-fim-de-ano-limpeza');
  end if;
  if (now() at time zone 'America/Sao_Paulo')::date < date '2027-01-05' then
    perform cron.schedule('recesso-fim-de-ano-limpeza', '10 3 * * *', 'select private.recesso_limpar();');
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 2) FRENTE 2: configuração (armada para 23/12/2026; ligado = false é o desligamento rápido)
-- ---------------------------------------------------------------------------------------------------------------
insert into public.app_settings (key, value)
values ('felicitacao_fim_ano_2026', jsonb_build_object(
  'ligado', true,
  'template', 'felicitacao_fim_de_ano_2026',
  'data', '2026-12-23',
  'hora_inicio', '16:00',
  'hora_fim', '17:45',
  'por_minuto', 25,
  'limite_total', 1000,
  'exigir_optin', false))
on conflict (key) do nothing;

-- Template enviado à Meta em 18/12/2026 (id 1799706137793229, MARKETING, sem cabeçalho, rodapé nem botão). Entra no cache como a Meta devolveu (PENDING);
-- a sincronização da tela Templates (ou a própria função, antes do disparo) atualiza o status. Se já existir, não toca.
insert into public.templates_cache (name, language, category, status, body, has_opt_out_button, synced_at)
values ('felicitacao_fim_de_ano_2026', 'pt_BR', 'MARKETING', 'PENDING',
$t$Olá, {{1}}! Passando em nome de toda a equipe da Sua Gráfica BH para agradecer pela parceria e confiança neste ano.

Desejamos um Feliz Natal e um 2027 de muito sucesso e ótimos projetos!

Voltamos ao expediente normal no dia 04/01/2027 e seguimos de portas abertas para o que você precisar no novo ano.$t$, false, now())
on conflict (name, language) do nothing;

-- ---------------------------------------------------------------------------------------------------------------
-- 3) Histórico: UM envio por telefone (variante do 9º dígito incluída) para sempre nesta campanha
-- ---------------------------------------------------------------------------------------------------------------
create table if not exists public.felicitacao_fim_ano_envios (
  id uuid primary key default gen_random_uuid(),
  telefone_chave text not null unique,
  wa_id text not null,
  contact_id uuid references public.contacts(id) on delete set null,
  conversation_id uuid references public.conversations(id) on delete set null,
  template text not null,
  nome_usado text,
  status text not null default 'reservado' check (status in ('reservado', 'enviado', 'falha_recuperavel', 'desistido')),
  tentativas smallint not null default 0,
  proxima_tentativa_em timestamptz,
  ultimo_erro_codigo integer,
  wa_message_id text,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz
);
create index if not exists felicitacao_envios_criado_idx on public.felicitacao_fim_ano_envios (criado_em);
create index if not exists felicitacao_envios_contact_idx on public.felicitacao_fim_ano_envios (contact_id) where contact_id is not null;
create index if not exists felicitacao_envios_conv_idx on public.felicitacao_fim_ano_envios (conversation_id) where conversation_id is not null;
create index if not exists felicitacao_envios_retry_idx on public.felicitacao_fim_ano_envios (proxima_tentativa_em) where status = 'falha_recuperavel';

-- a chave é sempre calculada no banco (mesma regra do Lote D): ninguém contorna a unicidade
create or replace function private.felicitacao_envio_chave() returns trigger language plpgsql set search_path = '' as $$
begin
  new.telefone_chave := private.avaliacao_chave(new.wa_id);
  return new;
end $$;
drop trigger if exists felicitacao_envio_chave on public.felicitacao_fim_ano_envios;
create trigger felicitacao_envio_chave before insert or update of wa_id on public.felicitacao_fim_ano_envios
  for each row execute function private.felicitacao_envio_chave();

alter table public.felicitacao_fim_ano_envios enable row level security;
drop policy if exists felicitacao_envios_staff_ler on public.felicitacao_fim_ano_envios;
create policy felicitacao_envios_staff_ler on public.felicitacao_fim_ano_envios for select to authenticated using (private.is_staff());
revoke all on public.felicitacao_fim_ano_envios from public, anon, authenticated;
grant select on public.felicitacao_fim_ano_envios to authenticated;
grant all on public.felicitacao_fim_ano_envios to service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- 4) Público-alvo: 1 contato por telefone (9º dígito unificado), só quem tem pedido PAGO válido
--    Pago = payment_status 'aprovado' com paid_at, fora de teste, sem cancelamento, estorno, exclusão ou reembolso pendente.
-- ---------------------------------------------------------------------------------------------------------------
create or replace function private.felicitacao_candidatos()
returns table (contact_id uuid, wa_id text, chave text, nome text)
language sql stable security definer set search_path = '' as $$
  select distinct on (private.avaliacao_chave(c.wa_id))
         c.id, c.wa_id, private.avaliacao_chave(c.wa_id),
         left(coalesce(nullif(btrim(private.fu_nome(c.name)), ''), 'cliente'), 40)
    from public.contacts c
    join public.orders o on o.contact_id = c.id
   where o.payment_status = 'aprovado' and o.paid_at is not null and coalesce(o.teste, false) = false
     and o.cancelado_em is null and o.estornado_em is null and o.excluido_em is null and coalesce(o.reembolso_pendente, false) = false
     and c.wa_id is not null
   order by private.avaliacao_chave(c.wa_id), o.paid_at desc, c.id;
$$;

-- Motivo de bloqueio (null = pode receber). Mesma função na reserva, no resumo e nos testes.
create or replace function private.felicitacao_bloqueio(p_contact uuid, p_retentativa boolean default false)
returns text language plpgsql stable security definer set search_path = '' as $$
declare ct public.contacts%rowtype; cfg jsonb; v text[]; v_norm text; v_tpl text;
begin
  select value into cfg from public.app_settings where key = 'felicitacao_fim_ano_2026';
  v_tpl := coalesce(cfg ->> 'template', 'felicitacao_fim_de_ano_2026');
  select * into ct from public.contacts where id = p_contact;
  if not found then return 'contato_inexistente'; end if;
  v_norm := private.prospeccao_norm_telefone(ct.wa_id);
  if v_norm is null then return 'sem_telefone'; end if;
  v := private.prospeccao_variantes_tel(v_norm);
  if coalesce(ct.is_teste, false) or 'teste' = any (coalesce(ct.tags, '{}'))
     or exists (select 1 from public.numeros_teste n where private.avaliacao_chave(n.telefone) = private.avaliacao_chave(ct.wa_id)) then
    return 'teste';
  end if;
  if not exists (select 1 from public.orders o join public.contacts c on c.id = o.contact_id
                  where c.wa_id = any (v) and o.payment_status = 'aprovado' and o.paid_at is not null and coalesce(o.teste, false) = false
                    and o.cancelado_em is null and o.estornado_em is null and o.excluido_em is null and coalesce(o.reembolso_pendente, false) = false) then
    return 'sem_pedido_pago';
  end if;
  if exists (select 1 from public.contacts c where c.wa_id = any (v) and (coalesce(c.optout, false) or c.marketing_consent = 'opted_out'))
     or exists (select 1 from public.marketing_suppressions s where s.wa_id = any (v)) then
    return 'optout';
  end if;
  if coalesce((cfg ->> 'exigir_optin')::boolean, false)
     and not exists (select 1 from public.contacts c where c.wa_id = any (v) and c.marketing_consent = 'opted_in') then
    return 'sem_optin';
  end if;
  if exists (select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id
              where c.wa_id = any (v) and private.l5_conversa_luto(cv.id)) then
    return 'luto';
  end if;
  if exists (select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id
              where c.wa_id = any (v)
                and (cv.needs_human or exists (select 1 from unnest(coalesce(cv.labels, '{}')) l where l ~* '(reclama|defeito|problema)'))) then
    return 'reclamacao_aberta';
  end if;
  if exists (select 1 from public.felicitacao_fim_ano_envios e
              where e.telefone_chave = private.avaliacao_chave(ct.wa_id) and not (p_retentativa and e.status = 'falha_recuperavel'))
     or exists (select 1 from public.messages m join public.conversations cv on cv.id = m.conversation_id join public.contacts c2 on c2.id = cv.contact_id
                 where c2.wa_id = any (v) and m.direction = 'out' and m.template_name = v_tpl) then
    return 'ja_enviado';
  end if;
  return null;
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 5) Próximo envio: interruptor, data/hora, template APPROVED, cadência, teto; reserva ANTES de falar com a Meta
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.felicitacao_proximo(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  cfg jsonb; v_tpl text; v_status text; v_loc timestamp; v_tot int; v_min int; v_porm int; v_motivo text; v_contagem jsonb := '{}'::jsonb;
  r record; v_conv uuid; v_id uuid; v_wa text; v_nome text;
begin
  if coalesce((select auth.role()), '') <> 'service_role' then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into cfg from public.app_settings where key = 'felicitacao_fim_ano_2026';
  if cfg is null or not coalesce((cfg ->> 'ligado')::boolean, false) then return jsonb_build_object('ok', false, 'motivo', 'desligado'); end if;

  -- janela única: só no dia configurado (23/12/2026) e entre hora_inicio e o fim do minuto hora_fim (Brasília)
  v_loc := p_agora at time zone 'America/Sao_Paulo';
  if v_loc::date <> (cfg ->> 'data')::date
     or v_loc::time < (cfg ->> 'hora_inicio')::time
     or v_loc::time >= (cfg ->> 'hora_fim')::time + interval '1 minute' then
    return jsonb_build_object('ok', false, 'motivo', 'fora_da_janela');
  end if;

  v_tpl := coalesce(cfg ->> 'template', 'felicitacao_fim_de_ano_2026');
  select status into v_status from public.templates_cache where name = v_tpl and language = 'pt_BR';
  if v_status is distinct from 'APPROVED' then
    begin
      perform public.alerta_criar('felicitacao_fim_ano', 'alta', null, null, null,
        'Felicitação de fim de ano NÃO enviada: o template ' || v_tpl || ' está ' || coalesce(v_status, 'ausente') || ' na Meta. Zero mensagens saíram.',
        jsonb_build_object('url', 'https://crm.suagraficabh.com.br/templates'),
        'felicitacao_fim_ano:template:' || v_loc::date);
    exception when others then
      raise warning 'Alerta da felicitação falhou: %', sqlerrm;
    end;
    return jsonb_build_object('ok', false, 'motivo', 'template_nao_aprovado', 'status', coalesce(v_status, 'AUSENTE'));
  end if;

  perform pg_advisory_xact_lock(hashtext('felicitacao_fim_ano_2026'));
  -- reserva pendurada (função caiu no meio) NUNCA reenvia: vira desistido e continua bloqueando o telefone
  update public.felicitacao_fim_ano_envios set status = 'desistido' where status = 'reservado' and criado_em < p_agora - interval '10 minutes';

  select count(*) into v_tot from public.felicitacao_fim_ano_envios where status in ('enviado', 'reservado', 'falha_recuperavel');
  if v_tot >= coalesce((cfg ->> 'limite_total')::int, 1000) then return jsonb_build_object('ok', false, 'motivo', 'limite_total'); end if;
  v_porm := least(greatest(coalesce((cfg ->> 'por_minuto')::int, 25), 1), 30);
  select count(*) into v_min from public.felicitacao_fim_ano_envios
   where criado_em > p_agora - interval '60 seconds' and status in ('enviado', 'reservado', 'falha_recuperavel');
  if v_min >= v_porm then return jsonb_build_object('ok', false, 'motivo', 'cadencia'); end if;

  for r in
    select e.contact_id, e.id as envio_id, 0 as ord, e.telefone_chave as chave, null::text as nome, null::text as wa_id
      from public.felicitacao_fim_ano_envios e
     where e.status = 'falha_recuperavel' and e.proxima_tentativa_em <= p_agora
    union all
    select f.contact_id, null, 1, f.chave, f.nome, f.wa_id from private.felicitacao_candidatos() f
     order by 3, 4
     limit 500
  loop
    v_motivo := private.felicitacao_bloqueio(r.contact_id, r.envio_id is not null);
    if v_motivo is not null then
      v_contagem := v_contagem || jsonb_build_object(v_motivo, coalesce((v_contagem ->> v_motivo)::int, 0) + 1);
      continue;
    end if;
    select id into v_conv from public.conversations where contact_id = r.contact_id;
    if r.envio_id is not null then
      update public.felicitacao_fim_ano_envios set status = 'reservado', criado_em = p_agora where id = r.envio_id and status = 'falha_recuperavel';
      select e.wa_id, e.nome_usado into v_wa, v_nome from public.felicitacao_fim_ano_envios e where e.id = r.envio_id;
      v_id := r.envio_id;
    else
      v_wa := r.wa_id; v_nome := r.nome;
      begin
        insert into public.felicitacao_fim_ano_envios (wa_id, telefone_chave, contact_id, conversation_id, template, nome_usado)
        values (v_wa, '', r.contact_id, v_conv, v_tpl, v_nome) returning id into v_id;
      exception when unique_violation then
        v_contagem := v_contagem || jsonb_build_object('ja_enviado', coalesce((v_contagem ->> 'ja_enviado')::int, 0) + 1);
        continue;
      end;
    end if;
    return jsonb_build_object('ok', true, 'envio_id', v_id, 'wa_id', v_wa, 'template', v_tpl, 'variaveis', jsonb_build_array(coalesce(v_nome, 'cliente')));
  end loop;
  return jsonb_build_object('ok', false, 'motivo', 'sem_candidato', 'bloqueados', v_contagem);
end $$;

-- ---------------------------------------------------------------------------------------------------------------
-- 6) Confirmar (grava no histórico da conversa) e falhar (sem fila travada, sem reenvio duplicado)
-- ---------------------------------------------------------------------------------------------------------------
create or replace function public.felicitacao_confirmar(p_envio uuid, p_wa_message_id text, p_corpo text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e public.felicitacao_fim_ano_envios%rowtype; v_conv uuid; v_now timestamptz := now();
begin
  if coalesce((select auth.role()), '') <> 'service_role' then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into e from public.felicitacao_fim_ano_envios where id = p_envio for update;
  if not found then raise exception 'Envio não encontrado.'; end if;
  update public.felicitacao_fim_ano_envios
     set status = 'enviado', enviado_em = v_now, wa_message_id = p_wa_message_id, tentativas = tentativas + 1, proxima_tentativa_em = null
   where id = p_envio;
  v_conv := coalesce(e.conversation_id, (select id from public.conversations where contact_id = e.contact_id));
  if v_conv is not null then
    insert into public.messages (conversation_id, wa_message_id, direction, type, body, template_name, status, created_at)
    values (v_conv, p_wa_message_id, 'out', 'template', left(p_corpo, 4000), e.template, 'sent', v_now)
    on conflict do nothing;
    update public.conversations set last_message_at = v_now, last_message_preview = left(p_corpo, 120) where id = v_conv;
    update public.felicitacao_fim_ano_envios set conversation_id = v_conv where id = p_envio and conversation_id is null;
  end if;
  return jsonb_build_object('ok', true, 'conversation_id', v_conv);
end $$;

-- 131049 (limite de marketing por pessoa), 131026 e demais códigos permanentes: desiste daquele telefone e a fila segue.
-- 130429 (vazão) e 131056 (par): tenta de novo em 2 min, no máximo 3 vezes. 131048, 368 e 130472 (qualidade/restrição): desliga o interruptor e avisa o dono.
create or replace function public.felicitacao_falhar(p_envio uuid, p_codigo integer default null, p_permanente boolean default false)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare e public.felicitacao_fim_ano_envios%rowtype; v_n int; v_status text; v_perm boolean;
begin
  if coalesce((select auth.role()), '') <> 'service_role' then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into e from public.felicitacao_fim_ano_envios where id = p_envio for update;
  if not found then return jsonb_build_object('ok', false); end if;
  if e.status = 'enviado' then return jsonb_build_object('ok', true, 'status', 'enviado'); end if;
  v_n := e.tentativas + 1;
  v_perm := p_permanente or p_codigo in (131049, 131026, 131050, 131051, 132000, 132001, 132005, 132007, 132012, 132015, 132016);
  v_status := case when v_perm or v_n >= 3 then 'desistido' else 'falha_recuperavel' end;
  update public.felicitacao_fim_ano_envios
     set status = v_status, tentativas = v_n, ultimo_erro_codigo = p_codigo,
         proxima_tentativa_em = case when v_status = 'falha_recuperavel' then now() + interval '2 minutes' end
   where id = p_envio;
  if p_codigo in (131048, 368, 130472) then
    update public.app_settings
       set value = value || jsonb_build_object('ligado', false, 'circuito_motivo', 'Meta devolveu o erro ' || p_codigo, 'circuito_em', now())
     where key = 'felicitacao_fim_ano_2026';
    begin
      perform public.alerta_criar('felicitacao_fim_ano', 'alta', null, null, null,
        'Felicitação de fim de ano desligada: a Meta devolveu o erro ' || p_codigo || ' (qualidade ou restrição do número).',
        jsonb_build_object('url', 'https://crm.suagraficabh.com.br/configuracoes'),
        'felicitacao_fim_ano:circuito:' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'));
    exception when others then
      raise warning 'Alerta da felicitação falhou: %', sqlerrm;
    end;
  end if;
  return jsonb_build_object('ok', true, 'status', v_status, 'tentativas', v_n);
end $$;

revoke all on function private.felicitacao_envio_chave() from public, anon;
revoke all on function private.felicitacao_candidatos() from public, anon, authenticated;
revoke all on function private.felicitacao_bloqueio(uuid, boolean) from public, anon, authenticated;
revoke all on function public.felicitacao_proximo(timestamptz) from public, anon, authenticated;
revoke all on function public.felicitacao_confirmar(uuid, text, text) from public, anon, authenticated;
revoke all on function public.felicitacao_falhar(uuid, integer, boolean) from public, anon, authenticated;
grant execute on function public.felicitacao_proximo(timestamptz) to service_role;
grant execute on function public.felicitacao_confirmar(uuid, text, text) to service_role;
grant execute on function public.felicitacao_falhar(uuid, integer, boolean) to service_role;
grant execute on function private.felicitacao_candidatos() to service_role;
grant execute on function private.felicitacao_bloqueio(uuid, boolean) to service_role;

-- ---------------------------------------------------------------------------------------------------------------
-- 7) Agendamento: todo minuto, das 16h às 17h59 de Brasília (19 a 20 UTC), SÓ em 23/12; o banco confere data e hora de novo.
--    Depois de 04/01/2027 a rotina de limpeza do recesso remove este agendamento.
-- ---------------------------------------------------------------------------------------------------------------
do $$
begin
  if exists (select 1 from cron.job where jobname = 'felicitacao-fim-de-ano-2026') then
    perform cron.unschedule('felicitacao-fim-de-ano-2026');
  end if;
  if (now() at time zone 'America/Sao_Paulo')::date < date '2027-01-04' then
    perform cron.schedule(
      'felicitacao-fim-de-ano-2026',
      '* 19-20 23 12 *',
      $job$
        select net.http_post(
          url := 'https://bhlosshvwmlyzhbghsrc.supabase.co/functions/v1/felicitacao-fim-de-ano',
          headers := jsonb_build_object(
            'Content-Type', 'application/json',
            'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret' limit 1)
          ),
          body := '{}'::jsonb
        );
      $job$);
  end if;
end $$;
