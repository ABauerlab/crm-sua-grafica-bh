-- Lote A (30/11/2026): regressão em produção, sempre com ROLLBACK (o bloco termina em exceção com o resultado).
-- Guilherme/Michel/Wellington: o valor escolhido pelo cliente vira o item do orçamento; idempotência de 15 min;
-- item não buscado é bloqueado; despedida; limite de lembretes; entrega em UTILITY.
-- Rodar com o MCP do Supabase (execute_sql) ou psql. Ajuste v_cv/v_ct para uma conversa com buscas dos últimos 2 dias.
do $t$
declare
  v_cv uuid := '403a68b4-1ac9-4bd8-ac40-bb6ede13fcbd'; v_ct uuid := 'ec377014-4522-4e66-bb16-5327294b9c13';
  r1 jsonb; r2 jsonb; r3 jsonb; v_itens text; v_ok boolean := true; v_msg text := '';
begin
  -- 1) cliente escolhe 144,99 e a Laura passa o SKU errado (SV1200, R$ 131,99): vira o SKU buscado de R$ 144,99
  insert into public.messages (conversation_id, wa_message_id, direction, type, body) values (v_cv, 'wamid.TESTE_LOTEA_1', 'in', 'text', '144,99');
  r1 := public.montar_orcamento(v_ct, '[{"sku":"SV1200","quantidade":1}]'::jsonb, '{}'::jsonb);
  select string_agg(i.sku || '=' || i.preco_unitario, ',') into v_itens from public.orcamento_itens i where i.orcamento_id = (r1 ->> 'orcamento_id')::uuid;
  if v_itens is distinct from 'GVLF1=144.99' then v_ok := false; v_msg := v_msg || ' [144,99 virou ' || coalesce(v_itens, 'nada') || ']'; end if;
  -- 2) a mesma chamada de novo (segunda mensagem 19 s depois) reaproveita o orçamento
  r2 := public.montar_orcamento(v_ct, '[{"sku":"SV1200","quantidade":1}]'::jsonb, '{}'::jsonb);
  if not coalesce((r2 ->> 'reutilizado')::boolean, false) or (r1 ->> 'orcamento_id') <> (r2 ->> 'orcamento_id') then v_ok := false; v_msg := v_msg || ' [sem reuso]'; end if;
  -- 3) cliente escolhe 181,42: CVL1000
  insert into public.messages (conversation_id, wa_message_id, direction, type, body, created_at) values (v_cv, 'wamid.TESTE_LOTEA_2', 'in', 'text', '181,42', now() + interval '1 second');
  r3 := public.montar_orcamento(v_ct, '[{"sku":"GVLF1","quantidade":1}]'::jsonb, '{}'::jsonb);
  select string_agg(i.sku || '=' || i.preco_unitario, ',') into v_itens from public.orcamento_itens i where i.orcamento_id = (r3 ->> 'orcamento_id')::uuid;
  if v_itens is distinct from 'CVL1000=181.42' then v_ok := false; v_msg := v_msg || ' [181,42 virou ' || coalesce(v_itens, 'nada') || ']'; end if;
  delete from public.messages where wa_message_id like 'wamid.TESTE_LOTEA%';
  -- 4) SKU que nunca foi buscado na conversa é bloqueado
  if public.montar_orcamento(v_ct, '[{"sku":"3100AC","quantidade":1}]'::jsonb, '{}'::jsonb) ->> 'motivo' is distinct from 'item_nao_conferido' then v_ok := false; v_msg := v_msg || ' [sku nao buscado passou]'; end if;
  -- 5) despedidas
  if not (private.msg_encerra_conversa('Ah sim então nao daria, mas agradeço') and private.msg_encerra_conversa('Ok vou olhar e te falo')
          and private.msg_encerra_conversa('Obrigada') and private.msg_encerra_conversa('depois eu vejo')) then v_ok := false; v_msg := v_msg || ' [despedida nao detectada]'; end if;
  if private.msg_encerra_conversa('quero 1000 cartões, qual o valor?') or private.msg_encerra_conversa('não consigo abrir o link') then v_ok := false; v_msg := v_msg || ' [falso positivo de despedida]'; end if;
  -- 6) entrega em UTILITY e marketing pausado
  if (select template_janela_fechada from public.followup_regras where codigo = 'POS_ENTREGA') <> 'pos_venda_satisfacao'
     or (select upper(category) from public.templates_cache where name = 'pos_venda_satisfacao') <> 'UTILITY' then v_ok := false; v_msg := v_msg || ' [entrega nao e utility]'; end if;
  if exists (select 1 from public.followup_regras where codigo like 'RECOMPRA\_%' escape '\' and ativo) then v_ok := false; v_msg := v_msg || ' [recompra ativa]'; end if;
  raise exception 'LOTE_A ok=% %', v_ok, v_msg;
end $t$;
