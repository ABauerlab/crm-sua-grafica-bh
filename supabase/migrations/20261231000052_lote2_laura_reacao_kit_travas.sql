-- Lote 2 (11/12/2026): Laura que responde, cobra o preço certo e mostra o produto certo.
-- Aditiva e idempotente. Funções públicas que ganham regra nova viram invólucros: a versão anterior é movida
-- para private.*_pre_l2 (uma única vez) e a nova chama a anterior.
--  1. Reação, figurinha etc. nunca substituem o texto do cliente (debounce, rodada e retomada).
--  2. Rajada: bolha com pergunta é pulada quando o cliente já mandou mensagem nova depois do primeiro envio.
--  3. Preço oficial de kit e anúncio: anúncio órfão mapeado + alerta, buscar_produto devolve o kit promocional,
--     a trava aceita o preço do kit/anúncio e barra a soma dos itens avulsos do kit.
--  4. Valor oferecido x orçamento: só ofertas da Laura, item a item, e orientação humana posterior vale mais.
--  5. Saída: soft_only de pergunta sai sem a pergunta; "a confirmar" sem chamar o dono e prazo de SKU antigo
--     depois de mudança humana são barrados com orientação; frase neutra variada.
--  6. Arte só depois do "de acordo" com pedido, prazo e valor (arte_sem_pagamento_abrir).
--  7. Catálogo de despedida determinístico (fila + agendamento).
--  8. Lembrete humano (sem "Olá, você.") e produto pelo nome do kit / descrição do orçamento.
--  9. Contexto: orientação humana recente, edição manual do pedido e nota fiscal antes/depois do pagamento.

set lock_timeout = '10s';

-- ---------------------------------------------------------------------------------------------------------
-- 0. Auxiliares
-- ---------------------------------------------------------------------------------------------------------
create or replace function private.l2_tipo_processavel(p_tipo text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_tipo, '') in ('text', 'audio', 'image', 'document')
$$;

create or replace function private.l2_msg_humana_substantiva(p text)
returns boolean language sql immutable set search_path to '' as $$
  select length(coalesce(p, '')) >= 25 and p ~* ('(r\$\s*\d|\m[0-3]?\d/[01]?\d\M|\d+\s*(un\M|unid|p[cç]s?\M|cm\M|mm\M|x\s*\d)'
    || '|\mprazo|dias?\s+[uú]teis|segunda|ter[cç]a|quarta|quinta|sexta|s[aá]bado|amanh[aã]|fica\s+pront|pront[oa]\s+(na|no|at[eé]|em|dia|para|pra)'
    || '|no\s+lugar|em\s+vez|\mtroc|\mmud(a|ar|ei|amos|ando)\M|\malter|outr[oa]\s+(papel|produto|modelo|formato|tamanho|op[cç][aã]o|material)|desconto|\mvalor)')
$$;

-- Orientação humana ativa: depois da última oferta da Laura (até 24 h), mensagens substantivas da equipe nas
-- últimas 6 h, ou edição manual do pedido/orçamento. Mensagem curta de acompanhamento ("vou ver aqui") não conta.
create or replace function private.l2_orientacao_humana(p_conv uuid, p_ref timestamptz default now())
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare v_oferta timestamptz; v_msgs jsonb; v_desde timestamptz; v_edit timestamptz;
begin
  select max(m.created_at) into v_oferta from public.messages m
   where m.conversation_id = p_conv and m.direction = 'out' and m.sent_by is null and m.template_name is null
     and m.deleted_at is null and m.created_at <= p_ref and m.created_at > p_ref - interval '24 hours'
     and (cardinality(private.valores_citados(m.body)) > 0 or m.body ~ '\m[0-3]?\d/[01]?\d\M');
  select coalesce(jsonb_agg(jsonb_build_object('em', t.created_at, 'texto', left(t.body, 400)) order by t.created_at), '[]'::jsonb),
         min(t.created_at)
    into v_msgs, v_desde
    from (select m.created_at, m.body from public.messages m
           where m.conversation_id = p_conv and m.direction = 'out' and m.sent_by is not null and m.type = 'text'
             and m.deleted_at is null and m.created_at <= p_ref and m.created_at > p_ref - interval '6 hours'
             and m.created_at > coalesce(v_oferta, '-infinity'::timestamptz)
             and private.l2_msg_humana_substantiva(m.body)
           order by m.created_at desc limit 6) t;
  select nullif(c.collected_data ->> 'dono_editou_pedido_em', '')::timestamptz into v_edit
    from public.conversations c where c.id = p_conv;
  if v_edit is not null and (v_edit > p_ref or v_edit < p_ref - interval '6 hours') then v_edit := null; end if;
  if v_edit is not null then v_desde := least(coalesce(v_desde, v_edit), v_edit); end if;
  return jsonb_build_object('ativa', v_desde is not null, 'desde', v_desde, 'mensagens', v_msgs, 'pedido_editado_em', v_edit);
end $$;

create or replace function private.l2_regex_a_confirmar()
returns text language sql immutable set search_path to '' as $$
  select '((vou|vamos|irei|iremos|preciso|deixa\s+eu|deixe-me)\s+(ver|verificar|confirmar|checar|consultar|conferir|alinhar|falar|conversar)\s+((isso|aqui|certinho|direitinho|rapidinho)\s+)?(com|junto\s+(a|ao|à))\s+(a\s+|o\s+)?(nossa\s+|nosso\s+|meu\s+|minha\s+)?(produ[cç][aã]o|dono|respons[aá]vel|gr[aá]fica|setor|gerente|gestor|jo[aã]o|f[aá]brica|equipe(?!\s+de\s+arte)|time(?!\s+de\s+arte))'
      || '|j[aá]\s+(avisei|acionei|chamei|passei|encaminhei)\s+(pro|pra|para\s+o|para\s+a|ao|à|o|a)\s+(nosso\s+|nossa\s+)?(respons[aá]vel|dono|produ[cç][aã]o|setor)'
      || '|(prazo|valor|data|pre[cç]o|entrega|frete|previs[aã]o)\s+((fica|ficam|est[aá]|segue)\s+)?a\s+confirmar'
      || '|vou\s+confirmar\s+(e|com)\s+.{0,40}te\s+(falo|retorno|aviso|respondo|passo))'
$$;

create or replace function private.l2_datas_texto(p text)
returns text[] language sql immutable set search_path to '' as $$
  select coalesce(array_agg(distinct lpad(split_part(x[1], '/', 1), 2, '0') || '/' || lpad(split_part(x[1], '/', 2), 2, '0')), '{}')
    from regexp_matches(coalesce(p, ''), '\m([0-3]?\d/[01]?\d)\M', 'g') x
$$;

-- Prazo de SKU fora do pedido vigente: só com orientação humana ativa. Data "antiga" = data_prevista de
-- orçamento criado antes da orientação; vale qualquer data vigente (pedido aberto, orçamento novo, data do evento,
-- datas ditas pelo cliente ou pela equipe nas últimas 6 h).
create or replace function private.l2_trava_prazo_fora(p_conv uuid, p_texto text, p_ref timestamptz default now())
returns text[] language plpgsql stable security definer set search_path to '' as $$
declare v_or jsonb := private.l2_orientacao_humana(p_conv, p_ref); v_desde timestamptz; v_txt text[]; v_old text[]; v_ok text[];
begin
  if not coalesce((v_or ->> 'ativa')::boolean, false) then return '{}'; end if;
  v_desde := (v_or ->> 'desde')::timestamptz;
  v_txt := private.l2_datas_texto(p_texto);
  if cardinality(v_txt) = 0 then return '{}'; end if;
  select coalesce(array_agg(distinct to_char(q.data_prevista, 'DD/MM')), '{}') into v_old
    from public.orcamentos q where q.conversation_id = p_conv and q.data_prevista is not null
     and q.criado_em < v_desde and q.criado_em > p_ref - interval '7 days';
  select coalesce(array_agg(distinct d), '{}') into v_ok from (
    select to_char(o.due_date, 'DD/MM') d from public.orders o
     where o.conversation_id = p_conv and o.excluido_em is null and o.due_date is not null
       and (o.updated_at >= v_desde or o.created_at >= v_desde)
    union all select to_char(q.data_prevista, 'DD/MM') from public.orcamentos q
     where q.conversation_id = p_conv and q.criado_em >= v_desde and q.data_prevista is not null
    union all select to_char(q.data_evento, 'DD/MM') from public.orcamentos q
     where q.conversation_id = p_conv and q.data_evento is not null and q.criado_em > p_ref - interval '7 days'
    union all select unnest(private.l2_datas_texto(m.body)) from public.messages m
     where m.conversation_id = p_conv and (m.direction = 'in' or m.sent_by is not null)
       and m.created_at > p_ref - interval '6 hours' and m.created_at <= p_ref) t where d is not null;
  if exists (select 1 from unnest(v_txt) d where d = any (v_old) and not d = any (v_ok)) then
    return array['prazo:sku_fora_do_pedido'];
  end if;
  return '{}';
end $$;

-- Kits promocionais em vigor (preço do kit e soma dos itens avulsos pela planilha)
create or replace function private.l2_kits_promo(p_ref timestamptz default now())
returns table (kit_id uuid, slug text, nome text, preco numeric, descricao text, palavras text, soma_avulsa numeric, itens jsonb)
language sql stable security definer set search_path to '' as $$
  select k.id, k.slug, k.nome, k.preco_promocional, k.descricao_cliente, k.palavras_chave,
         (select sum(c.preco_venda * i.pacotes) from public.kits_comerciais_itens i join public.catalogo c on c.sku = i.sku where i.kit_id = k.id),
         (select coalesce(jsonb_agg(jsonb_build_object('sku', i.sku, 'quantidade', i.pacotes) order by i.ordem), '[]'::jsonb)
            from public.kits_comerciais_itens i where i.kit_id = k.id)
    from public.kits_comerciais k
   where k.ativo and k.preco_promocional is not null
     and (p_ref at time zone 'America/Sao_Paulo')::date between coalesce(k.promo_inicio, '-infinity'::date) and coalesce(k.promo_fim, 'infinity'::date)
$$;

create or replace function private.l2_trava_soma_kit(p_texto text)
returns text[] language sql stable security definer set search_path to '' as $$
  select case when exists (
    select 1 from private.l2_kits_promo() k, unnest(private.valores_citados(p_texto)) v
     where k.soma_avulsa is not null and abs(v - k.soma_avulsa) < 0.011 and abs(v - k.preco) >= 0.011)
  then array['preco:soma_avulsa_do_kit'] else '{}'::text[] end
$$;

-- Valores oficiais fora das ferramentas: preços dos kits em vigor e das opções do anúncio da conversa
create or replace function private.l2_valores_extra(p_conv uuid, p_ref timestamptz default now())
returns numeric[] language plpgsql stable security definer set search_path to '' as $$
declare v_of jsonb; v numeric[] := '{}';
begin
  select coalesce(array_agg(k.preco), '{}') into v from private.l2_kits_promo(p_ref) k;
  begin v_of := private.oferta_anuncio(p_conv); exception when others then v_of := null; end;
  if v_of is not null then
    select v || coalesce(array_agg((x ->> 'preco')::numeric), '{}') into v
      from jsonb_array_elements(coalesce(v_of -> 'kits', '[]'::jsonb)) x where x ->> 'preco' ~ '^[0-9.]+$';
    select v || coalesce(array_agg((x ->> 'preco')::numeric), '{}') into v
      from jsonb_array_elements(coalesce(v_of -> 'opcoes', '[]'::jsonb)) x where x ->> 'preco' ~ '^[0-9.]+$';
  end if;
  return v;
end $$;

create or replace function private.l2_sem_perguntas(p text)
returns text language sql immutable set search_path to '' as $$
  select nullif(btrim(regexp_replace(regexp_replace(coalesce(p, ''), '[^.!?\n]*\?+', '', 'g'), '\n{3,}', E'\n\n', 'g')), '')
$$;

create or replace function private.l2_frase_neutra(p_semente text)
returns text language sql immutable set search_path to '' as $$
  select (array['Já te passo certinho em 1 minutinho, tá?',
                'Só um instante que já te mando certinho.',
                'Um minutinho que já te respondo direitinho.',
                'Já te retorno aqui em instantes, tá bom?'])[1 + abs(hashtext(coalesce(p_semente, ''))) % 4]
$$;

revoke all on function private.l2_tipo_processavel(text), private.l2_msg_humana_substantiva(text),
  private.l2_orientacao_humana(uuid, timestamptz), private.l2_regex_a_confirmar(), private.l2_datas_texto(text),
  private.l2_trava_prazo_fora(uuid, text, timestamptz), private.l2_kits_promo(timestamptz), private.l2_trava_soma_kit(text),
  private.l2_valores_extra(uuid, timestamptz), private.l2_sem_perguntas(text), private.l2_frase_neutra(text)
  from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- 1 e 2. Reação nunca substitui texto; rajada
-- ---------------------------------------------------------------------------------------------------------
create or replace function public.agente_debounce(p_message uuid, p_esperar boolean default true)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare m record; v_corte timestamptz; v_msgs jsonb;
begin
  select * into m from public.messages where id = p_message;
  if not found then return jsonb_build_object('ultima', false); end if;

  -- Lote 2: só mensagem que a Laura processa agrupa esta (reação, figurinha etc. não engolem o texto)
  if exists (select 1 from public.messages x
              where x.conversation_id = m.conversation_id and x.direction = 'in'
                and private.l2_tipo_processavel(x.type) and x.deleted_at is null
                and (x.created_at, x.id) > (m.created_at, m.id)) then
    update public.agente_execucoes
       set status = 'agrupada', motivo = 'agrupada_com_mensagem_seguinte', finalizado_em = now()
     where message_id = p_message;
    return jsonb_build_object('ultima', false);
  end if;

  select max(created_at) into v_corte from public.messages
   where conversation_id = m.conversation_id and direction = 'out' and type <> 'reaction';

  select coalesce(jsonb_agg(jsonb_build_object('id', t.id, 'tipo', t.type, 'corpo', t.body, 'media_id', t.media_id) order by t.created_at), '[]'::jsonb)
    into v_msgs
    from (select id, type, body, media_id, created_at from public.messages
           where conversation_id = m.conversation_id and direction = 'in'
             and (private.l2_tipo_processavel(type) or id = m.id)
             and ((case when v_corte is not null and v_corte >= m.created_at then created_at >= m.created_at
                        else created_at > coalesce(v_corte, '-infinity'::timestamptz) end)
                  or id = m.id)
           order by created_at desc limit 10) t;

  if v_msgs = '[]'::jsonb or jsonb_array_length(v_msgs) = 0 then
    v_msgs := jsonb_build_array(jsonb_build_object('id', m.id, 'tipo', m.type, 'corpo', m.body, 'media_id', m.media_id));
  end if;
  return jsonb_build_object('ultima', true, 'mensagens', v_msgs, 'conversation_id', m.conversation_id, 'prolongou', false);
end $$;

create or replace function public.agente_pode_enviar_rodada(p_conversation uuid, p_message uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare v_motivo text; m record; v_ex record;
begin
  v_motivo := public.agente_bloqueio(p_conversation);
  if v_motivo is null then
    select created_at, id into m from public.messages where id = p_message;
    if found and exists (select 1 from public.messages x where x.conversation_id = p_conversation and x.direction = 'in'
                            and private.l2_tipo_processavel(x.type) and x.deleted_at is null
                            and (x.created_at, x.id) > (m.created_at, m.id)) then
      v_motivo := 'mensagem_nova';
    end if;
  end if;
  if v_motivo = 'mensagem_nova' then /* lote_final_rajada */
    select e.id, e.iniciado_em into v_ex from public.agente_execucoes e
     where e.message_id = p_message and e.status = 'rodando' order by e.iniciado_em desc limit 1;
    if found and exists (select 1 from public.messages o where o.conversation_id = p_conversation and o.direction = 'out'
                            and o.sent_by is null and o.created_at >= v_ex.iniciado_em) then
      insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
      values (p_conversation, 'sistema', 'rodada_rajada_concluida', jsonb_build_object('execucao_id', v_ex.id, 'motivo', 'mensagem_nova_depois_do_primeiro_envio'),
              'ok', 'public.agente_pode_enviar_rodada');
      return jsonb_build_object('pode', true, 'motivo', null, 'rajada', true);
    end if;
  end if;
  if v_motivo is not null then /* lote3_descartada */
    update public.agente_execucoes set motivo = 'descartada:' || v_motivo
     where message_id = p_message and status = 'rodando' and coalesce(motivo, '') not like 'descartada:%';
  end if;
  return jsonb_build_object('pode', v_motivo is null, 'motivo', v_motivo);
end $$;

-- Versão com o texto da bolha (WF1): na rajada, bolha com pergunta é pulada (a mensagem nova do cliente será
-- respondida na próxima rodada; perguntar de novo o que ele acabou de responder é redundante).
create or replace function public.agente_pode_enviar_rodada(p_conversation uuid, p_message uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb := public.agente_pode_enviar_rodada(p_conversation, p_message);
begin
  if coalesce((r ->> 'rajada')::boolean, false) and coalesce(p_texto, '') ~ '\?' then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (p_conversation, 'sistema', 'rajada_pergunta_pulada', jsonb_build_object('message_id', p_message), 'ok', 'public.agente_pode_enviar_rodada');
    return jsonb_build_object('pode', false, 'motivo', 'rajada_pergunta_pulada', 'rajada', true);
  end if;
  return r;
end $$;
revoke all on function public.agente_pode_enviar_rodada(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.agente_pode_enviar_rodada(uuid, uuid, text) to service_role;

create or replace function private.agente_rodada_reprocessar(p_conversation uuid, p_origem text default 'finalizar')
returns boolean language plpgsql security definer set search_path to '' as $$
declare v_url text; mi record; v_ex record; v_n int;
begin
  select valor into v_url from public.app_segredos where chave = 'n8n_wf1_entrada_url';
  if v_url is null then return false; end if;
  if coalesce((select (value ->> 'enabled')::boolean from public.app_settings where key = 'agent_retomada'), true) = false then return false; end if;
  if public.agente_bloqueio(p_conversation) is not null then return false; end if;
  if exists (select 1 from public.contacts ct join public.conversations cv on cv.contact_id = ct.id
              where cv.id = p_conversation and 'teste' = any (coalesce(ct.tags, '{}'))) then return false; end if;
  if exists (select 1 from public.agente_execucoes e where e.conversation_id = p_conversation and e.status in ('rodando', 'recebida')
              and e.iniciado_em > now() - interval '150 seconds') then return false; end if;
  -- Lote 2: a última mensagem PROCESSÁVEL (uma reação depois do texto não vira a mensagem retomada)
  select m.id, m.created_at into mi from public.messages m
   where m.conversation_id = p_conversation and m.direction = 'in' and m.deleted_at is null
     and private.l2_tipo_processavel(m.type)
   order by m.created_at desc limit 1;
  if not found or mi.created_at < now() - interval '6 hours' then return false; end if;
  -- resposta depois dela encerra; a frase neutra de espera e reações não contam como resposta
  if exists (select 1 from public.messages o where o.conversation_id = p_conversation and o.direction = 'out' and o.created_at > mi.created_at
              and o.type <> 'reaction'
              and not (o.sent_by is null and o.body in ('Já te passo certinho em 1 minutinho, tá?', 'Só um instante que já te mando certinho.',
                         'Um minutinho que já te respondo direitinho.', 'Já te retorno aqui em instantes, tá bom?',
                         'Deixa eu confirmar isso certinho aqui e já te respondo, tá?'))) then return false; end if;
  select e.status into v_ex from public.agente_execucoes e where e.message_id = mi.id;
  if found and not (v_ex.status in ('ocupada', 'erro', 'descartada', 'agrupada') or (p_origem = 'vigia' and v_ex.status = 'concluida')) then return false; end if;
  select count(*) into v_n from public.agent_logs l where l.conversation_id = p_conversation and l.action = 'retomada' and l.detail ->> 'message_id' = mi.id::text;
  if v_n >= 4 then return false; end if;
  if exists (select 1 from public.agent_logs l where l.conversation_id = p_conversation and l.action = 'retomada'
              and l.detail ->> 'message_id' = mi.id::text and l.created_at > now() - interval '2 minutes') then return false; end if;
  delete from public.agente_execucoes where message_id = mi.id;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (p_conversation, 'sistema', 'retomada', jsonb_build_object('message_id', mi.id, 'origem', p_origem), 'ok', 'private.agente_rodada_reprocessar');
  perform net.http_post(url := v_url, headers := '{"Content-Type": "application/json", "x-gbh-token": "retomada"}'::jsonb, body := jsonb_build_object('message_id', mi.id));
  return true;
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- 3. Anúncio órfão e kit promocional
-- ---------------------------------------------------------------------------------------------------------
insert into public.anuncios_produtos (ad_id, ad_nome, kit_id, kit_ids, skus_oferta, ativo, campanha, abertura, regras, familia, criativo)
select '120248170692360160', 'Crachá com Cordão (anúncio antigo)', a.kit_id, a.kit_ids, a.skus_oferta, true, a.campanha, a.abertura, a.regras, a.familia, null  -- criativo é único por campanha
  from public.anuncios_produtos a
 where a.ad_id = '120248322371190160'
   and not exists (select 1 from public.anuncios_produtos x where x.ad_id = '120248170692360160');

create or replace function public.anuncios_orfaos(p_dias integer default 14)
returns table (ad_id text, conversas bigint, ultima timestamptz)
language sql stable security definer set search_path to '' as $$
  select c.last_referral ->> 'source_id', count(*), max(c.last_message_at)
    from public.conversations c
   where private.is_staff() and c.last_referral ->> 'source_id' is not null
     and c.last_message_at > now() - make_interval(days => greatest(coalesce(p_dias, 14), 1))
     and not exists (select 1 from public.anuncios_produtos a where a.ad_id = c.last_referral ->> 'source_id')
   group by 1 order by 3 desc
$$;
revoke all on function public.anuncios_orfaos(integer) from public, anon;
grant execute on function public.anuncios_orfaos(integer) to authenticated, service_role;

create or replace function private.anuncio_orfao_vigiar()
returns integer language plpgsql security definer set search_path to '' as $$
declare r record; n integer := 0;
begin
  for r in select c.last_referral ->> 'source_id' ad_id, count(*) conversas, (array_agg(c.id order by c.last_message_at desc))[1] conv
             from public.conversations c
            where c.last_referral ->> 'source_id' is not null and c.last_message_at > now() - interval '3 days'
              and not exists (select 1 from public.anuncios_produtos a where a.ad_id = c.last_referral ->> 'source_id')
            group by 1 loop
    perform public.alerta_criar('anuncio_orfao', 'baixa', null, r.conv, null,
      'Anúncio sem produto ligado (' || r.ad_id || '): a Laura não sabe o preço oficial. Ligue o anúncio ao kit ou SKU em Campanhas.',
      jsonb_build_object('ad_id', r.ad_id, 'conversas', r.conversas), 'anuncio_orfao:' || r.ad_id);
    n := n + 1;
  end loop;
  return n;
end $$;
revoke all on function private.anuncio_orfao_vigiar() from public, anon, authenticated;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'anuncio-orfao-vigiar';
    perform cron.schedule('anuncio-orfao-vigiar', '17 */3 * * *', 'select private.anuncio_orfao_vigiar()');
  end if;
end $$;

-- buscar_produto devolve o kit promocional em vigor quando a busca casa com ele
do $$ begin
  if to_regprocedure('private.buscar_produto_pre_l2(text,integer,jsonb)') is null then
    alter function public.buscar_produto(text, integer, jsonb) rename to buscar_produto_pre_l2;
    alter function public.buscar_produto_pre_l2(text, integer, jsonb) set schema private;
  end if;
end $$;

create or replace function public.buscar_produto(p_termo text, p_quantidade integer default null, p_filtros jsonb default '{}'::jsonb)
returns jsonb language plpgsql volatile security definer set search_path to '' as $$
declare r jsonb := private.buscar_produto_pre_l2(p_termo, p_quantidade, p_filtros); t text; v_kits jsonb;
begin
  if r is null or jsonb_typeof(r) <> 'object' then return r; end if;
  t := lower(extensions.unaccent(coalesce(p_termo, '')));
  select jsonb_agg(jsonb_build_object('kit', k.nome, 'preco', k.preco, 'descricao', k.descricao, 'itens', k.itens) order by k.preco)
    into v_kits
    from private.l2_kits_promo() k
   where exists (select 1 from unnest(string_to_array(lower(extensions.unaccent(coalesce(k.palavras, ''))), ',')) w
                  where length(btrim(w)) >= 6 and position(btrim(w) in t) > 0)
      or (k.slug like '%crachas-cordoes%' and t ~ 'crach' and t ~ 'cord')
      or (k.slug = 'dez26-kit-loja-delivery' and t ~ 'adesiv' and t ~ 'agradec' and t !~ '(bopp|geladeira|freezer)');
  if v_kits is null then return r; end if;
  return r || jsonb_build_object('kit_promocional', v_kits,
    'orientacao_kit', 'Há kit promocional em vigor para o que o cliente pediu: use SÓ o preço do kit (kit_promocional.preco). '
      || 'Nunca some os itens avulsos para formar o valor do kit. Para cotar, chame montar_orcamento com os SKUs e as quantidades de kit_promocional.itens: o banco aplica o preço do kit sozinho.');
end $$;
revoke all on function public.buscar_produto(text, integer, jsonb) from public, anon;
grant execute on function public.buscar_produto(text, integer, jsonb) to authenticated, service_role;
revoke all on function private.buscar_produto_pre_l2(text, integer, jsonb) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- 4. Valor oferecido x orçamento (só ofertas da Laura, item a item, orientação humana vale mais)
-- ---------------------------------------------------------------------------------------------------------
create or replace function private.valor_oferecido_conferir(p_orcamento uuid)
returns jsonb language plpgsql stable security definer set search_path to '' as $$
declare
  o record; v_choice record; v_prev record; v_q numeric[]; v_ok boolean; v_cand jsonb;
begin
  select q.id, coalesce(q.conversation_id, (select cv.id from public.conversations cv where cv.contact_id = q.contact_id limit 1)) as conversation_id,
         q.total, q.subtotal, q.frete_valor, q.criado_em
    into o from public.orcamentos q where q.id = p_orcamento;
  if not found or o.conversation_id is null or coalesce(o.total, 0) <= 0 then return jsonb_build_object('ok', true); end if;
  select m.id, m.created_at, m.body into v_choice from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
     and m.created_at < o.criado_em + interval '1 minute' and m.created_at > o.criado_em - interval '12 hours'
   order by m.created_at desc limit 1;
  if not found or not private.msg_confirma_pedido(regexp_replace(coalesce(v_choice.body, ''), '^\[[áa]udio\]\s*', '')) then
    return jsonb_build_object('ok', true);
  end if;
  -- Lote 2: só a oferta da Laura (mensagem da equipe e template não são "oferta" a conferir)
  select m.body, m.created_at into v_prev from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'out' and m.deleted_at is null
     and m.sent_by is null and m.template_name is null
     and m.created_at < v_choice.created_at and m.created_at > v_choice.created_at - interval '12 hours'
     and cardinality(private.valores_citados(m.body)) > 0
   order by m.created_at desc limit 1;
  if not found then return jsonb_build_object('ok', true); end if;
  -- Lote 2: a equipe mudou o pedido depois da oferta (troca de produto, prazo, valor): vale o que a equipe combinou
  if exists (select 1 from public.messages h
              where h.conversation_id = o.conversation_id and h.direction = 'out' and h.sent_by is not null and h.type = 'text'
                and h.deleted_at is null and h.created_at > v_prev.created_at and h.created_at < o.criado_em + interval '1 minute'
                and private.l2_msg_humana_substantiva(h.body))
     or exists (select 1 from public.conversations c
                 where c.id = o.conversation_id
                   and nullif(c.collected_data ->> 'dono_editou_pedido_em', '')::timestamptz > v_prev.created_at) then
    return jsonb_build_object('ok', true, 'motivo', 'orientacao_humana');
  end if;
  v_q := private.valores_citados(v_prev.body);
  v_ok := exists (select 1 from unnest(v_q) q
                  where abs(q - o.total) < 0.01 or abs(q - coalesce(o.subtotal, o.total)) < 0.01
                     or abs(q - (o.total - coalesce(o.frete_valor, 0))) < 0.01);
  -- Lote 2: orçamento de vários itens confere item a item (cada item com o valor oferecido dele)
  if not v_ok and (select count(*) from public.orcamento_itens i where i.orcamento_id = p_orcamento) > 1 then
    v_ok := not exists (select 1 from public.orcamento_itens i
                         where i.orcamento_id = p_orcamento
                           and not exists (select 1 from unnest(v_q) q
                                            where abs(q - coalesce(i.valor_total, i.preco_unitario * i.quantidade)) < 0.01
                                               or abs(q - i.preco_unitario) < 0.01));
  end if;
  if v_ok then return jsonb_build_object('ok', true); end if;
  select coalesce(jsonb_agg(jsonb_build_object('valor', t.preco_venda, 'sku', t.sku, 'descricao', t.descricao) order by t.preco_venda, t.sku), '[]'::jsonb)
    into v_cand
    from (select distinct c.sku, c.preco_venda, left(c.descricao, 60) descricao
            from public.agente_execucoes e
            cross join lateral jsonb_array_elements_text(to_jsonb(e.skus_vistos)) s(sku)
            join public.catalogo c on c.sku = s.sku
           where e.conversation_id = o.conversation_id and e.iniciado_em > o.criado_em - interval '12 hours' and e.iniciado_em < o.criado_em
             and exists (select 1 from unnest(v_q) q where abs(q - c.preco_venda) < 0.01)) t;
  return jsonb_build_object('ok', false, 'total', o.total, 'oferecido', to_jsonb(v_q), 'candidatos', v_cand);
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- 5. Trava de saída do Lote 2
-- ---------------------------------------------------------------------------------------------------------
do $$ begin
  if to_regprocedure('private.agente_saida_segura_pre_l2(uuid,text)') is null then
    alter function public.agente_saida_segura(uuid, text) rename to agente_saida_segura_pre_l2;
    alter function public.agente_saida_segura_pre_l2(uuid, text) set schema private;
  end if;
end $$;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  r jsonb := private.agente_saida_segura_pre_l2(p_execucao, p_texto);
  ex record; v_mot text[]; v_or jsonb; v_hum text; v_perm numeric[]; v_txtv numeric[]; v_novos text[] := '{}';
  v_orient text[] := '{}'; v_base text; v_sem text; v_dt text[];
begin
  select e.id, e.conversation_id, e.ferramentas, e.valores_vistos, e.iniciado_em into ex from public.agente_execucoes e where e.id = p_execucao;
  if ex.conversation_id is null or r is null then return r; end if;
  select coalesce(array_agg(x), '{}') into v_mot from jsonb_array_elements_text(coalesce(r -> 'motivos', '[]'::jsonb)) x;
  v_or := private.l2_orientacao_humana(ex.conversation_id);
  select string_agg(m.body, E'\n') into v_hum from public.messages m
   where m.conversation_id = ex.conversation_id and m.direction = 'out' and m.sent_by is not null and m.type = 'text'
     and m.deleted_at is null and m.created_at > now() - interval '6 hours';

  -- (a) preço: valores oficiais de kit/anúncio e valores ditos pela equipe também são verificados
  if 'preco_nao_verificado' = any (v_mot) then
    v_txtv := private.valores_citados(p_texto);
    v_perm := coalesce(ex.valores_vistos, '{}') || private.l2_valores_extra(ex.conversation_id) || private.valores_citados(v_hum)
           || coalesce((select array_agg(q.total) from public.orcamentos q where q.conversation_id = ex.conversation_id
                         and q.criado_em > now() - interval '72 hours' and q.total > 0), '{}')
           || coalesce((select array_agg(i.valor_total) from public.orcamento_itens i join public.orcamentos q on q.id = i.orcamento_id
                         where q.conversation_id = ex.conversation_id and q.criado_em > now() - interval '72 hours'), '{}');
    if cardinality(v_txtv) > 0 and not exists (select 1 from unnest(v_txtv) v
                                                  where not exists (select 1 from unnest(v_perm) p where abs(p - v) < 0.011)) then
      v_mot := array_remove(v_mot, 'preco_nao_verificado');
    end if;
  end if;
  -- (b) data combinada pela equipe nas últimas 6 h não é "data que a ferramenta não deu"
  if 'promessa:data_que_a_ferramenta_nao_deu' = any (v_mot) and v_hum is not null then
    v_dt := private.l2_datas_texto(p_texto);
    if (cardinality(v_dt) > 0 and v_dt <@ private.l2_datas_texto(v_hum))
       or (cardinality(v_dt) = 0 and exists (select 1 from regexp_matches(lower(p_texto), '(segunda|ter[cç]a|quarta|quinta|sexta|s[aá]bado|amanh[aã])', 'g') w
                                              where position(w[1] in lower(v_hum)) > 0)) then
      v_mot := array_remove(v_mot, 'promessa:data_que_a_ferramenta_nao_deu');
    end if;
  end if;
  if cardinality(v_mot) = 0 and not coalesce((r ->> 'ok')::boolean, true) then
    r := r || jsonb_build_object('ok', true, 'soft_only', false, 'texto_saneado', null, 'motivos', '[]'::jsonb, 'liberado_l2', true);
  elsif not coalesce((r ->> 'ok')::boolean, true) then
    r := r || jsonb_build_object('motivos', to_jsonb(v_mot));
  end if;

  -- (c) bloqueio leve só por pergunta depois do encerramento: sai o texto sem as frases com pergunta
  if coalesce((r ->> 'soft_only')::boolean, false) and v_mot = array['promessa:pergunta_apos_encerramento'] then
    v_sem := private.l2_sem_perguntas(coalesce(r ->> 'texto_saneado', p_texto));
    if v_sem is not null then r := r || jsonb_build_object('texto_saneado', v_sem); end if;
  end if;

  -- (d) travas novas sobre o texto que vai sair
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then coalesce(r ->> 'texto_saneado', p_texto)
                 else p_texto end;
  if v_base ~* private.l2_regex_a_confirmar() and not coalesce(ex.ferramentas ? 'chamar_dono', false) then
    v_novos := array_append(v_novos, 'promessa:a_confirmar');
    v_orient := array_append(v_orient, 'Não diga que vai ver/confirmar com a produção, o dono ou o responsável. Se o produto, o acabamento ou o prazo não atende, ofereça a alternativa real mais próxima (buscar_produto com outra tiragem ou produto equivalente e o prazo de calcular_prazo). Só chame chamar_dono se o cliente recusar todas as opções reais.');
  end if;
  if cardinality(private.l2_trava_prazo_fora(ex.conversation_id, v_base)) > 0 then
    v_novos := array_append(v_novos, 'prazo:sku_fora_do_pedido');
    v_orient := array_append(v_orient, 'A equipe mudou o pedido nesta conversa (veja orientacao_humana no contexto): não repita o prazo nem o produto antigos. Use o prazo e o produto combinados pela equipe ou o do orçamento novo.');
  end if;
  if cardinality(private.l2_trava_soma_kit(v_base)) > 0 then
    v_novos := array_append(v_novos, 'preco:soma_avulsa_do_kit');
    v_orient := array_append(v_orient, 'O valor citado é a soma dos itens avulsos de um kit promocional. Use só o preço do kit (kit_promocional.preco).');
  end if;
  if cardinality(v_novos) > 0 then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (ex.conversation_id, 'ia', 'saida_trava_l2', jsonb_build_object('execucao_id', p_execucao, 'motivos', to_jsonb(v_novos)), 'bloqueado', 'public.agente_saida_segura');
    r := r || jsonb_build_object('ok', false, 'soft_only', false, 'texto_saneado', null,
      'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || to_jsonb(v_novos));
  end if;
  if cardinality(v_orient) > 0 then r := r || jsonb_build_object('orientacao', array_to_string(v_orient, ' ')); end if;
  if not coalesce((r ->> 'ok')::boolean, true) then
    r := r || jsonb_build_object('texto_seguro', private.l2_frase_neutra(p_execucao::text));
  end if;
  return r;
end $$;
revoke all on function public.agente_saida_segura(uuid, text) from public, anon, authenticated;
grant execute on function public.agente_saida_segura(uuid, text) to service_role;
revoke all on function private.agente_saida_segura_pre_l2(uuid, text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- 6. Arte só depois do "de acordo" com pedido, prazo e valor
-- ---------------------------------------------------------------------------------------------------------
create or replace function private.l2_msg_concorda(p text)
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p, '') !~* '\m(n[aã]o|nao)\M.{0,15}(concordo|de acordo|t[aá] certo|pode)'
     and coalesce(p, '') ~* ('(de\s+acordo|\mconcordo|t[aá]\s+(certo|ok|[oó]timo|bom|perfeito|tudo\s+certo)|tudo\s+certo|pode\s+(seguir|fazer|produzir|ser|mandar\s+ver|sim)'
       || '|\mfechad[oa]\M|\mcombinado\M|\mperfeito\M|\mcerto\M|\mbeleza\M|\mblz\M|\mshow\M|\mbora\M|^\s*(sim|ok|okay|isso|pode|s)\s*[.!]*\s*$|\mestou\s+de\s+acordo|\mt[oô]\s+de\s+acordo)')
$$;

do $$ begin
  if to_regprocedure('private.arte_sem_pagamento_abrir_pre_l2(uuid,uuid,text)') is null then
    alter function public.arte_sem_pagamento_abrir(uuid, uuid, text) rename to arte_sem_pagamento_abrir_pre_l2;
    alter function public.arte_sem_pagamento_abrir_pre_l2(uuid, uuid, text) set schema private;
  end if;
end $$;

create or replace function public.arte_sem_pagamento_abrir(p_conversation uuid, p_orcamento uuid default null, p_material text default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare q record; v_desde timestamptz;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  -- pedido já na fila de arte, já pedido antes ou cliente pediu para ver a arte antes: regra anterior
  if exists (select 1 from public.orders od where od.conversation_id = p_conversation and od.excluido_em is null
               and (od.stage = 'arte_sem_pagamento' or od.arte_sem_pagamento_pedida_em is not null)
               and od.created_at > now() - interval '7 days')
     or private.cliente_quer_ver_arte_antes(p_conversation) then
    return private.arte_sem_pagamento_abrir_pre_l2(p_conversation, p_orcamento, p_material);
  end if;
  select oc.id, oc.total, oc.data_prevista, coalesce(oc.pdf_enviado_em, oc.atualizado_em) enviado_em
    into q from public.orcamentos oc
   where oc.conversation_id = p_conversation and (p_orcamento is null or oc.id = p_orcamento)
     and (oc.pdf_enviado_em is not null or oc.link_pagamento is not null)
     and oc.criado_em > now() - interval '72 hours'
   order by oc.criado_em desc limit 1;
  if q.id is null then  -- PDF ainda não saiu: a regra anterior manda gerar o PDF primeiro
    return private.arte_sem_pagamento_abrir_pre_l2(p_conversation, p_orcamento, p_material);
  end if;
  v_desde := coalesce((select max(m.created_at) from public.messages m
                        where m.conversation_id = p_conversation and m.direction = 'out' and m.type = 'document'
                          and m.created_at >= q.enviado_em - interval '10 minutes'), q.enviado_em);
  if exists (select 1 from public.messages m
              where m.conversation_id = p_conversation and m.direction = 'in' and m.deleted_at is null and m.created_at > v_desde
                and (m.type in ('image', 'document')
                     or (m.type in ('text', 'audio') and private.l2_msg_concorda(coalesce(nullif(m.meta ->> 'transcricao', ''), m.body))))) then
    return private.arte_sem_pagamento_abrir_pre_l2(p_conversation, p_orcamento, p_material);
  end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (p_conversation, 'sistema', 'arte_exige_concordancia', jsonb_build_object('orcamento', q.id), 'bloqueado', 'public.arte_sem_pagamento_abrir');
  return jsonb_build_object('ok', false, 'motivo', 'confirmar_pedido_primeiro',
    'orientacao', 'Antes de pedir o material da arte, confirme em UMA pergunta curta: "Tá de acordo com o pedido, o prazo'
      || coalesce(' (pronto em ' || to_char(q.data_prevista, 'DD/MM') || ')', '') || ' e o valor'
      || coalesce(' (' || private.brl(q.total) || ')', '') || '?". Só depois do sim do cliente chame abrir_arte_sem_pagamento. Não diga que houve bloqueio.');
end $$;
revoke all on function public.arte_sem_pagamento_abrir(uuid, uuid, text) from public, anon, authenticated;
grant execute on function public.arte_sem_pagamento_abrir(uuid, uuid, text) to service_role;
revoke all on function private.arte_sem_pagamento_abrir_pre_l2(uuid, uuid, text) from public, anon, authenticated;
revoke all on function private.l2_msg_concorda(text) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- 7. Edição manual do pedido pela equipe marca a conversa (invalida produto/prazo antigos no contexto)
-- ---------------------------------------------------------------------------------------------------------
create or replace function private.l2_pedido_editado_marcar()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_conv uuid; v_row record;
begin
  if auth.uid() is null then return null; end if;  -- só edição de gente logada (Laura e sistema usam service role)
  begin
    v_row := case when tg_op = 'DELETE' then old else new end;
    if tg_table_name = 'order_items' then
      select o.conversation_id into v_conv from public.orders o where o.id = v_row.order_id;
    else
      select q.conversation_id into v_conv from public.orcamentos q where q.id = v_row.orcamento_id;
    end if;
    if v_conv is not null then
      update public.conversations
         set collected_data = coalesce(collected_data, '{}'::jsonb) || jsonb_build_object('dono_editou_pedido_em', now())
       where id = v_conv;
    end if;
  exception when others then
    raise warning 'l2_pedido_editado_marcar: %', sqlerrm;
  end;
  return null;
end $$;
revoke all on function private.l2_pedido_editado_marcar() from public, anon, authenticated;

drop trigger if exists l2_pedido_editado on public.order_items;
create trigger l2_pedido_editado after insert or update or delete on public.order_items
  for each row execute function private.l2_pedido_editado_marcar();
drop trigger if exists l2_pedido_editado on public.orcamento_itens;
create trigger l2_pedido_editado after insert or update or delete on public.orcamento_itens
  for each row execute function private.l2_pedido_editado_marcar();

-- ---------------------------------------------------------------------------------------------------------
-- 8. Contexto da Laura: orientação humana e nota fiscal
-- ---------------------------------------------------------------------------------------------------------
do $$ begin
  if to_regprocedure('private.agente_contexto_pre_l2(uuid)') is null then
    alter function public.agente_contexto(uuid) rename to agente_contexto_pre_l2;
    alter function public.agente_contexto_pre_l2(uuid) set schema private;
  end if;
end $$;

create or replace function public.agente_contexto(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare r jsonb := private.agente_contexto_pre_l2(p_conversation); v_or jsonb; v_pago boolean; ct record; v_falta text[] := '{}'; v_orc jsonb;
begin
  if r is null or jsonb_typeof(r) <> 'object' or r ? 'erro' then return r; end if;
  begin
    v_or := private.l2_orientacao_humana(p_conversation);
    if coalesce((v_or ->> 'ativa')::boolean, false) then
      select jsonb_build_object('numero', private.orcamento_numero(q.numero), 'total', q.total, 'pronto_em', to_char(q.data_prevista, 'DD/MM'),
               'itens', q.itens_exibicao)
        into v_orc from public.orcamentos q
       where q.conversation_id = p_conversation and q.criado_em >= (v_or ->> 'desde')::timestamptz
       order by q.criado_em desc limit 1;
      r := r || jsonb_build_object('orientacao_humana', v_or || jsonb_build_object(
        'orcamento_vigente', v_orc,
        'regra', 'A equipe falou com o cliente ou mudou o pedido depois da sua última oferta. O que a equipe combinou (produto, prazo, valor) vale mais do que qualquer coisa que você disse antes. Não repita produto, preço nem prazo antigos; se for orçar, monte com o produto combinado pela equipe.'));
    end if;
    select c.* into ct from public.contacts c join public.conversations v on v.contact_id = c.id where v.id = p_conversation;
    v_pago := exists (select 1 from public.orders o where o.contact_id = ct.id and o.excluido_em is null
                        and o.payment_status = 'aprovado' and o.created_at > now() - interval '30 days'
                        and coalesce(o.stage, '') not in ('entregue', 'perdido', 'recompra'));
    if coalesce(ct.document, '') = '' then v_falta := array_append(v_falta, 'CPF ou CNPJ'); end if;
    if coalesce(ct.name, '') = '' or ct.name ~ '^\+?[0-9 ]+$' then v_falta := array_append(v_falta, 'nome ou razão social'); end if;
    if coalesce(ct.email, '') = '' then v_falta := array_append(v_falta, 'e-mail'); end if;
    r := r || jsonb_build_object('nota_fiscal', jsonb_build_object(
      'fase', case when v_pago then 'pos_pagamento' else 'antes_do_pagamento' end,
      'faltando', to_jsonb(v_falta),
      'regra', case when v_pago
        then 'Pedido pago: se o cliente falar de nota fiscal, peça só o que falta (' || coalesce(nullif(array_to_string(v_falta, ', '), ''), 'nada') || ') e salve com salvar_contato e nota_fiscal = "true".'
        else 'Antes do pagamento não pergunte dados da nota: eles são preenchidos na própria tela de pagamento (o link /pagar). Se o cliente perguntar, diga que a nota sai em todo pedido e que os dados são preenchidos no link de pagamento.' end));
  exception when others then
    raise warning 'agente_contexto l2: %', sqlerrm;
  end;
  return r;
end $$;
revoke all on function public.agente_contexto(uuid) from public, anon, authenticated;
grant execute on function public.agente_contexto(uuid) to service_role;
revoke all on function private.agente_contexto_pre_l2(uuid) from public, anon, authenticated;

-- ---------------------------------------------------------------------------------------------------------
-- 9. Catálogo de despedida determinístico
-- ---------------------------------------------------------------------------------------------------------
create or replace function private.l2_desistencia_ampliada(p text)
returns boolean language sql immutable set search_path to '' as $$
  select private.msg_desistencia_educada(p) or (
    coalesce(p, '') !~ '\?' and length(coalesce(p, '')) <= 220 and (
      p ~* '(vou|vamos|preciso|deixa\s+eu)\s+(analisar|pensar|avaliar|ver\s+com\s+calma)'
      or p ~* '(vou|vamos|preciso)\s+(ver|conversar|falar|consultar|alinhar|conferir)\s+(isso\s+|aqui\s+)?com\s+(o\s+|a\s+)?(meu|minha|nosso|nossa|os|as)?\s*(s[oó]ci|espos|marido|mulher|chefe|patr[aã]o|gerente|diretor|financeiro|fam[ií]lia)'
      or p ~* '\m(te|lhe)\s+(retorno|dou\s+(um\s+)?retorno|aviso|falo|chamo)\s+(depois|mais\s+tarde|amanh[aã]|semana|segunda|qualquer|assim\s+que|em\s+breve|logo)'
      or p ~* 'qualquer\s+coisa\s+(eu\s+)?(te|lhe)\s+(chamo|falo|aviso|procuro|retorno)'
      or p ~* 'depois\s+(eu\s+)?(te|lhe)\s+(retorno|falo|chamo|aviso)'))
$$;
revoke all on function private.l2_desistencia_ampliada(text) from public, anon, authenticated;

create table if not exists public.catalogo_despedida_fila (
  id uuid primary key default gen_random_uuid(),
  conversation_id uuid not null references public.conversations(id) on delete cascade,
  message_id uuid references public.messages(id) on delete set null,
  agendado_para timestamptz not null default now() + interval '90 seconds',
  status text not null default 'pendente' check (status in ('pendente', 'enviado', 'pulado')),
  motivo text,
  criado_em timestamptz not null default now(),
  processado_em timestamptz
);
create unique index if not exists catalogo_despedida_fila_conversa on public.catalogo_despedida_fila (conversation_id);
create index if not exists catalogo_despedida_fila_pendente on public.catalogo_despedida_fila (agendado_para) where status = 'pendente';
alter table public.catalogo_despedida_fila enable row level security;
drop policy if exists catalogo_despedida_fila_staff on public.catalogo_despedida_fila;
create policy catalogo_despedida_fila_staff on public.catalogo_despedida_fila for select to authenticated using (private.is_staff());
revoke all on public.catalogo_despedida_fila from anon;

create or replace function private.l2_catalogo_despedida_agendar()
returns trigger language plpgsql security definer set search_path to '' as $$
declare v_txt text;
begin
  begin
    if new.direction <> 'in' or new.type <> 'text' then return null; end if;
    v_txt := new.body;
    if not private.l2_desistencia_ampliada(v_txt) or v_txt ~* '\m(indo|buscar|retirar|passar\s+a[ií]|pegar)\M' then return null; end if;
    if not exists (select 1 from public.conversations c where c.id = new.conversation_id and coalesce(c.ai_handled, false) and not coalesce(c.needs_human, false)) then return null; end if;
    -- só depois de a Laura ter passado preço (72 h) e sem pedido pago recente
    if not exists (select 1 from public.messages o where o.conversation_id = new.conversation_id and o.direction = 'out' and o.sent_by is null
                     and o.body ~ 'R\$\s*\d' and o.created_at > new.created_at - interval '72 hours') then return null; end if;
    if exists (select 1 from public.orders o join public.conversations c on c.contact_id = o.contact_id
                where c.id = new.conversation_id and o.payment_status = 'aprovado' and o.created_at > now() - interval '30 days') then return null; end if;
    if exists (select 1 from public.catalogo_envios e where e.conversation_id = new.conversation_id and e.status in ('reservado', 'enviado')) then return null; end if;
    insert into public.catalogo_despedida_fila (conversation_id, message_id) values (new.conversation_id, new.id)
    on conflict (conversation_id) do nothing;
  exception when others then
    raise warning 'catalogo despedida agendar: %', sqlerrm;
  end;
  return null;
end $$;
revoke all on function private.l2_catalogo_despedida_agendar() from public, anon, authenticated;
drop trigger if exists l2_catalogo_despedida on public.messages;
create trigger l2_catalogo_despedida after insert on public.messages
  for each row when (new.direction = 'in' and new.type = 'text') execute function private.l2_catalogo_despedida_agendar();

create or replace function public.catalogo_despedida_pendentes(p_limite integer default 10)
returns table (id uuid, conversation_id uuid)
language sql security definer set search_path to '' as $$
  select f.id, f.conversation_id from public.catalogo_despedida_fila f
   where f.status = 'pendente' and f.agendado_para <= now()
   order by f.agendado_para limit greatest(coalesce(p_limite, 10), 1)
$$;
revoke all on function public.catalogo_despedida_pendentes(integer) from public, anon, authenticated;
grant execute on function public.catalogo_despedida_pendentes(integer) to service_role;

create or replace function public.catalogo_despedida_reservar(p_fila uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare f record; v_conv record; v_cfg jsonb; v_id uuid; v_motivo text; v_txt text;
begin
  select * into f from public.catalogo_despedida_fila where id = p_fila for update;
  if not found or f.status <> 'pendente' then return jsonb_build_object('ok', false, 'motivo', 'fila_processada'); end if;
  select c.id, c.contact_id, c.last_inbound_at, c.ad_window_until, c.ai_handled, c.needs_human, ct.wa_id, ct.marketing_consent
    into v_conv from public.conversations c join public.contacts ct on ct.id = c.contact_id where c.id = f.conversation_id;
  select value into v_cfg from public.app_settings where key = 'catalogo';
  select string_agg(coalesce(nullif(m.meta ->> 'transcricao', ''), m.body), E'\n') into v_txt from public.messages m
   where m.conversation_id = f.conversation_id and m.direction = 'in' and m.created_at > now() - interval '30 minutes';
  v_motivo := case
    when v_conv.id is null or v_conv.wa_id is null then 'conversa_nao_encontrada'
    when v_cfg is null or coalesce(v_cfg ->> 'arquivo', '') = '' then 'catalogo_indisponivel'
    when greatest(coalesce(v_conv.last_inbound_at + interval '24 hours', '-infinity'), coalesce(v_conv.ad_window_until, '-infinity')) <= now() then 'janela_fechada'
    when v_conv.marketing_consent = 'opted_out' or exists (select 1 from public.marketing_suppressions s where s.wa_id = v_conv.wa_id) then 'opt_out'
    when not coalesce(v_conv.ai_handled, false) or coalesce(v_conv.needs_human, false) then 'modo_humano'
    when exists (select 1 from public.catalogo_envios e where e.conversation_id = f.conversation_id and e.status in ('reservado', 'enviado')) then 'ja_enviado'
    when private.msg_pede_parar(v_txt) then 'opt_out'
    when private.msg_cliente_irritado(v_txt) then 'cliente_irritado'
    -- o cliente seguiu a conversa com algo que não é despedida: nada de catálogo
    when exists (select 1 from public.messages m where m.conversation_id = f.conversation_id and m.direction = 'in'
                   and private.l2_tipo_processavel(m.type) and m.created_at > (select x.created_at from public.messages x where x.id = f.message_id)
                   and not (m.type = 'text' and private.l2_desistencia_ampliada(m.body))) then 'cliente_continuou'
    when exists (select 1 from public.orders o where o.contact_id = v_conv.contact_id and o.payment_status = 'aprovado' and o.created_at > now() - interval '30 days') then 'pago'
    else null end;
  if v_motivo is not null then
    update public.catalogo_despedida_fila set status = 'pulado', motivo = v_motivo, processado_em = now() where id = f.id;
    return jsonb_build_object('ok', false, 'motivo', v_motivo, 'mensagem', 'Catálogo de despedida não enviado: ' || v_motivo);
  end if;
  insert into public.catalogo_envios (conversation_id, contact_id, origem, cenario)
  values (f.conversation_id, v_conv.contact_id, 'laura', 'despedida') returning id into v_id;
  update public.catalogo_despedida_fila set status = 'enviado', motivo = null, processado_em = now() where id = f.id;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (f.conversation_id, 'sistema', 'catalogo_despedida_auto', jsonb_build_object('fila', f.id, 'envio', v_id), 'ok', 'public.catalogo_despedida_reservar');
  return jsonb_build_object('ok', true, 'id', v_id, 'wa_id', v_conv.wa_id, 'cenario', 'despedida',
    'arquivo', v_cfg ->> 'arquivo', 'media_path', 'catalogo/' || (v_cfg ->> 'arquivo'),
    'legenda', v_cfg ->> 'legenda', 'paginas', (v_cfg ->> 'paginas')::int, 'ja_enviado_antes', false);
exception when unique_violation then
  update public.catalogo_despedida_fila set status = 'pulado', motivo = 'ja_enviado', processado_em = now() where id = p_fila;
  return jsonb_build_object('ok', false, 'motivo', 'ja_enviado');
end $$;
revoke all on function public.catalogo_despedida_reservar(uuid) from public, anon, authenticated;
grant execute on function public.catalogo_despedida_reservar(uuid) to service_role;

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'catalogo-despedida';
    perform cron.schedule('catalogo-despedida', '* * * * *', $job$
      select net.http_post(
        timeout_milliseconds := 30000, url := 'https://bhlosshvwmlyzhbghsrc.supabase.co/functions/v1/catalogo-enviar?modo=fila',
        headers := jsonb_build_object('Content-Type', 'application/json',
          'x-cron-secret', (select decrypted_secret from vault.decrypted_secrets where name = 'cron_secret' limit 1)),
        body := '{}'::jsonb)
      where exists (select 1 from public.catalogo_despedida_fila where status = 'pendente' and agendado_para <= now())
    $job$);
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- 10. Lembrete humano: sem "Olá, você." e produto pelo kit / descrição do orçamento
-- ---------------------------------------------------------------------------------------------------------
do $$ begin
  if to_regprocedure('private.rec_produto_pre_l2(uuid,uuid,integer)') is null then
    alter function private.rec_produto(uuid, uuid, integer) rename to rec_produto_pre_l2;
  end if;
end $$;

create or replace function private.rec_produto(p_orc uuid, p_order uuid, p_max integer default 8)
returns text language plpgsql stable security definer set search_path to '' as $$
declare v_kit text; v_desc text; v_n integer;
begin
  if p_orc is not null then
    select lower(k.nome) into v_kit from public.orcamentos q join public.kits_comerciais k on k.id = q.kit_promocional_id where q.id = p_orc;
    if v_kit is not null then return v_kit; end if;
    select nullif(btrim(q.itens_exibicao -> 0 ->> 'descricao'), ''), jsonb_array_length(coalesce(q.itens_exibicao, '[]'::jsonb))
      into v_desc, v_n
      from public.orcamentos q where q.id = p_orc and jsonb_typeof(q.itens_exibicao) = 'array';
    if v_desc is not null and v_desc ~ '[a-zà-ÿ]' then
      v_desc := array_to_string((regexp_split_to_array(regexp_replace(v_desc, '\s+', ' ', 'g'), ' '))[1:greatest(p_max, 1)], ' ');
      return v_desc || case when v_n > 1 then ' e mais ' || (v_n - 1)::text || ' item(ns)' else '' end;
    end if;
  end if;
  return private.rec_produto_pre_l2(p_orc, p_order, p_max);
end $$;
revoke all on function private.rec_produto(uuid, uuid, integer) from public, anon, authenticated;
revoke all on function private.rec_produto_pre_l2(uuid, uuid, integer) from public, anon, authenticated;

do $$
declare d text;
begin
  d := pg_get_functiondef('private.followup_montar_rec(uuid,timestamptz)'::regprocedure);
  if position('coalesce(n, ''você'')' in d) > 0 then
    execute replace(d, 'coalesce(n, ''você'')', 'coalesce(n, ''tudo bem'')');
  end if;
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- 11. Conhecimento: substituições ágeis (prazo apertado) e nota fiscal antes/depois do pagamento
-- ---------------------------------------------------------------------------------------------------------
insert into public.conhecimento (titulo, conteudo, categoria, tags, fonte, ativo, revisar, slug, quando_usar, resposta_pronta, fatos, proximo_passo)
select 'Prazo apertado: alternativa real mais próxima',
       'Quando o produto pedido não fica pronto a tempo, não diga que vai ver com a produção nem com o dono. Ofereça a alternativa real mais próxima: o mesmo produto com outra tiragem ou acabamento mais simples, ou um produto equivalente de prazo menor (ex.: tag de papel com prazo apertado: cartão de visita no mesmo formato, sem furo). Sempre com o preço de buscar_produto e o prazo de calcular_prazo. Só chame o dono se o cliente recusar todas as opções reais. Se a equipe já combinou uma troca na conversa, siga o que a equipe combinou.',
       'prazo', array['prazo', 'urgente', 'substituicao', 'alternativa'], 'Decisão do dono 11/12/2026 (Lote 2)', true, false,
       'substituicoes-ageis-prazo',
       'Cliente precisa antes do prazo que a ferramenta deu, ou o produto pedido não atende.',
       'Nesse prazo esse modelo não fica pronto, mas tenho uma opção bem parecida que fica: te passo o valor e a data certinha?',
       'Nunca prometer data fora de calcular_prazo. Alternativa sempre com SKU real de buscar_produto.',
       'Oferecer a alternativa com preço e data reais e perguntar se pode fechar.'
where not exists (select 1 from public.conhecimento where slug = 'substituicoes-ageis-prazo');

insert into public.conhecimento (titulo, conteudo, categoria, tags, fonte, ativo, revisar, slug, quando_usar, resposta_pronta, fatos, proximo_passo)
select 'Nota fiscal: antes e depois do pagamento',
       'A nota fiscal sai em todo pedido. Antes do pagamento, os dados da nota (nome ou razão social, CPF ou CNPJ, endereço e e-mail) são preenchidos na própria tela de pagamento do link. Depois de pago, se faltar algum dado, peça só o que falta na conversa e salve com salvar_contato e nota_fiscal = "true".',
       'pagamento', array['nota fiscal', 'nf', 'cnpj', 'cpf'], 'Decisão do dono 11/12/2026 (Lote 2)', true, false,
       'nota-fiscal-antes-depois-pagamento',
       'Cliente pergunta sobre nota fiscal, CNPJ na nota ou dados para faturamento.',
       'A nota sai em todo pedido, tá? Os dados dela vc preenche na própria tela de pagamento do link.',
       'Antes do pagamento: dados no link /pagar. Depois de pago: pedir só o que falta e salvar com nota_fiscal = "true".',
       'Seguir para o fechamento.'
where not exists (select 1 from public.conhecimento where slug = 'nota-fiscal-antes-depois-pagamento');

reset lock_timeout;
