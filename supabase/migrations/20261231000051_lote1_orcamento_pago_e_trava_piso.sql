-- Lote 1 (11/12/2026), complemento:
-- a) Pedido pago com orçamento ainda em rascunho: confirmar_pagamento só fecha enviado/aceito (de propósito, para nunca
--    travar o pagamento). Um gatilho novo fecha o rascunho como pago em bloco protegido (erro vira aviso, nunca bloqueia).
-- b) Reconciliação: orçamentos em rascunho de pedido pago -> pago; de pedido perdido -> perdido.
-- c) A trava do /pagar só recusa abaixo do piso (ou do piso duro). Preço já ofertado acima do piso é mantido
--    (ex.: desconto de campanha já concedido ao cliente), sem nunca vender abaixo do piso.
-- Aditiva e idempotente.

set lock_timeout = '5s';

-- a) gatilho
create or replace function private.orcamento_rascunho_pago_sincronizar()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare r record;
begin
  if new.payment_status = 'aprovado' and old.payment_status is distinct from 'aprovado' then
    for r in select id from public.orcamentos
              where order_id = new.id and status = 'rascunho' and coalesce(modo, 'padrao') <> 'comparativo' loop
      begin
        update public.orcamentos set status = 'pago' where id = r.id;
      exception when others then
        raise warning 'orcamento_rascunho_pago_sincronizar: %', sqlerrm;
      end;
    end loop;
  end if;
  return new;
end;
$function$;
revoke all on function private.orcamento_rascunho_pago_sincronizar() from public, anon, authenticated;

drop trigger if exists orders_orcamento_rascunho_pago on public.orders;
create trigger orders_orcamento_rascunho_pago
  after update of payment_status on public.orders
  for each row execute function private.orcamento_rascunho_pago_sincronizar();

-- b) reconciliação (nada é apagado)
do $do$
declare r record; v_novo text; v_ok int := 0; v_falha int := 0;
begin
  for r in
    select o.id, o.numero, od.payment_status, od.stage
      from public.orcamentos o join public.orders od on od.id = o.order_id
     where o.status = 'rascunho' and not o.teste and coalesce(o.modo, 'padrao') <> 'comparativo'
       and (od.payment_status = 'aprovado' or od.stage = 'perdido')
  loop
    v_novo := case when r.payment_status = 'aprovado' then 'pago' else 'perdido' end;
    begin
      update public.orcamentos set status = v_novo where id = r.id and status = 'rascunho';
      v_ok := v_ok + 1;
    exception when others then
      v_falha := v_falha + 1;
      raise warning 'reconciliar orçamento %: %', r.numero, sqlerrm;
    end;
  end loop;
  raise notice 'Lote 1 (complemento): % orçamentos reconciliados, % com falha', v_ok, v_falha;
end $do$;

-- c) trava do /pagar: só piso e piso duro
create or replace function private.checkout_trava_lucro(p_order uuid)
 returns text
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare v_orc uuid; v_val jsonb; v_receita numeric; v_min numeric; v_duro numeric;
begin
  select o.id into v_orc from public.orcamentos o
   where o.order_id = p_order and o.status in ('rascunho', 'enviado', 'aceito', 'expirado') and coalesce(o.modo, 'padrao') <> 'comparativo'
   order by o.criado_em desc limit 1;
  if v_orc is null then return null; end if;
  v_val := public.validar_margem(v_orc);
  if coalesce(v_val ->> 'status', 'ok') = 'ok' then return null; end if;
  v_receita := nullif(v_val ->> 'receita', '')::numeric;
  v_min := nullif(v_val ->> 'receita_minima', '')::numeric;
  v_duro := nullif(v_val ->> 'receita_piso_duro', '')::numeric;
  -- preço já ofertado acima do piso e do piso duro: mantém (o cliente paga o que foi combinado)
  if v_receita is not null and v_min is not null and v_receita >= v_min and v_receita >= coalesce(v_duro, 0) then
    return null;
  end if;
  return 'Orçamento recusado pela trava de lucro (' || coalesce(v_val ->> 'motivo', 'prejuízo') || ').';
exception when others then
  -- na dúvida, não cobra: o dono confere (nunca vender com prejuízo)
  raise warning 'checkout_trava_lucro: %', sqlerrm;
  return 'Não foi possível conferir a trava de lucro.';
end;
$function$;
revoke all on function private.checkout_trava_lucro(uuid) from public, anon, authenticated;
