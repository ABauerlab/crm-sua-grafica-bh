-- Prompt 3 (01/12/2026): a ferramenta gerar_link_pagamento (a Laura cola o link na conversa) também não reenvia o link do
-- checkout se ele JÁ foi enviado ao cliente e o cliente não pediu de novo nem mudou nada. Fail-open. Aditiva e idempotente.
create or replace function public.orcamento_link_permitido(p_orcamento uuid) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o record; v_token text; v_enviado timestamptz; v_pediu boolean;
begin
  select id, conversation_id, order_id into o from public.orcamentos where id = p_orcamento;
  if not found or o.conversation_id is null or o.order_id is null then return jsonb_build_object('permitido', true); end if;
  select checkout_token into v_token from public.orders where id = o.order_id;
  if v_token is null then return jsonb_build_object('permitido', true); end if;
  select max(m.created_at) into v_enviado from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'out' and m.created_at > now() - interval '48 hours'
     and position(v_token in coalesce(m.body, '')) > 0;
  if v_enviado is null then return jsonb_build_object('permitido', true); end if;
  select exists (
    select 1 from public.messages m
     where m.conversation_id = o.conversation_id and m.direction = 'in' and m.created_at > v_enviado
       -- imagem, arquivo e vídeo são questão de arte e NÃO mudam orçamento nem link; áudio só vale pelo texto transcrito ("[áudio] ...")
       and m.type in ('text', 'audio') and coalesce(m.body, '') ~* '(\y(link|reenvi|manda|envia|novamente|erro|boleto|parcel|mud|troc|alter|outr|diferent|aument|diminu|tamanho|papel|acabament|quant|unidade|valor|pre[cç]o|desconto)\w*|de novo|\d+\s*(un|unid|unidades|mil|milheiro|cm|mm|x)\y|n[aã]o (abre|abriu|consegui|aparece))'
  ) into v_pediu;
  if v_pediu then return jsonb_build_object('permitido', true); end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'envio_link_bloqueado',
            jsonb_build_object('orcamento', p_orcamento, 'motivo', 'cliente_nao_pediu_link'), 'bloqueado', 'public.orcamento_link_permitido');
  return jsonb_build_object('permitido', false, 'motivo', 'link_ja_enviado');
end;
$$;
revoke all on function public.orcamento_link_permitido(uuid) from public, anon, authenticated;
grant execute on function public.orcamento_link_permitido(uuid) to service_role;
