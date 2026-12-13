-- Teste do disparo automático da prospecção (com rollback; seguro em produção). Falha = exceção.
begin;
do $$
declare
  v_seg timestamptz; v_agora timestamptz; ev_bh uuid; ev_int uuid; ev_longe uuid; ev_est uuid;
  x_bh uuid; x_int uuid; r jsonb; v_n int; i int; v_itens jsonb;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);

  -- 1) celular válido: só 55 + DDD + 9 + 8 dígitos
  assert private.prospeccao_celular_valido('5531988887701'), 'celular de BH deveria valer';
  assert not private.prospeccao_celular_valido('553133334444'), 'fixo não vale';
  assert not private.prospeccao_celular_valido('553140031234'), '4003 não vale';
  assert not private.prospeccao_celular_valido('553140041234'), '4004 não vale';
  assert not private.prospeccao_celular_valido('558001234567'), '0800 não vale';
  assert not private.prospeccao_celular_valido(null), 'nulo não vale';

  -- 2) horário comercial: segunda a sexta, 09:00 às 17:30 de Brasília
  v_seg := date_trunc('week', now() at time zone 'America/Sao_Paulo') + interval '7 days';  -- próxima segunda 00:00 local
  assert private.prospeccao_horario_comercial((v_seg + interval '10 hours') at time zone 'America/Sao_Paulo'), 'segunda 10h vale';
  assert private.prospeccao_horario_comercial((v_seg + interval '4 days 17 hours 30 minutes') at time zone 'America/Sao_Paulo'), 'sexta 17h30 vale';
  assert not private.prospeccao_horario_comercial((v_seg + interval '17 hours 31 minutes') at time zone 'America/Sao_Paulo'), '17h31 não vale';
  assert not private.prospeccao_horario_comercial((v_seg + interval '8 hours 59 minutes') at time zone 'America/Sao_Paulo'), '8h59 não vale';
  assert not private.prospeccao_horario_comercial((v_seg + interval '5 days 10 hours') at time zone 'America/Sao_Paulo'), 'sábado não vale';
  assert not private.prospeccao_horario_comercial((v_seg + interval '6 days 10 hours') at time zone 'America/Sao_Paulo'), 'domingo não vale';
  v_agora := (v_seg + interval '10 hours') at time zone 'America/Sao_Paulo';

  -- isola do banco real (tudo volta no rollback)
  delete from public.prospeccao_disparos;
  update public.prospeccao_expositores set status = 'invalido';
  update public.prospeccao_eventos set status = 'ignorado' where status in ('novo', 'aprovado', 'extraindo');
  update public.templates_cache set status = 'APPROVED' where name = 'prospeccao_evento_b2b';
  assert exists (select 1 from public.templates_cache where name = 'prospeccao_evento_b2b' and status = 'APPROVED'), 'o teste precisa do template no cache';
  perform public.prospeccao_config_salvar(true, 2, true, 10);

  ev_bh := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Auto BH', 'cidade', 'Belo Horizonte', 'data_inicio', (v_seg::date + 40)::text, 'fonte', 'teste'))->>'id')::uuid;
  ev_int := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Auto Interior', 'cidade', 'Montes Claros', 'data_inicio', (v_seg::date + 20)::text, 'fonte', 'teste'))->>'id')::uuid;
  ev_longe := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Auto Longe', 'cidade', 'Belo Horizonte', 'data_inicio', (v_seg::date + 90)::text, 'fonte', 'teste'))->>'id')::uuid;
  perform public.prospeccao_expositores_importar_lote(ev_bh, jsonb_build_array(
    jsonb_build_object('nome_empresa', 'Auto Fixo', 'telefone_principal', '(31) 3333-4444'),
    jsonb_build_object('nome_empresa', 'Auto Celular BH', 'telefone_principal', '(31) 98777-0001')));
  perform public.prospeccao_expositores_importar_lote(ev_int, jsonb_build_array(
    jsonb_build_object('nome_empresa', 'Auto Celular Interior', 'telefone_principal', '(38) 98777-0002')));
  perform public.prospeccao_expositores_importar_lote(ev_longe, jsonb_build_array(
    jsonb_build_object('nome_empresa', 'Auto Fora da Janela', 'telefone_principal', '(31) 98777-0003')));
  select id into x_bh from public.prospeccao_expositores where nome_empresa = 'Auto Celular BH';
  select id into x_int from public.prospeccao_expositores where nome_empresa = 'Auto Celular Interior';

  -- 3) seleção: só celular válido, evento entre 15 e 60 dias, BH antes do interior, nunca fixo nem fora da janela
  r := public.prospeccao_auto_proximo(v_agora);
  assert (r->>'ok')::boolean and (r->>'expositor_id')::uuid = x_bh, 'deveria escolher o celular de BH primeiro: ' || r::text;
  update public.prospeccao_expositores set status = 'invalido' where id = x_bh;
  r := public.prospeccao_auto_proximo(v_agora);
  assert (r->>'ok')::boolean and (r->>'expositor_id')::uuid = x_int, 'depois do BH vem o interior: ' || r::text;
  update public.prospeccao_expositores set status = 'invalido' where id = x_int;
  r := public.prospeccao_auto_proximo(v_agora);
  assert not (r->>'ok')::boolean and r->>'motivo' = 'sem_candidato', 'fixo e evento fora da janela não podem sair: ' || r::text;
  update public.prospeccao_expositores set status = 'fila' where id in (x_bh, x_int);

  -- horário e interruptor
  r := public.prospeccao_auto_proximo((v_seg + interval '5 days 10 hours') at time zone 'America/Sao_Paulo');
  assert r->>'motivo' = 'fora_do_horario', 'sábado não dispara: ' || r::text;
  perform public.prospeccao_config_salvar(true, 2, false, null);
  r := public.prospeccao_auto_proximo(v_agora);
  assert r->>'motivo' = 'desligado', 'interruptor desligado: ' || r::text;
  perform public.prospeccao_config_salvar(true, 2, true, null);
  update public.templates_cache set status = 'PENDING' where name = 'prospeccao_evento_b2b';
  r := public.prospeccao_auto_proximo(v_agora);
  assert r->>'motivo' = 'template_pendente', 'sem template aprovado não dispara: ' || r::text;
  update public.templates_cache set status = 'APPROVED' where name = 'prospeccao_evento_b2b';

  -- 4) teto diário configurável e intervalo de gotejamento
  insert into public.prospeccao_disparos (telefone_normalizado, status, enviado_em) values ('5531900000001', 'enviado', now());
  perform public.prospeccao_config_salvar(true, 2, null, 1);
  r := public.prospeccao_auto_proximo(v_agora);
  assert r->>'motivo' = 'limite_diario', 'teto de 1 por dia: ' || r::text;
  perform public.prospeccao_config_salvar(true, 2, null, 5);
  update public.prospeccao_disparos set criado_em = v_agora - interval '10 minutes';
  r := public.prospeccao_auto_proximo(v_agora);
  assert r->>'motivo' = 'aguardando_intervalo', 'gotejamento: ' || r::text;
  update public.prospeccao_disparos set criado_em = v_agora - interval '40 minutes';
  r := public.prospeccao_auto_proximo(v_agora);
  assert (r->>'ok')::boolean, 'passados 25 min libera: ' || r::text;
  r := public.prospeccao_config_salvar(true, 2, null, 999);
  assert (r->>'limite_disparos_dia')::int = 20, 'limite máximo de 20';
  r := public.prospeccao_config_salvar(true, 2, null, 0);
  assert (r->>'limite_disparos_dia')::int = 1, 'limite mínimo de 1';

  -- 5) número sem WhatsApp vira inválido
  perform public.prospeccao_expositor_invalido(x_bh);
  assert (select status from public.prospeccao_expositores where id = x_bh) = 'invalido', 'deveria marcar inválido';

  -- 6) disjuntor: 3 "Não tenho interesse" no mesmo dia desligam o automático
  perform public.prospeccao_config_salvar(true, 2, true, 10);
  delete from public.prospeccao_disparos;
  update public.prospeccao_expositores set status = 'fila' where id = x_int;
  insert into public.prospeccao_disparos (telefone_normalizado, status, enviado_em, optout_em)
  select '55319000001' || i, 'enviado', now() - interval '3 hours', now() from generate_series(1, 2) i;
  r := public.prospeccao_auto_proximo(v_agora);
  assert (r->>'ok')::boolean, '2 pedidos de parar não abrem o disjuntor: ' || r::text;
  insert into public.prospeccao_disparos (telefone_normalizado, status, enviado_em, optout_em) values ('5531900000193', 'enviado', now() - interval '3 hours', now());
  r := public.prospeccao_auto_proximo(v_agora);
  assert r->>'motivo' = 'circuito_aberto', '3 pedidos de parar abrem o disjuntor: ' || r::text;
  assert not (public.prospeccao_config_ler()->>'disparo_automatico')::boolean, 'o automático deveria estar desligado';
  assert (public.prospeccao_config_ler()->>'circuito_motivo') is not null, 'deveria guardar o motivo';
  perform public.prospeccao_circuito_abrir('Erro de qualidade da Meta (teste).');
  assert (public.prospeccao_config_ler()->>'circuito_motivo') like 'Erro de qualidade%', 'erro da Meta também abre o disjuntor';
  r := public.prospeccao_config_salvar(true, 2, true, null);
  assert (r->>'disparo_automatico')::boolean and (r->>'circuito_motivo') is null, 'religar limpa o motivo';
  delete from public.prospeccao_disparos;

  -- 7) estoque: com 40 celulares válidos esperando, a aprovação automática de eventos pula o dia
  update public.prospeccao_expositores set status = 'invalido';
  ev_est := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Estoque', 'cidade', 'Belo Horizonte', 'data_inicio', (current_date + 30)::text, 'fonte', 'teste'))->>'id')::uuid;
  select jsonb_agg(jsonb_build_object('nome_empresa', 'Estoque ' || i, 'telefone_principal', '319' || '8' || lpad(i::text, 7, '0'))) into v_itens from generate_series(1, 39) i;
  perform public.prospeccao_expositores_importar_lote(ev_est, v_itens);
  assert private.prospeccao_estoque_celular() = 39, 'estoque deveria ter 39: ' || private.prospeccao_estoque_celular();
  r := public.prospeccao_auto_aprovar();
  assert r->>'pulado' is null, 'com 39 não pula: ' || r::text;
  perform public.prospeccao_expositores_importar_lote(ev_est, jsonb_build_array(jsonb_build_object('nome_empresa', 'Estoque 40', 'telefone_principal', '(31) 98000-0040')));
  assert private.prospeccao_estoque_celular() = 40, 'estoque deveria ter 40';
  r := public.prospeccao_auto_aprovar();
  assert r->>'pulado' = 'estoque', 'com 40 pula a aprovação: ' || r::text;

end $$;
rollback;
