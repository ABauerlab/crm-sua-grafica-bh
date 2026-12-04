-- Lote Extra 2 (03/12/2026): operação sem erro.
--   1. Frete pago sincronizado em orders (delivery_method, delivery_service, delivery_fee, delivery_address) + etapa "Pronto p/ Envio"
--      separada de "Pronto p/ Retirada" e nenhum aviso de retirada na Praça Sete para pedido com envio.
--   2. Várias artes no mesmo pedido (order_art_previews ganha grupo, rótulo, ordem e remoção), aprovadas no MESMO /pagar/<token>.
--   3. Pedido manual rápido sem SKU (cliente + título ou valor), vincular SKU depois e edição de custo/venda só do dono, auditada.
-- Aditiva e idempotente: colunas "if not exists", restrições recriadas com a lista ampliada, funções novas "create or replace" e
-- trechos de funções existentes trocados só quando a âncora existe (blocos guardados).
set lock_timeout = '3s';

-- =====================================================================================================================
-- 1. FRETE / ENVIO
-- =====================================================================================================================
alter table public.orders add column if not exists delivery_service text;
alter table public.orders add column if not exists delivery_origem text;
comment on column public.orders.delivery_service is 'Serviço de envio pago ou combinado (SEDEX, PAC, Correios, Motoboy, Entrega por aplicativo). Só informativo.';
comment on column public.orders.delivery_origem is 'De onde veio a entrega: item (linha de frete), orcamento, checkout, manual ou padrao.';
comment on column public.orders.delivery_fee is 'Valor do frete (informativo). O frete já entra no total como item "Frete ..."; nunca somar de novo.';

alter table public.orders drop constraint if exists orders_delivery_method_check;
alter table public.orders add constraint orders_delivery_method_check
  check (delivery_method = any (array['retirada', 'uber', 'correios', 'motoboy']));
alter table public.orders drop constraint if exists orders_delivery_origem_check;
alter table public.orders add constraint orders_delivery_origem_check
  check (delivery_origem is null or delivery_origem = any (array['item', 'orcamento', 'checkout', 'manual', 'padrao']));
alter table public.orders drop constraint if exists orders_stage_check;
alter table public.orders add constraint orders_stage_check
  check (stage = any (array['novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'pago', 'arte', 'prova', 'producao',
                            'pronto', 'pronto_envio', 'entregue', 'recompra', 'perdido']));

-- Endereço completo do contato numa linha só (para copiar em 1 clique). Null se não houver nada.
create or replace function private.pedido_endereco_envio(p_contact uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select nullif(concat_ws(' - ',
           coalesce(nullif(concat_ws(', ', nullif(btrim(c.logradouro), ''), nullif(btrim(c.numero), ''), nullif(btrim(c.complemento), '')), ''),
                    nullif(btrim(c.address), '')),
           nullif(btrim(c.bairro), ''),
           nullif(concat_ws('/', nullif(btrim(c.municipio), ''), nullif(upper(btrim(c.uf)), '')), ''),
           case when length(regexp_replace(coalesce(c.cep, ''), '\D', '', 'g')) = 8
                then 'CEP ' || substr(regexp_replace(c.cep, '\D', '', 'g'), 1, 5) || '-' || substr(regexp_replace(c.cep, '\D', '', 'g'), 6) end), '')
    from public.contacts c where c.id = p_contact
$$;
revoke all on function private.pedido_endereco_envio(uuid) from public, anon, authenticated;

-- Serviço a partir da descrição da linha de frete ("Frete Correios SEDEX · prazo de 3 dias úteis").
create or replace function private.frete_servico_da_descricao(p text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p ~* 'aplicativo' then 'Entrega por aplicativo'
    when p ~* 'sedex' then 'SEDEX'
    when p ~* '\mpac\M' then 'PAC'
    when p ~* 'mini' then 'Mini Envios'
    when p ~* 'jadlog' then 'Jadlog'
    when p ~* 'loggi' then 'Loggi'
    when p ~* 'motoboy' then 'Motoboy'
    else 'Correios' end
$$;
revoke all on function private.frete_servico_da_descricao(text) from public, anon, authenticated;

-- Fonte única da entrega do pedido: linha de frete (vence sempre) > escolha do checkout/manual > orçamento > retirada.
-- Só grava quando algo muda. O valor é informativo: o frete já está no total como item.
create or replace function private.pedido_entrega_sincronizar(p_order uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
declare
  o public.orders%rowtype; fr record; oc public.orcamentos%rowtype;
  v_met text; v_srv text; v_fee numeric; v_org text; v_end text;
begin
  select * into o from public.orders where id = p_order;
  if not found then return; end if;

  select i.description, sum(i.qty * i.unit_price) as valor into fr
    from public.order_items i where i.order_id = p_order and i.description ~* '^frete'
   group by i.description, i.created_at order by i.created_at desc limit 1;

  if fr.description is not null then
    v_srv := private.frete_servico_da_descricao(fr.description);
    v_met := case when v_srv = 'Entrega por aplicativo' then 'uber' when v_srv = 'Motoboy' then 'motoboy' else 'correios' end;
    v_fee := coalesce(fr.valor, 0); v_org := 'item';
  elsif o.delivery_origem in ('checkout', 'manual') and o.delivery_method is not null then
    v_met := o.delivery_method; v_srv := o.delivery_service; v_fee := coalesce(o.delivery_fee, 0); v_org := o.delivery_origem;
    if v_met = 'correios' then v_met := 'retirada'; v_srv := null; v_fee := 0; end if; -- linha de frete removida: não há mais envio pago
  else
    select * into oc from public.orcamentos q where q.order_id = p_order order by q.criado_em desc limit 1;
    if oc.id is not null and oc.frete_modo = 'correios' then
      v_met := 'correios'; v_fee := coalesce(oc.frete_valor, 0); v_org := 'orcamento';
      select upper(c.servico) into v_srv from public.frete_cotacoes c where c.id = oc.frete_cotacao_id;
      v_srv := coalesce(v_srv, 'Correios');
    elsif oc.id is not null and oc.frete_modo = 'uber_cliente' then
      v_met := 'uber'; v_srv := 'Entrega por aplicativo'; v_fee := 0; v_org := 'orcamento';
    elsif oc.id is not null and oc.frete_modo = 'bike_gratis' then
      v_met := 'motoboy'; v_srv := 'Motoboy (entrega grátis)'; v_fee := 0; v_org := 'orcamento';
    else
      v_met := 'retirada'; v_srv := null; v_fee := 0; v_org := case when oc.id is not null then 'orcamento' else 'padrao' end;
    end if;
  end if;

  v_end := o.delivery_address;
  if v_met <> 'retirada' and nullif(btrim(coalesce(v_end, '')), '') is null then
    v_end := private.pedido_endereco_envio(o.contact_id);
  end if;

  if (o.delivery_method, o.delivery_service, coalesce(o.delivery_fee, 0), o.delivery_address, o.delivery_origem)
     is distinct from (v_met, v_srv, v_fee, v_end, v_org) then
    update public.orders set delivery_method = v_met, delivery_service = v_srv, delivery_fee = v_fee, delivery_address = v_end, delivery_origem = v_org
     where id = p_order;
  end if;
end
$$;
revoke all on function private.pedido_entrega_sincronizar(uuid) from public, anon, authenticated;

-- Gatilhos que mantêm a entrega em dia: linha de frete, criação/pagamento/etapa do pedido e o orçamento ligado.
create or replace function private.order_items_entrega_sync()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (tg_op <> 'DELETE' and new.description ~* '^frete') or (tg_op <> 'INSERT' and old.description ~* '^frete') then
    perform private.pedido_entrega_sincronizar(coalesce(new.order_id, old.order_id));
  end if;
  return null;
end
$$;
drop trigger if exists order_items_entrega_sync on public.order_items;
create trigger order_items_entrega_sync after insert or update or delete on public.order_items
  for each row execute function private.order_items_entrega_sync();

create or replace function private.orders_entrega_sync()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  perform private.pedido_entrega_sincronizar(new.id);
  return null;
end
$$;
drop trigger if exists orders_entrega_sync_ins on public.orders;
create trigger orders_entrega_sync_ins after insert on public.orders
  for each row execute function private.orders_entrega_sync();
drop trigger if exists orders_entrega_sync_upd on public.orders;
create trigger orders_entrega_sync_upd after update of payment_status, stage, contact_id on public.orders
  for each row when (new.payment_status is distinct from old.payment_status or new.stage is distinct from old.stage or new.contact_id is distinct from old.contact_id)
  execute function private.orders_entrega_sync();

create or replace function private.orcamentos_entrega_sync()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.order_id is not null then perform private.pedido_entrega_sincronizar(new.order_id); end if;
  return null;
end
$$;
drop trigger if exists orcamentos_entrega_sync on public.orcamentos;
create trigger orcamentos_entrega_sync after update of order_id, frete_modo, frete_valor on public.orcamentos
  for each row execute function private.orcamentos_entrega_sync();

-- Roteamento: "Pronto" com envio (correios, aplicativo, motoboy) vai para "Pronto p/ Envio"; retirada fica em "Pronto" (p/ Retirada).
-- Nome com "a_" para rodar antes dos outros gatilhos BEFORE (todos já enxergam a etapa certa).
create or replace function private.orders_pronto_rota()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.stage = 'pronto' and coalesce(new.delivery_method, 'retirada') <> 'retirada' then
    new.stage := 'pronto_envio';
  elsif new.stage = 'pronto_envio' and coalesce(new.delivery_method, 'retirada') = 'retirada' then
    new.stage := 'pronto';
  end if;
  return new;
end
$$;
revoke all on function private.orders_pronto_rota() from public, anon, authenticated;
drop trigger if exists orders_a_pronto_rota on public.orders;
create trigger orders_a_pronto_rota before insert or update on public.orders
  for each row execute function private.orders_pronto_rota();

-- Limite de horas da etapa nova no Kanban (só cria se não existir)
update public.app_settings
   set value = jsonb_set(value, '{stage_limit_hours,pronto_envio}', '48'::jsonb, true)
 where key = 'kanban' and value ? 'stage_limit_hours' and not (value -> 'stage_limit_hours' ? 'pronto_envio');

-- Checkout: a escolha do cliente (Correios, aplicativo, entrega grátis ou retirada) vira a entrega do pedido.
do $mig$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'checkout_definir_frete_lx2') then
    alter function public.checkout_definir_frete(text, numeric, text, integer, text, jsonb) set schema private;
    alter function private.checkout_definir_frete(text, numeric, text, integer, text, jsonb) rename to checkout_definir_frete_lx2;
  end if;
end
$mig$;
revoke all on function private.checkout_definir_frete_lx2(text, numeric, text, integer, text, jsonb) from public, anon, authenticated;

create or replace function public.checkout_definir_frete(p_token text, p_valor numeric, p_nome text, p_prazo_dias integer, p_cep text, p_endereco jsonb default '{}'::jsonb)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r jsonb; o public.orders%rowtype; v_met text; v_srv text;
begin
  r := private.checkout_definir_frete_lx2(p_token, p_valor, p_nome, p_prazo_dias, p_cep, p_endereco);
  if coalesce((r ->> 'ok')::boolean, false) then
    o := private.checkout_pedido(p_token);
    v_met := case when coalesce(p_nome, '') ~* 'aplicativo' then 'uber'
                  when coalesce(p_valor, 0) > 0 then 'correios'
                  when coalesce(p_nome, '') ~* 'gr[aá]tis' then 'motoboy'
                  else 'retirada' end;
    v_srv := case v_met when 'uber' then 'Entrega por aplicativo' when 'motoboy' then 'Motoboy (entrega grátis)'
                        when 'correios' then private.frete_servico_da_descricao(coalesce(p_nome, '')) end;
    if o.id is not null then
      update public.orders set delivery_method = v_met, delivery_service = v_srv, delivery_origem = 'checkout',
             delivery_fee = case when v_met = 'correios' then p_valor else 0 end,
             delivery_address = case when v_met = 'retirada' then delivery_address else coalesce(nullif(btrim(coalesce(delivery_address, '')), ''), private.pedido_endereco_envio(contact_id)) end
       where id = o.id;
      perform private.pedido_entrega_sincronizar(o.id);
    end if;
  end if;
  return r;
end
$$;
revoke all on function public.checkout_definir_frete(text, numeric, text, integer, text, jsonb) from public, anon, authenticated;
grant execute on function public.checkout_definir_frete(text, numeric, text, integer, text, jsonb) to service_role;

-- Dono muda a entrega no pedido (método, serviço, endereço, rastreio). Fica como "manual" e não é sobrescrito pelo orçamento.
create or replace function public.pedido_definir_entrega(p_order uuid, p_metodo text, p_servico text default null, p_endereco text default null, p_rastreio text default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare o public.orders%rowtype;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'pedido_inexistente'); end if;
  if p_metodo is not null and p_metodo not in ('retirada', 'uber', 'correios', 'motoboy') then
    return jsonb_build_object('ok', false, 'erro', 'metodo_invalido', 'mensagem', 'Escolha retirada, Correios, motoboy ou aplicativo.');
  end if;
  update public.orders set
    delivery_method = coalesce(p_metodo, delivery_method),
    delivery_service = case when p_metodo = 'retirada' then null when p_servico is not null then nullif(left(btrim(p_servico), 60), '') else delivery_service end,
    delivery_address = case when p_endereco is not null then nullif(left(btrim(p_endereco), 400), '') else delivery_address end,
    delivery_tracking = case when p_rastreio is not null then nullif(left(btrim(p_rastreio), 300), '') else delivery_tracking end,
    delivery_origem = case when p_metodo is not null and not exists (select 1 from public.order_items i where i.order_id = o.id and i.description ~* '^frete') then 'manual' else delivery_origem end
  where id = o.id;
  perform private.pedido_entrega_sincronizar(o.id);
  insert into public.order_events (order_id, kind, message) values (o.id, 'delivery',
    concat_ws(' · ', 'Entrega atualizada no pedido',
      case when p_metodo is not null then 'método: ' || p_metodo end,
      case when p_rastreio is not null then 'rastreio: ' || coalesce(nullif(btrim(p_rastreio), ''), '(apagado)') end));
  select * into o from public.orders where id = p_order;
  return jsonb_build_object('ok', true, 'delivery_method', o.delivery_method, 'delivery_service', o.delivery_service,
    'delivery_fee', o.delivery_fee, 'delivery_address', o.delivery_address, 'delivery_tracking', o.delivery_tracking, 'stage', o.stage);
end
$$;
revoke all on function public.pedido_definir_entrega(uuid, text, text, text, text) from public, anon;
grant execute on function public.pedido_definir_entrega(uuid, text, text, text, text) to authenticated;

-- Aviso automático de "pronto para retirada" nunca sai para pedido com envio (frete pago, aplicativo ou motoboy).
do $mig$
declare d text;
begin
  select pg_get_functiondef('public.pedido_definir_subestatus(uuid, text, text)'::regprocedure) into d;
  if position('lx2_envio' in d) = 0 then
    if position($q$if p_sub = 'pronto_retirada' and o.delivery_method = 'uber' then$q$ in d) = 0 then raise exception 'âncora de pedido_definir_subestatus não encontrada'; end if;
    execute replace(d, $q$if p_sub = 'pronto_retirada' and o.delivery_method = 'uber' then$q$,
      $q$if p_sub = 'pronto_retirada' and coalesce(o.delivery_method, 'retirada') <> 'retirada' then /* lx2_envio */$q$);
  end if;

  select pg_get_functiondef('public.pedido_aviso_montar(uuid, timestamptz)'::regprocedure) into d;
  if position('lx2_envio' in d) = 0 then
    if position($q$if a.tipo = 'pronto_retirada' then$q$ in d) = 0 then raise exception 'âncora de pedido_aviso_montar não encontrada'; end if;
    execute replace(d, $q$if a.tipo = 'pronto_retirada' then$q$, $q$if a.tipo = 'pronto_retirada' and coalesce(o.delivery_method, 'retirada') <> 'retirada' then /* lx2_envio */
    update public.pedido_avisos set status = 'pulado', erro = 'pedido_com_envio' where id = a.id and status <> 'enviado';
    return jsonb_build_object('ok', false, 'acao', 'pular', 'motivo', 'pedido_com_envio');
  end if;
  if a.tipo = 'pronto_retirada' then$q$);
  end if;

  select pg_get_functiondef('public.pedido_aviso_resultado(uuid, boolean, text, text, text, boolean, timestamptz)'::regprocedure) into d;
  if position('lx2_pulado' in d) = 0 then
    if position($q$if a.status = 'enviado' then return jsonb_build_object('ok', true, 'ja_registrado', true); end if;$q$ in d) = 0 then raise exception 'âncora de pedido_aviso_resultado não encontrada'; end if;
    execute replace(d, $q$if a.status = 'enviado' then return jsonb_build_object('ok', true, 'ja_registrado', true); end if;$q$,
      $q$if a.status = 'enviado' then return jsonb_build_object('ok', true, 'ja_registrado', true); end if;
  if a.status = 'pulado' and a.erro = 'pedido_com_envio' then return jsonb_build_object('ok', true, 'status', 'pulado'); end if; /* lx2_pulado */$q$);
  end if;

  -- etapa nova nas listas de etapas que exigem item / que já saíram do funil
  select pg_get_functiondef('private.orders_bloquear_sem_itens()'::regprocedure) into d;
  if position('pronto_envio' in d) = 0 then
    if position($q$'producao', 'pronto', 'entregue')$q$ in d) = 0 then raise exception 'âncora de orders_bloquear_sem_itens não encontrada'; end if;
    execute replace(d, $q$'producao', 'pronto', 'entregue')$q$, $q$'producao', 'pronto', 'pronto_envio', 'entregue')$q$);
  end if;

  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'public' and p.proname = 'alertas_varredura' limit 1;
  if d is not null and position('pronto_envio' in d) = 0 and position($q$'entregue', 'pronto')$q$ in d) > 0 then
    execute replace(d, $q$'entregue', 'pronto')$q$, $q$'entregue', 'pronto', 'pronto_envio')$q$);
  end if;
end
$mig$;

-- Backfill: todos os pedidos passam pela mesma regra (fica 'retirada' quando não há frete).
do $mig$
declare r record;
begin
  for r in select id from public.orders loop
    perform private.pedido_entrega_sincronizar(r.id);
  end loop;
end
$mig$;

-- =====================================================================================================================
-- 2. VÁRIAS ARTES NO MESMO PEDIDO
-- =====================================================================================================================
alter table public.order_art_previews add column if not exists grupo smallint not null default 1;
alter table public.order_art_previews add column if not exists rotulo text;
alter table public.order_art_previews add column if not exists ordem smallint not null default 1;
alter table public.order_art_previews add column if not exists order_item_id uuid references public.order_items(id) on delete set null;
alter table public.order_art_previews add column if not exists removida_em timestamptz;
alter table public.order_art_previews drop constraint if exists order_art_previews_rotulo_tamanho;
alter table public.order_art_previews add constraint order_art_previews_rotulo_tamanho check (rotulo is null or char_length(rotulo) <= 60);
create index if not exists order_art_previews_grupo_idx on public.order_art_previews (order_id, grupo, version desc);
comment on column public.order_art_previews.grupo is 'Arte do pedido (1, 2, 3...). Cada grupo tem as suas versões; vale a última versão não removida.';

-- Artes ativas do pedido: a última versão de cada grupo que não foi removida, na ordem de exibição.
create or replace function private.arte_previas_ativas(p_order uuid)
returns setof public.order_art_previews
language sql
stable
security definer
set search_path = ''
as $$
  select * from (
    select distinct on (p.grupo) p.* from public.order_art_previews p
     where p.order_id = p_order and p.removida_em is null
     order by p.grupo, p.version desc) x
  order by x.ordem, x.grupo
$$;
revoke all on function private.arte_previas_ativas(uuid) from public, anon, authenticated;

-- Publica uma arte nova (p_grupo null) ou uma nova versão de uma arte (p_grupo = número). Usa a mesma publicação de sempre
-- (trava de lucro, etapa e link único do pedido) e depois marca grupo, rótulo, ordem e item.
create or replace function public.arte_previa_publicar_grupo(p_order uuid, p_paginas jsonb, p_original_path text, p_filename text,
  p_grupo integer default null, p_rotulo text default null, p_item uuid default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r jsonb; v_grupo int; v_ant public.order_art_previews%rowtype; v_rot text := nullif(left(btrim(coalesce(p_rotulo, '')), 60), ''); v_tinha_aprovada boolean;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_item is not null and not exists (select 1 from public.order_items i where i.id = p_item and i.order_id = p_order) then
    return jsonb_build_object('ok', false, 'erro', 'item_invalido');
  end if;
  if p_grupo is null then
    select coalesce(max(grupo), 0) + 1 into v_grupo from public.order_art_previews where order_id = p_order;
  else
    v_grupo := p_grupo;
    select * into v_ant from public.order_art_previews where order_id = p_order and grupo = p_grupo and removida_em is null order by version desc limit 1;
    if v_ant.id is null and exists (select 1 from public.order_art_previews where order_id = p_order and removida_em is null) then
      return jsonb_build_object('ok', false, 'erro', 'grupo_invalido', 'mensagem', 'Esta arte não existe mais no pedido. Atualize a tela.');
    end if;
  end if;
  select exists (select 1 from private.arte_previas_ativas(p_order) a where a.approved_at is not null) into v_tinha_aprovada;
  r := public.arte_previa_publicar(p_order, p_paginas, p_original_path, p_filename);
  if not coalesce((r ->> 'ok')::boolean, false) then return r; end if;
  update public.order_art_previews set grupo = v_grupo,
         rotulo = coalesce(v_rot, v_ant.rotulo),
         ordem = coalesce(v_ant.ordem, v_grupo),
         order_item_id = coalesce(p_item, v_ant.order_item_id)
   where order_id = p_order and version = (r ->> 'versao')::int;
  -- arte nova ou nova versão depois de uma aprovação: o pedido volta a esperar a aprovação de todas
  update public.orders set art_status = 'enviada' where id = p_order and art_status = 'aprovada' and stage in ('novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'prova');
  return r || jsonb_build_object('grupo', v_grupo, 'rotulo', coalesce(v_rot, v_ant.rotulo),
    'artes', (select count(*) from private.arte_previas_ativas(p_order)), 'tinha_aprovada', v_tinha_aprovada);
end
$$;
revoke all on function public.arte_previa_publicar_grupo(uuid, jsonb, text, text, integer, text, uuid) from public, anon;
grant execute on function public.arte_previa_publicar_grupo(uuid, jsonb, text, text, integer, text, uuid) to authenticated;

-- Remove uma arte do pedido (todas as versões do grupo saem do checkout). Nunca apaga arquivo nem histórico.
create or replace function public.arte_previa_remover(p_order uuid, p_grupo integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare o public.orders%rowtype; v_n int; v_pend int; v_rot text;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order and excluido_em is null for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'pedido_inexistente'); end if;
  if o.stage not in ('novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento', 'pago', 'arte', 'prova') then
    return jsonb_build_object('ok', false, 'erro', 'etapa_invalida', 'mensagem', 'Depois da produção a arte não sai mais do pedido.');
  end if;
  select max(rotulo) into v_rot from public.order_art_previews where order_id = p_order and grupo = p_grupo;
  update public.order_art_previews set removida_em = now() where order_id = p_order and grupo = p_grupo and removida_em is null;
  get diagnostics v_n = row_count;
  if v_n = 0 then return jsonb_build_object('ok', false, 'erro', 'grupo_invalido'); end if;
  select count(*) filter (where approved_at is null), count(*) into v_pend, v_n from private.arte_previas_ativas(p_order);
  if v_n > 0 and v_pend = 0 then
    update public.orders set art_status = 'aprovada' where id = p_order and art_status <> 'aprovada';
  end if;
  insert into public.order_events (order_id, kind, message)
    values (p_order, 'art', 'Arte ' || coalesce('"' || v_rot || '"', p_grupo::text) || ' removida do checkout');
  return jsonb_build_object('ok', true, 'artes', v_n, 'pendentes', v_pend);
end
$$;
revoke all on function public.arte_previa_remover(uuid, integer) from public, anon;
grant execute on function public.arte_previa_remover(uuid, integer) to authenticated;

-- Rótulo e ordem de uma arte (ex.: "Cartão de Visita", "Panfleto A5").
create or replace function public.arte_previa_rotular(p_order uuid, p_grupo integer, p_rotulo text, p_ordem integer default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare v_n int;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  update public.order_art_previews set rotulo = nullif(left(btrim(coalesce(p_rotulo, '')), 60), ''),
         ordem = coalesce(greatest(1, least(p_ordem, 99))::smallint, ordem)
   where order_id = p_order and grupo = p_grupo;
  get diagnostics v_n = row_count;
  if v_n = 0 then return jsonb_build_object('ok', false, 'erro', 'grupo_invalido'); end if;
  return jsonb_build_object('ok', true);
end
$$;
revoke all on function public.arte_previa_rotular(uuid, integer, text, integer) from public, anon;
grant execute on function public.arte_previa_rotular(uuid, integer, text, integer) to authenticated;

-- Checkout: devolve TODAS as artes ativas em "previas" e mantém "previa" (a primeira ainda não aprovada, senão a primeira).
create or replace function public.checkout_carregar(p_token text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r jsonb; o public.orders%rowtype; v_lista jsonb; v_prim jsonb;
begin
  r := public.checkout_carregar_pre_previa(p_token);
  if not coalesce((r ->> 'ok')::boolean, false) then return r; end if;
  o := private.checkout_pedido(p_token);
  if o.id is not null and private.checkout_preco_travado(o.id) then
    r := r || jsonb_build_object('preco_travado', true, 'quantidades', '[]'::jsonb, 'sugestoes', '[]'::jsonb);
  else
    r := r || jsonb_build_object('preco_travado', false);
  end if;
  if o.id is null then
    select x.* into o from public.orders x where x.checkout_token = p_token limit 1;
  end if;
  if o.id is null then return r; end if;
  select coalesce(jsonb_agg(jsonb_build_object('grupo', a.grupo, 'rotulo', a.rotulo, 'versao', a.version, 'aprovada', a.approved_at is not null,
           'aprovada_em', a.approved_at, 'paginas', a.pages) order by a.ordem, a.grupo), '[]'::jsonb)
    into v_lista from private.arte_previas_ativas(o.id) a;
  if jsonb_array_length(v_lista) = 0 then return r; end if;
  select t.e into v_prim from jsonb_array_elements(v_lista) with ordinality t(e, n) order by (t.e ->> 'aprovada')::boolean, t.n limit 1;
  return r || jsonb_build_object('previa', v_prim, 'previas', v_lista,
    'artes_pendentes', (select count(*) from jsonb_array_elements(v_lista) e where not (e ->> 'aprovada')::boolean));
end
$$;

-- Aprovação por arte: vale a última versão do grupo; o pedido só fica "arte aprovada" quando TODAS estão aprovadas.
create or replace function public.checkout_aprovar_arte(p_token text, p_versao integer)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare o record; v public.order_art_previews%rowtype; v_pend int; v_total int;
begin
  select * into o from public.orders where checkout_token = p_token and excluido_em is null;
  if not found then return jsonb_build_object('ok', false, 'erro', 'link_invalido'); end if;
  if not exists (select 1 from public.order_art_previews where order_id = o.id and removida_em is null) then
    return jsonb_build_object('ok', false, 'erro', 'sem_previa');
  end if;
  select * into v from public.order_art_previews where order_id = o.id and version = p_versao;
  if v.id is null or v.removida_em is not null
     or exists (select 1 from public.order_art_previews x where x.order_id = o.id and x.grupo = v.grupo and x.version > v.version and x.removida_em is null) then
    return jsonb_build_object('ok', false, 'erro', 'versao_desatualizada', 'mensagem', 'A arte foi atualizada. Confira a nova versão antes de aprovar.');
  end if;
  if v.approved_at is null then
    update public.order_art_previews set approved_at = now() where id = v.id;
    insert into public.order_events (order_id, kind, message) values (o.id, 'art',
      'Cliente aprovou a prévia da arte' || coalesce(' "' || v.rotulo || '"', '') || ' v' || v.version || ' no checkout');
  end if;
  select count(*) filter (where approved_at is null), count(*) into v_pend, v_total from private.arte_previas_ativas(o.id);
  if v_pend = 0 then
    update public.orders set art_status = 'aprovada' where id = o.id and art_status <> 'aprovada';
  end if;
  return jsonb_build_object('ok', true, 'versao', v.version, 'ja_aprovada', v.approved_at is not null,
    'todas_aprovadas', v_pend = 0, 'faltam', v_pend, 'artes', v_total);
end
$$;

-- =====================================================================================================================
-- 3. PEDIDO MANUAL RÁPIDO, SKU DEPOIS E EDIÇÃO AUDITADA DE CUSTO/VENDA
-- =====================================================================================================================
create table if not exists public.pedido_item_valores_log (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders(id) on delete cascade,
  order_item_id uuid,
  sku text,
  acao text not null check (acao in ('editar', 'vincular_sku', 'pedido_rapido')),
  preco_antes numeric, preco_depois numeric,
  custo_antes numeric, custo_depois numeric,
  qtd integer,
  motivo text,
  usuario uuid default auth.uid(),
  criado_em timestamptz not null default now()
);
create index if not exists pedido_item_valores_log_order on public.pedido_item_valores_log (order_id, criado_em desc);
alter table public.pedido_item_valores_log enable row level security;
revoke all on public.pedido_item_valores_log from anon, authenticated;
grant select on public.pedido_item_valores_log to authenticated;
drop policy if exists pedido_item_valores_log_select on public.pedido_item_valores_log;
create policy pedido_item_valores_log_select on public.pedido_item_valores_log for select to authenticated using (private.is_admin());

-- Custo e preço do item: só o dono (admin) muda pelo CRM; toda mudança fica registrada e o preço digitado trava o /pagar.
create or replace function private.order_items_valores_guarda()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') = 'authenticated'
     and (new.unit_cost is distinct from old.unit_cost or new.unit_price is distinct from old.unit_price)
     and not private.is_admin() then
    raise exception 'Só o dono edita custo e preço de venda do item.' using errcode = '42501';
  end if;
  return new;
end
$$;
revoke all on function private.order_items_valores_guarda() from public, anon, authenticated;
drop trigger if exists order_items_valores_guarda on public.order_items;
create trigger order_items_valores_guarda before update of unit_cost, unit_price on public.order_items
  for each row execute function private.order_items_valores_guarda();

create or replace function private.order_items_valores_auditar()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if coalesce(auth.role(), '') = 'authenticated'
     and (new.unit_cost is distinct from old.unit_cost or new.unit_price is distinct from old.unit_price) then
    insert into public.pedido_item_valores_log (order_id, order_item_id, sku, acao, preco_antes, preco_depois, custo_antes, custo_depois, qtd, motivo)
    values (new.order_id, new.id, new.code, coalesce(nullif(current_setting('gbh.valor_acao', true), ''), 'editar'),
            old.unit_price, new.unit_price, old.unit_cost, new.unit_cost, new.qty, nullif(current_setting('gbh.valor_motivo', true), ''));
    if new.unit_price is distinct from old.unit_price and coalesce(new.checkout_extra, false) = false then
      update public.orders set price_override_reason = 'Preço editado à mão no pedido pelo dono'
       where id = new.order_id and nullif(btrim(coalesce(price_override_reason, '')), '') is null;
    end if;
  end if;
  return null;
end
$$;
revoke all on function private.order_items_valores_auditar() from public, anon, authenticated;
drop trigger if exists order_items_valores_auditar on public.order_items;
create trigger order_items_valores_auditar after update of unit_cost, unit_price on public.order_items
  for each row execute function private.order_items_valores_auditar();

-- Pedido com valor R$ 0,00 também não avança (protege contra card fantasma, inclusive o pedido rápido sem valor).
do $mig$
declare d text;
begin
  select pg_get_functiondef('private.orders_bloquear_sem_itens()'::regprocedure) into d;
  if position('lx2_valor_zero' in d) = 0 then
    if position($q$  return new;
end $function$$q$ in d) = 0 then raise exception 'âncora final de orders_bloquear_sem_itens não encontrada'; end if;
    execute replace(d, $q$  return new;
end $function$$q$, $q$  if new.stage is distinct from old.stage
     and new.stage in ('aguardando_pagamento', 'pago', 'arte', 'prova', 'producao', 'pronto', 'pronto_envio', 'entregue')
     and not coalesce(new.teste, false) and not coalesce(new.payment_manual, false) and new.payment_status <> 'aprovado'
     and coalesce((select sum(i.qty * i.unit_price) from public.order_items i where i.order_id = new.id), 0) <= 0 then /* lx2_valor_zero */
    raise exception 'Pedido com valor R$ 0,00 não pode avançar. Informe o valor ou vincule o SKU do catálogo.' using errcode = 'P0001';
  end if;
  return new;
end $function$$q$);
  end if;
end
$mig$;

-- Pedido manual rápido: cliente + título ou valor, sem SKU. Só o dono pelo CRM (a IA e o servidor não chamam).
create or replace function public.pedido_manual_rapido(p_contact uuid, p_titulo text, p_valor numeric default null, p_custo numeric default null)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  pr public.parametros_comerciais%rowtype; v_tit text := nullif(left(btrim(coalesce(p_titulo, '')), 120), '');
  v_valor numeric := round(coalesce(p_valor, 0), 2); v_custo numeric := round(greatest(coalesce(p_custo, 0), 0), 2);
  v_fee numeric; v_conv uuid; v_order uuid; v_num bigint; v_item uuid;
begin
  if coalesce(auth.role(), '') <> 'authenticated' or not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if not exists (select 1 from public.contacts where id = p_contact) then return jsonb_build_object('ok', false, 'erro', 'contato_inexistente'); end if;
  if v_tit is null and v_valor <= 0 then
    return jsonb_build_object('ok', false, 'erro', 'informe_titulo_ou_valor', 'mensagem', 'Informe o que é o pedido ou o valor combinado.');
  end if;
  if v_valor < 0 or v_valor > 1000000 then return jsonb_build_object('ok', false, 'erro', 'valor_invalido'); end if;
  if v_custo > 0 and not private.is_admin() then return jsonb_build_object('ok', false, 'erro', 'sem_permissao_custo'); end if;
  select * into pr from public.parametros_comerciais where id = 1;
  v_fee := coalesce((private.taxa_pagamento(null) ->> 'pct')::numeric, 0);
  if v_valor > 0 and v_custo > 0 and round(v_valor * (1 - (pr.imposto_pct + v_fee) / 100), 2) < v_custo then
    return jsonb_build_object('ok', false, 'erro', 'prejuizo', 'mensagem', 'Com esse custo o pedido daria prejuízo. Aumente o valor.',
      'piso_duro', round(v_custo / (1 - (pr.imposto_pct + v_fee) / 100), 2));
  end if;
  select id into v_conv from public.conversations where contact_id = p_contact limit 1;
  insert into public.orders (contact_id, conversation_id, title, stage, tax_pct, payment_fee_pct, delivery_method, delivery_origem, price_override_reason, notes)
  values (p_contact, v_conv, coalesce(v_tit, 'Pedido manual'), 'novo', pr.imposto_pct, v_fee, 'retirada', 'padrao',
          case when v_valor > 0 then 'Pedido manual rápido: valor combinado com o cliente' end,
          'Pedido manual rápido (sem SKU). Vincule o SKU do catálogo na aba Itens antes da produção.')
  returning id, number into v_order, v_num;
  perform set_config('gbh.preco_aprovado', 'on', true);
  insert into public.order_items (order_id, code, fora_catalogo, description, qty, unit_cost, unit_price)
  values (v_order, null, true, coalesce(v_tit, 'Item manual'), 1, v_custo, v_valor) returning id into v_item;
  perform set_config('gbh.preco_aprovado', 'off', true);
  insert into public.pedido_item_valores_log (order_id, order_item_id, acao, preco_depois, custo_depois, qtd, motivo)
  values (v_order, v_item, 'pedido_rapido', v_valor, v_custo, 1, 'Pedido manual rápido');
  insert into public.order_events (order_id, kind, message)
  values (v_order, 'note', 'Pedido manual rápido criado no CRM (sem SKU' || case when v_valor > 0 then ', valor combinado ' || private.brl(v_valor) else ', sem valor ainda' end || ').');
  return jsonb_build_object('ok', true, 'order_id', v_order, 'numero', v_num, 'item_id', v_item);
end
$$;
revoke all on function public.pedido_manual_rapido(uuid, text, numeric, numeric) from public, anon;
grant execute on function public.pedido_manual_rapido(uuid, text, numeric, numeric) to authenticated;

-- Vincula um SKU do catálogo a um item (manual ou não): puxa produto, custo, prazo e preço sugerido (calcular_preco) e mostra a margem.
-- p_simular = true só devolve a sugestão. Pedido pago nunca muda de preço. Abaixo do piso duro (prejuízo) é recusado.
create or replace function public.pedido_item_vincular_sku(p_item uuid, p_sku text, p_usar_preco_sugerido boolean default null, p_simular boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  it public.order_items%rowtype; o public.orders%rowtype; c public.catalogo%rowtype; pr public.parametros_comerciais%rowtype;
  calc jsonb; v_sug numeric; v_usar boolean; v_preco numeric; v_custo numeric; v_desc text; v_liq numeric; v_pago boolean; v_pct numeric;
begin
  if not private.is_admin() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into it from public.order_items where id = p_item for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'item_inexistente'); end if;
  select * into o from public.orders where id = it.order_id;
  select * into c from public.catalogo where sku = upper(btrim(coalesce(p_sku, ''))) and active limit 1;
  if c.id is null then return jsonb_build_object('ok', false, 'erro', 'sku_nao_encontrado', 'mensagem', 'SKU não encontrado no catálogo ativo.'); end if;
  select * into pr from public.parametros_comerciais where id = 1;
  calc := public.calcular_preco(c.sku, 1, '{}'::jsonb);
  v_sug := case when coalesce((calc ->> 'ok')::boolean, false) then (calc ->> 'preco_total')::numeric end;
  v_pago := o.payment_status = 'aprovado' or coalesce(o.payment_manual, false);
  v_usar := not v_pago and v_sug is not null and coalesce(p_usar_preco_sugerido, it.unit_price <= 0);
  v_preco := case when v_usar then v_sug else it.unit_price end;
  v_custo := coalesce(c.custo, 0);
  v_pct := coalesce(o.tax_pct, pr.imposto_pct) + coalesce(o.payment_fee_pct, 0);
  v_liq := round(v_preco * it.qty * (1 - v_pct / 100) - v_custo * it.qty, 2);
  v_desc := btrim(regexp_replace(concat_ws(' ', c.categoria, c.descricao, c.cores, case when c.tamanho_mm is not null and c.tamanho_mm !~* '^0\s*x\s*0$' then c.tamanho_mm end,
                                 '(' || coalesce(c.quantidade, 1) || ' un)'), '\s+', ' ', 'g'));
  if p_simular then
    return jsonb_build_object('ok', true, 'simulacao', true, 'sku', c.sku, 'produto', v_desc, 'custo', v_custo, 'preco_sugerido', v_sug,
      'preco_aplicado', v_preco, 'usa_sugerido', v_usar, 'prazo_dias_uteis', c.prazo_dias_uteis, 'lucro_liquido', v_liq,
      'margem_pct', case when v_preco > 0 then round(v_liq / (v_preco * it.qty) * 100, 1) end, 'pago', v_pago,
      'piso', calc -> 'piso', 'prejuizo', v_preco > 0 and v_liq < 0);
  end if;
  if v_preco > 0 and v_liq < 0 then
    return jsonb_build_object('ok', false, 'erro', 'prejuizo', 'mensagem', 'Com o custo deste SKU o preço atual daria prejuízo. Use o preço sugerido ou aumente o valor.',
      'preco_sugerido', v_sug, 'custo', v_custo);
  end if;
  perform set_config('gbh.valor_acao', 'vincular_sku', true);
  perform set_config('gbh.valor_motivo', 'SKU ' || c.sku || ' vinculado' || case when v_usar then ' com o preço sugerido' else ' mantendo o preço' end, true);
  perform set_config('gbh.preco_aprovado', 'on', true);
  update public.order_items set code = c.sku, fora_catalogo = false, description = coalesce(nullif(v_desc, ''), description),
         unit_cost = v_custo, unit_price = v_preco, lead_days = c.prazo_dias_uteis
   where id = it.id;
  perform set_config('gbh.preco_aprovado', 'off', true);
  perform set_config('gbh.valor_acao', '', true);
  perform set_config('gbh.valor_motivo', '', true);
  insert into public.order_events (order_id, kind, message) values (it.order_id, 'price',
    'SKU ' || c.sku || ' vinculado ao item' || case when v_usar then ' (preço sugerido ' || private.brl(v_preco) || ')' else ' (preço mantido ' || private.brl(v_preco) || ')' end);
  return jsonb_build_object('ok', true, 'sku', c.sku, 'produto', v_desc, 'custo', v_custo, 'preco_aplicado', v_preco, 'usa_sugerido', v_usar,
    'prazo_dias_uteis', c.prazo_dias_uteis, 'lucro_liquido', v_liq);
end
$$;
revoke all on function public.pedido_item_vincular_sku(uuid, text, boolean, boolean) from public, anon;
grant execute on function public.pedido_item_vincular_sku(uuid, text, boolean, boolean) to authenticated;

-- Edição livre de custo e venda do item (só o dono), com motivo opcional, recálculo e auditoria. Nunca com prejuízo.
create or replace function public.pedido_item_editar_valores(p_item uuid, p_preco numeric, p_custo numeric, p_motivo text default null, p_simular boolean default false)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare it public.order_items%rowtype; o public.orders%rowtype; v_pct numeric; v_liq numeric; v_tot numeric;
begin
  if not private.is_admin() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into it from public.order_items where id = p_item for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'item_inexistente'); end if;
  select * into o from public.orders where id = it.order_id;
  if p_preco is null or p_preco < 0 or p_custo is null or p_custo < 0 then return jsonb_build_object('ok', false, 'erro', 'valor_invalido'); end if;
  if (o.payment_status = 'aprovado' or coalesce(o.payment_manual, false)) and round(p_preco, 2) <> it.unit_price then
    return jsonb_build_object('ok', false, 'erro', 'pedido_pago', 'mensagem', 'Pedido pago: o preço de venda não muda mais (o custo pode ser corrigido).');
  end if;
  v_pct := coalesce(o.tax_pct, 0) + coalesce(o.payment_fee_pct, 0);
  v_tot := round(p_preco * it.qty, 2);
  v_liq := round(v_tot * (1 - coalesce(o.discount_pct, 0) / 100) * (1 - v_pct / 100) - p_custo * it.qty, 2);
  if p_simular then
    return jsonb_build_object('ok', true, 'simulacao', true, 'total_linha', v_tot, 'lucro_liquido', v_liq,
      'margem_pct', case when v_tot > 0 then round(v_liq / v_tot * 100, 1) end, 'prejuizo', v_tot > 0 and v_liq < 0);
  end if;
  if v_tot > 0 and v_liq < 0 and not coalesce(it.checkout_extra, false) then
    return jsonb_build_object('ok', false, 'erro', 'prejuizo', 'mensagem', 'Com esse custo e esse preço o item daria prejuízo.', 'lucro_liquido', v_liq);
  end if;
  perform set_config('gbh.valor_acao', 'editar', true);
  perform set_config('gbh.valor_motivo', coalesce(nullif(left(btrim(coalesce(p_motivo, '')), 300), ''), 'Edição de custo/venda no pedido'), true);
  perform set_config('gbh.preco_aprovado', 'on', true);
  update public.order_items set unit_price = round(p_preco, 2), unit_cost = round(p_custo, 2) where id = it.id;
  perform set_config('gbh.preco_aprovado', 'off', true);
  perform set_config('gbh.valor_acao', '', true);
  perform set_config('gbh.valor_motivo', '', true);
  insert into public.order_events (order_id, kind, message) values (it.order_id, 'price',
    'Dono editou o item: venda ' || private.brl(it.unit_price) || ' → ' || private.brl(round(p_preco, 2)) || ', custo ' || private.brl(it.unit_cost) || ' → ' || private.brl(round(p_custo, 2))
    || coalesce(' (' || nullif(btrim(coalesce(p_motivo, '')), '') || ')', ''));
  return jsonb_build_object('ok', true, 'total_linha', v_tot, 'lucro_liquido', v_liq, 'margem_pct', case when v_tot > 0 then round(v_liq / v_tot * 100, 1) end);
end
$$;
revoke all on function public.pedido_item_editar_valores(uuid, numeric, numeric, text, boolean) from public, anon;
grant execute on function public.pedido_item_editar_valores(uuid, numeric, numeric, text, boolean) to authenticated;
