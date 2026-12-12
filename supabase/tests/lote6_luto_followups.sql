-- Lote 6: luto bloqueia follow-ups. Rodar em produção: nada é gravado (termina em exception).
do $$
declare v_c uuid; v_v uuid; v_b boolean; v_n int;
begin
  select cv.contact_id, cv.id into v_c, v_v from public.conversations cv join public.contacts c on c.id = cv.contact_id where c.wa_id like '%3193649031' limit 1;
  if v_c is null then raise exception 'LOTE6 SKIP sem contato de luto de referência'; end if;
  v_b := private.contato_bloqueado_proativo(v_c);
  if not v_b then raise exception 'LOTE6 FALHA: contato em luto não bloqueado'; end if;
  insert into public.followup_fila (contact_id, conversation_id, regra_codigo, chave, agendado_para, teste, status)
    values (v_c, v_v, 'Q1', 'lote6-teste-' || gen_random_uuid(), now() - interval '1 minute', true, 'pendente');
  perform set_config('request.jwt.claim.role', 'service_role', true);
  perform public.followup_reservar('cadencia', 5, now());
  select count(*) into v_n from public.followup_fila where conversation_id = v_v and chave like 'lote6-teste-%' and status = 'cancelado' and motivo = 'luto';
  if v_n <> 1 then raise exception 'LOTE6 FALHA: item de luto não cancelado (%)', v_n; end if;
  if private.contato_bloqueado_proativo(gen_random_uuid()) then raise exception 'LOTE6 FALHA: contato inexistente bloqueado'; end if;
  raise exception 'LOTE6 LUTO OK bloqueio + cancelamento da fila';
end $$;
