-- Botão "Pix direto" do operador: em vez da chave manual (que faz bancos como o Santander mostrarem "Alerta de golpe!"),
-- a mensagem leva o link /pagar do pedido, onde o cliente gera o Pix Copia e Cola oficial do Mercado Pago (baixa automática).
-- Aditiva e idempotente. A conciliação de Pix que já caiu pela chave (pix_direto_sugestoes/confirmar) segue como está.
set lock_timeout = '5s';

create or replace function public.pix_direto_mensagem(p_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  o public.orders%rowtype; c public.contacts%rowtype; cv public.conversations%rowtype;
  v_total numeric; v_ref text; v_nome text; v_texto text; v_ate timestamptz; v_aberta boolean; v_link text;
begin
  if not private.is_staff() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order;
  if not found or o.excluido_em is not null then raise exception 'Pedido não encontrado.' using errcode = 'P0001'; end if;
  if o.payment_status = 'aprovado' then raise exception 'Este pedido já está pago.' using errcode = 'P0001'; end if;
  select total into v_total from public.order_financials where order_id = p_order;
  if coalesce(v_total, 0) <= 0 then raise exception 'O pedido está sem valor. Inclua os itens antes de enviar o link de pagamento.' using errcode = 'P0001'; end if;
  if coalesce(o.checkout_token, '') = '' then raise exception 'Este pedido ainda não tem link de pagamento.' using errcode = 'P0001'; end if;
  select * into c from public.contacts where id = o.contact_id;
  select * into cv from public.conversations where id = o.conversation_id;
  v_ref := coalesce(private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0'));
  v_nome := nullif(split_part(trim(coalesce(c.name, '')), ' ', 1), '');
  v_link := 'https://suagraficabh.com.br/pagar/' || o.checkout_token;
  v_texto := format(E'%s Segue o link para pagar o seu pedido %s no Pix (ou no cartão em até 2x sem juros):\n\n%s\n\nValor: %s\n\nÉ só abrir, tocar em Gerar Pix e copiar o código no app do seu banco. Quando for confirmar, vai aparecer 58.481.181 João Victor Bauer Rocha Gomes (CNPJ 58.481.181/0001-03), que é a Sua Gráfica BH. A confirmação é automática, não precisa mandar comprovante. Se tiver qualquer dificuldade pra abrir, me chama aqui. Combinado?',
    case when v_nome is null then 'Oi!' else 'Oi, ' || v_nome || '!' end, v_ref, v_link, private.brl_milhar(v_total));
  v_texto := private.saudacao_corrigir(v_texto, c.name);
  v_ate := greatest(cv.last_inbound_at + interval '24 hours', cv.ad_window_until);
  v_aberta := v_ate is not null and v_ate > now();
  return jsonb_build_object(
    'order_id', o.id, 'conversation_id', o.conversation_id, 'referencia', v_ref, 'valor', v_total,
    'link', v_link, 'texto', v_texto, 'janela_aberta', coalesce(v_aberta, false), 'janela_ate', v_ate,
    'ultimo_envio', (select max(criado_em) from public.pix_direto_eventos where order_id = o.id and tipo = 'pix_chave_enviada'));
end;
$function$;
revoke all on function public.pix_direto_mensagem(uuid) from public, anon;
grant execute on function public.pix_direto_mensagem(uuid) to authenticated, service_role;

-- O registro do envio fala em link (o tipo de evento segue pix_chave_enviada, usado pela conciliação)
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
  values (p_order, 'payment', format('Link de pagamento (Pix) enviado ao cliente (%s, %s).', private.brl_milhar(v_total), v_ref));
  return jsonb_build_object('ok', true, 'evento_id', v_id);
end;
$function$;
revoke all on function public.pix_direto_registrar_envio(uuid, text) from public, anon;
grant execute on function public.pix_direto_registrar_envio(uuid, text) to authenticated, service_role;

-- Resposta rápida /pix sem a chave manual
update public.quick_replies
   set title = 'Pix pelo link',
       body = E'Pra pagar no Pix é só abrir o link do seu pedido, tocar em Gerar Pix e copiar o código no app do seu banco. A confirmação é automática, não precisa mandar comprovante. Se tiver qualquer dificuldade pra abrir, me chama aqui.'
 where shortcut = 'pix' and body ~* 'pagamento@';
