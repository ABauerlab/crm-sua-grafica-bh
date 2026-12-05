-- Catálogo oficial em PDF (05/12/2026): bucket público, registro de envios e travas da Laura.
-- Aditiva e idempotente. Aplicar com lock_timeout curto.
--
-- * Bucket público `catalogo` (só PDF, até 5 MB). O arquivo sobe por `catalogo-enviar` (modo publicar), que só aceita
--   bytes cujo SHA-256 bate com app_settings.catalogo.sha256: ninguém consegue trocar o catálogo por outro arquivo.
-- * `catalogo_envios`: cada envio (Inbox ou Laura), com reserva antes de falar com a Meta.
-- * `catalogo_envio_reservar`: única porta de entrada. Confere janela, opt-out, modo humano, cliente irritado,
--   negociação ativa, cenário (pedido do cliente ou despedida amigável) e o limite de 1 envio da Laura por conversa.
-- * `catalogo_envio_concluir`: marca enviado ou falhou (falha libera a reserva).
set lock_timeout = '5s';

-- ---------------------------------------------------------------- bucket e configuração
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('catalogo', 'catalogo', true, 5242880, array['application/pdf'])
on conflict (id) do update set public = true, file_size_limit = 5242880, allowed_mime_types = array['application/pdf'];

insert into public.app_settings (key, value)
values ('catalogo', jsonb_build_object(
  'arquivo', 'Catalogo_Sua_Grafica_BH.pdf',
  'sha256', 'd9bf871f1057a2473fe62de0387b9cc8d58f2270a48d7318adbe815d1a28acd8',
  'tamanho_bytes', 1781341,
  'paginas', 15,
  'legenda', 'Catálogo Sua Gráfica BH 📘 Cartões, papelaria, panfletos, adesivos, banners, embalagens, brindes e muito mais. Quando precisar de algum material, é só chamar aqui que o orçamento sai na hora.'
))
on conflict (key) do update set value = excluded.value;

-- ---------------------------------------------------------------- registro dos envios
create table if not exists public.catalogo_envios (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  contact_id uuid references public.contacts(id) on delete set null,
  origem text not null check (origem in ('inbox', 'laura')),
  cenario text not null check (cenario in ('manual', 'pedido', 'despedida')),
  status text not null default 'reservado' check (status in ('reservado', 'enviado', 'falhou')),
  enviado_por uuid,
  wa_message_id text,
  erro text,
  criado_em timestamptz not null default now(),
  concluido_em timestamptz
);
create index if not exists catalogo_envios_conversa_idx on public.catalogo_envios (conversation_id, criado_em desc);
-- Laura: no máximo 1 envio (reservado ou enviado) por conversa, garantido pelo banco
create unique index if not exists catalogo_envios_laura_unico on public.catalogo_envios (conversation_id)
  where origem = 'laura' and status in ('reservado', 'enviado');

alter table public.catalogo_envios enable row level security;
drop policy if exists catalogo_envios_ler on public.catalogo_envios;
create policy catalogo_envios_ler on public.catalogo_envios for select to authenticated using ((select private.is_staff()));
revoke insert, update, delete on public.catalogo_envios from anon, authenticated;

-- ---------------------------------------------------------------- leitura das mensagens do cliente
-- pediu o catálogo com todas as letras
create or replace function private.msg_pede_catalogo_explicito(p text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p, '') ~* '(\mcat[aá]logo|\mportf[oó]lio|\mportif[oó]lio)';
$$;

-- pergunta aberta sobre o que a gráfica faz (sem produto definido)
create or replace function private.msg_pergunta_aberta_produtos(p text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p, '') ~* '(o\s+que\s+(mais\s+)?(voc[eê]s|vcs|a\s+gr[aá]fica)\s+(faz|fazem|trabalha\w*|vende\w*|tem|t[eê]m|produz\w*|oferece\w*)|quais\s+(s[aã]o\s+)?(os\s+)?(produtos|servi[cç]os|materiais|itens)|que\s+(tipos?\s+de\s+)?(produtos|servi[cç]os|materiais)\s+(voc[eê]s|vcs)|trabalh\w+\s+com\s+o\s+qu[eê]|(manda|mostra|envia|passa)\w*\s+(\w+\s+)?(os\s+)?(produtos|op[cç][oõ]es\s+de\s+produtos|lista\s+de\s+produtos|servi[cç]os)|tudo\s+(o\s+)?que\s+(voc[eê]s|vcs)\s+(faz|fazem))';
$$;

-- cliente irritado ou reclamando: nunca mandar catálogo
create or replace function private.msg_cliente_irritado(p text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p, '') ~* '(\mreclama\w*|\mprocon\M|\mabsurd\w*|\mpalha[cç]ada|\mrid[ií]cul\w*|\mvergonha\M|\mdescaso|\mp[eé]ssimo|\mhorr[ií]vel|\mlixo\M|\mgolpe\M|\menganad\w*|\mnunca\s+mais\M|\mvou\s+(te\s+)?(processar|denunciar)|\mreembolso\M|\mdevolu[cç][aã]o\M|\mestorno\M|\mme\s+deixa\s+em\s+paz|\mpara\s+de\s+(me\s+)?(mandar|encher|chamar)|\mchato\M|\minsuport[aá]vel)';
$$;

-- pediu para não receber mais mensagens (além do PARAR que o webhook já trata)
create or replace function private.msg_pede_parar(p text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p, '') ~* '(^\s*(parar|pare|sair|stop|cancelar)\s*[.!]*\s*$|n[aã]o\s+(me\s+)?(mand|envi)\w*\s+mais|tir[ae]\w*\s+(o\s+)?meu\s+(n[uú]mero|contato)|me\s+(tira|remove|exclui)\w*\s+da\s+lista|n[aã]o\s+quero\s+(mais\s+)?receber)';
$$;

-- desistência educada por prazo, valor ou momento ("não vai dar tempo", "vou deixar pra depois", "agora não vou fechar")
create or replace function private.msg_desistencia_educada(p text) returns boolean
language sql immutable set search_path = '' as $$
  select coalesce(p, '') !~ '\?' and (
    private.msg_recusa_forte(p)
    or coalesce(p, '') ~* '(n[aã]o\s+(vai|vou|iria|ia)\s+(dar|conseguir)(\s+tempo)?|n[aã]o\s+d[aá]\s+tempo|prazo\s+(muito\s+|bem\s+)?(curto|apertado)|(deixar|deixo|deixa|fica)\s+(pra|para)\s+(depois|outra\s+(hora|vez|oportunidade)|a\s+pr[oó]xima|o\s+ano\s+que\s+vem)|agora\s+n[aã]o\s+(vou|vai|d[aá]|consigo)\s*(fechar|dar|conseguir)?|n[aã]o\s+vou\s+fechar|vou\s+(ter\s+que\s+)?deixar\s+(pra|para)|(ficou|t[aá]|est[aá])\s+(muito\s+|meio\s+|um\s+pouco\s+)?(caro|salgado|puxado|fora\s+do\s+(meu\s+)?or[cç]amento)|sem\s+verba|fica\s+pra\s+pr[oó]xima)'
  );
$$;

revoke all on function private.msg_pede_catalogo_explicito(text) from public, anon, authenticated;
revoke all on function private.msg_pergunta_aberta_produtos(text) from public, anon, authenticated;
revoke all on function private.msg_cliente_irritado(text) from public, anon, authenticated;
revoke all on function private.msg_pede_parar(text) from public, anon, authenticated;
revoke all on function private.msg_desistencia_educada(text) from public, anon, authenticated;

-- ---------------------------------------------------------------- reserva (única porta de entrada)
create or replace function public.catalogo_envio_reservar(
  p_conversation uuid,
  p_origem text,
  p_cenario text default 'manual',
  p_por uuid default null
) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_conv record;
  v_cfg jsonb;
  v_janela timestamptz;
  v_txt text;
  v_ult text;
  v_neg boolean;
  v_id uuid;
  v_prev record;
begin
  if p_origem not in ('inbox', 'laura') then
    return jsonb_build_object('ok', false, 'motivo', 'origem_invalida', 'mensagem', 'Origem inválida.');
  end if;
  if p_origem = 'inbox' then p_cenario := 'manual'; end if;
  if p_origem = 'laura' and coalesce(p_cenario, '') not in ('pedido', 'despedida') then
    return jsonb_build_object('ok', false, 'motivo', 'cenario_invalido', 'mensagem', 'Use cenario "pedido" ou "despedida".');
  end if;

  perform pg_advisory_xact_lock(hashtext('catalogo_envio:' || p_conversation::text));

  select c.id, c.contact_id, c.last_inbound_at, c.ad_window_until, c.ai_handled, c.needs_human,
         ct.wa_id, ct.marketing_consent
    into v_conv
    from public.conversations c join public.contacts ct on ct.id = c.contact_id
   where c.id = p_conversation;
  if v_conv.id is null or v_conv.wa_id is null then
    return jsonb_build_object('ok', false, 'motivo', 'conversa_nao_encontrada', 'mensagem', 'Conversa não encontrada.');
  end if;

  select value into v_cfg from public.app_settings where key = 'catalogo';
  if v_cfg is null or coalesce(v_cfg ->> 'arquivo', '') = '' then
    return jsonb_build_object('ok', false, 'motivo', 'catalogo_indisponivel', 'mensagem', 'O catálogo ainda não foi publicado.');
  end if;

  -- janela de 24 h (ou 72 h de anúncio): documento é mensagem livre
  v_janela := greatest(coalesce(v_conv.last_inbound_at + interval '24 hours', '-infinity'::timestamptz),
                       coalesce(v_conv.ad_window_until, '-infinity'::timestamptz));
  if v_janela <= now() then
    return jsonb_build_object('ok', false, 'motivo', 'janela_fechada', 'mensagem', 'Disponível apenas com a janela de atendimento aberta.');
  end if;

  -- quem pediu para parar não recebe catálogo
  if v_conv.marketing_consent = 'opted_out'
     or exists (select 1 from public.marketing_suppressions s where s.wa_id = v_conv.wa_id) then
    return jsonb_build_object('ok', false, 'motivo', 'opt_out', 'mensagem', 'Este contato pediu para não receber promoções.');
  end if;

  -- clique duplo / chamada repetida: um envio em andamento ou de agora há pouco
  select e.* into v_prev from public.catalogo_envios e
   where e.conversation_id = p_conversation and e.status in ('reservado', 'enviado')
   order by e.criado_em desc limit 1;
  if v_prev.id is not null and v_prev.criado_em > now() - interval '2 minutes' then
    return jsonb_build_object('ok', false, 'motivo', 'ja_enviando', 'mensagem', 'O catálogo acabou de ser enviado nesta conversa.');
  end if;

  if p_origem = 'laura' then
    -- 1 envio por conversa (de qualquer origem: se a equipe já mandou, a Laura não repete)
    if v_prev.id is not null then
      return jsonb_build_object('ok', false, 'motivo', 'ja_enviado', 'mensagem', 'O catálogo já foi enviado nesta conversa. Não envie de novo.');
    end if;
    if not coalesce(v_conv.ai_handled, false) or coalesce(v_conv.needs_human, false) then
      return jsonb_build_object('ok', false, 'motivo', 'modo_humano', 'mensagem', 'A conversa está com a equipe.');
    end if;

    -- o que o cliente disse por último (mensagens recebidas nos últimos 20 min, depois da última resposta nossa)
    select string_agg(coalesce(nullif(m.meta ->> 'transcricao', ''), m.body), E'\n' order by m.created_at),
           (array_agg(coalesce(nullif(m.meta ->> 'transcricao', ''), m.body) order by m.created_at desc))[1]
      into v_txt, v_ult
      from public.messages m
     where m.conversation_id = p_conversation and m.direction = 'in' and m.type in ('text', 'audio')
       and m.deleted_at is null
       and coalesce(nullif(m.meta ->> 'transcricao', ''), m.body) is not null
       and m.created_at > now() - interval '20 minutes'
       and m.created_at > coalesce((select max(o.created_at) from public.messages o
                                     where o.conversation_id = p_conversation and o.direction = 'out'),
                                   '-infinity'::timestamptz);
    if v_txt is null then
      return jsonb_build_object('ok', false, 'motivo', 'sem_mensagem_recente', 'mensagem', 'Não há mensagem recente do cliente pedindo o catálogo.');
    end if;
    if private.msg_pede_parar(v_txt) then
      return jsonb_build_object('ok', false, 'motivo', 'opt_out', 'mensagem', 'O cliente pediu para não receber mensagens.');
    end if;
    if private.msg_cliente_irritado(v_txt) then
      return jsonb_build_object('ok', false, 'motivo', 'cliente_irritado', 'mensagem', 'Cliente reclamando ou irritado: não envie catálogo.');
    end if;

    -- negociação ativa: orçamento ou pedido aberto nas últimas 72 h
    v_neg := exists (select 1 from public.orcamentos o
                      where o.conversation_id = p_conversation and not coalesce(o.teste, false)
                        and o.criado_em > now() - interval '72 hours'
                        and coalesce(o.status, '') not in ('perdido', 'expirado', 'cancelado', 'recusado', 'pago'))
          or exists (select 1 from public.orders d
                      where d.conversation_id = p_conversation and d.excluido_em is null
                        and d.stage in ('cotando', 'aguardando_pagamento', 'arte_sem_pagamento')
                        and d.updated_at > now() - interval '72 hours');

    if p_cenario = 'pedido' then
      if not (private.msg_pede_catalogo_explicito(v_txt) or private.msg_pergunta_aberta_produtos(v_txt)) then
        return jsonb_build_object('ok', false, 'motivo', 'sem_pedido_de_catalogo',
          'mensagem', 'O cliente não pediu o catálogo nem perguntou o que a gráfica faz. Siga o atendimento normal.');
      end if;
      -- em negociação, só com pedido explícito do catálogo (pergunta aberta não desvia o fechamento)
      if v_neg and not private.msg_pede_catalogo_explicito(v_txt) then
        return jsonb_build_object('ok', false, 'motivo', 'negociacao_ativa',
          'mensagem', 'Há orçamento em andamento: foque no fechamento, sem catálogo.');
      end if;
    else -- despedida
      if not private.msg_desistencia_educada(v_ult) then
        return jsonb_build_object('ok', false, 'motivo', 'sem_despedida',
          'mensagem', 'O cliente não encerrou por prazo, valor ou momento. Siga o atendimento normal.');
      end if;
    end if;
  end if;

  insert into public.catalogo_envios (conversation_id, contact_id, origem, cenario, enviado_por)
  values (p_conversation, v_conv.contact_id, p_origem, p_cenario, p_por)
  returning id into v_id;

  return jsonb_build_object('ok', true, 'id', v_id, 'wa_id', v_conv.wa_id, 'cenario', p_cenario,
    'arquivo', v_cfg ->> 'arquivo', 'media_path', 'catalogo/' || (v_cfg ->> 'arquivo'),
    'legenda', v_cfg ->> 'legenda', 'paginas', (v_cfg ->> 'paginas')::int,
    'ja_enviado_antes', v_prev.id is not null);
exception
  when unique_violation then
    return jsonb_build_object('ok', false, 'motivo', 'ja_enviado', 'mensagem', 'O catálogo já foi enviado nesta conversa. Não envie de novo.');
end;
$$;

create or replace function public.catalogo_envio_concluir(p_id uuid, p_ok boolean, p_wa_message_id text default null, p_erro text default null)
returns jsonb
language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  update public.catalogo_envios
     set status = case when p_ok then 'enviado' else 'falhou' end,
         wa_message_id = p_wa_message_id,
         erro = left(p_erro, 300),
         concluido_em = now()
   where id = p_id and status = 'reservado'
   returning status into v_status;
  if v_status is null then return jsonb_build_object('ok', false, 'motivo', 'reserva_nao_encontrada'); end if;
  if p_ok then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    select e.conversation_id, case when e.origem = 'laura' then 'ia' else 'humano' end, 'catalogo_enviado',
           jsonb_build_object('envio_id', e.id, 'origem', e.origem, 'cenario', e.cenario), 'ok', 'catalogo-enviar'
      from public.catalogo_envios e where e.id = p_id;
  end if;
  return jsonb_build_object('ok', true, 'status', v_status);
end;
$$;

revoke all on function public.catalogo_envio_reservar(uuid, text, text, uuid) from public, anon, authenticated;
revoke all on function public.catalogo_envio_concluir(uuid, boolean, text, text) from public, anon, authenticated;
grant execute on function public.catalogo_envio_reservar(uuid, text, text, uuid) to service_role;
grant execute on function public.catalogo_envio_concluir(uuid, boolean, text, text) to service_role;
