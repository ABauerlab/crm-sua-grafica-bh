-- Prompt 3 (01/12/2026): alertas de arte antes do pagamento e fim da prévia /previa. Roda em transação desfeita
-- (termina com exception de propósito; a mensagem traz o resultado). Esperado: imagem1=1, imagem2 (dedupe)=1, ver_arte=1,
-- link_previa={promessa:link_previa}, link_pagar={}, criar.erro=previa_desativada.
do $t$
declare c record; r1 text[]; r2 text[]; n1 int; n2 int; n3 int;
begin
  select cv.id into c from public.conversations cv join public.contacts ct on ct.id = cv.contact_id
   where ct.wa_id <> (select whatsapp_dono from public.agente_config where id = 1)
     and not exists (select 1 from public.orders o where o.conversation_id = cv.id and o.payment_status = 'aprovado')
     and not exists (select 1 from public.alertas a where a.conversation_id = cv.id and a.criado_em > now() - interval '2 hours') limit 1;
  insert into public.messages (conversation_id, direction, type, body, status) values (c.id, 'in', 'image', '[imagem recebida]', 'delivered');
  select count(*) into n1 from public.alertas where conversation_id = c.id and tipo = 'cliente_enviou_arte';
  insert into public.messages (conversation_id, direction, type, body, status) values (c.id, 'in', 'image', '[imagem recebida]', 'delivered');
  select count(*) into n2 from public.alertas where conversation_id = c.id and tipo = 'cliente_enviou_arte';
  insert into public.messages (conversation_id, direction, type, body, status) values (c.id, 'in', 'text', 'Tem como me mostrar como ficaria?', 'delivered');
  select count(*) into n3 from public.alertas where conversation_id = c.id and tipo = 'cliente_quer_ver_arte';
  r1 := private.saida_travas_extra(null, 'Olha: https://suagraficabh.com.br/previa/bab428792c7441aeaa8bac3eb41f73f4');
  r2 := private.saida_travas_extra(null, 'Link: https://suagraficabh.com.br/pagar/bab428792c7441aeaa8bac3eb41f73f4');
  raise exception 'RESULT imagem1=% imagem2=% ver_arte=% link_previa=% link_pagar=% criar=%', n1, n2, n3, r1, r2, public.previa_arte_criar(null)::text;
end $t$;
