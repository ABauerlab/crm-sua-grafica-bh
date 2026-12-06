-- Retorno combinado (06/12/2026): o cliente diz "fecho na sexta" / "volto dia 10" e a gente chama no início desse dia.
-- Aditiva e idempotente. Reaproveita o motor de follow-up (followup_fila -> WF6 a cada 3 min -> followup_reservar -> followup_montar
-- -> proativo-enviar -> followup_resultado), então valem as travas que já existem: opt-out, 1 proativa por dia, pausa geral e
-- janela de horário. Nenhum workflow do n8n muda.
--   1. retornos_agendados: o compromisso (data, nota, origem 'atendente' ou 'auto'), 1 pendente por contato.
--   2. private.retorno_extrair_data: lê a data na fala do cliente (amanhã, sexta, dia 10, semana que vem) só com intenção de voltar.
--   3. Gatilho em messages: o cliente combinou voltar e tem negociação aberta -> cria o retorno sozinho (vale na IA e no modo manual).
--   4. Regra RETORNO (09h às 19h) na família "cadencia" do followup_reservar; followup_montar_retorno monta o texto livre ou o template
--      UTILITY retorno_combinado. Sem como enviar (modo humano, janela fechada sem template aprovado) vira alerta ao dono.
--   5. public.retorno_agendar / retorno_cancelar para o botão do chat.
set lock_timeout = '5s';

-- ------------------------------------------------------------------ 1. tabela
create table if not exists public.retornos_agendados (
  id uuid primary key default gen_random_uuid(),
  contact_id uuid not null references public.contacts(id) on delete cascade,
  conversation_id uuid references public.conversations(id) on delete set null,
  order_id uuid references public.orders(id) on delete set null,
  orcamento_id uuid references public.orcamentos(id) on delete set null,
  data_retorno date not null,
  nota text,
  origem text not null default 'atendente' check (origem in ('atendente', 'auto', 'laura')),
  trecho text,
  status text not null default 'pendente' check (status in ('pendente', 'enviado', 'cancelado', 'pulado', 'erro')),
  motivo text,
  fila_id uuid,
  criado_por uuid,
  criado_em timestamptz not null default now(),
  enviado_em timestamptz
);
comment on table public.retornos_agendados is 'Retorno combinado com o cliente: no início do dia marcado a Laura (ou um alerta ao dono, no modo manual) retoma a venda.';
create unique index if not exists retornos_agendados_um_pendente on public.retornos_agendados (contact_id) where status = 'pendente';
create index if not exists retornos_agendados_conversa on public.retornos_agendados (conversation_id, criado_em desc);
create index if not exists retornos_agendados_data on public.retornos_agendados (data_retorno) where status = 'pendente';

alter table public.retornos_agendados enable row level security;
drop policy if exists retornos_agendados_ler on public.retornos_agendados;
create policy retornos_agendados_ler on public.retornos_agendados for select to authenticated using ((select private.is_staff()));
revoke all on public.retornos_agendados from anon;
revoke insert, update, delete on public.retornos_agendados from authenticated;

-- ------------------------------------------------------------------ 2. regra do motor
alter table public.followup_regras drop constraint if exists followup_regras_referencia_check;
alter table public.followup_regras add constraint followup_regras_referencia_check
  check (referencia = any (array['orcamento_enviado', 'link_pagamento', 'pedido_entregue', 'pedido_pago', 'conversa_parada', 'checkout_aberto',
                                 'anuncio_parado', 'recusa_preco', 'carrinho_abandonado', 'ad_3h', 'rec_pagamento', 'rec_cotacao', 'retorno_agendado']));

insert into public.followup_regras (codigo, descricao, referencia, atraso_minutos, template_janela_fechada, hora_min, hora_max, ativo, revisar) values
  ('RETORNO', 'Retorno combinado: no início do dia que o cliente marcou (ou que o atendente marcou), retoma a venda. Texto livre com a janela aberta; fora dela, template UTILITY retorno_combinado. Modo manual vira alerta ao dono', 'retorno_agendado', 0, 'retorno_combinado', 9, 19, true, false)
on conflict (codigo) do update set descricao = excluded.descricao, referencia = excluded.referencia, template_janela_fechada = excluded.template_janela_fechada,
  hora_min = excluded.hora_min, hora_max = excluded.hora_max;

-- ------------------------------------------------------------------ 3. leitura da data na fala do cliente
create or replace function private.retorno_extrair_data(p text, p_agora timestamptz default now())
returns date language plpgsql stable set search_path = '' as $$
declare
  t text := lower(extensions.unaccent(coalesce(p, '')));
  hoje date := (p_agora at time zone 'America/Sao_Paulo')::date;
  dow integer := extract(isodow from (p_agora at time zone 'America/Sao_Paulo')::date)::integer;
  d date; m text[]; alvo integer; n integer;
begin
  if t = '' or t ~ '\?' then return null; end if;
  if t ~ '(nao (vou|vamos|quero|preciso)|desist|ja (fechei|comprei|resolvi)|sem interesse|deixa pra la)' then return null; end if;
  -- intenção de voltar/fechar numa data (sem ela, "sexta" sozinho não vira retorno)
  if t !~ '(\m(vou|vamos|irei|iremos|vai|posso)\M.{0,30}\m(fechar|pagar|chamar|avisar|retornar|voltar|confirmar|decidir|definir|aprovar|resolver|passar|falar|conversar|alinhar|ver|fazer o pedido)\M|\mfecho\M|\mfechamos\M|\mte (chamo|aviso|retorno|falo|confirmo|procuro|mando)\M|\mretorno\M|\mvolto\M|\mconfirmo\M|\mentro em contato\M|\mdou (um )?retorno\M)' then return null; end if;

  if t ~ '\mdepois de amanha\M' then d := hoje + 2;
  elsif t ~ '\mamanha\M' then d := hoje + 1;
  else
    m := regexp_match(t, '\m(segunda|terca|quarta|quinta|sexta|sabado|domingo)(-feira)?\M');
    if m is not null then
      alvo := case m[1] when 'segunda' then 1 when 'terca' then 2 when 'quarta' then 3 when 'quinta' then 4 when 'sexta' then 5 when 'sabado' then 6 else 7 end;
      d := hoje + ((alvo - dow + 6) % 7) + 1; -- próxima ocorrência, sempre depois de hoje
      if t ~ '(semana que vem|proxima semana|semana seguinte)' and d < hoje + (8 - dow) then d := d + 7; end if;
    elsif t ~ '(semana que vem|proxima semana|semana seguinte)' then
      d := hoje + (8 - dow);
    else
      -- "dia 10 de janeiro" e "10/01": o mês vem na frase; sem ano, vale o próximo que ainda não passou
      m := regexp_match(t, '\mdia (\d{1,2}) de (janeiro|fevereiro|marco|abril|maio|junho|julho|agosto|setembro|outubro|novembro|dezembro)\M');
      if m is not null then
        n := array_position(array['janeiro','fevereiro','marco','abril','maio','junho','julho','agosto','setembro','outubro','novembro','dezembro'], m[2]);
        m := array[m[1], n::text];
      else
        m := regexp_match(t, '\m(\d{1,2})/(\d{1,2})\M');
      end if;
      if m is not null and m[2] ~ '^\d+$' and m[2]::integer between 1 and 12 and m[1]::integer between 1 and 31 then
        begin
          d := make_date(extract(year from hoje)::integer, m[2]::integer, m[1]::integer);
          if d <= hoje then d := make_date(extract(year from hoje)::integer + 1, m[2]::integer, m[1]::integer); end if;
        exception when others then return null;
        end;
      elsif t ~ '\mdia \d{1,2} de [a-z]' then
        return null; -- mês que não reconheço: melhor não marcar do que marcar errado
      else
        m := regexp_match(t, '\mdia (\d{1,2})\M');
      end if;
      if d is null and m is not null then
        n := m[1]::integer;
        if n between 1 and 31 then
          begin
            if n > extract(day from hoje)::integer then d := make_date(extract(year from hoje)::integer, extract(month from hoje)::integer, n);
            else d := make_date(extract(year from (hoje + interval '1 month'))::integer, extract(month from (hoje + interval '1 month'))::integer, n);
            end if;
          exception when others then return null;
          end;
        end if;
      end if;
    end if;
  end if;
  if d is null then return null; end if;
  -- a gráfica não atende no fim de semana: o retorno vai para a segunda
  if extract(isodow from d) = 6 then d := d + 2; elsif extract(isodow from d) = 7 then d := d + 1; end if;
  if d <= hoje or d > hoje + 45 then return null; end if;
  return d;
end $$;
revoke all on function private.retorno_extrair_data(text, timestamptz) from public, anon, authenticated;

-- ------------------------------------------------------------------ 4. criar o retorno (um só caminho: botão, gatilho e Laura)
create or replace function private.retorno_criar(p_conversa uuid, p_data date, p_nota text, p_origem text, p_por uuid, p_trecho text default null, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_contact uuid; v_hoje date := (p_agora at time zone 'America/Sao_Paulo')::date; v_teste boolean; v_orc uuid; v_ord uuid;
  v_id uuid := gen_random_uuid(); v_quando timestamptz; v_fila uuid; v_prod text;
begin
  select cv.contact_id, coalesce(ct.is_teste, false) into v_contact, v_teste
    from public.conversations cv join public.contacts ct on ct.id = cv.contact_id where cv.id = p_conversa;
  if v_contact is null then return jsonb_build_object('ok', false, 'motivo', 'conversa_inexistente'); end if;
  if p_data is null or p_data < v_hoje then return jsonb_build_object('ok', false, 'motivo', 'data_no_passado'); end if;
  if p_data > v_hoje + 120 then return jsonb_build_object('ok', false, 'motivo', 'data_longe_demais'); end if;

  select o.id into v_orc from public.orcamentos o
   where o.contact_id = v_contact and o.status in ('rascunho', 'enviado') and coalesce(o.total, 0) > 0 and o.criado_em > p_agora - interval '30 days'
   order by o.criado_em desc limit 1;
  select x.id into v_ord from public.orders x
   where x.contact_id = v_contact and x.excluido_em is null and x.cancelado_em is null and x.payment_status <> 'aprovado' and not coalesce(x.payment_manual, false)
     and x.stage in ('novo', 'cotando', 'aguardando_pagamento', 'arte_sem_pagamento')
   order by x.created_at desc limit 1;
  v_prod := private.rec_produto(v_orc, v_ord);

  -- um retorno pendente por contato: o novo substitui o anterior
  update public.followup_fila set status = 'cancelado', motivo = 'retorno_substituido'
   where status = 'pendente' and regra_codigo = 'RETORNO' and contact_id = v_contact;
  update public.retornos_agendados set status = 'cancelado', motivo = 'substituido' where contact_id = v_contact and status = 'pendente';

  insert into public.retornos_agendados (id, contact_id, conversation_id, order_id, orcamento_id, data_retorno, nota, origem, trecho, criado_por)
  values (v_id, v_contact, p_conversa, v_ord, v_orc, p_data, nullif(left(btrim(coalesce(p_nota, '')), 300), ''),
          case when p_origem in ('atendente', 'auto', 'laura') then p_origem else 'atendente' end, left(p_trecho, 300), p_por);

  -- início do dia marcado (09h de Brasília); se for hoje, sai no próximo ciclo
  v_quando := greatest(((p_data::timestamp + interval '9 hours') at time zone 'America/Sao_Paulo'), p_agora + interval '1 minute');
  insert into public.followup_fila (contact_id, conversation_id, orcamento_id, order_id, regra_codigo, chave, agendado_para, teste, produto)
  values (v_contact, p_conversa, v_orc, v_ord, 'RETORNO', 'RETORNO:' || v_id::text, v_quando, v_teste, v_prod)
  returning id into v_fila;
  update public.retornos_agendados set fila_id = v_fila where id = v_id;

  -- quem combinou de voltar não recebe cobrança no meio do caminho
  update public.followup_fila set status = 'cancelado', motivo = 'retorno_combinado'
   where contact_id = v_contact and status = 'pendente' and regra_codigo ~ '^(F[1-4]|Q[1-2]|CARRINHO|REC_)';
  return jsonb_build_object('ok', true, 'id', v_id, 'data', p_data, 'quando', v_quando);
end $$;
revoke all on function private.retorno_criar(uuid, date, text, text, uuid, text, timestamptz) from public, anon, authenticated;

create or replace function public.retorno_agendar(p_conversa uuid, p_data date, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not (private.is_staff() or private.dono_ou_servidor()) then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  return private.retorno_criar(p_conversa, p_data, p_nota, 'atendente', auth.uid());
end $$;
revoke all on function public.retorno_agendar(uuid, date, text) from public, anon;
grant execute on function public.retorno_agendar(uuid, date, text) to authenticated, service_role;

-- a Laura (n8n, service role) também pode marcar, caso o dono queira uma ferramenta depois
create or replace function public.agente_agendar_retorno(p_conversation uuid, p_data date, p_nota text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  return private.retorno_criar(p_conversation, p_data, p_nota, 'laura', null);
end $$;
revoke all on function public.agente_agendar_retorno(uuid, date, text) from public, anon, authenticated;
grant execute on function public.agente_agendar_retorno(uuid, date, text) to service_role;

create or replace function public.retorno_cancelar(p_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r public.retornos_agendados%rowtype;
begin
  if not (private.is_staff() or private.dono_ou_servidor()) then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into r from public.retornos_agendados where id = p_id for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'inexistente'); end if;
  if r.status <> 'pendente' then return jsonb_build_object('ok', true, 'ja_encerrado', true, 'status', r.status); end if;
  update public.retornos_agendados set status = 'cancelado', motivo = 'cancelado_pela_equipe' where id = r.id;
  update public.followup_fila set status = 'cancelado', motivo = 'retorno_cancelado' where id = r.fila_id and status in ('pendente', 'reservado');
  return jsonb_build_object('ok', true);
end $$;
revoke all on function public.retorno_cancelar(uuid) from public, anon;
grant execute on function public.retorno_cancelar(uuid) to authenticated, service_role;

-- ------------------------------------------------------------------ 5. o cliente combinou de voltar: cria sozinho (IA ou manual)
create or replace function private.retorno_auto_trg()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_data date; v_contact uuid; v_aberta boolean;
begin
  if new.direction <> 'in' or new.body is null or coalesce(new.type, 'text') not in ('text', 'audio') then return new; end if;
  v_data := private.retorno_extrair_data(new.body, coalesce(new.created_at, now()));
  if v_data is null then return new; end if;
  select cv.contact_id into v_contact from public.conversations cv where cv.id = new.conversation_id;
  if v_contact is null then return new; end if;
  -- só com negociação aberta: orçamento com valor ou pedido ainda sem pagamento
  select exists (select 1 from public.orcamentos o where o.contact_id = v_contact and o.status in ('rascunho', 'enviado') and coalesce(o.total, 0) > 0 and o.criado_em > now() - interval '30 days')
      or exists (select 1 from public.orders x where x.contact_id = v_contact and x.excluido_em is null and x.cancelado_em is null and x.payment_status <> 'aprovado'
                   and not coalesce(x.payment_manual, false) and x.stage in ('novo', 'cotando', 'aguardando_pagamento', 'arte_sem_pagamento') and x.created_at > now() - interval '30 days')
    into v_aberta;
  if not v_aberta then return new; end if;
  -- não sobrepõe um retorno que a equipe marcou à mão para o mesmo contato
  if exists (select 1 from public.retornos_agendados r where r.contact_id = v_contact and r.status = 'pendente' and r.origem = 'atendente') then return new; end if;
  perform private.retorno_criar(new.conversation_id, v_data, null, 'auto', null, new.body, coalesce(new.created_at, now()));
  return new;
exception when others then
  return new; -- nunca bloqueia a entrada de mensagens
end $$;

drop trigger if exists messages_retorno_auto on public.messages;
create trigger messages_retorno_auto after insert on public.messages
  for each row when (new.direction = 'in') execute function private.retorno_auto_trg();

-- ------------------------------------------------------------------ 6. espelho: o resultado da fila volta para o retorno
create or replace function private.retorno_sync_fila()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.regra_codigo <> 'RETORNO' or new.status is not distinct from old.status then return new; end if;
  if new.status in ('enviado', 'cancelado', 'pulado', 'erro') then
    update public.retornos_agendados
       set status = new.status, motivo = coalesce(new.motivo, motivo), enviado_em = case when new.status = 'enviado' then coalesce(new.enviado_em, now()) end
     where fila_id = new.id and status = 'pendente';
  end if;
  return new;
exception when others then
  return new;
end $$;
drop trigger if exists followup_fila_retorno_sync on public.followup_fila;
create trigger followup_fila_retorno_sync after update of status on public.followup_fila
  for each row execute function private.retorno_sync_fila();

-- ------------------------------------------------------------------ 7. montagem da mensagem do dia
create or replace function private.followup_montar_retorno(p_fila uuid, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  f public.followup_fila%rowtype; r public.retornos_agendados%rowtype; ct public.contacts%rowtype; cv public.conversations%rowtype;
  v_hoje date := (p_agora at time zone 'America/Sao_Paulo')::date; v_janela boolean; v_nome text; v_assunto text; v_prod text; v_texto text;
  v_tpl text := 'retorno_combinado'; v_tpl_ok boolean; v_motivo text; v_var integer;
begin
  select * into f from public.followup_fila where id = p_fila;
  select * into r from public.retornos_agendados where fila_id = p_fila;
  if not found or r.status <> 'pendente' then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'retorno_encerrado'); end if;
  select * into ct from public.contacts where id = f.contact_id;
  select * into cv from public.conversations where id = coalesce(f.conversation_id, r.conversation_id);
  if cv.id is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'sem_conversa'); end if;

  if private.contato_bloqueado_proativo(f.contact_id) then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'optout'); end if;
  if coalesce(ct.status_lead, '') in ('perdido', 'cliente') then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'contato_' || ct.status_lead); end if;
  if exists (select 1 from public.orders x where x.contact_id = f.contact_id and x.excluido_em is null and (x.payment_status = 'aprovado' or coalesce(x.payment_manual, false))
              and coalesce(x.paid_at, x.created_at) >= r.criado_em) then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'pago');
  end if;
  -- o cliente desistiu depois de combinar
  if exists (select 1 from public.messages m where m.conversation_id = cv.id and m.direction = 'in' and m.deleted_at is null and m.created_at > r.criado_em
                and private.msg_recusa_forte(m.body)) then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_recusou');
  end if;
  -- já conversaram hoje (o cliente voltou antes da hora): não repete o assunto
  if exists (select 1 from public.messages m where m.conversation_id = cv.id and m.deleted_at is null and m.created_at > r.criado_em
                and (m.created_at at time zone 'America/Sao_Paulo')::date >= r.data_retorno and m.created_at < p_agora) then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'conversa_ja_retomada');
  end if;

  v_prod := private.rec_produto(r.orcamento_id, r.order_id, 8);
  v_nome := private.fu_nome(ct.name);
  v_assunto := case when v_prod is not null then 'o orçamento de ' || v_prod else 'o seu orçamento' end;
  v_janela := cv.last_inbound_at is not null and cv.last_inbound_at + interval '24 hours' > p_agora;

  -- modo manual: o dono/atendente é quem chama, a IA não escreve por cima
  if coalesce(cv.modo_atendimento, 'ia') <> 'ia' or coalesce(cv.needs_human, false) or not coalesce(cv.ai_handled, true) then
    v_motivo := 'modo_manual';
  elsif not v_janela and not exists (select 1 from public.templates_cache t where t.name = v_tpl and t.status = 'APPROVED' and upper(t.category) = 'UTILITY') then
    v_motivo := 'sem_template';
  end if;
  if v_motivo is not null then
    perform public.alerta_criar('retorno_combinado', 'alta', f.contact_id, cv.id, f.order_id,
      'Hoje é o dia de retomar com ' || coalesce(ct.name, 'o cliente') || ': ' || v_assunto || '.' || coalesce(' Nota: ' || r.nota, '')
        || case v_motivo when 'modo_manual' then ' A conversa está em modo manual, então a mensagem não saiu sozinha.' else ' A janela de 24 h está fechada e o template do retorno ainda não está aprovado.' end,
      jsonb_build_object('retorno_id', r.id, 'data', r.data_retorno), 'retorno:' || r.id::text, null);
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'alertado_' || v_motivo);
  end if;

  v_var := abs(hashtext(f.id::text)) % 2;
  v_texto := case v_var
    when 0 then format('Oi, %s! Hoje é o dia que a gente combinou de retomar %s. Quer que eu já gere o link pra fechar?', coalesce(v_nome, 'tudo bem'), v_assunto)
    else format('Bom dia, %s! Passando hoje, como combinado, pra retomar %s. Posso seguir com o seu pedido?', coalesce(v_nome, 'tudo bem'), v_assunto) end;

  return jsonb_build_object('ok', true, 'acao', 'enviar', 'via', case when v_janela then 'livre' else 'template' end,
    'texto', v_texto, 'template', v_tpl, 'params', jsonb_build_array(coalesce(v_nome, 'tudo bem'), v_assunto), 'conversation_id', cv.id,
    'regra', f.regra_codigo, 'toque', 1, 'janela_ate', cv.last_inbound_at + interval '24 hours', 'com_condicao', false,
    'simular', 'teste' = any (coalesce(ct.tags, '{}')) or f.teste);
end $$;
revoke all on function private.followup_montar_retorno(uuid, timestamptz) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function private.followup_montar_retorno(uuid, timestamptz) to service_role;
  end if;
end $$;

-- ------------------------------------------------------------------ 8. encaixe no motor (patch idempotente por troca de texto)
do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef('public.followup_montar(uuid,timestamptz)'::regprocedure) into d;
  if position('followup_montar_retorno' in d) = 0 then
    novo := replace(d, $q$if found and f.regra_codigo ~ '^(F[1-4]|Q[1-2]|PAG_|CARRINHO|REC_)' then$q$,
      $q$if found and f.regra_codigo = 'RETORNO' then return private.followup_montar_retorno(p_fila, p_agora); end if; /* retorno_combinado */
  if found and f.regra_codigo ~ '^(F[1-4]|Q[1-2]|PAG_|CARRINHO|REC_)' then$q$);
    if position('followup_montar_retorno' in novo) = 0 then raise exception 'patch followup_montar (retorno) não aplicou'; end if;
    execute novo;
  end if;

  select pg_get_functiondef('public.followup_reservar(text,integer,timestamptz)'::regprocedure) into d;
  if position('retorno_combinado' in d) = 0 then
    -- RETORNO entra na família cadência (WF6 a cada 3 min) e no modo manual a decisão é do montar (alerta), não um "pulado" silencioso
    novo := replace(d, $q$(v_cadencia and regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2]|REC_)')$q$, $q$(v_cadencia and regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2]|REC_|RETORNO$)')$q$);
    novo := replace(novo, $q$elsif v_cadencia and coalesce(cv.modo_atendimento, 'ia') <> 'ia' then v_motivo := 'modo_humano';$q$,
      $q$elsif v_cadencia and f.regra_codigo <> 'RETORNO' and coalesce(cv.modo_atendimento, 'ia') <> 'ia' then v_motivo := 'modo_humano'; /* retorno_combinado */$q$);
    if position('RETORNO$)' in novo) = 0 or position('retorno_combinado' in novo) = 0 then raise exception 'patch followup_reservar (retorno) não aplicou'; end if;
    execute novo;
  end if;
end $mig$;
