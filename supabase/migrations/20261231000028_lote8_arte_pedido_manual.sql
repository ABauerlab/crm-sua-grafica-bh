-- Lote 8 (dezembro): pedido manual + arte em uma ação, sempre no MESMO link /pagar/<checkout_token> do pedido.
-- arte_previa_publicar passa a aceitar o pedido manual ainda em Novo/Cotando (com itens): sincroniza o orçamento do
-- pedido pelo caminho oficial (pedido_sincronizar_orcamento), passa pela trava de lucro (orcamento_marcar_enviado) e
-- move para Aguardando pagamento. O token devolvido é sempre o do pedido: nenhum link novo nasce aqui.
-- Aditiva e idempotente: troca de trechos da função atual (só aplica se o trecho antigo ainda existir).
set lock_timeout = '3s';

do $do$
declare
  v_def text := pg_get_functiondef('public.arte_previa_publicar(uuid,jsonb,text,text)'::regprocedure);
  v_old1 text := $t$  if o.stage not in ('arte_sem_pagamento', 'aguardando_pagamento', 'prova') then
    return jsonb_build_object('ok', false, 'erro', 'etapa_invalida', 'mensagem', 'A prévia só pode ser enviada em Arte s/ Pagamento, Aguardando pagamento ou Prova.');
  end if;$t$;
  v_new1 text := $t$  if o.stage not in ('novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'prova') then
    return jsonb_build_object('ok', false, 'erro', 'etapa_invalida', 'mensagem', 'A prévia só pode ser enviada antes do pagamento (Novo, Cotando, Arte s/ Pagamento, Aguardando pagamento) ou em Prova.');
  end if;
  -- Lote 8: pedido manual em Novo/Cotando precisa de item do catálogo; o orçamento do pedido é sincronizado antes da trava de lucro
  if o.stage in ('novo', 'cotando') then
    if not exists (select 1 from public.order_items i where i.order_id = p_order) then
      return jsonb_build_object('ok', false, 'erro', 'sem_itens', 'mensagem', 'Adicione o produto ao pedido antes de enviar a arte.');
    end if;
    perform public.pedido_sincronizar_orcamento(p_order);
  end if;$t$;
  v_old2 text := $t$  if o.stage = 'arte_sem_pagamento' then
    update public.orders set stage = 'aguardando_pagamento' where id = p_order;$t$;
  v_new2 text := $t$  if o.stage in ('novo', 'cotando', 'arte_sem_pagamento') then
    update public.orders set stage = 'aguardando_pagamento' where id = p_order;$t$;
begin
  if position(v_old1 in v_def) > 0 and position(v_old2 in v_def) > 0 then
    execute replace(replace(v_def, v_old1, v_new1), v_old2, v_new2);
  elsif position('sem_itens' in v_def) = 0 then
    raise exception 'arte_previa_publicar mudou em produção; revise o Lote 8 antes de aplicar';
  end if;
end;
$do$;
