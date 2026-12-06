-- Retorno combinado (06/12/2026). Roda no banco local (rodar-local.sh) ou em produção: termina em rollback, sem Gemini e sem Meta.
-- Esperado: "RETORNO: tudo ok" ou a lista das checagens que falharam.
begin;
do $$
declare
  falhas text[] := '{}'; v_ct uuid; v_cv uuid; v_ret jsonb; v_id uuid; v_fila uuid; m jsonb; v_hoje date := (now() at time zone 'America/Sao_Paulo')::date;
  v_seg date;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  -- 1. leitura da data na fala do cliente (referência fixa: quarta-feira 2026-12-09 12:00 de Brasília)
  if private.retorno_extrair_data('Vou fechar amanhã com vocês', '2026-12-09 15:00+00') is distinct from date '2026-12-10' then falhas := falhas || 'amanha'::text; end if;
  if private.retorno_extrair_data('te aviso depois de amanhã', '2026-12-09 15:00+00') is distinct from date '2026-12-11' then falhas := falhas || 'depois_de_amanha'::text; end if;
  if private.retorno_extrair_data('Vou pagar na sexta', '2026-12-09 15:00+00') is distinct from date '2026-12-11' then falhas := falhas || 'sexta'::text; end if;
  if private.retorno_extrair_data('volto na segunda pra fechar', '2026-12-09 15:00+00') is distinct from date '2026-12-14' then falhas := falhas || 'segunda'::text; end if;
  if private.retorno_extrair_data('Fecho semana que vem', '2026-12-09 15:00+00') is distinct from date '2026-12-14' then falhas := falhas || 'semana_que_vem'::text; end if;
  if private.retorno_extrair_data('te chamo dia 15', '2026-12-09 15:00+00') is distinct from date '2026-12-15' then falhas := falhas || 'dia_15'::text; end if;
  if private.retorno_extrair_data('te chamo dia 5', '2026-12-09 15:00+00') is distinct from date '2027-01-05' then falhas := falhas || 'dia_5_mes_seguinte'::text; end if;
  if private.retorno_extrair_data('te aviso sábado', '2026-12-09 15:00+00') is distinct from date '2026-12-14' then falhas := falhas || 'sabado_vira_segunda'::text; end if;
  if private.retorno_extrair_data('Qual o prazo na sexta?', '2026-12-09 15:00+00') is not null then falhas := falhas || 'pergunta_nao_vira_retorno'::text; end if;
  if private.retorno_extrair_data('Preciso do material na sexta', '2026-12-09 15:00+00') is not null then falhas := falhas || 'sem_intencao_nao_vira_retorno'::text; end if;
  if private.retorno_extrair_data('não vou fechar, desisti, obrigado, na sexta eu vejo', '2026-12-09 15:00+00') is not null then falhas := falhas || 'desistencia'::text; end if;
  if private.retorno_extrair_data('te chamo dia 31 de março', '2026-12-09 15:00+00') is not null then falhas := falhas || 'longe_demais'::text; end if;
  if private.retorno_extrair_data('te chamo dia 12 de janeiro', '2026-12-09 15:00+00') is distinct from date '2027-01-12' then falhas := falhas || 'dia_mes'::text; end if;
  if private.retorno_extrair_data('fecho 18/12', '2026-12-09 15:00+00') is distinct from date '2026-12-18' then falhas := falhas || 'dd_mm'::text; end if;

  -- 2. gatilho: negociação aberta + "vou fechar amanhã" cria o retorno e a fila
  insert into public.contacts (wa_id, name) values ('5531900000044', 'Cliente Retorno') returning id into v_ct;
  insert into public.conversations (contact_id, status, last_inbound_at) values (v_ct, 'open', now()) returning id into v_cv;
  insert into public.messages (conversation_id, direction, type, body, wa_message_id) values (v_cv, 'in', 'text', 'vou fechar amanhã', 'wamid.ret.1');
  if (select count(*) from public.retornos_agendados where contact_id = v_ct) <> 0 then falhas := falhas || 'sem_negociacao_nao_cria'::text; end if;

  -- o total do orçamento é recalculado pelos itens; a negociação aberta vem de um pedido em cotação
  insert into public.orders (contact_id, stage) values (v_ct, 'cotando');
  insert into public.messages (conversation_id, direction, type, body, wa_message_id) values (v_cv, 'in', 'text', 'Vou fechar amanhã', 'wamid.ret.2');
  select r.id, r.fila_id into v_id, v_fila from public.retornos_agendados r where r.contact_id = v_ct and r.status = 'pendente';
  if v_id is null then falhas := falhas || 'gatilho_nao_criou'::text; end if;
  if not exists (select 1 from public.followup_fila where id = v_fila and regra_codigo = 'RETORNO' and status = 'pendente'
                  and (agendado_para at time zone 'America/Sao_Paulo')::time = time '09:00') then falhas := falhas || 'fila_09h'::text; end if;

  -- 3. botão do chat substitui o retorno automático; cancelar cancela a fila
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  v_ret := public.retorno_agendar(v_cv, v_hoje + 3, 'cliente quer mostrar ao sócio');
  if (v_ret ->> 'ok') <> 'true' then falhas := falhas || 'agendar_manual'::text; end if;
  if (select count(*) from public.retornos_agendados where contact_id = v_ct and status = 'pendente') <> 1 then falhas := falhas || 'um_pendente_por_contato'::text; end if;
  if (select status from public.followup_fila where id = v_fila) <> 'cancelado' then falhas := falhas || 'substituido_cancela_fila'::text; end if;
  if (public.retorno_agendar(v_cv, v_hoje - 1) ->> 'motivo') <> 'data_no_passado' then falhas := falhas || 'data_passado'::text; end if;
  -- a fala do cliente não sobrepõe o retorno marcado à mão
  insert into public.messages (conversation_id, direction, type, body, wa_message_id) values (v_cv, 'in', 'text', 'te aviso na sexta', 'wamid.ret.3');
  if (select data_retorno from public.retornos_agendados where contact_id = v_ct and status = 'pendente') <> v_hoje + 3 then falhas := falhas || 'manual_nao_e_sobreposto'::text; end if;

  -- 4. montagem: janela aberta -> texto livre com pergunta e sem travessão
  select r.id, r.fila_id into v_id, v_fila from public.retornos_agendados r where r.contact_id = v_ct and r.status = 'pendente';
  m := public.followup_montar(v_fila, now());
  if m ->> 'acao' <> 'enviar' or m ->> 'via' <> 'livre' or m ->> 'texto' !~ '\?$' or m ->> 'texto' ~ '—' then falhas := falhas || ('montar_livre:' || m::text); end if;
  -- janela fechada sem template aprovado: vira alerta e não envia
  update public.conversations set last_inbound_at = now() - interval '3 days' where id = v_cv;
  delete from public.templates_cache where name = 'retorno_combinado';
  m := public.followup_montar(v_fila, now());
  if m ->> 'acao' <> 'pular' or m ->> 'motivo' <> 'alertado_sem_template' or not exists (select 1 from public.alertas where chave = 'retorno:' || v_id::text) then falhas := falhas || ('sem_template:' || m::text); end if;
  -- com o template aprovado (UTILITY): sai por template com 2 parâmetros
  insert into public.templates_cache (name, language, category, status, body) values ('retorno_combinado', 'pt_BR', 'UTILITY', 'APPROVED', 'teste')
    on conflict (name, language) do update set status = 'APPROVED', category = 'UTILITY';
  m := public.followup_montar(v_fila, now());
  if m ->> 'acao' <> 'enviar' or m ->> 'via' <> 'template' or jsonb_array_length(m -> 'params') <> 2 then falhas := falhas || ('montar_template:' || m::text); end if;
  -- modo manual: alerta e não escreve
  update public.conversations set last_inbound_at = now(), modo_atendimento = 'humano' where id = v_cv;
  m := public.followup_montar(v_fila, now());
  if m ->> 'acao' <> 'pular' or m ->> 'motivo' <> 'alertado_modo_manual' then falhas := falhas || ('modo_manual:' || m::text); end if;
  update public.conversations set modo_atendimento = 'ia' where id = v_cv;
  -- cliente desistiu depois de combinar
  insert into public.messages (conversation_id, direction, type, body, wa_message_id) values (v_cv, 'in', 'text', 'não quero mais, obrigado', 'wamid.ret.4');
  m := public.followup_montar(v_fila, now());
  if m ->> 'acao' <> 'pular' then falhas := falhas || ('desistiu:' || m::text); end if;

  -- 5. espelho: resultado da fila volta para o retorno; cancelar pelo botão
  perform public.followup_resultado(v_fila, true, 'livre', 'wamid.x', null, false, now());
  if (select status from public.retornos_agendados where id = v_id) <> 'enviado' then falhas := falhas || 'espelho_enviado'::text; end if;
  v_ret := public.retorno_agendar(v_cv, v_hoje + 2);
  v_id := (v_ret ->> 'id')::uuid;
  perform public.retorno_cancelar(v_id);
  if (select status from public.retornos_agendados where id = v_id) <> 'cancelado' then falhas := falhas || 'cancelar'::text; end if;

  raise exception 'RETORNO: %', case when cardinality(falhas) = 0 then 'tudo ok' else array_to_string(falhas, ' | ') end;
end $$;
rollback;
