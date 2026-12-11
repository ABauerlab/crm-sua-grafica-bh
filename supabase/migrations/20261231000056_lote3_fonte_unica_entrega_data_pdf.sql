-- Lote 3 (11/12/2026): fonte única de entrega e data entre pedido, orçamento, PDF e confirmação de pagamento.
-- 1) O PDF do orçamento ligado a um pedido lê a entrega e a data do PEDIDO (o dono muda no pedido e o PDF acompanha).
-- 2) A confirmação de pagamento usa o número SG do orçamento (o mesmo do PDF) e nunca "a confirmar" quando há data:
--    coalesce(due_date do pedido, data_prevista do orçamento, calcular_prazo dos itens).
-- 3) Selo "PDF desatualizado": hash das ENTRADAS (itens, valores, cliente, entrega e data do pedido) gravado quando o PDF é gerado.
-- Aditiva e idempotente.
set lock_timeout = '5s';

alter table public.orcamentos add column if not exists pdf_entradas_hash text;

-- ---------------------------------------------------------------- previsão única do pedido
create or replace function private.pedido_previsao(p_order uuid)
returns date
language plpgsql
stable
security definer
set search_path = ''
as $$
declare v_due date; v_orc date; v_calc date; s text; pz jsonb;
begin
  select o.due_date into v_due from public.orders o where o.id = p_order;
  if v_due is not null then return v_due; end if;
  select q.data_prevista into v_orc from public.orcamentos q
   where q.order_id = p_order and q.data_prevista is not null
   order by (q.status in ('enviado', 'pago', 'aceito')) desc, q.criado_em desc limit 1;
  if v_orc is not null then return v_orc; end if;
  for s in select distinct oi.code from public.order_items oi
            where oi.order_id = p_order and oi.code is not null and oi.description !~* '^frete' loop
    begin
      pz := public.calcular_prazo(s, now(), false);
    exception when others then pz := null;
    end;
    if coalesce((pz ->> 'ok')::boolean, false) and (v_calc is null or (pz ->> 'data_pronto')::date > v_calc) then
      v_calc := (pz ->> 'data_pronto')::date;
    end if;
  end loop;
  return v_calc;
end $$;
revoke all on function private.pedido_previsao(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------- entrega do pedido no vocabulário do orçamento
create or replace function private.l3_frete_modo_do_pedido(p_metodo text)
returns text
language sql
immutable
set search_path = ''
as $$
  select case p_metodo when 'retirada' then 'retirada' when 'correios' then 'correios'
                       when 'uber' then 'uber_cliente' when 'motoboy' then 'bike_gratis' end;
$$;
revoke all on function private.l3_frete_modo_do_pedido(text) from public, anon, authenticated;

-- ---------------------------------------------------------------- hash das entradas do PDF
create or replace function private.orcamento_entradas_hash(p_orcamento uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $$
  select md5(jsonb_build_object(
    'itens', (select coalesce(jsonb_agg(jsonb_build_object('d', i.descricao, 'e', i.especificacao, 'q', i.quantidade, 's', i.sku, 'p', i.preco_unitario)
                                        order by i.criado_em, i.id), '[]'::jsonb)
                from public.orcamento_itens i where i.orcamento_id = q.id),
    'exib', q.itens_exibicao, 'sub', q.subtotal, 'total', q.total, 'desc', q.desconto_valor,
    'arte', jsonb_build_array(q.arte_modo, q.arte_valor), 'frete', jsonb_build_array(q.frete_modo, q.frete_valor),
    'cliente', (select c.name from public.contacts c where c.id = q.contact_id),
    'pedido', (select jsonb_build_array(o.delivery_method, o.due_date) from public.orders o where o.id = q.order_id),
    'cenarios', (select coalesce(jsonb_agg(jsonb_build_array(c.sku, c.quantidade, c.preco_total) order by c.grupo_opcao, c.ordem), '[]'::jsonb)
                   from public.orcamento_cenarios c where c.orcamento_id = q.id)
  )::text)
  from public.orcamentos q where q.id = p_orcamento;
$$;
revoke all on function private.orcamento_entradas_hash(uuid) from public, anon, authenticated;

create or replace function private.orcamento_pdf_entradas_trg()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if new.pdf_hash is distinct from old.pdf_hash or new.pdf_gerado_em is distinct from old.pdf_gerado_em then
    new.pdf_entradas_hash := private.orcamento_entradas_hash(new.id);
  end if;
  return new;
exception when others then
  raise warning 'orcamento_pdf_entradas_trg falhou: %', sqlerrm;
  return new;
end $$;
revoke all on function private.orcamento_pdf_entradas_trg() from public, anon, authenticated;

drop trigger if exists orcamentos_pdf_entradas on public.orcamentos;
create trigger orcamentos_pdf_entradas before update of pdf_hash, pdf_gerado_em on public.orcamentos
  for each row execute function private.orcamento_pdf_entradas_trg();

-- Situação do PDF para a tela (staff). Sem hash gravado (PDF antigo) não acusa nada.
create or replace function public.orcamento_pdf_situacao(p_orcamentos uuid[])
returns table(orcamento_id uuid, tem_pdf boolean, desatualizado boolean, gerado_em timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select q.id, q.pdf_path is not null,
         q.pdf_path is not null and q.pdf_entradas_hash is not null
           and q.pdf_entradas_hash is distinct from private.orcamento_entradas_hash(q.id),
         q.pdf_gerado_em
    from public.orcamentos q
   where private.is_staff() and q.id = any (p_orcamentos);
$$;
revoke all on function public.orcamento_pdf_situacao(uuid[]) from public, anon;
grant execute on function public.orcamento_pdf_situacao(uuid[]) to authenticated, service_role;

-- PDFs já gerados: marca as entradas atuais como base (daqui para frente o selo acusa mudanças)
update public.orcamentos q set pdf_entradas_hash = private.orcamento_entradas_hash(q.id)
 where q.pdf_path is not null and q.pdf_entradas_hash is null
   and q.criado_em > now() - interval '60 days';

-- ---------------------------------------------------------------- PDF lê entrega e data do pedido
do $$
begin
  if to_regprocedure('private.orcamento_documento_pre_l3(uuid)') is null then
    alter function public.orcamento_documento(uuid) rename to orcamento_documento_pre_l3;
    alter function public.orcamento_documento_pre_l3(uuid) set schema private;
  end if;
end $$;
revoke all on function private.orcamento_documento_pre_l3(uuid) from public, anon, authenticated;

create or replace function public.orcamento_documento(p_orcamento uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare base jsonb; o public.orders%rowtype; v_modo text; v_mudou boolean := false; v_sem jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  base := private.orcamento_documento_pre_l3(p_orcamento);
  if base is null then return null; end if;
  select x.* into o from public.orders x join public.orcamentos q on q.order_id = x.id where q.id = p_orcamento;
  if not found then return base; end if;
  v_modo := private.l3_frete_modo_do_pedido(o.delivery_method);
  if v_modo is not null and v_modo is distinct from base #>> '{frete,modo}' then
    base := jsonb_set(base, '{frete,modo}', to_jsonb(v_modo)); v_mudou := true;
  end if;
  if o.due_date is not null and o.due_date::text is distinct from base ->> 'data_prevista' then
    base := base || jsonb_build_object('data_prevista', o.due_date, 'prazo_frase', null); v_mudou := true;
  end if;
  if not v_mudou then return base; end if;
  -- só muda o hash quando o pedido trouxe algo diferente (o resto dos PDFs não é regerado à toa)
  v_sem := base - 'hash' - 'vencido' - 'status';
  return v_sem || jsonb_build_object('hash', md5(v_sem::text), 'vencido', base -> 'vencido', 'status', base -> 'status');
end $$;
revoke all on function public.orcamento_documento(uuid) from public, anon;
grant execute on function public.orcamento_documento(uuid) to authenticated, service_role;

-- ---------------------------------------------------------------- confirmação de pagamento: número SG do orçamento e data real
do $$
begin
  if to_regprocedure('private.pagamento_pos_reservar_msg_pre_l3(uuid)') is null then
    alter function public.pagamento_pos_reservar_msg(uuid) rename to pagamento_pos_reservar_msg_pre_l3;
    alter function public.pagamento_pos_reservar_msg_pre_l3(uuid) set schema private;
  end if;
end $$;
revoke all on function private.pagamento_pos_reservar_msg_pre_l3(uuid) from public, anon, authenticated;

create or replace function public.pagamento_pos_reservar_msg(p_order uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare r jsonb; v_prev date;
begin
  r := private.pagamento_pos_reservar_msg_pre_l3(p_order);
  if coalesce((r ->> 'enviar')::boolean, false) then
    v_prev := private.pedido_previsao(p_order);
    r := r || jsonb_build_object(
      'pedido', coalesce(private.orcamento_numero_do_pedido(p_order), r ->> 'pedido'),
      'pedido_interno', r ->> 'pedido',
      'previsao', coalesce(to_char(v_prev, 'DD/MM'), r ->> 'previsao'));
  end if;
  return r;
end $$;
revoke all on function public.pagamento_pos_reservar_msg(uuid) from public, anon, authenticated;
grant execute on function public.pagamento_pos_reservar_msg(uuid) to service_role;
