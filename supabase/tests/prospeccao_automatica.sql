-- Teste da aprovação automática da prospecção (com rollback; seguro em produção). Falha = exceção.
begin;
do $$
declare
  ev_feira uuid; ev_show uuid; ev_longe uuid; r jsonb; v_n int; v_st text; v_tent int;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  -- isola o teste dos eventos reais (tudo volta no rollback)
  update public.prospeccao_eventos set status = 'ignorado' where status in ('novo', 'aprovado', 'extraindo');
  update public.prospeccao_eventos set extracao_ultima_em = null;

  ev_feira := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Teste Auto 2027', 'cidade', 'Belo Horizonte', 'data_inicio', (current_date + 60)::text, 'fonte', 'teste'))->>'id')::uuid;
  ev_show := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Churrasco Teste Auto', 'cidade', 'Belo Horizonte', 'data_inicio', (current_date + 20)::text, 'fonte', 'teste'))->>'id')::uuid;
  ev_longe := (public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Muito Longe', 'cidade', 'Montes Claros', 'data_inicio', (current_date + 400)::text, 'fonte', 'teste'))->>'id')::uuid;

  -- teto de 1 por dia: escolhe a feira (nome de evento com expositores vem antes), nunca o evento fora da janela
  perform public.prospeccao_config_salvar(true, 1);
  r := public.prospeccao_auto_aprovar();
  assert jsonb_array_length(r->'eventos') = 1, 'deveria aprovar 1 evento: ' || r::text;
  assert (r->'eventos'->0->>'id')::uuid = ev_feira, 'deveria priorizar a feira';
  select status, extracao_tentativas into v_st, v_tent from public.prospeccao_eventos where id = ev_feira;
  assert v_st = 'extraindo' and v_tent = 1, 'feira deveria estar extraindo com 1 tentativa';
  assert (select status from public.prospeccao_eventos where id = ev_longe) = 'novo', 'evento fora da janela não pode ser aprovado';

  -- teto atingido: não aprova mais nada no dia
  r := public.prospeccao_auto_aprovar();
  assert jsonb_array_length(r->'eventos') = 0 and (r->>'limite_atingido')::boolean, 'teto diário deveria bloquear: ' || r::text;

  -- interruptor desligado: nada acontece
  perform public.prospeccao_config_salvar(false, 5);
  r := public.prospeccao_auto_aprovar();
  assert jsonb_array_length(r->'eventos') = 0, 'com a automação desligada nada é aprovado';
  perform public.prospeccao_config_salvar(true, 5);

  -- falha: volta para aprovado e só tenta de novo depois do intervalo
  perform public.prospeccao_evento_marcar(ev_feira, 'aprovado', 'Lista ainda não divulgada');
  update public.prospeccao_eventos set extracao_ultima_em = null where id = ev_feira;
  r := public.prospeccao_auto_aprovar();
  assert exists (select 1 from jsonb_array_elements(r->'eventos') x where (x->>'id')::uuid = ev_feira), 'deveria tentar de novo a feira (sem última tentativa)';
  update public.prospeccao_eventos set status = 'aprovado', extracao_tentativas = 3, extracao_ultima_em = now() - interval '10 days' where id = ev_feira;
  r := public.prospeccao_auto_aprovar();
  assert not exists (select 1 from jsonb_array_elements(r->'eventos') x where (x->>'id')::uuid = ev_feira), 'depois de 3 tentativas não tenta mais';

  -- vigia: evento preso em extraindo volta para aprovado
  update public.prospeccao_eventos set status = 'extraindo', extracao_ultima_em = now() - interval '40 minutes' where id = ev_show;
  perform public.prospeccao_auto_aprovar();
  assert (select status from public.prospeccao_eventos where id = ev_show) = 'aprovado', 'o vigia deveria devolver o evento preso';

  -- limites da configuração
  r := public.prospeccao_config_salvar(true, 999);
  assert (r->>'max_extracoes_dia')::int = 20, 'o limite máximo é 20';

  -- sem acesso para anon
  perform set_config('request.jwt.claims', '{"role":"anon"}', true);
  set local role anon;
  begin
    perform public.prospeccao_auto_aprovar();
    raise exception 'anon não pode executar';
  exception when insufficient_privilege then null;
  end;
  reset role;
end $$;
rollback;
