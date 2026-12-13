-- Prospecção 100% automática e segura para a WABA (13/12/2026, decisão do dono).
--  * Disparo automático em gotejamento (segunda a sexta, 09:00 às 17:30 de Brasília, um expositor por vez, intervalo mínimo entre envios),
--    só para celular brasileiro válido, só com o template prospeccao_evento_b2b APPROVED, com teto diário editável (1 a 20).
--  * Todas as travas da migration 065 continuam valendo (um disparo por telefone para sempre, zero opt-out, zero conversa recente,
--    Laura ligada na conversa). Os workflows do n8n continuam SEM nenhum nó de WhatsApp: o envio sai só da Edge Function.
--  * Disjuntor: erro de qualidade/limite da Meta ou 3 pedidos de "Não tenho interesse" no mesmo dia desligam o disparo automático e avisam o dono.
--  * Economia: teto de aprovação automática de eventos cai para 2 por dia e a aprovação pula o dia se já há 40 celulares válidos na fila.
-- Aditiva e idempotente.
set lock_timeout = '5s';

alter table public.prospeccao_disparos add column if not exists optout_em timestamptz;

-- Configuração (novas chaves; não sobrescreve o que o dono já mudou)
update public.app_settings
   set value = jsonb_build_object('disparo_automatico', true, 'limite_disparos_dia', 10, 'intervalo_minutos', 25, 'estoque_minimo_pular', 40) || value
 where key = 'prospeccao';
update public.app_settings set value = value || '{"max_extracoes_dia": 2}'::jsonb
 where key = 'prospeccao' and (value ->> 'max_extracoes_dia') = '4';

-- ---------------------------------------------------------------------------------------------------------------------
-- Funções privadas
-- ---------------------------------------------------------------------------------------------------------------------
-- Celular brasileiro: 55 + DDD + 9 + 8 dígitos. Fixo, 0800, 4003 e 4004 ficam de fora.
create or replace function private.prospeccao_celular_valido(p_norm text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(p_norm ~ '^55[1-9][0-9]9[0-9]{8}$' and p_norm !~ '^55[0-9]{2}40(03|04)', false);
$$;

-- Segunda a sexta, das 09:00 às 17:30 em Brasília
create or replace function private.prospeccao_horario_comercial(p_agora timestamptz default now())
returns boolean language sql immutable set search_path = '' as $$
  select extract(isodow from (p_agora at time zone 'America/Sao_Paulo')) between 1 and 5
     and (p_agora at time zone 'America/Sao_Paulo')::time between time '09:00' and time '17:30';
$$;

-- Expositores com celular válido esperando disparo (evento vivo, telefone nunca prospectado)
create or replace function private.prospeccao_estoque_celular()
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int
    from public.prospeccao_expositores x
    join public.prospeccao_eventos e on e.id = x.evento_id
   where x.status in ('fila', 'retentar')
     and private.prospeccao_celular_valido(x.telefone_normalizado)
     and e.status not in ('ignorado', 'encerrado') and e.data_inicio >= (now() at time zone 'America/Sao_Paulo')::date
     and not exists (select 1 from public.prospeccao_disparos d where d.telefone_normalizado = any (private.prospeccao_variantes_tel(x.telefone_normalizado)));
$$;

-- Desliga o disparo automático e avisa o dono (uma vez por dia e motivo)
create or replace function private.prospeccao_circuito_abrir(p_motivo text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  update public.app_settings
     set value = value || jsonb_build_object('disparo_automatico', false, 'circuito_motivo', left(p_motivo, 300), 'circuito_em', now())
   where key = 'prospeccao';
  begin
    perform public.alerta_criar('prospeccao_eventos', 'alta', null, null, null,
      'Disparo automático da prospecção desligado: ' || left(p_motivo, 200) || ' Revise em /prospeccao antes de ligar de novo.',
      jsonb_build_object('url', 'https://crm.suagraficabh.com.br/prospeccao'),
      'prospeccao:circuito:' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'));
  exception when others then
    raise warning 'Alerta do disjuntor da prospecção falhou: %', sqlerrm;
  end;
end $$;

-- 3 ou mais "Não tenho interesse" vindos da prospecção no mesmo dia abrem o disjuntor
create or replace function private.prospeccao_circuito_avaliar()
returns boolean language plpgsql security definer set search_path = '' as $$
declare n int; ligado boolean;
begin
  select coalesce((value ->> 'disparo_automatico')::boolean, true) into ligado from public.app_settings where key = 'prospeccao';
  if not coalesce(ligado, true) then return false; end if;
  select count(*) into n from public.prospeccao_disparos
   where optout_em >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo');
  if n >= 3 then
    perform private.prospeccao_circuito_abrir(n || ' pedidos de "Não tenho interesse" vindos da prospecção hoje.');
    return true;
  end if;
  return false;
end $$;

revoke all on function private.prospeccao_celular_valido(text) from public, anon;
revoke all on function private.prospeccao_horario_comercial(timestamptz) from public, anon;
revoke all on function private.prospeccao_estoque_celular() from public, anon;
revoke all on function private.prospeccao_circuito_abrir(text) from public, anon;
revoke all on function private.prospeccao_circuito_avaliar() from public, anon;

-- ---------------------------------------------------------------------------------------------------------------------
-- Botão "Não tenho interesse": igual à 065, agora registrando o horário e avaliando o disjuntor
-- ---------------------------------------------------------------------------------------------------------------------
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
  update public.prospeccao_disparos set optout_em = coalesce(optout_em, now()) where telefone_normalizado = any (v);
  perform private.prospeccao_circuito_avaliar();
  return jsonb_build_object('ok', true, 'mudou', v_mudou, 'contact_id', v_contact);
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Configuração: leitura e gravação (a assinatura antiga de 2 parâmetros sai para não haver ambiguidade)
-- ---------------------------------------------------------------------------------------------------------------------
drop function if exists public.prospeccao_config_salvar(boolean, int);

create or replace function public.prospeccao_config_ler()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb; v_tpl text;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into v from public.app_settings where key = 'prospeccao';
  select status into v_tpl from public.templates_cache where name = 'prospeccao_evento_b2b' and language = 'pt_BR';
  return coalesce(v, '{}'::jsonb)
    || jsonb_build_object(
         'extracoes_hoje', (select count(*) from public.prospeccao_eventos
                             where extracao_ultima_em >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo')),
         'disparos_hoje', private.prospeccao_disparos_hoje(),
         'estoque_celulares', private.prospeccao_estoque_celular(),
         'template_status', coalesce(v_tpl, 'AUSENTE'));
end $$;

create or replace function public.prospeccao_config_salvar(
  p_auto_aprovar boolean, p_max_extracoes_dia int, p_disparo_automatico boolean default null, p_limite_disparos_dia int default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_patch jsonb;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  v_patch := jsonb_build_object('auto_aprovar', coalesce(p_auto_aprovar, true), 'max_extracoes_dia', greatest(0, least(coalesce(p_max_extracoes_dia, 2), 20)));
  if p_disparo_automatico is not null then
    v_patch := v_patch || jsonb_build_object('disparo_automatico', p_disparo_automatico);
    if p_disparo_automatico then v_patch := v_patch || '{"circuito_motivo": null}'::jsonb; end if;
  end if;
  if p_limite_disparos_dia is not null then
    v_patch := v_patch || jsonb_build_object('limite_disparos_dia', greatest(1, least(p_limite_disparos_dia, 20)));
  end if;
  insert into public.app_settings (key, value) values ('prospeccao', v_patch)
  on conflict (key) do update set value = public.app_settings.value || v_patch;
  return public.prospeccao_config_ler();
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Disparo automático: quem é o próximo? (uma pergunta por execução; o envio e as travas finais ficam na Edge Function)
-- ---------------------------------------------------------------------------------------------------------------------
create or replace function public.prospeccao_auto_proximo(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  cfg jsonb; v_lim int; v_int int; v_id uuid;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into cfg from public.app_settings where key = 'prospeccao';
  cfg := coalesce(cfg, '{}'::jsonb);
  if not coalesce((cfg ->> 'disparo_automatico')::boolean, true) then return jsonb_build_object('ok', false, 'motivo', 'desligado'); end if;
  if not exists (select 1 from public.templates_cache where name = 'prospeccao_evento_b2b' and language = 'pt_BR' and status = 'APPROVED') then
    return jsonb_build_object('ok', false, 'motivo', 'template_pendente');
  end if;
  if not private.prospeccao_horario_comercial(p_agora) then return jsonb_build_object('ok', false, 'motivo', 'fora_do_horario'); end if;
  if private.prospeccao_circuito_avaliar() then return jsonb_build_object('ok', false, 'motivo', 'circuito_aberto'); end if;

  v_lim := greatest(1, least(coalesce((cfg ->> 'limite_disparos_dia')::int, 10), 20));
  v_int := greatest(5, coalesce((cfg ->> 'intervalo_minutos')::int, 25));
  if private.prospeccao_disparos_hoje() >= v_lim then return jsonb_build_object('ok', false, 'motivo', 'limite_diario'); end if;
  if exists (select 1 from public.prospeccao_disparos d
              where (d.status = 'enviado' or d.criado_em > now() - interval '10 minutes') and d.criado_em > p_agora - make_interval(mins => v_int)) then
    return jsonb_build_object('ok', false, 'motivo', 'aguardando_intervalo');
  end if;

  -- BH e Região Metropolitana primeiro; evento entre 15 e 60 dias; só celular válido; só quem passa em todas as travas de higienização
  select x.id into v_id
    from public.prospeccao_expositores x
    join public.prospeccao_eventos e on e.id = x.evento_id
   where x.status in ('fila', 'retentar')
     and private.prospeccao_celular_valido(x.telefone_normalizado)
     and e.status not in ('ignorado', 'encerrado')
     and e.data_inicio between (p_agora at time zone 'America/Sao_Paulo')::date + 15 and (p_agora at time zone 'America/Sao_Paulo')::date + 60
     and private.prospeccao_bloqueio_disparo(x.telefone_normalizado) is null
   order by (e.regiao_mg = 'bh_rmbh') desc, e.data_inicio asc, x.ja_cliente desc, x.criado_em asc
   limit 1;
  if v_id is null then return jsonb_build_object('ok', false, 'motivo', 'sem_candidato'); end if;
  return jsonb_build_object('ok', true, 'expositor_id', v_id);
end $$;

-- A Meta disse que o número não tem WhatsApp: o expositor sai da fila (a vaga do dia volta porque o disparo foi cancelado)
create or replace function public.prospeccao_expositor_invalido(p_expositor_id uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  update public.prospeccao_expositores set status = 'invalido', proxima_tentativa_em = null
   where id = p_expositor_id and status in ('fila', 'retentar');
  return jsonb_build_object('ok', true);
end $$;

-- Erro de qualidade ou limite da Meta: desliga o disparo automático e avisa o dono
create or replace function public.prospeccao_circuito_abrir(p_motivo text)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  perform private.prospeccao_circuito_abrir(coalesce(nullif(btrim(p_motivo), ''), 'erro de qualidade da Meta.'));
  return jsonb_build_object('ok', true);
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Aprovação automática de eventos: igual à 066, agora pulando o dia quando o estoque da fila já é grande
-- ---------------------------------------------------------------------------------------------------------------------
create or replace function public.prospeccao_auto_aprovar()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  cfg jsonb; v_auto boolean; v_max int; v_tent int; v_dias int; v_jmin int; v_jmax int; v_feitas int; v_livre int; v_out jsonb; v_estoque int; v_minimo int;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into cfg from public.app_settings where key = 'prospeccao';
  cfg := coalesce(cfg, '{}'::jsonb);
  v_auto := coalesce((cfg ->> 'auto_aprovar')::boolean, true);
  v_max := coalesce((cfg ->> 'max_extracoes_dia')::int, 2);
  v_tent := coalesce((cfg ->> 'max_tentativas')::int, 3);
  v_dias := coalesce((cfg ->> 'dias_entre_tentativas')::int, 5);
  v_jmin := coalesce((cfg ->> 'janela_min_dias')::int, 3);
  v_jmax := coalesce((cfg ->> 'janela_max_dias')::int, 180);
  v_minimo := coalesce((cfg ->> 'estoque_minimo_pular')::int, 40);

  update public.prospeccao_eventos
     set status = 'aprovado', ultimo_erro = 'A busca de expositores demorou demais e foi interrompida.'
   where status = 'extraindo' and extracao_ultima_em is not null and extracao_ultima_em < now() - interval '20 minutes';

  if not v_auto then return jsonb_build_object('ok', true, 'auto', false, 'eventos', '[]'::jsonb); end if;

  v_estoque := private.prospeccao_estoque_celular();
  if v_estoque >= v_minimo then
    return jsonb_build_object('ok', true, 'auto', true, 'pulado', 'estoque', 'estoque', v_estoque, 'eventos', '[]'::jsonb);
  end if;

  select count(*) into v_feitas from public.prospeccao_eventos
   where extracao_ultima_em >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo');
  v_livre := greatest(0, v_max - v_feitas);
  if v_livre = 0 then return jsonb_build_object('ok', true, 'auto', true, 'limite_atingido', true, 'eventos', '[]'::jsonb); end if;

  with candidatos as (
    select e.id from public.prospeccao_eventos e
     where e.uf = 'MG'
       and e.data_inicio between current_date + v_jmin and current_date + v_jmax
       and (
         e.status = 'novo'
         or (e.status = 'aprovado' and e.aprovacao_automatica and e.extracao_tentativas < v_tent
             and (e.extracao_ultima_em is null or e.extracao_ultima_em < now() - make_interval(days => v_dias)))
       )
     order by (private.prospeccao_norm_texto(e.nome) ~ '(feira|expo|congresso|salao|summit|fair|convencao|simposio|festival|encontro|rodada|forum|business|show)') desc,
              (e.porte_estimado = 'grande') desc nulls last, e.data_inicio asc
     limit v_livre
     for update skip locked
  ), marcados as (
    update public.prospeccao_eventos e
       set status = 'extraindo', aprovado_em = coalesce(e.aprovado_em, now()), aprovacao_automatica = true,
           extracao_tentativas = e.extracao_tentativas + 1, extracao_ultima_em = now(), ultimo_erro = null
      from candidatos c where e.id = c.id
    returning e.id, e.nome, e.cidade, e.data_inicio, e.url_oficial, e.url_expositores
  )
  select coalesce(jsonb_agg(to_jsonb(m)), '[]'::jsonb) into v_out from marcados m;
  return jsonb_build_object('ok', true, 'auto', true, 'limite_dia', v_max, 'feitas_hoje', v_feitas, 'estoque', v_estoque, 'eventos', v_out);
end $$;

do $$
declare f text;
begin
  foreach f in array array[
    'public.prospeccao_config_ler()', 'public.prospeccao_config_salvar(boolean, int, boolean, int)', 'public.prospeccao_auto_proximo(timestamptz)',
    'public.prospeccao_expositor_invalido(uuid)', 'public.prospeccao_circuito_abrir(text)', 'public.prospeccao_auto_aprovar()', 'public.prospeccao_optout_botao(text)']
  loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;

-- ---------------------------------------------------------------------------------------------------------------------
-- Agendamento: a cada 5 minutos, de segunda a sexta, entre 09:00 e 20:55 UTC-3 (a função do banco só libera de 09:00 a 17:30 e
-- respeita o intervalo mínimo, então sai no máximo um envio a cada 25 minutos). Usa o segredo "cron_secret" do Vault.
-- ---------------------------------------------------------------------------------------------------------------------
create extension if not exists pg_cron;
create extension if not exists pg_net with schema extensions;
do $$
begin
  if exists (select 1 from cron.job where jobname = 'prospeccao-disparo-automatico') then
    perform cron.unschedule('prospeccao-disparo-automatico');
  end if;
  perform cron.schedule(
    'prospeccao-disparo-automatico',
    '*/5 12-20 * * 1-5',
    $job$
      select net.http_post(
        url := 'https://bhlosshvwmlyzhbghsrc.supabase.co/functions/v1/prospeccao-auto',
        headers := jsonb_build_object(
          'Content-Type', 'application/json',
          'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret' limit 1)
        ),
        body := '{}'::jsonb
      );
    $job$
  );
end $$;
