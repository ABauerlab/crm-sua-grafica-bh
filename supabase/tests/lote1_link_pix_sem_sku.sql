-- Lote 1 (11/12/2026): link sempre aberto, orçamento sem SKU, Pix só no e-mail, sem pagamento na entrega,
-- frete de corrida inventado e confirmação de pagamento sem o banco. Roda em produção sem deixar rastro (begin/rollback).
-- Nenhum cenário usa o Gemini nem a Meta.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare c uuid; cv uuid; oid uuid; tok text; r jsonb; v_orc uuid; v text[]; v_err text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  -- 1) /pagar sem linha em pagamentos abre como "aberto" e ganha link de 48 h pelo mesmo valor
  insert into public.contacts (wa_id, name, is_teste) values ('55000099931', 'Teste Lote1', true) returning id into c;
  insert into public.conversations (contact_id, ai_handled) values (c, true) returning id into cv;
  insert into public.orders (contact_id, conversation_id, title, stage, teste) values (c, cv, 'Teste lote 1', 'aguardando_pagamento', true) returning id, checkout_token into oid, tok;
  insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price) values (oid, null, true, 'Item de teste', 2, 10, 50);
  r := public.checkout_carregar(tok);
  perform pg_temp.chk(r ->> 'estado' = 'aberto', 'link: sem linha em pagamentos abre aberto');
  perform pg_temp.chk((r ->> 'validade_ate')::timestamptz > now() + interval '47 hours', 'link: validade renovada em 48 h');
  perform pg_temp.chk((select valor from public.pagamentos where order_id = oid and eh_link and link_ativo) = 100, 'link: renovado pelo mesmo valor');
  update public.pagamentos set expira_em = now() - interval '1 hour' where order_id = oid;
  perform pg_temp.chk(public.checkout_carregar(tok) ->> 'estado' = 'aberto', 'link: vencido é renovado ao abrir');
  perform pg_temp.chk((select count(*) from public.pagamentos where order_id = oid and eh_link and link_ativo) = 1, 'link: continua um link ativo só');
  r := public.checkout_link_garantir(oid, 'producao');
  perform pg_temp.chk((r ->> 'ok')::boolean and not (r ->> 'renovado')::boolean, 'garantir: link válido é reaproveitado');
  perform pg_temp.chk(not (public.checkout_link_garantir(oid, 'xx') ->> 'ok')::boolean, 'garantir: modo inválido recusado');
  update public.orders set payment_status = 'aprovado', paid_at = now(), payment_manual = true where id = oid;
  perform pg_temp.chk(public.checkout_link_garantir(oid, 'producao') ->> 'motivo' = 'ja_pago', 'garantir: pedido pago não renova');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.checkout_link_garantir(uuid,text)', 'execute'), 'garantir: anon não executa');
  perform pg_temp.chk(not has_function_privilege('authenticated', 'public.checkout_link_garantir(uuid,text)', 'execute'), 'garantir: authenticated não executa');

  -- 2) item sem SKU não trava a troca de status do orçamento
  select o.id into v_orc from public.orcamentos o
   where o.status not in ('perdido', 'pago') and coalesce(o.modo, 'padrao') <> 'comparativo'
     and exists (select 1 from public.orcamento_itens i where i.orcamento_id = o.id and i.sku is null)
   order by o.criado_em desc limit 1;
  if v_orc is not null then
    begin
      update public.orcamentos set status = 'perdido' where id = v_orc;
      v_err := null;
    exception when others then v_err := sqlerrm; end;
    perform pg_temp.chk(v_err is null, 'sem SKU: troca de status funciona (' || coalesce(v_err, 'ok') || ')');
  end if;
  perform pg_temp.chk(not exists (
      select 1 from public.orcamentos o join public.orders od on od.id = o.order_id
       where o.status = 'rascunho' and not o.teste and od.payment_status = 'aprovado'
         and exists (select 1 from public.orcamento_itens i where i.orcamento_id = o.id and i.sku is null)),
    'sem SKU: nenhum orçamento de pedido pago preso em rascunho');

  -- 3) Pix só no e-mail
  perform pg_temp.chk(not ((select value from public.app_settings where key = 'pix_direto') ? 'documento'), 'pix: CNPJ fora da config do Pix direto');
  perform pg_temp.chk(not exists (select 1 from public.quick_replies where body ~* 'pix' and body ~ '58\.481'), 'pix: resposta rápida sem CNPJ');
  r := public.agente_contexto(cv);
  -- 14/12/2026: a chave manual saiu do contexto (Pix só pelo link /pagar); cobertura completa em pix_so_pelo_link.sql
  perform pg_temp.chk(r #>> '{pagamento_oficial,pix_via}' = 'link_pagar' or r #>> '{pagamento_oficial,chave_pix}' = 'pagamento@suagraficabh.com.br', 'contexto: regra oficial de pagamento presente');

  v := private.saida_travas_pagamento(cv, 'Pode fazer o Pix na nossa chave CNPJ: 58.481.181/0001-03');
  perform pg_temp.chk(('pagamento:pix_chave_errada' = any(v) or 'pagamento:pix_chave_manual' = any(v)), 'trava: Pix no CNPJ bloqueado');
  v := private.saida_travas_pagamento(cv, 'Manda o Pix pra chave contato@gmail.com que eu confirmo');
  perform pg_temp.chk(('pagamento:pix_chave_errada' = any(v) or 'pagamento:pix_chave_manual' = any(v)), 'trava: Pix em outro e-mail bloqueado');
  v := private.saida_travas_pagamento(cv, 'O Pix é na chave e-mail pagamento@suagraficabh.com.br, titular Sua Gráfica BH.');
  perform pg_temp.chk(coalesce(array_length(v, 1), 0) = 0 or 'pagamento:pix_chave_manual' = any(v), 'trava: chave antiga passa só antes da migration 070 e é bloqueada depois');
  v := private.saida_travas_pagamento(cv, 'O CNPJ da Sua Gráfica BH é 58.481.181/0001-03.');
  perform pg_temp.chk(coalesce(array_length(v, 1), 0) = 0, 'trava: CNPJ sem Pix passa');

  -- 4) sem pagamento na entrega
  v := private.saida_travas_pagamento(cv, 'Pode ser 50% de entrada e 50% na hora que vier buscar.');
  perform pg_temp.chk('pagamento:na_entrega' = any(v), 'trava: 50% na retirada bloqueado');
  v := private.saida_travas_pagamento(cv, 'Passei a proposta de 50% pro responsável, já te falo.');
  perform pg_temp.chk('pagamento:na_entrega' = any(v), 'trava: proposta de sinal ao responsável bloqueada');
  v := private.saida_travas_pagamento(cv, 'Você pode pagar na entrega, sem problema.');
  perform pg_temp.chk('pagamento:na_entrega' = any(v), 'trava: pagar na entrega bloqueado');
  v := private.saida_travas_pagamento(cv, 'A gente não trabalha com pagamento na entrega, tá? É 100% antecipado no Pix ou cartão em 2x.');
  perform pg_temp.chk(coalesce(array_length(v, 1), 0) = 0, 'trava: negativa de pagamento na entrega passa');
  perform pg_temp.chk(exists (select 1 from public.conhecimento where slug = 'pagamento-100-antecipado' and ativo), 'conhecimento: trecho oficial ativo');
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where ativo and titulo ilike '%70%%30%%Retirada%'), 'conhecimento: 70/30 desativado');

  -- 5) frete inventado e confirmação falsa
  v := private.saida_travas_pagamento(cv, 'A corrida deu R$ 25,00, já estou solicitando o motoboy.');
  perform pg_temp.chk('frete:valor_inventado' = any(v), 'trava: valor de corrida inventado bloqueado');
  v := private.saida_travas_pagamento(cv, 'O frete fica R$ 15,00 para o seu bairro.');
  perform pg_temp.chk(not ('frete:valor_inventado' = any(v)), 'trava: frete da ferramenta não é confundido com corrida');
  v := private.saida_travas_pagamento(cv, 'O tamanho 10x15 sai por R$ 83,99 e o 9x9 sai por R$ 93,99.');
  perform pg_temp.chk(coalesce(array_length(v, 1), 0) = 0, 'trava: preço terminado em ,99 não é corrida');
  update public.orders set payment_status = 'pendente', paid_at = null where id = oid;
  v := private.saida_travas_pagamento(cv, 'Comprovante recebido com sucesso! Seu pedido já está liberado.');
  perform pg_temp.chk('pagamento:confirmacao_sem_banco' = any(v), 'trava: comprovante "recebido" sem pagamento no banco bloqueado');
  v := private.saida_travas_pagamento(cv, 'Assim que o pagamento for confirmado, o pedido entra na produção.');
  perform pg_temp.chk(coalesce(array_length(v, 1), 0) = 0, 'trava: promessa futura de confirmação passa');
  update public.orders set payment_status = 'aprovado', paid_at = now() where id = oid;
  v := private.saida_travas_pagamento(cv, 'Pagamento confirmado! Seu pedido já está na fila.');
  perform pg_temp.chk(coalesce(array_length(v, 1), 0) = 0, 'trava: confirmação com pedido pago passa');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ', ') filter (where not ok)
  end as resultado
from _t;
rollback;
