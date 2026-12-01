-- Prompt 3 (01/12/2026): o orçamento pode ser criado à vontade, mas um SEGUNDO PDF e um SEGUNDO link só saem se o cliente
-- pediu algo depois do orçamento anterior (mudança de produto, tamanho, quantidade, valor, link ou arquivo). Caso Gabe:
-- ele disse "vou passar pra minha esposa" e a Laura mandou outro orçamento e outro link por conta própria.
-- Fail-open: qualquer dúvida libera o envio (o comportamento antigo). Aditiva e idempotente.
create or replace function public.orcamento_envio_permitido(p_orcamento uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o record; v_prev timestamptz; v_prev_num text; v_pediu boolean;
begin
  select id, conversation_id, pdf_enviado_em into o from public.orcamentos where id = p_orcamento;
  if not found or o.conversation_id is null or o.pdf_enviado_em is not null then
    return jsonb_build_object('permitido', true);
  end if;
  select x.pdf_enviado_em, x.numero into v_prev, v_prev_num
    from public.orcamentos x
   where x.conversation_id = o.conversation_id and x.id <> o.id and x.pdf_enviado_em is not null
     and x.pdf_enviado_em > now() - interval '48 hours' and x.status not in ('pago', 'cancelado', 'perdido')
   order by x.pdf_enviado_em desc limit 1;
  if v_prev is null then return jsonb_build_object('permitido', true); end if;
  select exists (
    select 1 from public.messages m
     where m.conversation_id = o.conversation_id and m.direction = 'in' and m.created_at > v_prev
       -- imagem, arquivo e vídeo são questão de arte e NÃO mudam orçamento nem link; áudio só vale pelo texto transcrito ("[áudio] ...")
       and m.type in ('text', 'audio') and coalesce(m.body, '') ~* '(\d|\y(mud|troc|alter|outr|diferent|aument|diminu|menos|mais|tamanho|papel|acabament|lamina|verniz|colorid|frente|verso|quant|unidade|milheiro|or[cç]amento|link|pdf|valor|pre[cç]o|desconto|reenvi|novamente|quero|queria|prefiro|consegue|tem como|ao inv[eé]s|em vez)\w*|de novo|pode ser|d[aá] pra)'
  ) into v_pediu;
  if v_pediu then return jsonb_build_object('permitido', true); end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'envio_orcamento_bloqueado',
            jsonb_build_object('orcamento', p_orcamento, 'anterior', v_prev_num, 'motivo', 'cliente_nao_pediu'), 'bloqueado', 'public.orcamento_envio_permitido');
  return jsonb_build_object('permitido', false, 'motivo', 'cliente_nao_pediu', 'orcamento_anterior', v_prev_num);
end;
$$;
revoke all on function public.orcamento_envio_permitido(uuid) from public, anon, authenticated;
grant execute on function public.orcamento_envio_permitido(uuid) to service_role;
