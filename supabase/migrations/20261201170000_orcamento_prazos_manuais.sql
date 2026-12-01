-- Pedido manual: o orçamento nascia sem validade e sem data prevista (PDF com "Válido até" vazio e "Pronto em: a confirmar").
-- 1) pedido_sincronizar_orcamento passa a preencher validade (validade_horas) e data prevista (maior prazo dos itens) quando faltam.
-- 2) orcamento_definir_prazos deixa o atendente informar os dois à mão. O hash do PDF muda, então o próximo envio gera o PDF novo.
-- Aditiva e idempotente.

create or replace function public.pedido_sincronizar_orcamento(p_order uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  o public.orcamentos%rowtype; v_ped public.orders%rowtype; v_itens integer; v_bruto numeric; v_desc_pct numeric; v_arte numeric; v_criado boolean := false;
  v_lead integer;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into v_ped from public.orders where id = p_order;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  select count(*) into v_itens from public.order_items where order_id = p_order;
  select * into o from public.orcamentos where order_id = p_order and status in ('rascunho', 'enviado', 'aceito') order by criado_em desc limit 1;
  if not found then
    if v_itens = 0 or v_ped.paid_at is not null or v_ped.payment_confirmed_at is not null
       or v_ped.cancelado_em is not null or v_ped.excluido_em is not null
       or exists (select 1 from public.orcamentos x where x.order_id = p_order and x.status in ('perdido', 'cancelado')) then
      return jsonb_build_object('ok', true, 'sincronizado', false, 'motivo', 'sem_orcamento_ativo');
    end if;
    insert into public.orcamentos (contact_id, order_id, conversation_id, status, teste)
    values (v_ped.contact_id, p_order, v_ped.conversation_id, 'rascunho', v_ped.teste) returning * into o;
    v_criado := true;
  end if;
  delete from public.orcamento_itens where orcamento_id = o.id;
  insert into public.orcamento_itens (orcamento_id, sku, descricao, quantidade, preco_unitario, custo_unitario, especificacao)
  select o.id, nullif(btrim(oi.code), ''), oi.description, oi.qty, oi.unit_price, oi.unit_cost,
         case when nullif(btrim(oi.code), '') is not null then private.especificacao_publica(btrim(oi.code)) end
    from public.order_items oi
   where oi.order_id = p_order and oi.description !~* '^cria[cç][aã]o de arte' and oi.description !~* '^frete correios';
  select coalesce(sum(oi.qty * oi.unit_price), 0) into v_arte from public.order_items oi where oi.order_id = p_order and oi.description ~* '^cria[cç][aã]o de arte';
  select coalesce(sum(oi.qty * oi.unit_price), 0), coalesce(max(o2.discount_pct), 0) into v_bruto, v_desc_pct
    from public.order_items oi join public.orders o2 on o2.id = oi.order_id
   where oi.order_id = p_order and oi.description !~* '^cria[cç][aã]o de arte' and oi.description !~* '^frete correios';
  select max(oi.lead_days) into v_lead from public.order_items oi where oi.order_id = p_order and oi.lead_days is not null;
  update public.orcamentos set desconto_valor = round(v_bruto * v_desc_pct / 100, 2), itens_exibicao = null, arte_valor = round(v_arte, 2),
         arte_modo = case when v_arte > 0 then 'paga' when arte_modo = 'paga' then 'nenhuma' else arte_modo end,
         -- pedido manual: o que o atendente já definiu à mão fica; o que falta ganha um valor padrão (editável na aba Orçamentos)
         validade_ate = coalesce(validade_ate, now() + make_interval(hours => coalesce(validade_horas, 48))),
         data_prevista = coalesce(data_prevista, case when v_lead is not null then private.prazo_data(v_lead, now()) end)
   where id = o.id;
  perform private.orcamento_agrupar_exibicao(o.id);
  return jsonb_build_object('ok', true, 'sincronizado', true, 'criado', v_criado, 'orcamento_id', o.id, 'itens', v_itens);
end $function$;

create or replace function public.orcamento_definir_prazos(p_orcamento uuid, p_validade_ate timestamptz, p_data_prevista date)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare o public.orcamentos%rowtype;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orcamentos where id = p_orcamento for update;
  if not found then raise exception 'Orçamento não encontrado.' using errcode = 'P0001'; end if;
  if o.status not in ('rascunho', 'enviado', 'aceito') then raise exception 'Este orçamento já foi encerrado.' using errcode = 'P0001'; end if;
  if p_validade_ate is not null and p_validade_ate <= now() then raise exception 'A validade precisa ser uma data futura.' using errcode = 'P0001'; end if;
  if p_data_prevista is not null and p_data_prevista < (now() at time zone 'America/Sao_Paulo')::date then raise exception 'A data de entrega não pode estar no passado.' using errcode = 'P0001'; end if;
  update public.orcamentos set validade_ate = p_validade_ate, data_prevista = p_data_prevista where id = p_orcamento;
  return jsonb_build_object('ok', true);
end $function$;

revoke all on function public.orcamento_definir_prazos(uuid, timestamptz, date) from public, anon;
grant execute on function public.orcamento_definir_prazos(uuid, timestamptz, date) to authenticated, service_role;
