-- Teste do disparo de 1 clique da prospecção (com rollback; seguro em produção). Falha = exceção.
begin;
do $$
declare
  ev_a uuid; ev_b uuid; x1 uuid; x1b uuid; x2 uuid; x3 uuid; x4 uuid; x5 uuid;
  r jsonb; d uuid; v_conv record; v_n int; v_hoje int; v_ok boolean;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);

  ev_a := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Teste Disparo A', 'cidade', 'Uberlândia', 'data_inicio', (current_date + 40)::text, 'fonte', 'teste'))->>'id')::uuid;
  ev_b := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Teste Disparo B', 'cidade', 'Belo Horizonte', 'data_inicio', (current_date + 50)::text, 'fonte', 'teste'))->>'id')::uuid;
  perform public.prospeccao_expositores_importar_lote(ev_a, jsonb_build_array(
    jsonb_build_object('nome_empresa', 'Empresa Disparo Um', 'telefone_principal', '(31) 98888-7701'),
    jsonb_build_object('nome_empresa', 'Empresa Optout', 'telefone_principal', '(31) 98888-7702'),
    jsonb_build_object('nome_empresa', 'Empresa Conversa Ativa', 'telefone_principal', '(31) 98888-7703'),
    jsonb_build_object('nome_empresa', 'Empresa Limite', 'telefone_principal', '(31) 98888-7704')));
  perform public.prospeccao_expositores_importar_lote(ev_b, jsonb_build_array(
    jsonb_build_object('nome_empresa', 'Empresa Disparo Um (outro evento)', 'telefone_principal', '(31) 98888-7701'),
    jsonb_build_object('nome_empresa', 'Empresa Sem Prospecção', 'telefone_principal', '(31) 98888-7705')));
  select id into x1 from public.prospeccao_expositores where evento_id = ev_a and nome_empresa = 'Empresa Disparo Um';
  select id into x2 from public.prospeccao_expositores where evento_id = ev_a and nome_empresa = 'Empresa Optout';
  select id into x3 from public.prospeccao_expositores where evento_id = ev_a and nome_empresa = 'Empresa Conversa Ativa';
  select id into x4 from public.prospeccao_expositores where evento_id = ev_a and nome_empresa = 'Empresa Limite';
  select id into x1b from public.prospeccao_expositores where evento_id = ev_b and nome_empresa like 'Empresa Disparo Um%';
  select id into x5 from public.prospeccao_expositores where evento_id = ev_b and nome_empresa = 'Empresa Sem Prospecção';

  -- 1) disparo normal: reserva, confirma, contato + conversa com a Laura LIGADA e contexto do evento
  r := public.prospeccao_disparo_reservar(x1, null);
  assert (r->>'ok')::boolean, 'reserva deveria passar: ' || r::text;
  assert r->'variaveis'->>1 = 'Teste Disparo A', 'variável 2 = evento';
  d := (r->>'disparo_id')::uuid;
  r := public.prospeccao_disparo_confirmar(d, 'wamid.TESTE1', 'Olá, equipe da Empresa Disparo Um!');
  assert (r->>'ok')::boolean, 'confirmar';
  select cv.modo_atendimento, cv.ai_handled, cv.needs_human, cv.collected_data, c.tags, c.origem_detalhe, c.marketing_consent
    into v_conv from public.conversations cv join public.contacts c on c.id = cv.contact_id where cv.id = (r->>'conversation_id')::uuid;
  assert v_conv.modo_atendimento = 'ia' and v_conv.ai_handled and not v_conv.needs_human, 'conversa nasce com a IA ligada';
  assert v_conv.collected_data->'prospeccao'->>'evento' = 'Teste Disparo A' and v_conv.collected_data->'prospeccao'->>'regiao_mg' = 'interior', 'contexto do evento';
  assert 'prospeccao' in (select unnest(v_conv.tags)) and v_conv.origem_detalhe like 'prospeccao_eventos:%', 'origem de prospecção';
  assert v_conv.marketing_consent = 'none', 'o disparo não inventa consentimento';
  select count(*) into v_n from public.messages where conversation_id = (r->>'conversation_id')::uuid and direction = 'out' and template_name = 'prospeccao_evento_b2b';
  assert v_n = 1, 'mensagem do template registrada no chat';
  assert (select status from public.prospeccao_expositores where id = x1) = 'whatsapp_aberto', 'expositor vira whatsapp_aberto';

  -- 2) higienização global: mesmo telefone em OUTRO evento é bloqueado (também com a variante do 9º dígito)
  r := public.prospeccao_disparo_reservar(x1b, null);
  assert not (r->>'ok')::boolean and r->>'motivo' in ('ja_prospectado', 'expositor_indisponivel', 'conversa_ativa'), 'segundo disparo do mesmo telefone: ' || r::text;
  assert private.prospeccao_bloqueio_disparo('553188887701') = 'ja_prospectado', 'bloqueio global pelo histórico (variante sem o 9)';

  -- 3) optout = true bloqueia
  insert into public.contacts (wa_id, name, marketing_consent, marketing_consent_at) values ('5531988887702', 'Optout Teste', 'opted_out', now());
  assert (select optout from public.contacts where wa_id = '5531988887702'), 'optout gerado';
  r := public.prospeccao_disparo_reservar(x2, null);
  assert not (r->>'ok')::boolean and r->>'motivo' = 'optout', 'optout bloqueia: ' || r::text;

  -- 4) conversa ativa/recente com a Laura bloqueia
  insert into public.contacts (wa_id, name) values ('5531988887703', 'Conversa Ativa');
  insert into public.conversations (contact_id, last_message_at, ai_handled, modo_atendimento)
    select id, now() - interval '2 days', true, 'ia' from public.contacts where wa_id = '5531988887703';
  r := public.prospeccao_disparo_reservar(x3, null);
  assert not (r->>'ok')::boolean and r->>'motivo' = 'conversa_ativa', 'conversa recente bloqueia: ' || r::text;

  -- 5) limite diário de 20
  v_hoje := private.prospeccao_disparos_hoje();
  insert into public.prospeccao_disparos (telefone_normalizado, status, enviado_em)
    select '5599900000' || lpad(g::text, 3, '0'), 'enviado', now() from generate_series(1, greatest(20 - v_hoje, 0)) g;
  assert private.prospeccao_disparos_hoje() >= 20, 'contagem chegou a 20';
  r := public.prospeccao_disparo_reservar(x4, null);
  assert not (r->>'ok')::boolean and r->>'motivo' = 'limite_diario', 'limite diário: ' || r::text;
  assert (select bloqueio_disparo from jsonb_to_recordset(public.prospeccao_fila_listar('pendentes_hoje', ev_a, 'Limite', 10)) as t(bloqueio_disparo text)) = 'limite_diario', 'fila sinaliza o limite';

  -- 6) botão "Não tenho interesse": optout, expositor sem_interesse, nada novo para o telefone
  r := public.prospeccao_optout_botao('5531988887701');
  assert (r->>'ok')::boolean and (r->>'mudou')::boolean, 'botão registra: ' || r::text;
  assert (select optout from public.contacts where wa_id = '5531988887701'), 'contacts.optout = true';
  assert (select status from public.prospeccao_expositores where id = x1) = 'sem_interesse', 'expositor sem_interesse';
  assert private.prospeccao_bloqueio_disparo('5531988887701') in ('ja_prospectado', 'optout'), 'sem novo disparo';
  assert (public.prospeccao_optout_botao('5531988887701')->>'mudou')::boolean = false, 'repetir não muda de novo';
  r := public.prospeccao_optout_botao('5531988887705');
  assert not (r->>'ok')::boolean and r->>'motivo' = 'nao_e_prospeccao', 'quem não recebeu prospecção segue o fluxo normal';

  -- 7) sem acesso de anon
  set local role anon;
  v_ok := false;
  begin perform public.prospeccao_disparo_reservar(x5, null); exception when others then v_ok := true; end;
  assert v_ok, 'anon não executa a reserva';
  v_ok := false;
  begin perform public.prospeccao_optout_botao('5531988887701'); exception when others then v_ok := true; end;
  assert v_ok, 'anon não executa o optout';
  reset role;
  raise notice 'prospeccao_disparo: TUDO OK';
end $$;
rollback;
