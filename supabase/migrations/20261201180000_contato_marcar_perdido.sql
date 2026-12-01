-- Botão "Cliente perdido" na conversa: marca o contato como perdido, manda pedidos e orçamentos em aberto para Perdidos
-- e cancela os follow-ups pendentes. Contato com pedido pago não pode ser marcado. Aditiva e idempotente.

create or replace function public.contato_marcar_perdido(p_contact uuid, p_motivo text, p_obs text default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  v_obs text := nullif(btrim(p_obs), '');
  r record;
  v_pedidos integer := 0; v_orcs integer := 0; v_fup integer := 0;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_motivo is null or p_motivo not in ('preco', 'prazo', 'sumiu', 'decidiu_depois', 'abandonou_checkout', 'outro') then
    return jsonb_build_object('ok', false, 'motivo', 'motivo_invalido');
  end if;
  if p_motivo = 'outro' and v_obs is null then return jsonb_build_object('ok', false, 'motivo', 'obs_obrigatoria'); end if;
  perform 1 from public.contacts where id = p_contact for update;
  if not found then return jsonb_build_object('ok', false, 'motivo', 'nao_encontrado'); end if;
  if exists (select 1 from public.orders o where o.contact_id = p_contact and o.excluido_em is null
             and (o.payment_status = 'aprovado' or o.payment_manual or o.stage in ('pago', 'arte', 'prova', 'producao', 'pronto', 'entregue', 'recompra'))) then
    return jsonb_build_object('ok', false, 'motivo', 'tem_pedido_pago');
  end if;

  update public.contacts set status_lead = 'perdido', motivo_perda = p_motivo, perdido_em = now() where id = p_contact;

  for r in select o.id from public.orders o where o.contact_id = p_contact and o.excluido_em is null and o.cancelado_em is null and o.stage <> 'perdido' loop
    if coalesce((public.pedido_registrar_perda(r.id, p_motivo, v_obs) ->> 'ok')::boolean, false) then v_pedidos := v_pedidos + 1; end if;
  end loop;
  for r in select x.id from public.orcamentos x where x.contact_id = p_contact and x.status in ('rascunho', 'enviado', 'aceito') loop
    if coalesce((public.orcamento_registrar_perda(r.id, p_motivo, v_obs) ->> 'ok')::boolean, false) then v_orcs := v_orcs + 1; end if;
  end loop;

  update public.followup_fila set status = 'cancelado', motivo = 'contato_perdido'
   where contact_id = p_contact and status in ('pendente', 'reservado');
  get diagnostics v_fup = row_count;

  return jsonb_build_object('ok', true, 'pedidos', v_pedidos, 'orcamentos', v_orcs, 'followups_cancelados', v_fup);
end $function$;

revoke all on function public.contato_marcar_perdido(uuid, text, text) from public, anon;
grant execute on function public.contato_marcar_perdido(uuid, text, text) to authenticated, service_role;

-- Follow-up novo para contato perdido nasce cancelado (só o manual passa). Se o cliente voltar a escrever, o status sai de perdido sozinho.
create or replace function private.followup_bloquear_perdido()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if coalesce(new.manual, false) = false and new.status = 'pendente'
     and exists (select 1 from public.contacts c where c.id = new.contact_id and c.status_lead = 'perdido') then
    new.status := 'cancelado';
    new.motivo := 'contato_perdido';
  end if;
  return new;
end $function$;

drop trigger if exists followup_bloquear_perdido on public.followup_fila;
create trigger followup_bloquear_perdido before insert on public.followup_fila
  for each row execute function private.followup_bloquear_perdido();
