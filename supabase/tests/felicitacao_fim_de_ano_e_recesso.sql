-- Felicitação de fim de ano 2026 (migration 085) + limpeza automática do recesso em 04/01/2027.
-- Regressão em produção, SEMPRE com ROLLBACK (o bloco termina em exceção com o resultado) e SEM enviar nada no WhatsApp:
-- só chama as funções do banco; o envio é da Edge Function, que aqui não roda. Resultado esperado: erro "FELICITACAO OK".
do $t$
declare
  v_in timestamptz := timestamptz '2026-12-23 19:30:00+00';  -- 23/12/2026 16:30 em Brasília (dentro da janela)
  c1 uuid; c1b uuid; c2 uuid; c3 uuid; c4 uuid; c5 uuid; c6 uuid; c7 uuid; c8 uuid; c9 uuid; c10 uuid; cv5 uuid; cv6 uuid; cv10 uuid;
  r jsonb; v_ok boolean := true; v_msg text := ''; x text; v_id uuid; v_n int; v_ids uuid[] := '{}'; v_wa text[] := '{}'; i int;
  v_ativo boolean; v_job int;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  -- só os pedidos do teste podem ser candidatos (volta com o rollback)
  update public.orders set teste = true where payment_status = 'aprovado';
  update public.templates_cache set status = 'APPROVED' where name = 'felicitacao_fim_de_ano_2026' and language = 'pt_BR';
  update public.app_settings set value = value || '{"ligado":true,"por_minuto":30,"limite_total":1000,"exigir_optin":false}'::jsonb where key = 'felicitacao_fim_ano_2026';

  insert into public.contacts (wa_id, name) values ('5531999991001', 'maria silva') returning id into c1;
  insert into public.contacts (wa_id, name) values ('553199991001', 'Maria S.') returning id into c1b;           -- mesma pessoa, sem o 9
  insert into public.contacts (wa_id, name) values ('5531999991002', 'Não Pago') returning id into c2;          -- só pedido pendente
  insert into public.contacts (wa_id, name, marketing_consent, marketing_consent_at, marketing_consent_source) values ('5531999991003', 'Pedro Opt', 'opted_out', now(), 'whatsapp') returning id into c3;
  insert into public.contacts (wa_id, name) values ('5531999991004', '12345') returning id into c4;             -- nome inválido: vira "cliente"
  insert into public.contacts (wa_id, name) values ('5531999991005', 'Carla Luto') returning id into c5;
  insert into public.contacts (wa_id, name) values ('5531999991006', 'Ana Reclama') returning id into c6;
  insert into public.contacts (wa_id, name) values ('5531999991007', 'Bruno Estorno') returning id into c7;
  insert into public.contacts (wa_id, name, tags) values ('5531999991008', 'Teste Tag', array['teste']) returning id into c8;
  insert into public.contacts (wa_id, name) values ('5531999991009', 'Dora Segunda') returning id into c9;
  insert into public.contacts (wa_id, name, marketing_consent, marketing_consent_at, marketing_consent_source) values ('5531999991010', 'Edu Humano', 'opted_in', now(), 'whatsapp') returning id into c10;
  insert into public.conversations (contact_id) values (c10) returning id into cv10;
  update public.conversations set needs_human = true where id = cv10;
  insert into public.conversations (contact_id) values (c1b);
  insert into public.conversations (contact_id) values (c4);
  insert into public.conversations (contact_id) values (c9);
  insert into public.conversations (contact_id) values (c5) returning id into cv5;
  insert into public.conversations (contact_id) values (c6) returning id into cv6;

  insert into public.orders (contact_id, title, stage, payment_status, paid_at, teste) values
    (c1, 'P1', 'producao', 'aprovado', v_in - interval '20 days', false),
    (c1b, 'P1b', 'producao', 'aprovado', v_in - interval '10 days', false),
    (c2, 'P2 pendente', 'novo', 'pendente', null, false),
    (c3, 'P3 optout', 'entregue', 'aprovado', v_in - interval '20 days', false),
    (c4, 'P4 nome ruim', 'entregue', 'aprovado', v_in - interval '20 days', false),
    (c5, 'P5 luto', 'entregue', 'aprovado', v_in - interval '20 days', false),
    (c6, 'P6 reclama', 'entregue', 'aprovado', v_in - interval '20 days', false),
    (c8, 'P8 tag teste', 'entregue', 'aprovado', v_in - interval '20 days', false),
    (c9, 'P9', 'entregue', 'aprovado', v_in - interval '20 days', false),
    (c10, 'P10 humano', 'entregue', 'aprovado', v_in - interval '20 days', false);
  insert into public.orders (contact_id, title, stage, payment_status, paid_at, estornado_em, teste) values (c7, 'P7 estornado', 'entregue', 'aprovado', v_in - interval '20 days', v_in - interval '5 days', false);
  insert into public.messages (conversation_id, wa_message_id, direction, type, body) values (cv5, 'wamid.TESTE_FELIC_5', 'in', 'text', 'Preciso dos santinhos da missa de 7º dia da minha mãe');
  update public.conversations set labels = array['reclamação'] where id = cv6;

  -- 1) seleção, dedup e higiene (a mesma função da reserva)
  if private.felicitacao_bloqueio(c1) is not null then v_ok := false; v_msg := v_msg || ' [c1 bloqueado: ' || private.felicitacao_bloqueio(c1) || ']'; end if;
  if private.felicitacao_bloqueio(c2) is distinct from 'sem_pedido_pago' then v_ok := false; v_msg := v_msg || ' [não pago deveria sair: ' || coalesce(private.felicitacao_bloqueio(c2), 'null') || ']'; end if;
  if private.felicitacao_bloqueio(c3) is distinct from 'optout' then v_ok := false; v_msg := v_msg || ' [opt-out deveria sair]'; end if;
  if private.felicitacao_bloqueio(c5) is distinct from 'luto' then v_ok := false; v_msg := v_msg || ' [luto deveria sair: ' || coalesce(private.felicitacao_bloqueio(c5), 'null') || ']'; end if;
  -- decisão do dono (086): reclamação aberta e needs_human NÃO bloqueiam mais (consentimento none e opted_in entram)
  if private.felicitacao_bloqueio(c6) is not null or private.felicitacao_bloqueio(c10) is not null or private.felicitacao_bloqueio(c4) is not null then v_ok := false; v_msg := v_msg || ' [reclamação/needs_human/consent none deveriam entrar]'; end if;
  if private.felicitacao_bloqueio(c7) is distinct from 'sem_pedido_pago' then v_ok := false; v_msg := v_msg || ' [estornado deveria sair: ' || coalesce(private.felicitacao_bloqueio(c7), 'null') || ']'; end if;
  if private.felicitacao_bloqueio(c8) is distinct from 'teste' then v_ok := false; v_msg := v_msg || ' [teste deveria sair]'; end if;
  select count(*) into v_n from private.felicitacao_candidatos() where contact_id in (c1, c1b);
  if v_n <> 1 then v_ok := false; v_msg := v_msg || ' [dedup do 9º dígito: ' || v_n || ' candidatos para a mesma pessoa]'; end if;
  select nome into x from private.felicitacao_candidatos() where contact_id = c4;
  if x is distinct from 'cliente' then v_ok := false; v_msg := v_msg || ' [nome inválido deveria virar cliente, veio ' || coalesce(x, 'null') || ']'; end if;
  select nome into x from private.felicitacao_candidatos() where contact_id in (c1, c1b);
  if x is distinct from 'Maria' then v_ok := false; v_msg := v_msg || ' [nome capitalizado: ' || coalesce(x, 'null') || ']'; end if;

  -- 2) recusa fora da janela (data e hora de Brasília)
  foreach x in array array['2026-12-22 19:30:00+00', '2026-12-24 19:30:00+00', '2026-12-23 18:59:00+00', '2026-12-23 20:46:00+00', '2027-12-23 19:30:00+00'] loop
    r := public.felicitacao_proximo(x::timestamptz);
    if r ->> 'motivo' is distinct from 'fora_da_janela' then v_ok := false; v_msg := v_msg || ' [fora da janela deveria recusar ' || x || ': ' || r::text || ']'; end if;
  end loop;
  select count(*) into v_n from public.felicitacao_fim_ano_envios;
  if v_n <> 0 then v_ok := false; v_msg := v_msg || ' [fora da janela gravou reserva]'; end if;

  -- 3) recusa com template não aprovado (zero reservas)
  foreach x in array array['PENDING', 'REJECTED'] loop
    update public.templates_cache set status = x where name = 'felicitacao_fim_de_ano_2026' and language = 'pt_BR';
    r := public.felicitacao_proximo(v_in);
    if r ->> 'motivo' is distinct from 'template_nao_aprovado' or r ->> 'status' is distinct from x then v_ok := false; v_msg := v_msg || ' [template ' || x || ' deveria recusar: ' || r::text || ']'; end if;
  end loop;
  select count(*) into v_n from public.felicitacao_fim_ano_envios;
  if v_n <> 0 then v_ok := false; v_msg := v_msg || ' [template não aprovado gravou reserva]'; end if;
  update public.templates_cache set status = 'APPROVED' where name = 'felicitacao_fim_de_ano_2026' and language = 'pt_BR';

  -- 4) interruptor de desligamento rápido
  update public.app_settings set value = value || '{"ligado":false}'::jsonb where key = 'felicitacao_fim_ano_2026';
  if (public.felicitacao_proximo(v_in)) ->> 'motivo' is distinct from 'desligado' then v_ok := false; v_msg := v_msg || ' [interruptor desligado não recusou]'; end if;
  update public.app_settings set value = value || '{"ligado":true}'::jsonb where key = 'felicitacao_fim_ano_2026';

  -- 5) dentro da janela: percorre toda a fila; 1 envio por telefone e só elegíveis (17:45 ainda vale)
  r := public.felicitacao_proximo(timestamptz '2026-12-23 20:45:00+00');
  if not coalesce((r ->> 'ok')::boolean, false) then v_ok := false; v_msg := v_msg || ' [17:45 deveria estar dentro da janela: ' || r::text || ']'; end if;
  v_ids := array[(r ->> 'envio_id')::uuid]; v_wa := array[r ->> 'wa_id'];
  perform public.felicitacao_confirmar((r ->> 'envio_id')::uuid, 'wamid.TESTE_FELIC_OUT_0', 'Olá, Teste! felicitação');
  update public.felicitacao_fim_ano_envios set criado_em = criado_em - interval '2 minutes';
  for i in 1..12 loop
    r := public.felicitacao_proximo(v_in);
    exit when not coalesce((r ->> 'ok')::boolean, false);
    v_ids := v_ids || (r ->> 'envio_id')::uuid; v_wa := v_wa || (r ->> 'wa_id');
    perform public.felicitacao_confirmar((r ->> 'envio_id')::uuid, 'wamid.TESTE_FELIC_OUT_' || i, 'Olá, Teste! felicitação');
  end loop;
  if r ->> 'motivo' is distinct from 'sem_candidato' then v_ok := false; v_msg := v_msg || ' [fila não terminou: ' || r::text || ']'; end if;
  -- elegíveis esperados: uma só vez a pessoa c1/c1b (mesmo telefone com e sem o 9), c4, c6 (reclamação), c9 e c10 (needs_human); os pedidos reais pagos viraram teste só dentro do rollback
  if (select count(*) from public.felicitacao_fim_ano_envios where contact_id in (c1, c1b, c4, c6, c9, c10)) <> 5 then v_ok := false; v_msg := v_msg || ' [esperava 5 envios para c1/c4/c6/c9/c10]'; end if;
  if exists (select 1 from public.felicitacao_fim_ano_envios where contact_id in (c2, c3, c5, c7, c8)) then v_ok := false; v_msg := v_msg || ' [reservou para quem deveria estar excluído]'; end if;
  -- a mesma pessoa (c1 e a variante c1b sem o 9) recebe UMA só vez
  if (select count(*) from public.felicitacao_fim_ano_envios where contact_id in (c1, c1b)) <> 1 then v_ok := false; v_msg := v_msg || ' [a variante sem o 9 recebeu em duplicidade]'; end if;

  -- 6) trava de 1x por telefone: nova rodada não repete ninguém, variante do 9 e duplicata direta são recusadas
  r := public.felicitacao_proximo(v_in);
  if coalesce((r ->> 'ok')::boolean, false) then v_ok := false; v_msg := v_msg || ' [2ª rodada reenviou: ' || r::text || ']'; end if;
  if private.felicitacao_bloqueio(c1) is distinct from 'ja_enviado' or private.felicitacao_bloqueio(c1b) is distinct from 'ja_enviado' then v_ok := false; v_msg := v_msg || ' [telefone já enviado não ficou bloqueado]'; end if;
  begin
    insert into public.felicitacao_fim_ano_envios (wa_id, telefone_chave, template) values ('553199991001', 'x', 'felicitacao_fim_de_ano_2026');
    v_ok := false; v_msg := v_msg || ' [duplicata pela variante sem o 9 foi aceita]';
  exception when unique_violation then null;
  end;
  if (select count(*) from public.messages where template_name = 'felicitacao_fim_de_ano_2026' and direction = 'out' and wa_message_id like 'wamid.TESTE_FELIC_OUT_%') <> array_length(v_ids, 1) then
    v_ok := false; v_msg := v_msg || ' [confirmar não gravou a mensagem no histórico]';
  end if;

  -- 7) erro 131049: desiste só daquele telefone, a fila não trava e ninguém é reenviado
  delete from public.felicitacao_fim_ano_envios where contact_id = c9;
  delete from public.messages where wa_message_id like 'wamid.TESTE_FELIC_OUT_%';
  update public.felicitacao_fim_ano_envios set criado_em = criado_em - interval '2 minutes';
  r := public.felicitacao_proximo(v_in);
  if not coalesce((r ->> 'ok')::boolean, false) then v_ok := false; v_msg := v_msg || ' [não reservou o c9 para testar 131049: ' || r::text || ']'; end if;
  v_id := (r ->> 'envio_id')::uuid;
  r := public.felicitacao_falhar(v_id, 131049, true);
  if r ->> 'status' is distinct from 'desistido' then v_ok := false; v_msg := v_msg || ' [131049 deveria desistir: ' || r::text || ']'; end if;
  if (select ligado from (select (value ->> 'ligado')::boolean ligado from public.app_settings where key = 'felicitacao_fim_ano_2026') s) is not true then v_ok := false; v_msg := v_msg || ' [131049 não pode desligar a campanha]'; end if;
  r := public.felicitacao_proximo(v_in);
  if r ->> 'motivo' is distinct from 'sem_candidato' then v_ok := false; v_msg := v_msg || ' [depois do 131049 a fila deveria seguir sem repetir: ' || r::text || ']'; end if;

  -- 8) erro de qualidade (131048) desliga o interruptor
  delete from public.felicitacao_fim_ano_envios where contact_id = c9;
  r := public.felicitacao_proximo(v_in);
  r := public.felicitacao_falhar((r ->> 'envio_id')::uuid, 131048, false);
  if (select (value ->> 'ligado')::boolean from public.app_settings where key = 'felicitacao_fim_ano_2026') then v_ok := false; v_msg := v_msg || ' [131048 deveria desligar a campanha]'; end if;
  update public.app_settings set value = value || '{"ligado":true}'::jsonb where key = 'felicitacao_fim_ano_2026';

  -- 9) cadência por minuto
  delete from public.felicitacao_fim_ano_envios;
  update public.app_settings set value = value || '{"por_minuto":1}'::jsonb where key = 'felicitacao_fim_ano_2026';
  r := public.felicitacao_proximo(v_in);
  if not coalesce((r ->> 'ok')::boolean, false) then v_ok := false; v_msg := v_msg || ' [cadência: 1ª reserva falhou]'; end if;
  update public.felicitacao_fim_ano_envios set criado_em = v_in;   -- o teste simula o relógio em 23/12; em produção criado_em = now()
  r := public.felicitacao_proximo(v_in);
  if r ->> 'motivo' is distinct from 'cadencia' then v_ok := false; v_msg := v_msg || ' [cadência 1/min não segurou: ' || r::text || ']'; end if;

  -- 10) limpeza do recesso: antes de 04/01/2027 não mexe; a partir de 04/01 (Brasília) desativa; idempotente; remove os agendamentos
  select ativo into v_ativo from public.conhecimento where slug = 'empresa-recesso-fim-de-ano-2026';
  if v_ativo is not true then v_ok := false; v_msg := v_msg || ' [trecho do recesso deveria estar ativo antes]'; end if;
  r := private.recesso_limpar(timestamptz '2027-01-04 02:59:00+00');      -- 03/01 23:59 em Brasília
  if r ->> 'acao' is distinct from 'aguardando' or (select ativo from public.conhecimento where slug = 'empresa-recesso-fim-de-ano-2026') is not true then v_ok := false; v_msg := v_msg || ' [03/01 não deveria limpar: ' || r::text || ']'; end if;
  r := private.recesso_limpar(timestamptz '2027-01-04 03:00:00+00');      -- 04/01 00:00 em Brasília
  if r ->> 'acao' is distinct from 'limpo' or (r ->> 'desativados')::int <> 1 or (select ativo from public.conhecimento where slug = 'empresa-recesso-fim-de-ano-2026') then v_ok := false; v_msg := v_msg || ' [04/01 deveria desativar: ' || r::text || ']'; end if;
  r := private.recesso_limpar(timestamptz '2027-01-10 15:00:00+00');      -- já inativo: não faz nada e não dá erro
  if r ->> 'acao' is distinct from 'limpo' or (r ->> 'desativados')::int <> 0 then v_ok := false; v_msg := v_msg || ' [2ª execução deveria ser no-op: ' || r::text || ']'; end if;
  select count(*) into v_n from cron.job where jobname in ('felicitacao-fim-de-ano-2026', 'recesso-fim-de-ano-limpeza');
  if v_n <> 0 then v_ok := false; v_msg := v_msg || ' [agendamentos deveriam ter sido removidos: ' || v_n || ']'; end if;

  if v_ok then raise exception 'FELICITACAO OK'; else raise exception 'FELICITACAO FALHOU:%', v_msg; end if;
end $t$;
