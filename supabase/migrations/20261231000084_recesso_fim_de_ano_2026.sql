-- Recesso de fim de ano 2026 da Sua Gráfica BH (decisão do dono): fechado em 24/12, 25/12, 31/12 e 01/01 (sem produção e sem retirada).
-- Funciona normal de 21 a 23/12 e de 28 a 30/12; retorno em 04/01/2027.
-- Fonte única: public.holidays -> public.is_business_day -> add_business_days -> inicio_contagem/prazo_data/calcular_prazo/montar_orcamento/loja_prazo/trigger do pedido.
-- Aditiva e idempotente.
set local lock_timeout = '5s';

-- 1) Dias fechados (25/12 e 01/01 já existiam como feriado nacional; entram 24/12 e 31/12 como recesso da gráfica)
insert into public.holidays (day, name, scope, revisar) values
  ('2026-12-24', 'Recesso de fim de ano (fechado)', 'gráfica', false),
  ('2026-12-31', 'Recesso de fim de ano (fechado)', 'gráfica', false)
on conflict (day) do nothing;

-- 2) Disparo automático da prospecção: não envia em dia fechado (antes só olhava segunda a sexta, 9h às 17h30)
create or replace function private.prospeccao_horario_comercial(p_agora timestamptz default now())
returns boolean language sql stable set search_path = '' as $$
  select extract(isodow from (p_agora at time zone 'America/Sao_Paulo')) between 1 and 5
     and public.is_business_day((p_agora at time zone 'America/Sao_Paulo')::date)
     and (p_agora at time zone 'America/Sao_Paulo')::time between time '09:00' and time '17:30';
$$;

-- 3) Convite de avaliação no Google: não envia em dia fechado (sábado segue permitido; só vale o que está em holidays)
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
  if extract(isodow from v_loc) not between 1 and 6 or v_loc::time < time '09:00' or v_loc::time >= time '18:00'
     or exists (select 1 from public.holidays h where h.day = v_loc::date) then
    return jsonb_build_object('ok', false, 'motivo', 'fora_do_horario');
  end if;

  v_tpl := coalesce(cfg ->> 'template', 'avaliacao_google_pos_entrega');
  select status into v_status from public.templates_cache where name = v_tpl and language = 'pt_BR';
  if v_status is distinct from 'APPROVED' then return jsonb_build_object('ok', false, 'motivo', 'template_nao_aprovado', 'status', coalesce(v_status, 'AUSENTE')); end if;

  perform pg_advisory_xact_lock(hashtext('avaliacao_google'));
  update public.avaliacao_google_convites set status = 'desistido' where status = 'reservado' and criado_em < p_agora - interval '10 minutes';

  v_limite := coalesce((cfg ->> 'limite_dia')::int, 30);
  select count(*) into v_hoje from public.avaliacao_google_convites
   where (criado_em at time zone 'America/Sao_Paulo')::date = v_loc::date and status in ('enviado', 'reservado', 'falha_recuperavel');
  if v_hoje >= v_limite then return jsonb_build_object('ok', false, 'motivo', 'limite_diario'); end if;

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

-- 4) Base de conhecimento da Laura: calendário de produção e atendimento da própria Sua Gráfica BH.
-- O vetor (gte-small) é refeito pela função "conhecimento" (embedding nulo = pendente).
insert into public.conhecimento (slug, titulo, categoria, quando_usar, resposta_pronta, fatos, proximo_passo, tags, fonte, revisar, ativo, revisado_em)
values (
  'empresa-recesso-fim-de-ano-2026',
  'Horário especial de fim de ano 2026',
  'empresa',
  'Cliente pergunta se a gráfica funciona, produz, entrega ou deixa retirar no Natal ou no Ano Novo (24/12, 25/12, 31/12, 01/01), ou quer o pedido pronto num desses dias.',
  'No fim de ano a gente funciona normal de 21 a 23/12 e de 28 a 30/12. Fica fechado em 24/12, 25/12, 31/12 e 01/01, sem produção e sem retirada. Voltamos normal na segunda, 04/01/2027. O prazo que eu te passo já conta só os dias de funcionamento.',
  'Calendário de produção e atendimento da Sua Gráfica BH no fim de ano de 2026. Funcionamento normal: segunda 21/12 a quarta 23/12 e segunda 28/12 a quarta 30/12. FECHADO (sem produção e sem retirada): quinta 24/12, sexta 25/12, quinta 31/12 e sexta 01/01/2027. Retorno normal: segunda 04/01/2027. Nunca prometer produção, entrega ou retirada nos dias fechados. A data de pronto vem sempre da ferramenta de prazo, que já pula esses dias; não calcular data de cabeça.',
  'Informar a data que o sistema devolveu e voltar ao orçamento.',
  array['natal','ano novo','fim de ano','recesso','24 de dezembro','25 de dezembro','31 de dezembro','1 de janeiro','vespera de natal','reveillon','funciona no natal','abre no natal','abre dia 24','abre dia 31','feriado','retirar no feriado','entrega no natal','horario especial','dezembro','janeiro','voltam quando'],
  'Calendário oficial de fim de ano (dono, 18/12/2026)',
  false, true, now()
)
on conflict (slug) where slug is not null do update
  set titulo = excluded.titulo, categoria = excluded.categoria, quando_usar = excluded.quando_usar,
      resposta_pronta = excluded.resposta_pronta, fatos = excluded.fatos, proximo_passo = excluded.proximo_passo,
      tags = excluded.tags, revisar = false, ativo = true, revisado_em = now(), embedding = null, embedding_texto = null, embedding_em = null;
