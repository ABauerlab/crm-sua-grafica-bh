-- Lote 7 (dezembro): Pix direto pela chave da conta do Mercado Pago.
-- 1) "Enviar chave Pix" monta a mensagem no banco (valor do pedido, número do orçamento, chave e titular) e registra o envio.
-- 2) "Confirmar Pix recebido" (só admin) passa pelo caminho único private.confirmar_pagamento com método pix_direto e taxa 0,
--    cancela na hora os follow-ups pendentes do pedido e do contato (REC_PAG_*, REC_COT_* e os antigos) e audita.
--    O resto (etapa Pago, evento pagamento_confirmado para o WF5/cliente-pago-avisar e Purchase na CAPI) já vem do caminho único.
-- 3) Conciliação assistida: Pix recebido no extrato (mp_movimentos, sem referência SG) com valor exato de pedido aguardando
--    pagamento vira sugestão. Nunca baixa sozinho: o dono confirma em 1 clique.
-- Aditiva e idempotente.

-- Configuração da chave (editável; nunca segredo).
insert into public.app_settings (key, value)
values ('pix_direto', jsonb_build_object(
  'chave', 'pagamento@suagraficabh.com.br',
  'tipo_chave', 'e-mail',
  'titular', 'Sua Gráfica BH',
  'documento', '58.481.181/0001-03',
  'janela_conciliacao_dias', 10))
on conflict (key) do nothing;

-- Taxa zero para Pix direto (recebido pela chave, sem tarifa de gateway).
update public.parametros_comerciais
   set taxas_pagamento = taxas_pagamento || jsonb_build_object('pix_direto', jsonb_build_object('pct', 0, 'fixo', 0))
 where id = 1 and not (taxas_pagamento ? 'pix_direto');

create or replace function private.taxa_pagamento(p_metodo text, p_parcelas integer default 1)
returns jsonb
language plpgsql
stable
set search_path to ''
as $function$
declare
  pr public.parametros_comerciais%rowtype;
  m text := lower(coalesce(p_metodo, ''));
  n integer := greatest(coalesce(p_parcelas, 1), 1);
  v_chave text;
  v_conhecido boolean := true;
  v_pct numeric;
begin
  select * into pr from public.parametros_comerciais where id = 1;
  v_chave := case
    when m in ('cartao_credito', 'cartao', 'credit_card', 'credito', 'visa', 'master', 'mastercard', 'elo', 'amex', 'hipercard', 'diners', 'cabal', 'cartao_credito_2x') then
      case when n >= 2 or m = 'cartao_credito_2x' then 'cartao_credito_2x' else 'cartao_credito' end
    when m in ('debit_card', 'cartao_debito', 'debito') then 'cartao_debito'
    when m in ('saldo_mercado_pago', 'account_money') then 'saldo_mercado_pago'
    when m in ('linha_credito', 'consumer_credits') then 'linha_credito'
    when m in ('cartao_prepago', 'prepaid_card') then 'cartao_prepago'
    when m = 'pix' then 'pix'
    when m = 'pix_direto' then 'pix_direto'
    when m = 'open_finance' then 'open_finance'
    when m in ('boleto', 'ticket', 'bolbradesco', 'pec') then 'boleto'
    when m = 'dinheiro' then 'dinheiro'
    when m = 'transferencia' then 'transferencia'
    else null end;
  if v_chave is null or not (pr.taxas_pagamento ? v_chave) then
    v_chave := pr.metodo_piso;
    v_conhecido := false;
  end if;
  v_pct := (pr.taxas_pagamento -> v_chave ->> 'pct')::numeric;
  if v_chave = 'cartao_credito_2x' and n > 2 then v_pct := v_pct + (n - 2) * pr.parcela_adicional_pct; end if;
  return jsonb_build_object('chave', v_chave, 'pct', v_pct, 'fixo', (pr.taxas_pagamento -> v_chave ->> 'fixo')::numeric,
                            'conhecido', v_conhecido, 'parcelas', n);
end;
$function$;

-- Auditoria do Pix direto: envio da chave, confirmação e sugestão descartada.
create table if not exists public.pix_direto_eventos (
  id uuid primary key default gen_random_uuid(),
  tipo text not null check (tipo in ('pix_chave_enviada', 'pix_confirmado', 'sugestao_descartada')),
  order_id uuid references public.orders(id) on delete cascade,
  valor numeric,
  referencia text,
  mp_payment_id text,
  pagamento_id uuid references public.pagamentos(id) on delete set null,
  wa_message_id text,
  por uuid,
  detalhe jsonb not null default '{}'::jsonb,
  criado_em timestamptz not null default now(),
  constraint pix_direto_eventos_referencia_tamanho check (referencia is null or char_length(referencia) <= 300)
);
-- Idempotência: um pedido só é confirmado uma vez; um Pix do extrato só baixa um pedido.
create unique index if not exists pix_direto_eventos_confirmado_pedido on public.pix_direto_eventos (order_id) where tipo = 'pix_confirmado';
create unique index if not exists pix_direto_eventos_confirmado_mp on public.pix_direto_eventos (mp_payment_id) where tipo = 'pix_confirmado' and mp_payment_id is not null;
create index if not exists pix_direto_eventos_order on public.pix_direto_eventos (order_id, criado_em desc);
create index if not exists pix_direto_eventos_mp on public.pix_direto_eventos (mp_payment_id) where mp_payment_id is not null;
alter table public.pix_direto_eventos enable row level security;
drop policy if exists pix_direto_eventos_staff_le on public.pix_direto_eventos;
create policy pix_direto_eventos_staff_le on public.pix_direto_eventos for select to authenticated using ((select private.is_staff()));
revoke all on public.pix_direto_eventos from anon;
revoke insert, update, delete on public.pix_direto_eventos from authenticated;
grant select on public.pix_direto_eventos to authenticated;

-- Mensagem pronta do Pix (valor e número vêm do banco). Atendente pode enviar; confirmar é só do dono.
create or replace function public.pix_direto_mensagem(p_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  o public.orders%rowtype; c public.contacts%rowtype; cv public.conversations%rowtype;
  cfg jsonb; v_total numeric; v_ref text; v_nome text; v_texto text; v_ate timestamptz; v_aberta boolean;
begin
  if not private.is_staff() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order;
  if not found or o.excluido_em is not null then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if o.payment_status = 'aprovado' then raise exception 'Este pedido já está pago.' using errcode = 'P0001'; end if;
  select total into v_total from public.order_financials where order_id = p_order;
  if coalesce(v_total, 0) <= 0 then raise exception 'O pedido está sem valor. Inclua os itens antes de enviar a chave Pix.' using errcode = 'P0001'; end if;
  select value into cfg from public.app_settings where key = 'pix_direto';
  if coalesce(cfg ->> 'chave', '') = '' then raise exception 'Chave Pix não configurada.' using errcode = 'P0001'; end if;
  select * into c from public.contacts where id = o.contact_id;
  select * into cv from public.conversations where id = o.conversation_id;
  v_ref := coalesce(private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0'));
  v_nome := nullif(split_part(trim(coalesce(c.name, '')), ' ', 1), '');
  v_texto := format(E'%s Segue o Pix para fechar o seu pedido %s:\n\nValor: %s\nChave Pix (%s): %s\nTitular: %s%s\n\nAssim que pagar, me manda o comprovante aqui, por favor, que eu já confirmo e libero o seu pedido. Combinado?',
    case when v_nome is null then 'Oi!' else 'Oi, ' || v_nome || '!' end,
    v_ref, private.brl_milhar(v_total), coalesce(cfg ->> 'tipo_chave', 'chave'), cfg ->> 'chave',
    coalesce(cfg ->> 'titular', 'Sua Gráfica BH'),
    case when coalesce(cfg ->> 'documento', '') <> '' then ' (CNPJ ' || (cfg ->> 'documento') || ')' else '' end);
  v_ate := greatest(cv.last_inbound_at + interval '24 hours', cv.ad_window_until);
  v_aberta := v_ate is not null and v_ate > now();
  return jsonb_build_object(
    'order_id', o.id, 'conversation_id', o.conversation_id, 'referencia', v_ref, 'valor', v_total,
    'chave', cfg ->> 'chave', 'texto', v_texto, 'janela_aberta', coalesce(v_aberta, false), 'janela_ate', v_ate,
    'ultimo_envio', (select max(criado_em) from public.pix_direto_eventos where order_id = o.id and tipo = 'pix_chave_enviada'));
end;
$function$;

-- Registra o envio (chamado pelo front depois que o whatsapp-send devolveu sucesso).
create or replace function public.pix_direto_registrar_envio(p_order uuid, p_wa_message_id text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v_total numeric; v_ref text; v_id uuid; o public.orders%rowtype;
begin
  if not private.is_staff() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  select total into v_total from public.order_financials where order_id = p_order;
  v_ref := coalesce(private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0'));
  insert into public.pix_direto_eventos (tipo, order_id, valor, referencia, wa_message_id, por)
  values ('pix_chave_enviada', p_order, v_total, v_ref, nullif(trim(coalesce(p_wa_message_id, '')), ''), auth.uid())
  returning id into v_id;
  insert into public.order_events (order_id, kind, message)
  values (p_order, 'payment', format('Chave Pix enviada ao cliente (%s, %s).', private.brl_milhar(v_total), v_ref));
  return jsonb_build_object('ok', true, 'evento_id', v_id);
end;
$function$;

-- Confirmação do Pix direto: só admin. Idempotente (segunda chamada devolve ja_pago sem mexer em nada).
create or replace function public.pix_direto_confirmar(
  p_order uuid, p_valor numeric default null, p_referencia text default null, p_mp_payment_id text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  o public.orders%rowtype; v_total numeric; v_valor numeric; v_mp text; v_mov public.mp_movimentos%rowtype;
  v_pag uuid; v_ok boolean; v_n_fu integer := 0; v_div text; v_ref text; v_ev uuid;
begin
  if not private.is_admin() then raise exception 'Só o dono confirma Pix recebido.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if o.payment_status = 'aprovado' or exists (select 1 from public.pix_direto_eventos where order_id = p_order and tipo = 'pix_confirmado') then
    return jsonb_build_object('ok', false, 'motivo', 'ja_pago', 'order_id', p_order);
  end if;
  if o.excluido_em is not null then raise exception 'Pedido excluído não pode ser confirmado.' using errcode = 'P0001'; end if;
  select total into v_total from public.order_financials where order_id = p_order;
  if coalesce(v_total, 0) <= 0 then raise exception 'O pedido está sem valor.' using errcode = 'P0001'; end if;
  v_valor := round(coalesce(p_valor, v_total), 2);
  if v_valor <= 0 then raise exception 'Informe o valor recebido.' using errcode = 'P0001'; end if;
  v_mp := nullif(trim(coalesce(p_mp_payment_id, '')), '');

  if v_mp is not null then
    select * into v_mov from public.mp_movimentos where mp_payment_id = v_mp;
    if not found then raise exception 'Esse Pix não está no extrato do Mercado Pago.' using errcode = 'P0001'; end if;
    if v_mov.order_id is not null and v_mov.order_id <> p_order then raise exception 'Esse Pix já está ligado a outro pedido.' using errcode = 'P0001'; end if;
    if exists (select 1 from public.pagamentos where mp_payment_id = v_mp) then raise exception 'Esse Pix já foi usado em outro pagamento.' using errcode = 'P0001'; end if;
    if v_mov.tipo <> 'recebimento' or v_mov.status <> 'approved' then raise exception 'Esse movimento do extrato não é um recebimento aprovado.' using errcode = 'P0001'; end if;
    if p_valor is null then v_valor := round(v_mov.bruto, 2); end if;
  end if;
  if abs(v_valor - v_total) >= 0.01 then
    v_div := format('valor_recebido_%s_total_%s', v_valor, v_total);
  end if;

  -- método antes do caminho único: o gatilho de taxa grava 0% (pix_direto) e taxa_fonte = metodo
  update public.orders set payment_method = 'pix_direto', parcelas = null where id = p_order;
  insert into public.pagamentos (order_id, valor, status, modo, metodo, mp_payment_id, divergencia, aprovado_em)
  values (p_order, v_valor, 'aprovado', 'manual', 'pix_direto', v_mp, v_div, now())
  returning id into v_pag;
  v_ok := private.confirmar_pagamento(p_order, 'manual', 'pix_direto', v_mp, now(), v_pag);
  if not v_ok then raise exception 'Não foi possível confirmar o pagamento deste pedido.' using errcode = 'P0001'; end if;

  if v_mp is not null then
    update public.mp_movimentos set order_id = p_order, atualizado_em = now() where mp_payment_id = v_mp and order_id is null;
  end if;

  -- cancela na hora (o WF5 cancela de novo, sem efeito): pedido, orçamentos do pedido e tudo pendente do contato
  update public.followup_fila set status = 'cancelado', motivo = 'pix_direto_confirmado'
   where status = 'pendente'
     and (order_id = p_order
          or orcamento_id in (select id from public.orcamentos where order_id = p_order)
          or contact_id = o.contact_id);
  get diagnostics v_n_fu = row_count;

  v_ref := coalesce(private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0'));
  insert into public.pix_direto_eventos (tipo, order_id, valor, referencia, mp_payment_id, pagamento_id, por, detalhe)
  values ('pix_confirmado', p_order, v_valor, left(nullif(trim(coalesce(p_referencia, '')), ''), 300), v_mp, v_pag, auth.uid(),
          jsonb_build_object('total_pedido', v_total, 'divergencia', v_div, 'followups_cancelados', v_n_fu, 'orcamento', v_ref))
  returning id into v_ev;
  insert into public.order_events (order_id, kind, message)
  values (p_order, 'payment', format('Pix direto confirmado pelo dono: %s%s%s.', private.brl_milhar(v_valor),
    case when v_mp is not null then ' (extrato ' || v_mp || ')' else '' end,
    case when nullif(trim(coalesce(p_referencia, '')), '') is not null then ', ref.: ' || left(trim(p_referencia), 120) else '' end));

  return jsonb_build_object('ok', true, 'order_id', p_order, 'pagamento_id', v_pag, 'evento_id', v_ev, 'valor', v_valor,
    'divergencia', v_div, 'followups_cancelados', v_n_fu, 'referencia', v_ref);
end;
$function$;

-- Sugestões de conciliação: Pix recebido no extrato sem pedido e pedido aguardando com o mesmo valor, em data próxima.
create or replace function public.pix_direto_sugestoes(p_order uuid default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare v_dias integer; r jsonb;
begin
  if not private.is_admin() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select greatest(coalesce((value ->> 'janela_conciliacao_dias')::integer, 10), 1) into v_dias from public.app_settings where key = 'pix_direto';
  v_dias := coalesce(v_dias, 10);
  with movs as (
    select m.* from public.mp_movimentos m
     where m.tipo = 'recebimento' and m.status = 'approved' and m.metodo = 'pix' and m.modo = 'producao'
       and m.order_id is null and coalesce(m.referencia, '') !~ '^SG-[0-9]+'
       and m.data > now() - make_interval(days => v_dias)
       and not exists (select 1 from public.pagamentos p where p.mp_payment_id = m.mp_payment_id)
       and not exists (select 1 from public.orders x where x.payment_external_id = m.mp_payment_id)
       and not exists (select 1 from public.pix_direto_eventos e where e.mp_payment_id = m.mp_payment_id and e.tipo in ('pix_confirmado', 'sugestao_descartada'))
  ), cands as (
    select m.mp_payment_id, o.id as order_id, o.number, o.stage, o.created_at, c.name as cliente, c.wa_id,
           coalesce(private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0')) as ref,
           (select max(e.criado_em) from public.pix_direto_eventos e where e.order_id = o.id and e.tipo = 'pix_chave_enviada') as chave_enviada_em
      from movs m
      join public.orders o on o.payment_status not in ('aprovado', 'estornado') and o.excluido_em is null and not coalesce(o.teste, false)
                          and o.stage in ('novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento')
                          and o.created_at <= m.data + interval '1 hour'
                          and greatest(o.updated_at, o.created_at) >= m.data - make_interval(days => v_dias)
                          and (p_order is null or o.id = p_order)
      join public.order_financials f on f.order_id = o.id and abs(f.total - m.bruto) < 0.01
      left join public.contacts c on c.id = o.contact_id
  )
  select coalesce(jsonb_agg(jsonb_build_object(
           'mp_payment_id', m.mp_payment_id, 'data', m.data, 'valor', m.bruto, 'descricao', m.descricao,
           'unico', (select count(*) from cands k where k.mp_payment_id = m.mp_payment_id) = 1,
           'candidatos', (select jsonb_agg(jsonb_build_object('order_id', k.order_id, 'numero', k.number, 'referencia', k.ref,
                                 'cliente', coalesce(nullif(trim(k.cliente), ''), 'Cliente sem nome'), 'wa_id', k.wa_id, 'etapa', k.stage,
                                 'chave_enviada_em', k.chave_enviada_em)
                               order by k.chave_enviada_em desc nulls last, k.created_at desc)
                            from cands k where k.mp_payment_id = m.mp_payment_id))
         order by m.data desc), '[]'::jsonb)
    into r
    from movs m
   where exists (select 1 from cands k where k.mp_payment_id = m.mp_payment_id);
  return r;
end;
$function$;

-- Dono descarta uma sugestão (o Pix não é de pedido nenhum): some da lista, fica auditado.
create or replace function public.pix_direto_sugestao_descartar(p_mp_payment_id text, p_motivo text default null)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
begin
  if not private.is_admin() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if not exists (select 1 from public.mp_movimentos where mp_payment_id = p_mp_payment_id) then
    raise exception 'Movimento não encontrado no extrato.' using errcode = 'P0001';
  end if;
  insert into public.pix_direto_eventos (tipo, mp_payment_id, referencia, por)
  values ('sugestao_descartada', p_mp_payment_id, left(nullif(trim(coalesce(p_motivo, '')), ''), 300), auth.uid());
  return jsonb_build_object('ok', true);
end;
$function$;

revoke all on function public.pix_direto_mensagem(uuid) from public, anon;
revoke all on function public.pix_direto_registrar_envio(uuid, text) from public, anon;
revoke all on function public.pix_direto_confirmar(uuid, numeric, text, text) from public, anon;
revoke all on function public.pix_direto_sugestoes(uuid) from public, anon;
revoke all on function public.pix_direto_sugestao_descartar(text, text) from public, anon;
grant execute on function public.pix_direto_mensagem(uuid) to authenticated, service_role;
grant execute on function public.pix_direto_registrar_envio(uuid, text) to authenticated, service_role;
grant execute on function public.pix_direto_confirmar(uuid, numeric, text, text) to authenticated, service_role;
grant execute on function public.pix_direto_sugestoes(uuid) to authenticated, service_role;
grant execute on function public.pix_direto_sugestao_descartar(text, text) to authenticated, service_role;
