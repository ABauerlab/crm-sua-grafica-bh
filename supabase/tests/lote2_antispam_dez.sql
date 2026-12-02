-- Lote 2 do plano de dezembro: 3 casos de colisão de mensagem proativa (sempre com rollback).
-- Roda em produção sem deixar rastro: tudo dentro de begin/rollback, contato e conversa criados aqui.
-- Caso A (Ficou Nao/Gabe/Rodrigo): follow-up da Laura saiu hoje -> reativação manual em modo conversa é recusada (trava_diaria).
-- Caso B: reativação manual primeiro -> follow-up pendente do dia é cancelado e followup_reservar recusa depois.
-- Caso C: duas reativações manuais no mesmo dia -> a 2ª é recusada (ja_reativado_hoje).
-- Extra: número do orçamento (não do pedido) nos textos; anon sem execute nas funções internas; loja segue com anon.
begin;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
set local role service_role;
create temp table _r (caso text, ok boolean) on commit drop;

create temp table _t on commit drop as
with c1 as (insert into public.contacts (wa_id, name) values ('5531900000201', 'Teste Lote2 A') returning id),
     c2 as (insert into public.contacts (wa_id, name) values ('5531900000202', 'Teste Lote2 B') returning id),
     v1 as (insert into public.conversations (contact_id, last_inbound_at) select id, now() - interval '1 hour' from c1 returning id, contact_id),
     v2 as (insert into public.conversations (contact_id, last_inbound_at) select id, now() - interval '1 hour' from c2 returning id, contact_id)
select v1.id conv_a, v1.contact_id ct_a, v2.id conv_b, v2.contact_id ct_b from v1, v2;

-- Caso A: follow-up enviado hoje
insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para, status, enviado_em)
select ct_a, conv_a, 'PAG_24H', 'lote2-teste-a', now() - interval '3 hours', 'enviado', now() - interval '3 hours' from _t;
insert into _r select 'A trava_diaria' caso, (public.reativacao_reservar(null, conv_a, null, 'livre') ->> 'motivo') = 'trava_diaria' ok from _t;

-- Caso B: reativação manual cancela o follow-up pendente de hoje
insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para, status)
select ct_b, conv_b, 'PAG_24H', 'lote2-teste-b', now() + interval '1 minute', 'pendente' from _t;
insert into _r select 'B reserva ok' caso, (public.reativacao_reservar(null, conv_b, null, 'livre') ->> 'followups_cancelados')::int = 1 ok from _t;
insert into _r select 'B follow-up cancelado' caso, (select status = 'cancelado' and motivo = 'reativacao_manual_no_dia' from public.followup_fila where chave = 'lote2-teste-b') ok;

-- Caso C: segunda reativação manual do dia
insert into _r select 'C ja_reativado_hoje' caso, (public.reativacao_reservar(null, conv_b, null, 'livre') ->> 'motivo') = 'ja_reativado_hoje' ok from _t;

-- Permissões: anon fora das internas, dentro da loja
reset role;
-- Número do orçamento: Rodrigo (#478 -> SG-0687) e Gabe (#486 excluído, #487 vale)
insert into _r select 'número do orçamento' caso, private.orcamento_numero_do_pedido(o.id) = 'SG-0687' ok from public.orders o where o.number = 478;
insert into _r select 'ref do dono' caso, private.pedido_ref_dono(o.id) = '#478 (orçamento SG-0687)' ok from public.orders o where o.number = 478;
insert into _r select 'Gabe #486 excluído' caso, excluido_em is not null ok from public.orders where number = 486;
insert into _r select 'Gabe #487 segue' caso, excluido_em is null ok from public.orders where number = 487;

insert into _r select 'anon sem internas' caso, not (has_function_privilege('anon', 'public.agente_tool_inicio(uuid,text)', 'execute')
  or has_function_privilege('anon', 'public.e2e_exportar(text,text)', 'execute')
  or has_function_privilege('anon', 'public.origem_script()', 'execute')
  or has_function_privilege('anon', 'public.previa_arte_status(text)', 'execute')) ok;
insert into _r select 'anon na loja' caso, has_function_privilege('anon', 'public.loja_buscar(text,integer,text)', 'execute')
  and has_function_privilege('anon', 'public.loja_sku_produto(text)', 'execute')
  and has_function_privilege('anon', 'public.loja_calcular(jsonb,text,text)', 'execute')
  and has_function_privilege('anon', 'public.meta_evento_registrar(jsonb)', 'execute')
  and has_function_privilege('anon', 'public.origem_sessao_registrar(text,boolean,text)', 'execute') ok;
select caso, ok from _r;
rollback;
