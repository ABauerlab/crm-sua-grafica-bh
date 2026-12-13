-- Prospecção automática (13/12/2026, decisão do dono): o radar roda todo dia, o evento elegível é aprovado sozinho dentro de um
-- teto diário de extrações (controle de custo) e os expositores são buscados sem clique. Nenhum envio de WhatsApp nasce daqui.
-- Aditiva e idempotente.
set lock_timeout = '5s';

alter table public.prospeccao_eventos add column if not exists extracao_tentativas int not null default 0;
alter table public.prospeccao_eventos add column if not exists extracao_ultima_em timestamptz;
alter table public.prospeccao_eventos add column if not exists aprovacao_automatica boolean not null default false;

insert into public.app_settings (key, value)
values ('prospeccao', '{"auto_aprovar": true, "max_extracoes_dia": 4, "max_tentativas": 3, "dias_entre_tentativas": 5, "janela_min_dias": 3, "janela_max_dias": 180}'::jsonb)
on conflict (key) do nothing;

-- Leitura da configuração (equipe ou service role)
create or replace function public.prospeccao_config_ler()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v jsonb;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into v from public.app_settings where key = 'prospeccao';
  return coalesce(v, '{}'::jsonb)
    || jsonb_build_object('extracoes_hoje', (select count(*) from public.prospeccao_eventos
                                              where extracao_ultima_em >= (date_trunc('day', now() at time zone 'America/Sao_Paulo') at time zone 'America/Sao_Paulo')));
end $$;

-- Salva só os campos conhecidos, com limites (o dono controla o custo pela tela)
create or replace function public.prospeccao_config_salvar(p_auto_aprovar boolean, p_max_extracoes_dia int)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  insert into public.app_settings (key, value)
  values ('prospeccao', jsonb_build_object('auto_aprovar', coalesce(p_auto_aprovar, true), 'max_extracoes_dia', greatest(0, least(coalesce(p_max_extracoes_dia, 4), 20))))
  on conflict (key) do update
    set value = public.app_settings.value || jsonb_build_object('auto_aprovar', coalesce(p_auto_aprovar, true),
                                                                'max_extracoes_dia', greatest(0, least(coalesce(p_max_extracoes_dia, 4), 20)));
  return public.prospeccao_config_ler();
end $$;

-- Grava o site que o PROSP-2 descobriu (não sobrescreve o que já existe)
create or replace function public.prospeccao_evento_url_salvar(p_evento_id uuid, p_url_oficial text, p_url_expositores text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  update public.prospeccao_eventos
     set url_oficial = coalesce(url_oficial, left(nullif(btrim(p_url_oficial), ''), 500)),
         url_expositores = coalesce(url_expositores, left(nullif(btrim(p_url_expositores), ''), 500))
   where id = p_evento_id;
  return jsonb_build_object('ok', true);
end $$;

-- Aprovação automática com teto: devolve os eventos que o PROSP-1 deve mandar para o PROSP-2 agora.
--  1) devolve para Aprovado o evento parado em "extraindo" há mais de 20 minutos (vigia);
--  2) escolhe eventos novos (janela de datas) e eventos que falharam, até max_tentativas e com intervalo mínimo;
--  3) respeita max_extracoes_dia, contando as extrações iniciadas hoje (horário de Brasília);
--  4) prioriza porte grande, depois a data mais próxima. Marca "extraindo" e conta a tentativa.
create or replace function public.prospeccao_auto_aprovar()
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  cfg jsonb; v_auto boolean; v_max int; v_tent int; v_dias int; v_jmin int; v_jmax int; v_feitas int; v_livre int; v_out jsonb;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select value into cfg from public.app_settings where key = 'prospeccao';
  cfg := coalesce(cfg, '{}'::jsonb);
  v_auto := coalesce((cfg ->> 'auto_aprovar')::boolean, true);
  v_max := coalesce((cfg ->> 'max_extracoes_dia')::int, 4);
  v_tent := coalesce((cfg ->> 'max_tentativas')::int, 3);
  v_dias := coalesce((cfg ->> 'dias_entre_tentativas')::int, 5);
  v_jmin := coalesce((cfg ->> 'janela_min_dias')::int, 3);
  v_jmax := coalesce((cfg ->> 'janela_max_dias')::int, 180);

  update public.prospeccao_eventos
     set status = 'aprovado', ultimo_erro = 'A busca de expositores demorou demais e foi interrompida.'
   where status = 'extraindo' and extracao_ultima_em is not null and extracao_ultima_em < now() - interval '20 minutes';

  if not v_auto then return jsonb_build_object('ok', true, 'auto', false, 'eventos', '[]'::jsonb); end if;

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
  return jsonb_build_object('ok', true, 'auto', true, 'limite_dia', v_max, 'feitas_hoje', v_feitas, 'eventos', v_out);
end $$;

revoke all on function public.prospeccao_config_ler() from public, anon;
revoke all on function public.prospeccao_config_salvar(boolean, int) from public, anon;
revoke all on function public.prospeccao_evento_url_salvar(uuid, text, text) from public, anon;
revoke all on function public.prospeccao_auto_aprovar() from public, anon;
grant execute on function public.prospeccao_config_ler() to authenticated, service_role;
grant execute on function public.prospeccao_config_salvar(boolean, int) to authenticated, service_role;
grant execute on function public.prospeccao_evento_url_salvar(uuid, text, text) to authenticated, service_role;
grant execute on function public.prospeccao_auto_aprovar() to authenticated, service_role;

-- Evento que já falhou na extração manual entra na regra de nova tentativa automática.
update public.prospeccao_eventos set aprovacao_automatica = true
 where status = 'aprovado' and ultimo_erro is not null and not aprovacao_automatica;
