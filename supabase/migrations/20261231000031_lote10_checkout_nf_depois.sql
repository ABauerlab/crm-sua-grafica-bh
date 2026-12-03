-- Lote 10 (03/12/2026): checkout /pagar mobile-first, Pix liberado antes de e-mail e CPF.
-- Os dados da nota fiscal (nome, e-mail, CPF/CNPJ) passam a ser opcionais antes do pagamento e podem ser
-- enviados DEPOIS do pagamento confirmado, na tela de sucesso. checkout_salvar_dados (usada antes de pagar,
-- tudo obrigatório) continua igual; esta função nova aceita campos parciais e também pedido já pago.
-- Aditiva e idempotente (create or replace + grants).
set lock_timeout = '3s';

create or replace function public.checkout_salvar_nota(p_token text, p_nome text, p_email text, p_documento text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  o public.orders%rowtype;
  v_nome text := left(btrim(coalesce(p_nome, '')), 120);
  v_email text := lower(btrim(coalesce(p_email, '')));
  v_doc text := regexp_replace(coalesce(p_documento, ''), '\D', '', 'g');
  c public.contacts%rowtype;
begin
  o := private.checkout_pedido(p_token);
  if o.id is null then return jsonb_build_object('ok', false, 'erro', 'link_invalido'); end if;
  if o.cancelado_em is not null or o.excluido_em is not null then return jsonb_build_object('ok', false, 'erro', 'pedido_cancelado'); end if;
  if (select count(*) from public.checkout_eventos where order_id = o.id and tipo in ('dados_salvos', 'nf_dados_salvos') and criado_em > now() - interval '10 minutes') >= 12 then
    return jsonb_build_object('ok', false, 'erro', 'muitas_tentativas');
  end if;
  if v_nome = '' and v_email = '' and v_doc = '' then return jsonb_build_object('ok', false, 'erro', 'nada_para_salvar'); end if;
  if v_nome <> '' and length(v_nome) < 3 then return jsonb_build_object('ok', false, 'erro', 'nome_invalido'); end if;
  if v_email <> '' and (v_email !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' or length(v_email) > 160) then return jsonb_build_object('ok', false, 'erro', 'email_invalido'); end if;
  if v_doc <> '' and length(v_doc) not in (11, 14) then return jsonb_build_object('ok', false, 'erro', 'documento_invalido'); end if;

  -- Só grava o que veio; o que o cliente deixou em branco continua como estava
  update public.contacts set
    name = case when v_nome <> '' then v_nome else name end,
    email = case when v_email <> '' then v_email else email end,
    document = case when v_doc <> '' then v_doc else document end
   where id = o.contact_id
   returning * into c;

  -- Nota fiscal é padrão em todo pedido: guarda os dados no PRÓPRIO pedido deste link (não só no mais recente do contato)
  update public.orders set dados_fiscais = coalesce(dados_fiscais, '{}'::jsonb) || jsonb_strip_nulls(jsonb_build_object(
      'nome', coalesce(nullif(btrim(c.company), ''), c.name), 'documento', nullif(btrim(c.document), ''), 'email', nullif(btrim(c.email), ''),
      'atualizado_em', now(), 'origem', 'checkout'))
   where id = o.id;

  perform private.checkout_evento(o.id, 'nf_dados_salvos', jsonb_build_object('pos_pagamento', o.payment_status = 'aprovado'));
  return jsonb_build_object('ok', true);
end;
$function$;

revoke all on function public.checkout_salvar_nota(text, text, text, text) from public, anon, authenticated;
grant execute on function public.checkout_salvar_nota(text, text, text, text) to service_role;

comment on function public.checkout_salvar_nota(text, text, text, text) is
  'Lote 10: dados da NF no checkout /pagar (parciais, antes ou depois do pagamento). Só service role, via checkout-dados (acao nota).';
