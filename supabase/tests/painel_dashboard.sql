-- Painel (/painel): RPCs painel_resumo, painel_serie_diaria e painel_origem.
-- Janela de teste em janeiro de 2026 (antes de qualquer pedido real: o CRM só começou em 28/10/2026),
-- para as contagens serem exatas mesmo correndo contra o banco de produção. Tudo desfeito no rollback.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;
create or replace function pg_temp.erro_ok(p_sql text) returns boolean language plpgsql as $$
begin execute p_sql; return false; exception when others then return true; end $$;

do $$
declare
  v_staff uuid := gen_random_uuid();
  v_outro uuid := gen_random_uuid();
  v_c1 uuid; v_c2 uuid; v_c_teste uuid;
  v_a uuid; v_b uuid; v_c uuid; v_d uuid; v_e uuid; v_f_teste uuid; v_g_excluido uuid; v_h_arquivado uuid;
  -- Janeiro de 2026 em horário de Brasília (America/Sao_Paulo = UTC-3 fixo): meia-noite local = 03:00 UTC.
  v_de timestamptz := '2026-01-01T03:00:00+00';
  v_ate timestamptz := '2026-02-01T03:00:00+00';
  r jsonb; v_serie record; v_n int;
begin
  perform set_config('request.jwt.claim.role', 'service_role', true);
  insert into auth.users (id, email) values (v_staff, 'teste.painel.staff@example.com');
  insert into public.profiles (id, name, role) values (v_staff, 'Atendente teste', 'agent');

  insert into public.contacts (wa_id, name, created_at) values ('5531900001001', 'Lead orgânico', v_de + interval '5 days') returning id into v_c1;
  insert into public.contacts (wa_id, name, first_referral, created_at) values ('5531900001002', 'Lead anúncio', '{"source_id": "ad-1", "headline": "Campanha Teste"}'::jsonb, v_de + interval '6 days') returning id into v_c2;
  insert into public.contacts (wa_id, name, is_teste, created_at) values ('5531900001003', 'Contato de teste', true, v_de + interval '5 days') returning id into v_c_teste;

  -- A: exatamente no início do período (incluso: >= from)
  insert into public.orders (contact_id, title, created_at) values (v_c1, 'A no início', v_de) returning id into v_a;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_a, 'Item A', 1, 40, 100, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_de where id = v_a;

  -- B: 1 segundo antes do início (fica no período ANTERIOR, não no atual)
  insert into public.orders (contact_id, title, created_at) values (v_c1, 'B antes do início', v_de - interval '1 second') returning id into v_b;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_b, 'Item B', 1, 40, 100, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_de - interval '1 second' where id = v_b;

  -- C: no meio do período, de anúncio (origin_ad_id preenchido)
  insert into public.orders (contact_id, title, origin_ad_id, origin_label, created_at) values (v_c2, 'C meio do período', 'ad-1', 'Campanha Teste', v_de + interval '14 days 23 hours 59 minutes') returning id into v_c;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_c, 'Item C', 1, 50, 150, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_de + interval '14 days 23 hours 59 minutes' where id = v_c;

  -- D: 1 segundo antes do fim (incluso: < to)
  insert into public.orders (contact_id, title, created_at) values (v_c1, 'D antes do fim', v_ate - interval '1 second') returning id into v_d;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_d, 'Item D', 1, 40, 100, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_ate - interval '1 second' where id = v_d;

  -- E: exatamente no fim do período (excluído: fim é exclusivo)
  insert into public.orders (contact_id, title, created_at) values (v_c1, 'E no fim', v_ate) returning id into v_e;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_e, 'Item E', 1, 40, 100, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_ate where id = v_e;

  -- Pedido de teste, excluído e arquivado: dentro do período, mas nunca devem contar
  insert into public.orders (contact_id, title, teste, created_at) values (v_c1, 'F teste', true, v_de + interval '2 days') returning id into v_f_teste;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_f_teste, 'Item F', 1, 10, 200, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_de + interval '2 days' where id = v_f_teste;

  insert into public.orders (contact_id, title, created_at) values (v_c1, 'G excluído', v_de + interval '3 days') returning id into v_g_excluido;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_g_excluido, 'Item G', 1, 10, 200, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_de + interval '3 days', excluido_em = now() where id = v_g_excluido;

  insert into public.orders (contact_id, title, created_at) values (v_c1, 'H arquivado', v_de + interval '4 days') returning id into v_h_arquivado;
  insert into public.order_items (order_id, description, qty, unit_cost, unit_price, fora_catalogo) values (v_h_arquivado, 'Item H', 1, 10, 200, true);
  update public.orders set payment_status = 'aprovado', paid_at = v_de + interval '4 days', arquivado_em = now() where id = v_h_arquivado;

  -- Vira "o dono" para chamar as funções (is_staff)
  perform set_config('request.jwt.claim.role', 'authenticated', true);
  perform set_config('request.jwt.claim.sub', v_staff::text, true);

  -- painel_resumo: atual conta A, C, D (3 pagos) e não conta B (fica no anterior), E (fim exclusivo), teste/excluído/arquivado
  r := public.painel_resumo(v_de, v_ate);
  perform pg_temp.chk((r -> 'atual' ->> 'pedidos_pagos')::int = 3, 'atual tem 3 pedidos pagos (A, C, D)');
  perform pg_temp.chk((r -> 'atual' ->> 'faturamento')::numeric = 350, 'faturamento do período = 100 + 150 + 100');
  perform pg_temp.chk((r -> 'atual' ->> 'leads')::int = 2, 'leads do período: 2 contatos (o de teste não conta)');
  perform pg_temp.chk((r -> 'atual' -> 'anuncio' ->> 'pedidos_pagos')::int = 1, 'C é de anúncio');
  perform pg_temp.chk((r -> 'atual' -> 'anuncio' ->> 'leads')::int = 1, 'lead de anúncio: 1');
  perform pg_temp.chk((r -> 'atual' -> 'organico' ->> 'pedidos_pagos')::int = 2, 'A e D são orgânicos');
  perform pg_temp.chk((r -> 'anterior' ->> 'pedidos_pagos')::int = 1, 'anterior (mesmo tamanho, imediatamente antes) conta só B');
  perform pg_temp.chk((r -> 'anterior' ->> 'ate') = (r -> 'atual' ->> 'de'), 'anterior termina exatamente onde o atual começa');

  -- painel_serie_diaria: C foi pago em 15/01 23:59 de Brasília (14 dias + 23h59 depois da meia-noite de 01/01) -> cai no dia 15, não no 16
  select dia, faturamento into v_serie from public.painel_serie_diaria(v_de, v_ate) where dia = date '2026-01-15';
  perform pg_temp.chk(v_serie.faturamento = 150, 'série diária: 15/01 (horário de Brasília) recebe o pedido C, não o 16/01');
  select count(*) into v_n from public.painel_serie_diaria(v_de, v_ate) where dia = date '2026-01-16';
  perform pg_temp.chk(v_n = 1, 'o dia 16/01 existe na série (dias sem venda aparecem com zero)');
  select faturamento into v_serie from public.painel_serie_diaria(v_de, v_ate) where dia = date '2026-01-16';
  perform pg_temp.chk(v_serie.faturamento = 0, 'e tem faturamento zero (o pedido C ficou no dia 15)');
  select count(*) into v_n from public.painel_serie_diaria(v_de, v_ate);
  perform pg_temp.chk(v_n = 31, 'série cobre os 31 dias de janeiro');

  -- painel_origem: "Campanha Teste" (C) e null = Orgânico (A + D = 200)
  select count(*) into v_n from public.painel_origem(v_de, v_ate) where origin_label = 'Campanha Teste';
  perform pg_temp.chk(v_n = 1, 'painel_origem traz a campanha do pedido C');
  select faturamento into v_serie from public.painel_origem(v_de, v_ate) where origin_label is null;
  perform pg_temp.chk(v_serie.faturamento = 200, 'painel_origem: orgânico (origin_label nulo) soma A + D');

  -- Quem não é staff não vê nada (sem permissão)
  perform set_config('request.jwt.claim.sub', v_outro::text, true);
  perform pg_temp.chk(pg_temp.erro_ok(format('select public.painel_resumo(%L::timestamptz, %L::timestamptz)', v_de, v_ate)), 'painel_resumo exige private.is_staff()');
  perform pg_temp.chk(pg_temp.erro_ok(format('select * from public.painel_serie_diaria(%L::timestamptz, %L::timestamptz)', v_de, v_ate)), 'painel_serie_diaria exige private.is_staff()');
  perform pg_temp.chk(pg_temp.erro_ok(format('select * from public.painel_origem(%L::timestamptz, %L::timestamptz)', v_de, v_ate)), 'painel_origem exige private.is_staff()');

  -- Período inválido (fim antes ou igual ao início) é recusado, não devolve número inventado
  perform set_config('request.jwt.claim.sub', v_staff::text, true);
  perform pg_temp.chk(pg_temp.erro_ok(format('select public.painel_resumo(%L::timestamptz, %L::timestamptz)', v_ate, v_de)), 'painel_resumo recusa período invertido');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ', ') filter (where not ok)
  end as resultado
from _t;
rollback;
