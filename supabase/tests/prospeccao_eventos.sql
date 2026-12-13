-- Prospecção de eventos (13/12/2026): dedup, região, decisão humana preservada, cruzamento com contatos, 3 tentativas,
-- "Pediu WhatsApp" (contato + conversa, sem mensagem) e bloqueio de anon. Roda em produção com rollback; nada usa Gemini nem Meta.
-- Resultado: uma linha por checagem (ok = true). Qualquer ok = false é falha.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;
create or replace function pg_temp.como(p_role text, p_sub uuid) returns void language sql as $$
  select set_config('request.jwt.claims', json_build_object('role', p_role, 'sub', p_sub)::text, true)
$$;

do $$
declare
  v_staff uuid := (select id from public.profiles order by created_at limit 1);
  r jsonb; r2 jsonb; v_ev uuid; v_ev2 uuid; v_exp uuid; v_exp2 uuid; v_exp3 uuid; v_ct uuid; v_ct_id uuid;
  v_dia date; v_prox timestamptz; v_ok boolean; v_msgs int; v_lista jsonb;
begin
  perform pg_temp.como('authenticated', v_staff);

  -- normalização
  perform pg_temp.chk(private.prospeccao_norm_telefone('(31) 99999-1234') = '5531999991234', 'telefone: celular ganha 55');
  perform pg_temp.chk(private.prospeccao_norm_telefone('+55 31 3333-4444') = '553133334444', 'telefone: fixo com DDI');
  perform pg_temp.chk(private.prospeccao_norm_telefone('1234') is null, 'telefone: inválido vira null');
  perform pg_temp.chk(private.prospeccao_regiao('Contagem') = 'bh_rmbh' and private.prospeccao_regiao('Ibirité') = 'bh_rmbh', 'região: RMBH com acento');
  perform pg_temp.chk(private.prospeccao_regiao('Uberlândia') = 'interior' and private.prospeccao_regiao('Montes Claros') = 'interior', 'região: interior');

  -- evento_salvar: dedup, classificação e preservação de decisão humana
  r := public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Teste Prosp', 'cidade', 'Belo Horizonte', 'data_inicio', (current_date + 40)::text, 'fonte', 'teste'));
  v_ev := (r ->> 'id')::uuid;
  perform pg_temp.chk((r ->> 'novo')::boolean and r ->> 'regiao_mg' = 'bh_rmbh' and r ->> 'status' = 'novo', 'evento: novo em BH classificado bh_rmbh');
  r2 := public.prospeccao_evento_salvar(jsonb_build_object('nome', 'FEIRA teste prosp', 'cidade', 'belo horizonte', 'data_inicio', (current_date + 40)::text, 'url_oficial', 'https://exemplo.test'));
  perform pg_temp.chk(not (r2 ->> 'novo')::boolean and (r2 ->> 'id')::uuid = v_ev, 'evento: segunda gravação deduplica (caixa e acento)');
  perform pg_temp.chk((select url_oficial from public.prospeccao_eventos where id = v_ev) = 'https://exemplo.test', 'evento: dedup completa campos vazios');
  r := public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Expo Interior Prosp', 'cidade', 'Uberlândia', 'data_inicio', (current_date + 50)::text));
  v_ev2 := (r ->> 'id')::uuid;
  perform pg_temp.chk(r ->> 'regiao_mg' = 'interior', 'evento: Uberlândia é interior');
  perform pg_temp.chk(not (public.prospeccao_evento_salvar('{"nome":"x"}'::jsonb) ->> 'ok')::boolean, 'evento: sem cidade e data é recusado');

  perform public.prospeccao_evento_decidir(v_ev, 'aprovar');
  perform public.prospeccao_evento_decidir(v_ev2, 'ignorar');
  r := public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Feira Teste Prosp', 'cidade', 'Belo Horizonte', 'data_inicio', (current_date + 40)::text));
  perform pg_temp.chk(r ->> 'status' = 'aprovado', 'radar de novo não sobrescreve evento aprovado');
  r := public.prospeccao_evento_salvar(jsonb_build_object('nome', 'Expo Interior Prosp', 'cidade', 'Uberlândia', 'data_inicio', (current_date + 50)::text));
  perform pg_temp.chk(r ->> 'status' = 'ignorado', 'radar de novo não reabre evento ignorado');
  perform pg_temp.chk((select aprovado_em is not null and ultimo_erro is null from public.prospeccao_eventos where id = v_ev), 'aprovar grava aprovado_em e limpa erro');

  -- marcar extraindo / voltar com erro
  perform public.prospeccao_evento_marcar(v_ev, 'extraindo');
  perform pg_temp.chk((select status from public.prospeccao_eventos where id = v_ev) = 'extraindo', 'marcar: extraindo');
  perform public.prospeccao_evento_marcar(v_ev, 'aprovado', 'Falha de teste');
  perform pg_temp.chk((select status = 'aprovado' and ultimo_erro = 'Falha de teste' from public.prospeccao_eventos where id = v_ev), 'marcar: volta para aprovado com erro');

  -- cliente já existente para o cruzamento
  insert into public.contacts (wa_id, name, tags, is_teste) values ('5531988887777', 'Cliente Prosp Teste', array['teste'], true) returning id into v_ct;

  -- importar lote
  r := public.prospeccao_expositores_importar_lote(v_ev, jsonb_build_array(
    jsonb_build_object('nome_empresa', 'Empresa Cliente Prosp', 'telefone_principal', '(31) 98888-7777', 'site', 'https://a.test'),
    jsonb_build_object('nome_empresa', 'Empresa Nova Prosp', 'telefone_principal', '31 3222-1111', 'instagram', '@nova'),
    jsonb_build_object('nome_empresa', 'Empresa Sem Telefone Prosp', 'site', 'https://c.test'),
    jsonb_build_object('nome_empresa', '   ')));
  perform pg_temp.chk((r ->> 'recebidos')::int = 3 and (r ->> 'novos')::int = 3, 'lote: 3 válidos, vazio ignorado');
  perform pg_temp.chk((select ja_cliente and contact_id = v_ct from public.prospeccao_expositores where nome_empresa = 'Empresa Cliente Prosp' and evento_id = v_ev), 'lote: cruza com contacts e marca ja_cliente');
  perform pg_temp.chk((select not ja_cliente and telefone_normalizado = '553132221111' from public.prospeccao_expositores where nome_empresa = 'Empresa Nova Prosp' and evento_id = v_ev), 'lote: não cliente e telefone normalizado');
  perform pg_temp.chk((select telefone_normalizado is null and telefone_principal is null from public.prospeccao_expositores where nome_empresa = 'Empresa Sem Telefone Prosp' and evento_id = v_ev), 'lote: sem telefone fica null (nunca inventado)');
  perform pg_temp.chk((select gancho_abertura like '%Feira Teste Prosp%' and gancho_abertura like '%Praça Sete%' and gancho_abertura not like '%—%' and gancho_abertura not like '%–%' from public.prospeccao_expositores where nome_empresa = 'Empresa Nova Prosp'), 'lote: gancho cita evento, entrega local e não tem travessão');
  perform pg_temp.chk((select status = 'pronto' and extraido_em is not null from public.prospeccao_eventos where id = v_ev), 'lote: evento vira pronto');
  r := public.prospeccao_expositores_importar_lote(v_ev, jsonb_build_array(jsonb_build_object('nome_empresa', 'EMPRESA NOVA PROSP', 'site', 'https://nova.test')));
  perform pg_temp.chk((r ->> 'novos')::int = 0 and (select count(*) from public.prospeccao_expositores where evento_id = v_ev) = 3, 'lote: reimportar deduplica');

  -- fila: já cliente primeiro; evento ignorado fora
  v_lista := public.prospeccao_fila_listar('pendentes_hoje', v_ev, null, 50);
  perform pg_temp.chk(jsonb_array_length(v_lista) = 3 and (v_lista -> 0 ->> 'ja_cliente')::boolean, 'fila: já cliente vem primeiro');
  perform pg_temp.chk(jsonb_array_length(public.prospeccao_fila_listar('ja_clientes', v_ev, null, 50)) = 1, 'fila: filtro ja_clientes');
  perform pg_temp.chk(jsonb_array_length(public.prospeccao_fila_listar('interior', v_ev, null, 50)) = 0, 'fila: filtro interior exclui evento de BH');
  perform pg_temp.chk(jsonb_array_length(public.prospeccao_fila_listar('bh_rmbh', v_ev, 'nova', 50)) = 1, 'fila: busca por nome');

  -- ciclo de 3 tentativas "não atendeu"
  select id into v_exp from public.prospeccao_expositores where nome_empresa = 'Empresa Nova Prosp' and evento_id = v_ev;
  r := public.prospeccao_registrar_ligacao(v_exp, 'nao_atendeu', 'caixa postal');
  v_prox := (r ->> 'proxima_tentativa_em')::timestamptz;
  v_dia := (v_prox at time zone 'America/Sao_Paulo')::date;
  perform pg_temp.chk(r ->> 'status' = 'retentar' and (r ->> 'tentativas')::int = 1, '1ª tentativa: retentar');
  perform pg_temp.chk(extract(isodow from v_dia) < 6 and v_dia >= (now() at time zone 'America/Sao_Paulo')::date + 2, '1ª tentativa: reagenda em dia útil, 2 dias úteis à frente');
  perform pg_temp.chk(jsonb_array_length(public.prospeccao_fila_listar('retentativas', v_ev, null, 50)) = 0, 'fila: retentativa futura não aparece antes da data');
  update public.prospeccao_expositores set proxima_tentativa_em = now() - interval '1 minute' where id = v_exp;
  perform pg_temp.chk(jsonb_array_length(public.prospeccao_fila_listar('retentativas', v_ev, null, 50)) = 1, 'fila: retentativa vencida aparece');
  r := public.prospeccao_registrar_ligacao(v_exp, 'nao_atendeu');
  perform pg_temp.chk(r ->> 'status' = 'retentar' and (r ->> 'tentativas')::int = 2, '2ª tentativa: retentar');
  r := public.prospeccao_registrar_ligacao(v_exp, 'nao_atendeu');
  perform pg_temp.chk(r ->> 'status' = 'sem_interesse' and (r ->> 'tentativas')::int = 3 and r ->> 'proxima_tentativa_em' is null, '3ª tentativa: encerra em sem_interesse');
  perform pg_temp.chk((select count(*) from public.prospeccao_ligacoes where expositor_id = v_exp) = 3, 'ligações: 3 registros gravados');

  -- reagendado, número inválido, já fechou
  select id into v_exp2 from public.prospeccao_expositores where nome_empresa = 'Empresa Sem Telefone Prosp' and evento_id = v_ev;
  r := public.prospeccao_registrar_ligacao(v_exp2, 'reagendado', null, now() + interval '5 days');
  perform pg_temp.chk(r ->> 'status' = 'retentar' and (r ->> 'proxima_tentativa_em')::timestamptz > now() + interval '4 days', 'reagendado: usa a data informada');
  r := public.prospeccao_registrar_ligacao(v_exp2, 'numero_invalido');
  perform pg_temp.chk(r ->> 'status' = 'invalido', 'número inválido');
  perform pg_temp.chk((select count(*) from public.prospeccao_registrar_ligacao(v_exp2, 'ja_fechou') j where j ->> 'status' = 'sem_interesse') = 1, 'já fechou vira sem_interesse');
  begin
    select id into v_exp3 from public.prospeccao_expositores where nome_empresa = 'Empresa Sem Telefone Prosp' and evento_id = v_ev;
    perform public.prospeccao_registrar_ligacao(v_exp3, 'pediu_whatsapp');
    v_ok := false;
  exception when others then v_ok := true; end;
  perform pg_temp.chk(v_ok, 'pediu WhatsApp sem telefone é recusado');

  -- Pediu WhatsApp: reaproveita o contato já cliente e cria a conversa em modo humano, sem enviar nada
  select id into v_exp3 from public.prospeccao_expositores where nome_empresa = 'Empresa Cliente Prosp' and evento_id = v_ev;
  r := public.prospeccao_registrar_ligacao(v_exp3, 'pediu_whatsapp', 'quer catálogo');
  perform pg_temp.chk(r ->> 'status' = 'whatsapp_aberto' and (r ->> 'contact_id')::uuid = v_ct and r ->> 'conversation_id' is not null, 'pediu WhatsApp: reutiliza contato e devolve conversation_id');
  perform pg_temp.chk((select 'prospeccao' = any (tags) and notes like '%Feira Teste Prosp%' and origem_detalhe like 'prospeccao_eventos:%' from public.contacts where id = v_ct), 'pediu WhatsApp: contato marcado com origem de prospecção');
  perform pg_temp.chk((select marketing_consent = 'opted_in' from public.contacts where id = v_ct), 'pediu WhatsApp: opt-in registrado');
  perform pg_temp.chk((select not ai_handled from public.conversations where id = (r ->> 'conversation_id')::uuid), 'pediu WhatsApp: conversa em atendimento humano');
  select count(*) into v_msgs from public.messages where conversation_id = (r ->> 'conversation_id')::uuid;
  perform pg_temp.chk(v_msgs = 0, 'pediu WhatsApp: NENHUMA mensagem criada ou enviada');

  -- Pediu WhatsApp com contato novo
  r2 := public.prospeccao_expositores_importar_lote(v_ev, jsonb_build_array(jsonb_build_object('nome_empresa', 'Empresa Quente Prosp', 'telefone_principal', '(31) 97777-0001')));
  select id into v_exp3 from public.prospeccao_expositores where nome_empresa = 'Empresa Quente Prosp' and evento_id = v_ev;
  r := public.prospeccao_registrar_ligacao(v_exp3, 'pediu_whatsapp');
  perform pg_temp.chk((select wa_id = '5531977770001' and company = 'Empresa Quente Prosp' and 'prospeccao' = any (tags) from public.contacts where id = (r ->> 'contact_id')::uuid), 'pediu WhatsApp: cria contato novo com origem de prospecção');
  perform pg_temp.chk((select count(*) from public.messages where conversation_id = (r ->> 'conversation_id')::uuid) = 0, 'contato novo: sem mensagem');

  -- Quem pediu para parar não é reativado
  insert into public.contacts (wa_id, name, tags, is_teste, marketing_consent, marketing_consent_at, marketing_consent_source)
  values ('5531966660002', 'Optout Prosp', array['teste'], true, 'opted_out', now(), 'whatsapp');
  r2 := public.prospeccao_expositores_importar_lote(v_ev, jsonb_build_array(jsonb_build_object('nome_empresa', 'Empresa Optout Prosp', 'telefone_principal', '31 96666-0002')));
  select id into v_exp3 from public.prospeccao_expositores where nome_empresa = 'Empresa Optout Prosp' and evento_id = v_ev;
  r := public.prospeccao_registrar_ligacao(v_exp3, 'pediu_whatsapp');
  perform pg_temp.chk(r ->> 'aviso' is not null and (select marketing_consent = 'opted_out' from public.contacts where wa_id = '5531966660002'), 'opt-out permanece e vem aviso');

  -- resumo, listagem de eventos
  r := public.prospeccao_resumo_funil();
  perform pg_temp.chk((r ->> 'whatsapp_abertos')::int >= 3 and (r ->> 'ligacoes_semana')::int >= 6 and r ? 'pedidos_pagos_prospeccao' and r ? 'taxa_conversao_whatsapp', 'resumo do funil traz os 6 indicadores');
  perform pg_temp.chk(exists (select 1 from jsonb_array_elements(public.prospeccao_eventos_listar()) e where e ->> 'id' = v_ev::text and (e ->> 'qtd_expositores')::int = 5), 'eventos_listar traz contagem de expositores');

  -- bloqueios: anon e usuário sem perfil
  perform pg_temp.como('anon', null);
  begin perform public.prospeccao_fila_listar(); v_ok := false; exception when others then v_ok := sqlstate = '42501'; end;
  perform pg_temp.chk(v_ok, 'anon: fila_listar recusado');
  begin perform public.prospeccao_registrar_ligacao(v_exp3, 'sem_interesse'); v_ok := false; exception when others then v_ok := sqlstate = '42501'; end;
  perform pg_temp.chk(v_ok, 'anon: registrar_ligacao recusado');
  perform pg_temp.como('authenticated', gen_random_uuid());
  begin perform public.prospeccao_evento_salvar('{"nome":"x","cidade":"y","data_inicio":"2030-01-01"}'::jsonb); v_ok := false; exception when others then v_ok := sqlstate = '42501'; end;
  perform pg_temp.chk(v_ok, 'logado sem perfil: evento_salvar recusado');
  perform pg_temp.como('service_role', null);
  perform pg_temp.chk((public.prospeccao_evento_salvar('{"nome":"Via n8n Prosp","cidade":"Sete Lagoas","data_inicio":"2030-01-01"}'::jsonb) ->> 'ok')::boolean, 'service_role (n8n) pode salvar evento');

  -- privilégios no catálogo
  perform pg_temp.chk(not has_function_privilege('anon', 'public.prospeccao_fila_listar(text,uuid,text,integer)', 'execute'), 'anon sem execute em fila_listar');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.prospeccao_registrar_ligacao(uuid,text,text,timestamptz)', 'execute'), 'anon sem execute em registrar_ligacao');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.prospeccao_expositores_importar_lote(uuid,jsonb)', 'execute'), 'anon sem execute em importar_lote');
  perform pg_temp.chk(not has_table_privilege('anon', 'public.prospeccao_expositores', 'select'), 'anon sem select em expositores');
  perform pg_temp.chk(not has_table_privilege('authenticated', 'public.prospeccao_eventos', 'insert') and not has_table_privilege('authenticated', 'public.prospeccao_ligacoes', 'update'), 'authenticated só lê as tabelas');
  perform pg_temp.chk((select bool_and(relrowsecurity) from pg_class where oid in ('public.prospeccao_eventos'::regclass, 'public.prospeccao_expositores'::regclass, 'public.prospeccao_ligacoes'::regclass)), 'RLS ligada nas 3 tabelas');
end $$;

select n, ok, nome from _t order by n;
rollback;
