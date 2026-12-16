-- Lote C: fila "Ligar agora" (prioridade e higiene) e contexto do frete manual. Sempre com rollback; roda em produção sem deixar rastro.
-- Nenhum cenário usa o Gemini nem a Meta.
begin;
set local lock_timeout = '5s';
create temp table _r (caso text, ok boolean, detalhe text) on commit drop;
grant all on _r to authenticated;
grant all on _r to service_role;
create temp table _lista (order_id uuid, categoria text, prioridade int, ligacoes int) on commit drop;
grant all on _lista to authenticated;
create temp table _t (ids jsonb) on commit drop;
grant all on _t to authenticated;
grant all on _t to service_role;

do $$
declare
  v_staff uuid := '9669d774-cb9c-4547-b788-9ef2f94cd2fb';
  v_ct uuid; v_cv uuid; v_o uuid; v_ids jsonb := '{}'::jsonb; k text; n int := 0;
begin
  -- cria um cenário: chave, estágio final, horas na etapa, horas desde a última msg do cliente
  for k in select unnest(array['pag', 'arte', 'quente', 'pago', 'perdido', 'optout', 'manual', 'recente', 'snooze', 'descarta', 'luto']) loop
    n := n + 1;
    insert into public.contacts (wa_id, name) values ('55319000' || lpad((7000 + n)::text, 5, '0'), 'Teste Fila ' || k) returning id into v_ct;
    insert into public.conversations (contact_id, last_inbound_at) values (v_ct, now() - interval '5 hours') returning id into v_cv;
    insert into public.orders (contact_id, conversation_id, title, stage) values (v_ct, v_cv, 'Pedido fila ' || k, 'novo') returning id into v_o;
    insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price) values (v_o, 'SV1200', 'Cartão de visita teste ' || k, 500, 50, 331.06);
    if k in ('pag', 'pago', 'perdido', 'optout', 'manual', 'recente', 'snooze', 'descarta', 'luto') then
      update public.orders set stage = 'aguardando_pagamento' where id = v_o;
    elsif k = 'arte' then
      update public.orders set stage = 'arte_sem_pagamento' where id = v_o;
    else
      update public.orders set stage = 'cotando' where id = v_o;
      insert into public.orcamentos (contact_id, conversation_id, order_id, status, pdf_enviado_em, total, subtotal)
        values (v_ct, v_cv, v_o, 'enviado', now() - interval '6 hours', 331.06, 331.06);
    end if;
    update public.orders set stage_entered_at = now() - interval '4 hours' where id = v_o;
    if k = 'pago' then update public.orders set payment_status = 'aprovado' where id = v_o; end if;
    if k = 'perdido' then update public.contacts set status_lead = 'perdido' where id = v_ct; end if;
    if k = 'optout' then update public.contacts set marketing_consent = 'opted_out', marketing_consent_at = now(), marketing_consent_source = 'manual' where id = v_ct; end if;
    if k = 'manual' then
      insert into public.messages (conversation_id, direction, type, body, sent_by, created_at) values (v_cv, 'out', 'text', 'ligação combinada', v_staff, now() - interval '1 hour');
    end if;
    if k = 'recente' then update public.conversations set last_inbound_at = now() - interval '5 minutes' where id = v_cv; end if;
    if k = 'luto' then
      insert into public.messages (conversation_id, direction, type, body, created_at) values (v_cv, 'in', 'text', 'Estou no velório da minha mãe, falecimento ontem', now() - interval '5 hours');
    end if;
    v_ids := v_ids || jsonb_build_object(k, v_o);
  end loop;
  insert into _t values (v_ids);
end $$;

-- baseline estrutural
insert into _r values ('RLS ligado na tabela de ações', (select relrowsecurity from pg_class where oid = 'public.ligacao_fila_acoes'::regclass), null);
insert into _r values ('anon sem execute na fila', not has_function_privilege('anon', 'public.ligar_agora_listar()', 'execute'), null);
insert into _r values ('anon sem execute no registro', not has_function_privilege('anon', 'public.ligar_agora_registrar(uuid,text,text,integer,text)', 'execute'), null);
insert into _r values ('anon sem execute no contexto de frete', not has_function_privilege('anon', 'public.frete_manual_contexto(uuid)', 'execute'), null);
insert into _r values ('escrita direta bloqueada para authenticated', not has_table_privilege('authenticated', 'public.ligacao_fila_acoes', 'insert'), null);

select set_config('request.jwt.claims', '{"role":"authenticated","sub":"9669d774-cb9c-4547-b788-9ef2f94cd2fb"}', true);
set local role authenticated;

do $$
declare ids jsonb; k text; r jsonb; res jsonb; v_cat text; v_pri int;
begin
  select _t.ids into ids from _t;
  insert into _lista select l.order_id, l.categoria, l.prioridade, l.ligacoes from public.ligar_agora_listar() l;

  -- prioridade e categorias
  select categoria, prioridade into v_cat, v_pri from _lista where order_id = (ids ->> 'pag')::uuid;
  insert into _r values ('aguardando pagamento entra com prioridade 1', v_cat = 'aguardando_pagamento' and v_pri = 1, v_cat);
  select categoria, prioridade into v_cat, v_pri from _lista where order_id = (ids ->> 'arte')::uuid;
  insert into _r values ('parado na arte entra com prioridade 2', v_cat = 'parado_arte' and v_pri = 2, v_cat);
  select categoria, prioridade into v_cat, v_pri from _lista where order_id = (ids ->> 'quente')::uuid;
  insert into _r values ('orçamento quente entra com prioridade 3', v_cat = 'orcamento_quente' and v_pri = 3, v_cat);

  -- higiene
  for k in select unnest(array['pago', 'perdido', 'optout', 'manual', 'recente', 'luto']) loop
    insert into _r values ('higiene: ' || k || ' fica fora da fila', not exists (select 1 from _lista where order_id = (ids ->> k)::uuid), null);
  end loop;
  insert into _r values ('ordem: aguardando pagamento antes de arte e orçamento', (
    select (select min(ord) from (select row_number() over (order by prioridade) ord, order_id from _lista) x where order_id = (ids ->> 'pag')::uuid)
         < (select min(ord) from (select row_number() over (order by prioridade) ord, order_id from _lista) x where order_id = (ids ->> 'quente')::uuid)), null);

  -- ações: snooze esconde, descartar esconde, ação inválida é recusada
  r := public.ligar_agora_registrar((ids ->> 'snooze')::uuid, 'aguardando_pagamento', 'ligou_retornar', 6, 'sem resposta');
  insert into _r values ('ligou e retornar depois devolve adiar_ate', (r ->> 'ok')::boolean and (r ->> 'adiar_ate') is not null, r::text);
  r := public.ligar_agora_registrar((ids ->> 'descarta')::uuid, 'aguardando_pagamento', 'descartado', 24, null);
  insert into _r values ('descartar não tem prazo de volta', (r ->> 'ok')::boolean and (r ->> 'adiar_ate') is null, r::text);
  r := public.ligar_agora_registrar((ids ->> 'pag')::uuid, 'aguardando_pagamento', 'apagar', 24, null);
  insert into _r values ('ação inválida recusada', not (r ->> 'ok')::boolean, r::text);
  r := public.ligar_agora_registrar((ids ->> 'arte')::uuid, 'parado_arte', 'reativado', 24, null);
  insert into _r values ('reativado adia 48 h', (r ->> 'ok')::boolean and (r ->> 'adiar_ate')::timestamptz > now() + interval '47 hours', r::text);

  truncate _lista;
  insert into _lista select l.order_id, l.categoria, l.prioridade, l.ligacoes from public.ligar_agora_listar() l;
  insert into _r values ('snooze: some da fila', not exists (select 1 from _lista where order_id = (ids ->> 'snooze')::uuid), null);
  insert into _r values ('descartado: some da fila', not exists (select 1 from _lista where order_id = (ids ->> 'descarta')::uuid), null);
  insert into _r values ('reativado: some da fila', not exists (select 1 from _lista where order_id = (ids ->> 'arte')::uuid), null);
  insert into _r values ('quem não foi tratado continua na fila', exists (select 1 from _lista where order_id = (ids ->> 'pag')::uuid), null);

end $$;

reset role;
update public.ligacao_fila_acoes set adiar_ate = now() - interval '1 minute' where order_id = (select (ids ->> 'snooze')::uuid from _t);
select set_config('request.jwt.claims', '{"role":"authenticated","sub":"9669d774-cb9c-4547-b788-9ef2f94cd2fb"}', true);
set local role authenticated;

do $$
declare ids jsonb; res jsonb;
begin
  select _t.ids into ids from _t;
  -- snooze vencido volta contando a ligação
  truncate _lista;
  insert into _lista select l.order_id, l.categoria, l.prioridade, l.ligacoes from public.ligar_agora_listar() l;
  insert into _r values ('snooze vencido volta com ligações = 1', (select ligacoes = 1 from _lista where order_id = (ids ->> 'snooze')::uuid), null);

  -- frete manual: contexto sem pedido não quebra e não traz custo
  res := public.frete_manual_contexto((select conversation_id from public.orders where id = (ids ->> 'pag')::uuid));
  insert into _r values ('frete: contexto sem orçamento tem pacotes_ok falso', not (res ->> 'pacotes_ok')::boolean and res ? 'contato', res::text);
  res := public.frete_manual_contexto((select conversation_id from public.orders where id = (ids ->> 'quente')::uuid));
  insert into _r values ('frete: contexto com orçamento traz valor', (res #>> '{pedido,valor}')::numeric = 331.06, res::text);
  insert into _r values ('frete: contexto não expõe custo nem piso', res::text !~* 'custo|piso|fornecedor|margem', null);
end $$;

reset role;
select case when count(*) filter (where not ok) = 0 then 'OK: ' || count(*) || ' testes passaram' else 'FALHOU: ' || string_agg(caso || coalesce(' [' || detalhe || ']', ''), ' | ') filter (where not ok) end as resultado from _r;
rollback;
