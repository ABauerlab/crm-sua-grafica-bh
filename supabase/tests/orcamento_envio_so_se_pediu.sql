-- Transação desfeita: reproduz o caso Gabe. Esperado: bloqueado=false/permitido (sem pedido), libera com mensagem de mudança.
do $t$
declare c record; novo uuid; r1 jsonb; r2 jsonb; r3 jsonb;
begin
  select o.conversation_id cid, o.id oid into c from public.orcamentos o where o.numero = 693;
  select id into novo from public.orcamentos where numero = 694;
  update public.orcamentos set pdf_enviado_em = null where id = novo;
  delete from public.messages where conversation_id = c.cid and direction = 'in' and created_at > (select pdf_enviado_em from public.orcamentos where id = c.oid) and created_at > now() - interval '3 days' and false;
  r1 := public.orcamento_envio_permitido(novo);  -- só "vou passar pra minha esposa" depois do envio: bloqueia
  insert into public.messages (conversation_id, direction, type, body, status) values (c.cid, 'in', 'text', 'Pode ser em 500 unidades?', 'delivered');
  r2 := public.orcamento_envio_permitido(novo);  -- pediu mudança: libera
  r3 := public.orcamento_envio_permitido(c.oid); -- orçamento já enviado: libera (idempotência cuida)
  -- imagem, arquivo e áudio sem transcrição NÃO liberam; áudio transcrito com pedido libera (ver teste com rollback de 01/12)
  raise exception 'RESULT sem_pedido=% com_pedido=% ja_enviado=%', r1, r2, r3;
end $t$;
