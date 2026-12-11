-- Lote 3 (11/12/2026): fonte única de entrega/data, número SG na confirmação e selo "PDF desatualizado".
-- Roda em produção com rollback: a última instrução levanta exceção com o resumo e nada é gravado.
begin;
do $t$
declare
  r text := ''; falhas text := ''; v_o uuid; v_q uuid; d jsonb; v_prev date; v_sg text; v_hash1 text; v_hash2 text;
begin
  -- pedido com data e entrega próprias: previsão = due_date; SG = número do orçamento; PDF lê a entrega do pedido
  select o.id, q.id into v_o, v_q from public.orders o join public.orcamentos q on q.order_id = o.id
   where o.due_date is not null and o.delivery_method = 'motoboy' and q.frete_modo <> 'bike_gratis' limit 1;
  if v_o is null then
    select o.id, q.id into v_o, v_q from public.orders o join public.orcamentos q on q.order_id = o.id where o.due_date is not null limit 1;
  end if;
  v_prev := private.pedido_previsao(v_o);
  if v_prev is distinct from (select due_date from public.orders where id = v_o) then falhas := falhas || ' previsao_fora_do_due_date'; end if;
  v_sg := private.orcamento_numero_do_pedido(v_o);
  if v_sg is null or v_sg !~ '^SG-[0-9]{4}$' then falhas := falhas || ' sg_invalido'; end if;
  d := public.orcamento_documento(v_q);
  if (d ->> 'data_prevista')::date is distinct from v_prev then falhas := falhas || ' pdf_data_diferente_do_pedido'; end if;

  -- pedido sem due_date nunca devolve "a confirmar" quando há data no orçamento ou prazo calculável
  update public.orders set due_date = null where id = v_o;
  if private.pedido_previsao(v_o) is null and exists (select 1 from public.orcamentos where order_id = v_o and data_prevista is not null) then
    falhas := falhas || ' previsao_nula_com_orcamento';
  end if;

  -- hash das entradas muda quando o item muda (selo PDF desatualizado)
  v_hash1 := private.orcamento_entradas_hash(v_q);
  update public.orcamento_itens set quantidade = quantidade + 1 where id = (select id from public.orcamento_itens where orcamento_id = v_q limit 1);
  v_hash2 := private.orcamento_entradas_hash(v_q);
  if v_hash1 is not distinct from v_hash2 then falhas := falhas || ' hash_nao_mudou'; end if;

  -- mapa de entrega
  if private.l3_frete_modo_do_pedido('motoboy') <> 'bike_gratis' or private.l3_frete_modo_do_pedido('uber') <> 'uber_cliente' then falhas := falhas || ' mapa_entrega'; end if;

  r := case when falhas = '' then 'OK todos os checks' else 'FALHAS:' || falhas end;
  raise exception 'LOTE3_FONTE_UNICA %', r;
end $t$;
rollback;
