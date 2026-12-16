-- Lote D (16/12/2026): convite de avaliação no Google 7 dias depois da entrega, UM por cliente para sempre.
-- Regressão em produção, sempre com ROLLBACK (o bloco termina em exceção com o resultado). Rodar com o MCP do Supabase (execute_sql) ou psql.
do $t$
declare
  v_now timestamptz := timestamptz '2026-12-16 13:00:00+00';  -- quarta-feira, 10:00 em Brasília
  c1 uuid; c1b uuid; c2 uuid; c3 uuid; c4 uuid; c5 uuid; c6 uuid; c7 uuid; c8 uuid; c9 uuid; cv1 uuid; cv5 uuid; cv6 uuid; cv7 uuid;
  o1 uuid; o1b uuid; o1c uuid; o1v uuid; o2 uuid; o3 uuid; o4 uuid; o5 uuid; o6 uuid; o7 uuid; o8 uuid; o9 uuid; o10 uuid; o11 uuid; o12 uuid;
  r jsonb; v_ok boolean := true; v_msg text := ''; x text; v_id uuid;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  -- só os pedidos do teste podem ser candidatos
  update public.orders set teste = true where stage = 'entregue';
  update public.templates_cache set status = 'APPROVED', category = 'UTILITY' where name = 'avaliacao_google_pos_entrega' and language = 'pt_BR';
  update public.app_settings set value = value || '{"ligado":true,"link_confirmado":true}'::jsonb where key = 'avaliacao_google';

  insert into public.contacts (wa_id, name) values ('5531999990001', 'Teste Um') returning id into c1;
  insert into public.contacts (wa_id, name) values ('553199990001', 'Teste Um Sem Nove') returning id into c1b;
  insert into public.contacts (wa_id, name) values ('5531999990002', 'Teste Dois') returning id into c2;
  insert into public.contacts (wa_id, name) values ('5531999990003', 'Teste Tres') returning id into c3;
  insert into public.contacts (wa_id, name, marketing_consent, marketing_consent_at, marketing_consent_source) values ('5531999990004', 'Teste Quatro', 'opted_out', now(), 'whatsapp') returning id into c4;
  insert into public.contacts (wa_id, name) values ('5531999990005', 'Teste Cinco') returning id into c5;
  insert into public.contacts (wa_id, name) values ('5531999990006', 'Teste Seis') returning id into c6;
  insert into public.contacts (wa_id, name) values ('5531999990007', 'Teste Sete') returning id into c7;
  insert into public.contacts (wa_id, name) values ('5531999990008', 'Teste Oito') returning id into c8;
  insert into public.contacts (wa_id, name) values ('5531999990009', 'Teste Nove') returning id into c9;
  insert into public.conversations (contact_id) values (c1) returning id into cv1;
  insert into public.conversations (contact_id) values (c5) returning id into cv5;
  insert into public.conversations (contact_id) values (c6) returning id into cv6;
  insert into public.conversations (contact_id) values (c7) returning id into cv7;

  -- pedidos entregues
  insert into public.orders (contact_id, title, stage, delivered_at) values (c1, 'T1', 'entregue', v_now - interval '8 days') returning id into o1;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c1, 'T1b', 'entregue', v_now - interval '9 days') returning id into o1b;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c1, 'T1c', 'entregue', v_now - interval '10 days') returning id into o1c;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c1b, 'T1v', 'entregue', v_now - interval '8 days') returning id into o1v;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c2, 'T2 recente', 'entregue', v_now - interval '3 days') returning id into o2;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c3, 'T3 antigo', 'entregue', v_now - interval '40 days') returning id into o3;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c4, 'T4 optout', 'entregue', v_now - interval '8 days') returning id into o4;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c5, 'T5 luto', 'entregue', v_now - interval '8 days') returning id into o5;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c6, 'T6 defeito', 'entregue', v_now - interval '8 days') returning id into o6;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c7, 'T7 humano', 'entregue', v_now - interval '8 days') returning id into o7;
  insert into public.orders (contact_id, title, stage, delivered_at, cancelado_em) values (c8, 'T8 cancelado', 'entregue', v_now - interval '8 days', v_now - interval '7 days') returning id into o8;
  insert into public.orders (contact_id, title, stage, delivered_at, estornado_em) values (c9, 'T9 estornado', 'entregue', v_now - interval '8 days', v_now - interval '7 days') returning id into o9;
  insert into public.orders (contact_id, title, stage, delivered_at, excluido_em) values (c8, 'T10 excluido', 'entregue', v_now - interval '8 days', v_now - interval '7 days') returning id into o10;
  insert into public.orders (contact_id, title, stage, delivered_at, teste) values (c9, 'T11 teste', 'entregue', v_now - interval '8 days', true) returning id into o11;
  insert into public.orders (contact_id, title, stage) values (c9, 'T12 nao entregue', 'producao') returning id into o12;
  update public.orders set teste = false where id in (o1, o1b, o1c, o1v, o2, o3, o4, o5, o6, o7, o8, o9, o10, o12);

  insert into public.messages (conversation_id, wa_message_id, direction, type, body) values (cv5, 'wamid.TESTE_LOTED_5', 'in', 'text', 'Estamos encomendando a missa de 7º dia da minha mãe');
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (cv6, 'wamid.TESTE_LOTED_6', 'in', 'text', 'o material veio com defeito, as cores estão erradas', v_now - interval '7 days');
  update public.conversations set needs_human = true where id = cv7;

  -- 1) primeiro envio permitido depois de 7 dias
  if private.avaliacao_bloqueio(o1, v_now) is not null then v_ok := false; v_msg := v_msg || ' [1o envio bloqueado: ' || private.avaliacao_bloqueio(o1, v_now) || ']'; end if;
  r := public.avaliacao_google_proximo(v_now);
  if not coalesce((r ->> 'ok')::boolean, false) or r ->> 'wa_id' <> '5531999990001' or jsonb_array_length(r -> 'variaveis') <> 3 then v_ok := false; v_msg := v_msg || ' [proximo nao reservou o 1o: ' || r::text || ']'; end if;
  v_id := (r ->> 'convite_id')::uuid;
  -- confirmar grava no histórico da conversa
  perform public.avaliacao_google_confirmar(v_id, 'wamid.TESTE_LOTED_OUT', 'Oi, Teste! convite');
  if (select status from public.avaliacao_google_convites where id = v_id) <> 'enviado' then v_ok := false; v_msg := v_msg || ' [nao virou enviado]'; end if;
  if not exists (select 1 from public.messages where conversation_id = cv1 and template_name = 'avaliacao_google_pos_entrega' and direction = 'out') then v_ok := false; v_msg := v_msg || ' [sem historico na conversa]'; end if;
  -- 2) 2o e 3o pedido do mesmo cliente bloqueados para sempre
  if private.avaliacao_bloqueio(o1b, v_now) is distinct from 'ja_convidado' then v_ok := false; v_msg := v_msg || ' [2o pedido passou]'; end if;
  if private.avaliacao_bloqueio(o1c, v_now + interval '5 days') is distinct from 'ja_convidado' then v_ok := false; v_msg := v_msg || ' [3o pedido passou]'; end if;
  -- 3) variante do 9º dígito bloqueada (regra e constraint)
  if private.avaliacao_bloqueio(o1v, v_now) is distinct from 'ja_convidado' then v_ok := false; v_msg := v_msg || ' [variante sem 9 passou]'; end if;
  begin
    insert into public.avaliacao_google_convites (wa_id, telefone_chave, template) values ('553199990001', 'burlar', 'avaliacao_google_pos_entrega');
    v_ok := false; v_msg := v_msg || ' [constraint deixou duplicar a variante]';
  exception when unique_violation then null; end;
  -- 4) menos de 7 dias, fora da janela
  if private.avaliacao_bloqueio(o2, v_now) is distinct from 'menos_de_7_dias' then v_ok := false; v_msg := v_msg || ' [menos de 7 dias passou]'; end if;
  if private.avaliacao_bloqueio(o3, v_now) is distinct from 'fora_da_janela' then v_ok := false; v_msg := v_msg || ' [fora da janela passou]'; end if;
  -- 5) opt-out, luto, defeito, atendimento humano, cancelado, estornado, excluído, teste, não entregue
  for x in select unnest(array['optout:' || o4, 'luto:' || o5, 'reclamacao_aberta:' || o6, 'reclamacao_aberta:' || o7,
                               'cancelado_estornado_excluido:' || o8, 'cancelado_estornado_excluido:' || o9, 'cancelado_estornado_excluido:' || o10,
                               'teste:' || o11, 'nao_entregue:' || o12]) loop
    if private.avaliacao_bloqueio(split_part(x, ':', 2)::uuid, v_now) is distinct from split_part(x, ':', 1) then
      v_ok := false; v_msg := v_msg || ' [' || split_part(x, ':', 1) || ' passou: ' || coalesce(private.avaliacao_bloqueio(split_part(x, ':', 2)::uuid, v_now), 'null') || ']';
    end if;
  end loop;
  -- quem já recebeu o template antigo de avaliação também não recebe
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, template_name) values (cv5, 'wamid.TESTE_LOTED_OLD', 'out', 'template', 'x', 'pos_venda_avaliacao');
  update public.messages set deleted_at = now() where wa_message_id = 'wamid.TESTE_LOTED_5';
  if private.avaliacao_bloqueio(o5, v_now) is distinct from 'ja_convidado' then v_ok := false; v_msg := v_msg || ' [template antigo nao bloqueou]'; end if;
  -- 6) template PENDING, desligado, link não confirmado, fora do horário
  update public.templates_cache set status = 'PENDING' where name = 'avaliacao_google_pos_entrega' and language = 'pt_BR';
  if public.avaliacao_google_proximo(v_now) ->> 'motivo' is distinct from 'template_nao_aprovado' then v_ok := false; v_msg := v_msg || ' [PENDING nao bloqueou]'; end if;
  update public.templates_cache set status = 'APPROVED' where name = 'avaliacao_google_pos_entrega' and language = 'pt_BR';
  if public.avaliacao_google_proximo(v_now + interval '4 days 4 hours') ->> 'motivo' is distinct from 'fora_do_horario' then v_ok := false; v_msg := v_msg || ' [domingo/noite nao bloqueou]'; end if;
  if public.avaliacao_google_proximo(v_now + interval '9 hours') ->> 'motivo' is distinct from 'fora_do_horario' then v_ok := false; v_msg := v_msg || ' [19h nao bloqueou]'; end if;
  update public.app_settings set value = value || '{"link_confirmado":false}'::jsonb where key = 'avaliacao_google';
  if public.avaliacao_google_proximo(v_now) ->> 'motivo' is distinct from 'sem_link_confirmado' then v_ok := false; v_msg := v_msg || ' [link nao confirmado passou]'; end if;
  update public.app_settings set value = value || '{"link_confirmado":true,"ligado":false}'::jsonb where key = 'avaliacao_google';
  if public.avaliacao_google_proximo(v_now) ->> 'motivo' is distinct from 'desligado' then v_ok := false; v_msg := v_msg || ' [desligado passou]'; end if;
  update public.app_settings set value = value || '{"ligado":true}'::jsonb where key = 'avaliacao_google';
  -- 7) recategorizado como MARKETING: só com consentimento
  update public.templates_cache set category = 'MARKETING' where name = 'avaliacao_google_pos_entrega' and language = 'pt_BR';
  update public.orders set stage = 'entregue', delivered_at = v_now - interval '8 days' where id = o1b;
  insert into public.contacts (wa_id, name) values ('5531999990010', 'Teste Dez') returning id into c9;
  insert into public.orders (contact_id, title, stage, delivered_at) values (c9, 'T13', 'entregue', v_now - interval '8 days') returning id into o11;
  update public.orders set teste = false where id = o11;
  if private.avaliacao_bloqueio(o11, v_now) is distinct from 'marketing_sem_consentimento' then v_ok := false; v_msg := v_msg || ' [marketing sem consentimento passou]'; end if;
  update public.contacts set marketing_consent = 'opted_in', marketing_consent_at = now(), marketing_consent_source = 'manual' where id = c9;
  if private.avaliacao_bloqueio(o11, v_now) is not null then v_ok := false; v_msg := v_msg || ' [marketing opted_in bloqueado: ' || private.avaliacao_bloqueio(o11, v_now) || ']'; end if;
  update public.templates_cache set category = 'UTILITY' where name = 'avaliacao_google_pos_entrega' and language = 'pt_BR';
  -- 8) falha recuperável: espera, no máximo 3 tentativas e depois desiste (continua bloqueando); nunca reenvia depois de enviado
  r := public.avaliacao_google_proximo(v_now);
  v_id := (r ->> 'convite_id')::uuid;
  if not coalesce((r ->> 'ok')::boolean, false) or r ->> 'wa_id' <> '5531999990010' then v_ok := false; v_msg := v_msg || ' [2o cliente nao foi reservado: ' || r::text || ']'; end if;
  perform public.avaliacao_google_falhar(v_id, 131000, false);
  if (select status from public.avaliacao_google_convites where id = v_id) <> 'falha_recuperavel' then v_ok := false; v_msg := v_msg || ' [falha recuperavel mal tratada]'; end if;
  -- o relógio do teste é simulado (v_now): a espera de 1 h é recalculada em cima dele
  update public.avaliacao_google_convites set proxima_tentativa_em = v_now + interval '1 hour' where id = v_id;
  if coalesce(public.avaliacao_google_proximo(v_now) ->> 'wa_id', '') = '5531999990010' then v_ok := false; v_msg := v_msg || ' [reenviou antes da espera]'; end if;
  r := public.avaliacao_google_proximo(v_now + interval '2 hours');
  if r ->> 'convite_id' is distinct from v_id::text then v_ok := false; v_msg := v_msg || ' [nao retomou depois da espera: ' || r::text || ']'; end if;
  perform public.avaliacao_google_falhar(v_id, 131000, false);
  perform public.avaliacao_google_falhar(v_id, 131000, false);
  if (select status from public.avaliacao_google_convites where id = v_id) <> 'desistido' then v_ok := false; v_msg := v_msg || ' [nao desistiu na 3a]'; end if;
  if private.avaliacao_bloqueio(o11, v_now + interval '1 day') is distinct from 'ja_convidado' then v_ok := false; v_msg := v_msg || ' [desistido nao bloqueia]'; end if;
  -- 9) erro de qualidade da Meta desliga o interruptor
  insert into public.avaliacao_google_convites (wa_id, template, status) values ('5531999990099', 'avaliacao_google_pos_entrega', 'reservado') returning id into v_id;
  perform public.avaliacao_google_falhar(v_id, 131048, false);
  if (select (value ->> 'ligado')::boolean from public.app_settings where key = 'avaliacao_google') then v_ok := false; v_msg := v_msg || ' [erro de qualidade nao desligou]'; end if;
  -- 10) funções não executáveis por anon/authenticated
  if has_function_privilege('anon', 'public.avaliacao_google_proximo(timestamptz)', 'execute') or has_function_privilege('authenticated', 'public.avaliacao_google_confirmar(uuid,text,text)', 'execute') then v_ok := false; v_msg := v_msg || ' [funcao exposta]'; end if;
  raise exception 'LOTE_D ok=% %', v_ok, v_msg;
end $t$;
