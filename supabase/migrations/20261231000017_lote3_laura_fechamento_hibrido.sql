-- Lote 3 do plano de dezembro (02/12/2026): Laura com fechamento HÍBRIDO, pausa real, rodada que morre não fica muda,
-- trava de buscas, saudação única, SKU fixo do anúncio de cartões, troca de produto (crachá x credencial), lote de cordão
-- e frete coerente. Casos reais: Carlos, Ciro, Leo, Gabe e Filipe (ver docs/agente/manobras-do-dono.md).
-- Aditiva e idempotente: colunas com "if not exists", funções com "create or replace" e cópias *_pre_lote3 criadas só uma vez.

-- ============================================================================================================
-- 0. Estrutura
-- ============================================================================================================
alter table public.agente_execucoes drop constraint if exists agente_execucoes_status_check;
alter table public.agente_execucoes add constraint agente_execucoes_status_check
  check (status = any (array['recebida', 'rodando', 'concluida', 'ignorada', 'agrupada', 'ocupada', 'bloqueada', 'erro', 'descartada']));

alter table public.anuncios_produtos add column if not exists familia text;
alter table public.frete_cotacoes add column if not exists skus text[];
alter table public.orcamentos add column if not exists frete_cotacao_id uuid references public.frete_cotacoes (id) on delete set null;
create index if not exists orcamentos_frete_cotacao_id_idx on public.orcamentos (frete_cotacao_id);

-- Anúncio dos 1.000 cartões couchê 300g 4x4: SKU fixo SV1200 (9,1 x 5,1 cm, R$ 131,99 na planilha), decisão do dono em 30/11.
insert into public.anuncios_produtos (ad_id, ad_nome, sku, familia, observacao, ativo)
select '120248170691500160', '1.000 Cartões 300g 4x4 + Arte Grátis', 'SV1200', 'cartao',
       'Lote 3 (02/12/2026): SKU fixo do anúncio de cartões (tamanho padrão 9,1 x 5,1 cm). Formatos maiores só se o cliente pedir.', true
where not exists (select 1 from public.anuncios_produtos where ad_id = '120248170691500160');
update public.anuncios_produtos set familia = 'cartao' where ad_id = '120248170691500160' and familia is null;

-- ============================================================================================================
-- 1. Funções de apoio
-- ============================================================================================================
-- Família do produto pelo texto (a que aparece primeiro no texto vence: "cordão para crachá" = cordao).
create or replace function private.produto_familia(p_texto text)
returns text language plpgsql stable set search_path = '' as $$
declare v_t text := ' ' || lower(extensions.unaccent(coalesce(p_texto, ''))) || ' '; r record; v_pos int; v_melhor int := 0; v_fam text;
begin
  for r in select * from (values
      ('credencial', '\mcredenc'), ('cracha', '\mcrach'), ('cordao', '\mcord(ao|oes)\M|\mtirante'),
      ('cartao', '\mcart(ao|oes)\M'), ('banner', '\mbanner|\mlona\M|\mfaixa\M'), ('panfleto', '\mpanflet|\mflyer|\mfolheto'),
      ('adesivo', '\madesiv|\metiqueta'), ('convite', '\mconvite'), ('imantado', '\mima\M|\mimantad')) f(fam, re)
  loop
    v_pos := regexp_instr(v_t, r.re);
    if v_pos > 0 and (v_melhor = 0 or v_pos < v_melhor) then v_melhor := v_pos; v_fam := r.fam; end if;
  end loop;
  return v_fam;
end $$;

-- O cliente confirmou produto, quantidade e opção (ou pediu PDF/link, quer pagar, ou vai mostrar o orçamento a alguém).
create or replace function private.msg_confirma_pedido(p_texto text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(p_texto, '') ~* ('(\mfech(a|ado|amos|ar|o)\M|\mpode (ser|fazer|mandar|seguir|fechar|produzir|rodar)\M|\mvou querer\M|\mquero (esse|essa|este|esta|o de|a de|o primeiro|a primeira|o segundo|a segunda|[0-9])'
    || '|\mbora\M|\mconfirm|\mpode sim\M|\mt[aá] (bom|[oó]timo)\M|\messe mesmo\M|\messa mesma\M|\messe a[ií]\M|\mmanda (o |a )?(pdf|link|or[cç]amento)'
    || '|\mvou (mostrar|passar|mandar|levar|repassar) (pra|para|pro|pros|a|o|ao|aos|à)\M|\mlink\M|\mpdf\M|\mquero (pagar|fechar)|\mvou (pagar|fechar)|\mcomo (eu )?(pago|pagar)'
    || '|^\s*(sim|ok|okay|isso|perfeito|beleza|blz|show|fechado|combinado|pode)\s*[.!]*\s*$'
    || '|^\s*[0-9][0-9.]*\s*(un\M|unid|mil\M|cart|panfl|adesiv|crach|cord|banner|credenc|convite))');
$$;

create or replace function private.cliente_confirmou_pedido(p_conversation uuid, p_desde timestamptz default null)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.messages m
     where m.conversation_id = p_conversation and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
       and m.created_at > greatest(coalesce(p_desde, now() - interval '12 hours'), now() - interval '12 hours')
       and private.msg_confirma_pedido(regexp_replace(coalesce(m.body, ''), '^\[[áa]udio\]\s*', '')));
$$;

-- O cliente pediu para VER a arte antes de pagar (única porta da Arte s/ Pagamento no fechamento híbrido).
create or replace function private.cliente_quer_ver_arte_antes(p_conversation uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select exists (
    select 1 from public.messages m
     where m.conversation_id = p_conversation and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
       and m.created_at > now() - interval '48 hours'
       and private.msg_quer_ver_arte(regexp_replace(coalesce(m.body, ''), '^\[[áa]udio\]\s*', '')));
$$;

revoke all on function private.produto_familia(text) from public, anon;
revoke all on function private.msg_confirma_pedido(text) from public, anon;
revoke all on function private.cliente_confirmou_pedido(uuid, timestamptz) from public, anon;
revoke all on function private.cliente_quer_ver_arte_antes(uuid) from public, anon;

-- ============================================================================================================
-- 2. Cérebro: marca apresentou (saudação única), confirmou_pedido e quer_ver_arte_antes
-- ============================================================================================================
create or replace function private.cerebro_recalcular(p_conversation uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  c record; v_ult_out timestamptz; v_in text; v_assunto text; v_duv jsonb; v_itens jsonb := '[]'::jsonb; v_orc jsonb := null;
  v_ant jsonb; v_rec jsonb; v_brain jsonb; o record; v_apresentou boolean;
begin
  select cv.id, cv.contact_id, cv.collected_data, cv.brain into c from public.conversations cv where cv.id = p_conversation;
  if not found then return null; end if;
  select max(m.created_at) into v_ult_out from public.messages m where m.conversation_id = p_conversation and m.direction = 'out';
  select m.body into v_in from public.messages m
   where m.conversation_id = p_conversation and m.direction = 'in' and m.body is not null and m.deleted_at is null
   order by m.created_at desc limit 1;
  v_assunto := case when v_in is null then c.brain ->> 'assunto_atual' else private.cerebro_assunto(v_in) end;
  select coalesce(jsonb_agg(left(x.body, 160) order by x.created_at), '[]'::jsonb) into v_duv from (
    select m.body, m.created_at from public.messages m
     where m.conversation_id = p_conversation and m.direction = 'in' and m.body ~ '\?' and m.deleted_at is null
       and (v_ult_out is null or m.created_at > v_ult_out)
     order by m.created_at desc limit 3) x;
  select q.id, q.numero, q.status, q.total, q.criado_em into o from public.orcamentos q
   where q.contact_id = c.contact_id and q.status in ('rascunho', 'enviado', 'pago') order by q.criado_em desc limit 1;
  if found then
    v_orc := jsonb_build_object('numero', o.numero, 'status', o.status, 'total', o.total);
    select coalesce(jsonb_agg(jsonb_build_object('produto', left(i.descricao, 120), 'quantidade', i.quantidade, 'acabamento', i.acabamento) order by i.criado_em), '[]'::jsonb)
      into v_itens from (select * from public.orcamento_itens where orcamento_id = o.id order by criado_em limit 20) i;
  end if;
  v_ant := coalesce(c.brain -> 'assuntos_recentes', '[]'::jsonb);
  select coalesce(jsonb_agg(y.a order by y.mo), '[]'::jsonb) into v_rec from (
    select z.a, min(z.ord) mo from (
      select v_assunto a, 0::bigint ord where v_assunto is not null
      union all select t.e, t.n from jsonb_array_elements_text(v_ant) with ordinality t(e, n)) z
    group by z.a order by min(z.ord) limit 5) y;
  /* lote3_apresentou */
  v_apresentou := exists (select 1 from public.messages m where m.conversation_id = p_conversation and m.direction = 'out'
                            and m.body ~* '(aqui [ée] a laura|sou a laura)');
  v_brain := jsonb_build_object(
    'versao', 2,
    'interesse', nullif(left(coalesce(c.collected_data ->> 'interesse', ''), 120), ''),
    'quantidade', nullif(left(coalesce(c.collected_data ->> 'quantidade', ''), 20), ''),
    'itens', v_itens,
    'orcamento', v_orc,
    'assunto_atual', v_assunto,
    'assuntos_recentes', v_rec,
    'duvidas_pendentes', v_duv,
    'apresentou', v_apresentou,
    'confirmou_pedido', private.cliente_confirmou_pedido(p_conversation, null),
    'quer_ver_arte_antes', private.cliente_quer_ver_arte_antes(p_conversation),
    'atualizado_em', now());
  update public.conversations set brain = v_brain where id = p_conversation;
  return v_brain;
end $function$;

-- ============================================================================================================
-- 3. Fechamento HÍBRIDO: PDF e link saem quando o cliente confirma; arte s/ pagamento só se ele pedir para ver antes
-- ============================================================================================================
create or replace function public.orcamento_arte_primeiro(p_orcamento uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare o record; v_conf boolean; v_ver boolean;
begin
  select oc.id, oc.conversation_id, oc.order_id, oc.criado_em into o from public.orcamentos oc where oc.id = p_orcamento;
  if not found or o.conversation_id is null then return jsonb_build_object('permitido', true); end if;
  -- arte já publicada no checkout: libera sempre
  if o.order_id is not null and exists (select 1 from public.order_art_previews p where p.order_id = o.order_id) then
    return jsonb_build_object('permitido', true);
  end if;
  /* fechamento_hibrido */
  v_conf := private.cliente_confirmou_pedido(o.conversation_id, null);
  v_ver := private.cliente_quer_ver_arte_antes(o.conversation_id);
  if v_conf then return jsonb_build_object('permitido', true, 'motivo', 'cliente_confirmou'); end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'envio_antes_da_confirmacao_bloqueado', jsonb_build_object('orcamento', p_orcamento, 'quer_ver_arte', v_ver), 'bloqueado', 'public.orcamento_arte_primeiro');
  if v_ver then
    return jsonb_build_object('permitido', false, 'motivo', 'quer_ver_arte_antes',
      'orientacao', 'O cliente pediu para VER a arte antes de pagar: diga o valor total em texto (o da ferramenta), peça o material (logo, textos, telefone, cores) uma única vez e chame abrir_arte_sem_pagamento com o orcamento_id. Não envie PDF nem link agora.');
  end if;
  return jsonb_build_object('permitido', false, 'motivo', 'aguardando_confirmacao',
    'orientacao', 'FECHAMENTO HÍBRIDO: o cliente ainda não confirmou produto, quantidade e opção. Diga o valor total em texto (o da ferramenta) e pergunte de forma objetiva se pode fechar assim. Quando ele confirmar, chame gerar_pdf_orcamento de novo: o PDF e o link saem juntos e a arte vem depois no MESMO link.');
end;
$function$;

-- Arte s/ Pagamento: liga o orçamento recente a um pedido (fim do "sem_orcamento_combinado" mudo do Carlos),
-- só abre depois de PDF e link (ou se o cliente pediu para ver a arte antes) e não repete o pedido de material.
create or replace function public.arte_sem_pagamento_abrir(p_conversation uuid, p_orcamento uuid default null, p_material text default null)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare o record; v_material boolean; v_r jsonb; v_orc uuid; v_ver boolean; v_enviado boolean;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select od.* into o
    from public.orders od
   where od.conversation_id = p_conversation and od.excluido_em is null
     and od.stage in ('novo', 'cotando', 'aguardando_pagamento', 'arte_sem_pagamento')
     and (p_orcamento is null or od.id = (select order_id from public.orcamentos where id = p_orcamento))
   order by od.created_at desc limit 1;
  if not found then
    /* lote3_liga_orcamento */
    select oc.id into v_orc from public.orcamentos oc
     where oc.conversation_id = p_conversation and oc.status in ('rascunho', 'enviado') and oc.order_id is null
       and oc.criado_em > now() - interval '24 hours' and (p_orcamento is null or oc.id = p_orcamento)
     order by oc.criado_em desc limit 1;
    if v_orc is null then
      return jsonb_build_object('ok', false, 'motivo', 'sem_orcamento',
        'orientacao', 'Ainda não existe orçamento: chame montar_orcamento com o produto e a quantidade combinados (uma vez) e siga o FECHAMENTO HÍBRIDO. Não chame abrir_arte_sem_pagamento de novo nesta rodada.');
    end if;
    perform private.orcamento_para_pedido(v_orc);
    select od.* into o from public.orders od
     where od.id = (select order_id from public.orcamentos where id = v_orc) and od.excluido_em is null;
    if not found then
      return jsonb_build_object('ok', false, 'motivo', 'sem_pedido', 'orientacao', 'Diga que vai confirmar com a equipe e não chame esta ferramenta de novo.');
    end if;
  end if;
  if o.stage = 'arte_sem_pagamento' then
    return jsonb_build_object('ok', true, 'status', 'ja_na_fila', 'orientacao', 'A equipe de arte já está com o pedido. Diga que um responsável continua por aqui e não peça nada de novo.');
  end if;
  /* lote3_pdf_primeiro */
  v_ver := private.cliente_quer_ver_arte_antes(p_conversation);
  v_enviado := o.stage = 'aguardando_pagamento'
    or exists (select 1 from public.orcamentos q where q.order_id = o.id and (q.pdf_enviado_em is not null or q.link_pagamento is not null));
  if not v_ver and not v_enviado then
    return jsonb_build_object('ok', false, 'motivo', 'enviar_orcamento_primeiro',
      'orientacao', 'FECHAMENTO HÍBRIDO: primeiro chame gerar_pdf_orcamento com o orcamento_id (o PDF e o link saem juntos). Depois peça o material da arte uma única vez e avise que a arte aparece no MESMO link para conferir antes de pagar.');
  end if;
  v_material := lower(coalesce(p_material, '')) in ('sim', 'true', 's', '1')
    or exists (select 1 from public.messages m
                where m.conversation_id = p_conversation and m.direction = 'in' and m.type in ('image', 'document')
                  and m.created_at > o.created_at);
  if v_material then
    update public.orders set arte_sem_pagamento_pedida_em = coalesce(arte_sem_pagamento_pedida_em, now()) where id = o.id;
    v_r := private.arte_sem_pagamento_mover(o.id);
    return jsonb_build_object('ok', coalesce((v_r ->> 'ok')::boolean, false), 'status', 'movido',
      'orientacao', 'Diga em uma frase que a equipe de arte já recebeu o material e que um responsável continua o atendimento por aqui. Não peça mais nada, não prometa prazo nem valor novo.');
  end if;
  if o.arte_sem_pagamento_pedida_em is not null then
    return jsonb_build_object('ok', true, 'status', 'ja_pedido',
      'orientacao', 'O material da arte JÁ foi pedido antes: NÃO repita o pedido de dados. Responda só o que o cliente perguntou agora, em uma frase curta.');
  end if;
  update public.orders set arte_sem_pagamento_pedida_em = now() where id = o.id;
  return jsonb_build_object('ok', true, 'status', 'aguardando_briefing',
    'orientacao', 'Explique de forma natural que a equipe monta a arte e mostra aqui antes de pagar e envie, em uma mensagem clara, exatamente: "Para o nosso time de arte criar a sua arte, envie logo abaixo todas as informações que você deseja no material (logo, textos, telefone/WhatsApp, serviços e cores de preferência)." Não prometa prazo. Quando o cliente responder, o sistema passa para a equipe sozinho.');
end;
$function$;

-- ============================================================================================================
-- 4. Pausa de verdade: Arte s/ Pagamento ou needs_human = IA parada
-- ============================================================================================================
create or replace function public.agente_bloqueio(p_conversation uuid)
returns text language plpgsql stable security definer set search_path = '' as $function$
declare
  cfg record; v_global boolean; v_conv record; v_hora time; v_dow int; v_dias jsonb;
  v_auto boolean := coalesce((private.persona_cfg() ->> 'pos_pagamento_automatico')::boolean, true);
  v_piloto text[]; v_ult_out text;
begin
  select * into cfg from public.agente_config where id = 1;
  select coalesce((value ->> 'enabled')::boolean, false) into v_global from public.app_settings where key = 'agent';
  if not coalesce(cfg.ia_ligada, false) or not coalesce(v_global, false) then return 'ia_pausada'; end if;

  if not coalesce(cfg.atende_24h, true) then
    v_hora := (now() at time zone 'America/Sao_Paulo')::time;
    v_dow := extract(dow from now() at time zone 'America/Sao_Paulo')::int;
    v_dias := coalesce(cfg.horario_ia -> 'dias', '[0,1,2,3,4,5,6]'::jsonb);
    if not (v_dias @> to_jsonb(v_dow)) or v_hora < coalesce((cfg.horario_ia ->> 'inicio')::time, '00:00'::time)
       or v_hora > coalesce((cfg.horario_ia ->> 'fim')::time, '23:59'::time) then
      return 'fora_do_horario';
    end if;
  end if;

  select cv.contact_id, cv.modo_atendimento, cv.ai_handled, cv.setor, cv.needs_human, ct.optout, ct.wa_id, ct.tags into v_conv
  from public.conversations cv join public.contacts ct on ct.id = cv.contact_id where cv.id = p_conversation;
  if not found then return 'conversa_inexistente'; end if;
  if v_conv.wa_id = any (private.wa_variantes(cfg.whatsapp_dono)) then return 'numero_do_dono'; end if;
  if coalesce(cfg.piloto_ativo, false) and not ('teste' = any (coalesce(v_conv.tags, '{}'))) then
    select coalesce(array_agg(x), '{}') into v_piloto from unnest(cfg.piloto_wa_ids) n, lateral unnest(private.wa_variantes(n)) x;
    if not (v_conv.wa_id = any (v_piloto))
       and (abs(hashtext(coalesce(v_conv.wa_id, ''))) % 100) >= coalesce(cfg.piloto_percentual, 0) then
      return 'fora_do_piloto';
    end if;
  end if;
  if coalesce(v_conv.optout, false) then return 'optout'; end if;
  if coalesce(v_conv.modo_atendimento, 'ia') <> 'ia' or not coalesce(v_conv.ai_handled, true) then return 'modo_humano'; end if;

  /* lote3_pausa_real */
  if exists (select 1 from public.orders o where o.conversation_id = p_conversation and o.excluido_em is null and o.stage = 'arte_sem_pagamento') then
    return 'modo_humano';
  end if;
  if coalesce(v_conv.needs_human, false) then
    -- a mensagem de espera do próprio sistema ("Oi! Recebi sua mensagem e já volto") é retomada sozinha (agente_retomar_travadas)
    select m.body into v_ult_out from public.messages m where m.conversation_id = p_conversation and m.direction = 'out' order by m.created_at desc limit 1;
    if coalesce(v_ult_out, '') not like 'Oi! Recebi sua mensagem e já volto%' then return 'modo_humano'; end if;
  end if;

  if exists (select 1 from public.orders o where o.contact_id = v_conv.contact_id and o.excluido_em is null and o.stage in ('pago', 'arte', 'prova', 'producao')) then
    if not v_auto then return 'pedido_pago'; end if;
    if v_conv.setor in ('arte', 'dono') then
      return 'aguardando_dono';
    end if;
  end if;
  return null;
end;
$function$;

-- ============================================================================================================
-- 5. Rodada que morre não fica muda
-- ============================================================================================================
-- Reprocessa a última mensagem do cliente de uma conversa (mesmo caminho da retomada), com trava de repetição.
create or replace function private.agente_rodada_reprocessar(p_conversation uuid, p_origem text default 'finalizar')
returns boolean language plpgsql security definer set search_path = '' as $function$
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
  select m.id, m.created_at into mi from public.messages m
   where m.conversation_id = p_conversation and m.direction = 'in' and m.deleted_at is null order by m.created_at desc limit 1;
  if not found or mi.created_at < now() - interval '6 hours' then return false; end if;
  if exists (select 1 from public.messages o where o.conversation_id = p_conversation and o.direction = 'out' and o.created_at > mi.created_at) then return false; end if;
  select e.status into v_ex from public.agente_execucoes e where e.message_id = mi.id;
  if found and not (v_ex.status in ('ocupada', 'erro', 'descartada') or (p_origem = 'vigia' and v_ex.status = 'concluida')) then return false; end if;
  select count(*) into v_n from public.agent_logs l where l.conversation_id = p_conversation and l.action = 'retomada' and l.detail ->> 'message_id' = mi.id::text;
  if v_n >= 4 then return false; end if;
  if exists (select 1 from public.agent_logs l where l.conversation_id = p_conversation and l.action = 'retomada'
              and l.detail ->> 'message_id' = mi.id::text and l.created_at > now() - interval '2 minutes') then return false; end if;
  delete from public.agente_execucoes where message_id = mi.id;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (p_conversation, 'sistema', 'retomada', jsonb_build_object('message_id', mi.id, 'origem', p_origem), 'ok', 'private.agente_rodada_reprocessar');
  perform net.http_post(url := v_url, headers := '{"Content-Type": "application/json", "x-gbh-token": "retomada"}'::jsonb, body := jsonb_build_object('message_id', mi.id));
  return true;
end $function$;
revoke all on function private.agente_rodada_reprocessar(uuid, text) from public, anon;

-- A rodada que ia responder e foi descartada (mensagem nova, modo humano) fica marcada com o motivo.
create or replace function public.agente_pode_enviar_rodada(p_conversation uuid, p_message uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_motivo text; m record;
begin
  v_motivo := public.agente_bloqueio(p_conversation);
  if v_motivo is null then
    select created_at, id into m from public.messages where id = p_message;
    if found and exists (select 1 from public.messages x where x.conversation_id = p_conversation and x.direction = 'in'
                            and (x.created_at, x.id) > (m.created_at, m.id)) then
      v_motivo := 'mensagem_nova';
    end if;
  end if;
  if v_motivo is not null then /* lote3_descartada */
    update public.agente_execucoes set motivo = 'descartada:' || v_motivo
     where message_id = p_message and status = 'rodando' and coalesce(motivo, '') not like 'descartada:%';
  end if;
  return jsonb_build_object('pode', v_motivo is null, 'motivo', v_motivo);
end $function$;

create or replace function public.agente_finalizar(p_execucao uuid, p_status text default 'concluida', p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_seg numeric; v_conv uuid; v_mot text;
begin
  select motivo into v_mot from public.agente_execucoes where id = p_execucao;
  update public.agente_execucoes
     set status = case when p_status = 'concluida' and coalesce(v_mot, '') like 'descartada:%' then 'descartada'
                       when p_status = 'concluida' and coalesce(v_mot, '') like 'bloqueada:%' then 'bloqueada'
                       else p_status end,
         motivo = coalesce(p_motivo, motivo), finalizado_em = now()
   where id = p_execucao
  returning extract(epoch from (now() - iniciado_em)), conversation_id into v_seg, v_conv;
  if coalesce(v_seg, 0) > 90 then perform private.agente_alertar_lenta(p_execucao, v_seg); end if;
  /* lote3_reprocessar */
  if v_conv is not null then perform private.agente_rodada_reprocessar(v_conv, 'finalizar'); end if;
  return (select jsonb_build_object('ok', true, 'tokens', tokens_entrada + tokens_saida, 'custo', custo_estimado) from public.agente_execucoes where id = p_execucao);
end;
$function$;

-- Idempotência: rodada descartada também conta como já processada.
do $$
declare v_def text;
begin
  v_def := pg_get_functiondef('public.agente_iniciar(uuid)'::regprocedure);
  if position('''descartada''' in v_def) = 0 then
    v_def := replace(v_def, 'if v_ex.status in (''rodando'', ''concluida'') then', 'if v_ex.status in (''rodando'', ''concluida'', ''descartada'') then');
    execute v_def;
  end if;
end $$;

-- Vigia de silêncio (150 s): reprocessa a última mensagem; só alerta o dono se, passados 15 min, nada saiu.
create or replace function private.agente_silencio_vigiar()
returns integer language plpgsql security definer set search_path = '' as $function$
declare r record; n integer := 0;
begin
  for r in
    select c.id as conversation_id, c.contact_id, m.id as msg_id, m.created_at
      from public.conversations c
      join lateral (
        select m1.id, m1.created_at from public.messages m1
         where m1.conversation_id = c.id and m1.direction = 'in' and m1.deleted_at is null
         order by m1.created_at desc limit 1
      ) m on true
     where c.modo_atendimento = 'ia'
       and coalesce(c.ai_handled, true)
       and m.created_at between now() - interval '12 hours' and now() - interval '150 seconds' /* vigia_150s */
       and not exists (select 1 from public.messages o where o.conversation_id = c.id and o.direction = 'out' and o.created_at >= m.created_at)
       and not exists (select 1 from public.agente_execucoes e where e.conversation_id = c.id and (e.status = 'rodando' and e.iniciado_em > now() - interval '5 minutes' or e.teste))
  loop
    if private.agente_rodada_reprocessar(r.conversation_id, 'vigia') then
      n := n + 1;
    elsif r.created_at < now() - interval '15 minutes' then
      perform public.alerta_criar('agente_falhou', 'baixa', r.contact_id, r.conversation_id, null,
        'A Laura não respondeu esta conversa e a retomada automática não resolveu. Confira a conversa.',
        jsonb_build_object('mensagem_id', r.msg_id, 'origem', 'vigia_silencio'), 'silencio:' || r.msg_id, null);
      n := n + 1;
    end if;
  end loop;
  return n;
end $function$;

-- Nova tentativa do WF2 zera os contadores da rodada e marca o reinício nas buscas (o histórico fica).
create or replace function public.agente_rodada_reiniciar(p_execucao uuid)
returns jsonb language sql security definer set search_path = '' as $$
  update public.agente_execucoes set ferramentas = '{}'::jsonb, buscas = coalesce(buscas, '[]'::jsonb) || '[{"r": true}]'::jsonb
   where id = p_execucao returning jsonb_build_object('ok', true);
$$;
revoke all on function public.agente_rodada_reiniciar(uuid) from public, anon, authenticated;
grant execute on function public.agente_rodada_reiniciar(uuid) to service_role;

-- ============================================================================================================
-- 6. Guarda das ferramentas: mensagem nova aborta cedo, retry não duplica orçamento/link, 3 buscas por item
-- ============================================================================================================
create or replace function public.agente_tool_inicio(p_execucao uuid, p_ferramenta text, p_args jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  cfg record; v_n integer; v_total integer; v_falha text; v_ferr jsonb; v_buscas jsonb := '[]'::jsonb;
  v_termo text; v_qtd text; v_bloqueio text; v_idem integer; v_len integer; v_vazias integer; v_sim integer;
  ex record; v_fam text; v_desde_reset jsonb; v_mesma integer; v_n_reset integer; v_orc record; v_orient text;
begin
  select * into cfg from public.agente_config where id = 1;
  if exists (select 1 from public.agente_execucoes ex2 where ex2.id = p_execucao and ex2.rascunho) /* rascunho_bloqueio */
     and p_ferramenta not in ('buscar_produto', 'buscar_conhecimento', 'montar_orcamento', 'verificar_frete', 'salvar_contato') then
    return jsonb_build_object('permitido', false, 'motivo', 'rascunho');
  end if;
  select e.conversation_id, e.message_id, e.iniciado_em, e.teste, e.rascunho into ex from public.agente_execucoes e where e.id = p_execucao;

  /* lote3_mensagem_nova: o cliente escreveu de novo; a resposta desta rodada seria descartada, então para já */
  if found and ex.message_id is not null and not coalesce(ex.teste, false) and not coalesce(ex.rascunho, false)
     and exists (select 1 from public.messages x join public.messages m0 on m0.id = ex.message_id
                  where x.conversation_id = ex.conversation_id and x.direction = 'in' and x.deleted_at is null
                    and (x.created_at, x.id) > (m0.created_at, m0.id)) then
    perform public.agente_log(p_execucao, 'loop_ferramenta', p_ferramenta, null, 0, 0, null, jsonb_build_object('motivo', 'mensagem_nova'), 'bloqueado');
    return jsonb_build_object('permitido', false, 'motivo', 'mensagem_nova',
      'orientacao', 'O cliente mandou mensagem nova: encerre esta rodada agora, sem chamar mais ferramentas, respondendo só "ok". A próxima rodada responde tudo junto.');
  end if;

  /* lote3_ja_enviado_na_rodada: retry nunca gera 2º orçamento, 2º PDF nem 2º link (caso Gabe) */
  if found and p_ferramenta in ('montar_orcamento', 'gerar_pdf_orcamento', 'gerar_link_pagamento', 'oferecer_condicao_especial') then
    select q.numero, q.pdf_enviado_em, q.pagamento_gerado_em into v_orc from public.orcamentos q
     where q.conversation_id = ex.conversation_id and q.status in ('rascunho', 'enviado')
       and (q.pdf_enviado_em >= ex.iniciado_em or q.pagamento_gerado_em >= ex.iniciado_em)
     order by q.criado_em desc limit 1;
    if found then
      v_orient := 'O orçamento ' || private.orcamento_numero(v_orc.numero) || ' e o link de pagamento JÁ foram enviados nesta rodada. Não chame mais ferramentas de orçamento: escreva só uma frase curta confirmando o que foi enviado e peça o material da arte (logo, textos, telefone, cores), avisando que a arte aparece no mesmo link para conferir antes de pagar.';
      perform public.agente_log(p_execucao, 'loop_ferramenta', p_ferramenta, null, 0, 0, null, jsonb_build_object('motivo', 'ja_enviado_na_rodada'), 'bloqueado');
      return jsonb_build_object('permitido', false, 'motivo', 'ja_enviado_na_rodada', 'orientacao', v_orient);
    end if;
  end if;

  update public.agente_execucoes
  set ferramentas = jsonb_set(ferramentas, array[p_ferramenta], to_jsonb(coalesce((ferramentas ->> p_ferramenta)::int, 0) + 1))
  where id = p_execucao
  returning ferramentas, teste_falha, buscas into v_ferr, v_falha, v_buscas;
  if v_ferr is null then return jsonb_build_object('permitido', false, 'motivo', 'sem_execucao'); end if;
  v_n := (v_ferr ->> p_ferramenta)::int;
  select coalesce(sum(value::int), 0) into v_total from jsonb_each_text(v_ferr);
  if v_n > cfg.max_ferramenta_por_rodada or v_total > cfg.max_chamadas_por_rodada then
    perform public.agente_log(p_execucao, 'loop_ferramenta', p_ferramenta, null, 0, 0, null, jsonb_build_object('chamadas', v_n, 'total', v_total), 'bloqueado');
    return jsonb_build_object('permitido', false, 'motivo', 'loop', 'chamadas', v_n);
  end if;

  if p_ferramenta = 'buscar_produto' then
    v_termo := btrim(regexp_replace(lower(extensions.unaccent(coalesce(p_args ->> 'termo', ''))), '[^a-z0-9 ]+', ' ', 'g'));
    v_termo := regexp_replace(v_termo, '\s+', ' ', 'g');
    v_qtd := coalesce(p_args ->> 'quantidade', '');
    v_len := jsonb_array_length(v_buscas);
    v_fam := coalesce(private.produto_familia(v_termo), nullif(substring(v_termo from '([a-z]{3,})'), ''), '?');
    if v_termo <> '' then
      select count(*) into v_idem from jsonb_array_elements(v_buscas) b where b ->> 't' = v_termo and coalesce(b ->> 'q', '') = v_qtd;
      if v_idem >= 3 then v_bloqueio := 'busca_repetida'; end if;
      if v_bloqueio is null and v_len >= 5 then
        select count(*) into v_sim from (select b from jsonb_array_elements(v_buscas) with ordinality t(b, i) where b ? 't' order by i desc limit 5) x
         where private.jaccard_tokens(x.b ->> 't', v_termo) >= 0.5;
        if v_sim >= 5 then v_bloqueio := 'busca_sem_progresso'; end if;
      end if;
    end if;
    if v_bloqueio is null and v_len >= 3 then
      select count(*) filter (where (x.b ->> 'v') = 'true') into v_vazias from (select b from jsonb_array_elements(v_buscas) with ordinality t(b, i) where b ? 't' order by i desc limit 3) x;
      if v_vazias = 3 then v_bloqueio := 'buscas_sem_retorno'; end if;
    end if;
    /* lote3_limite_buscas: no máximo 3 buscas por item (família) e 6 por tentativa */
    if v_bloqueio is null then
      select coalesce(jsonb_agg(b order by i), '[]'::jsonb) into v_desde_reset from jsonb_array_elements(v_buscas) with ordinality t(b, i)
       where i > coalesce((select max(i2) from jsonb_array_elements(v_buscas) with ordinality t2(b2, i2) where b2 ? 'r'), 0);
      select count(*) filter (where coalesce(b ->> 'f', '?') = v_fam), count(*) into v_mesma, v_n_reset from jsonb_array_elements(v_desde_reset) b;
      if v_mesma >= 3 or v_n_reset >= 6 then v_bloqueio := 'limite_buscas'; end if;
    end if;
    if v_bloqueio is not null then
      perform public.agente_log(p_execucao, 'loop_ferramenta', p_ferramenta, null, 0, 0, null,
        jsonb_build_object('motivo', v_bloqueio, 'termo', v_termo, 'quantidade', v_qtd, 'familia', v_fam, 'buscas', v_len), 'bloqueado');
      return jsonb_build_object('permitido', false, 'motivo', v_bloqueio, 'chamadas', v_n,
        'orientacao', 'Limite de buscas deste item nesta rodada. Não busque de novo: use a melhor opção que já apareceu (a do anúncio, se houver) e siga com o cliente; se nada serviu, ofereça a mais próxima e pergunte se atende.');
    end if;
    update public.agente_execucoes set buscas = v_buscas || jsonb_build_array(jsonb_build_object('t', v_termo, 'q', v_qtd, 'v', null, 'f', v_fam)) where id = p_execucao;
  end if;
  return jsonb_build_object('permitido', true, 'simular_falha', coalesce(v_falha = p_ferramenta, false), 'chamada', v_n);
end;
$function$;

-- ============================================================================================================
-- 7. Trava de saída: saudação única e motivo de bloqueio gravado na rodada
-- ============================================================================================================
create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  r jsonb := public.agente_saida_base_execucao(p_execucao, p_texto);
  v_prom text[]; v_ct uuid; v_mot jsonb; v_s text; v_san text := ''; v_soft boolean; v_fq jsonb; v_rep boolean := false; v_dup text;
  v_conv uuid; v_base text; v_san2 text := '';
  v_re_apres text := '(aqui [ée] a laura|sou a laura|me chamo laura|meu nome [ée] laura)';
begin
  -- O endereço do balcão da Praça Sete (Rua Rio de Janeiro, 462, 22º andar, sala 2217) é o endereço comercial público da Sua Gráfica BH
  -- e faz parte das orientações oficiais de balcão na qualificação e fechamento. Nunca deve ser bloqueado como vazamento.
  if r -> 'motivos' ? 'vazamento:endereco' then
    v_mot := (select coalesce(jsonb_agg(m), '[]'::jsonb) from jsonb_array_elements_text(r -> 'motivos') m where m <> 'vazamento:endereco');
    r := jsonb_set(r, '{motivos}', v_mot);
    r := jsonb_set(r, '{ok}', to_jsonb(jsonb_array_length(v_mot) = 0));
  end if;
  if coalesce(p_texto, '') ~* '(calling tools?\s*:|control_token|default_api|\mcall_[0-9]{4,}|tool_call)' then
    r := jsonb_set(r, '{ok}', 'false'::jsonb);
    r := jsonb_set(r, '{motivos}', coalesce(r -> 'motivos', '[]'::jsonb) || '"vazamento:chamada_de_ferramenta"'::jsonb);
  end if;
  v_prom := public.agente_promessas_indevidas_execucao(p_execucao, p_texto);
  v_prom := v_prom || private.saida_travas_extra(p_execucao, p_texto);
  if coalesce(p_texto, '') ~* '((vou|iremos|irei|posso|podemos|farei|faremos)\s+(te\s+)?(reembolsar|estornar|devolver|ressarcir)|(reembolsarei|estornarei|devolverei|ressarcirei)|te\s+(reembolsamos|devolvemos))'
     and not v_prom @> array['promessa:reembolso'] then
    v_prom := array_append(v_prom, 'promessa:reembolso');
  end if;
  if array_length(v_prom, 1) > 0 then
    r := jsonb_set(r, '{ok}', 'false'::jsonb);
    r := jsonb_set(r, '{motivos}', coalesce(r -> 'motivos', '[]'::jsonb) || to_jsonb(v_prom));
  end if;
  select ex.conversation_id into v_conv from public.agente_execucoes ex where ex.id = p_execucao;
  select private.ficha_respostas(v_conv) into v_fq;
  if v_fq ->> 'quantidade_informada' is not null and (v_fq ->> 'quantidade_em')::timestamptz > now() - interval '36 hours' then /* pergunta_repetida */
    v_rep := exists (select 1 from regexp_split_to_table(coalesce(p_texto, ''), '(?<=[.!?])\s+|\n+') z
                      where z ~* '(quantos|quantas|qual (é )?a quantidade|que quantidade)' and z ~ '\?' and z !~* '(cord[aã]o|cord[oõ]es|tirante|brinde)');
    if v_rep then
      r := jsonb_set(r, '{ok}', 'false'::jsonb);
      r := jsonb_set(r, '{motivos}', coalesce(r -> 'motivos', '[]'::jsonb) || '"pergunta_repetida:quantidade"'::jsonb);
    end if;
  end if;
  if not coalesce((r ->> 'ok')::boolean, true) then /* texto_saneado */
    v_soft := not exists (select 1 from jsonb_array_elements_text(r -> 'motivos') mm where mm not like 'promessa:%' and mm not like 'pergunta_repetida:%' and mm <> 'preco_nao_verificado');
    if v_soft then
      for v_s in select btrim(x) from regexp_split_to_table(coalesce(p_texto, ''), '(?<=[.!?])\s+|\n+') x where btrim(x) <> '' loop
        if jsonb_array_length(public.agente_saida_base_execucao(p_execucao, v_s) -> 'motivos') = 0
           and coalesce(array_length(public.agente_promessas_indevidas_execucao(p_execucao, v_s), 1), 0) = 0
           and coalesce(array_length(private.saida_travas_extra(p_execucao, v_s), 1), 0) = 0
           and not (v_rep and v_s ~* '(quantos|quantas|qual (é )?a quantidade|que quantidade)' and v_s ~ '\?' and v_s !~* '(cord[aã]o|cord[oõ]es|tirante|brinde)') then
          v_san := v_san || case when v_san = '' then '' else ' ' end || v_s;
        end if;
      end loop;
      r := r || jsonb_build_object('soft_only', true, 'texto_saneado', case when length(v_san) >= 25 then v_san end);
    else
      r := r || jsonb_build_object('soft_only', false);
    end if;
  end if;
  if coalesce((r ->> 'ok')::boolean, true) then
    v_dup := private.saida_repeticao(p_execucao, p_texto);
    if v_dup is not null then
      r := r || jsonb_build_object('ok', false, 'soft_only', true, 'texto_saneado', v_dup, 'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || '"repeticao:frase"'::jsonb);
    end if;
  end if;
  /* lote3_saudacao_unica: quem já se apresentou na conversa não se apresenta de novo */
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto when coalesce((r ->> 'soft_only')::boolean, false) then r ->> 'texto_saneado' end;
  if v_base is not null and v_base ~* v_re_apres
     and exists (select 1 from public.messages m where m.conversation_id = v_conv and m.direction = 'out' and m.body ~* v_re_apres) then
    for v_s in select btrim(x) from regexp_split_to_table(v_base, '(?<=[.!?])\s+|\n+') x where btrim(x) <> '' loop
      if v_s !~* v_re_apres and v_s !~* '^(oi|ol[aá])\M[^.!?]{0,40}(tudo bem)?\s*[?!.]*$' then
        v_san2 := v_san2 || case when v_san2 = '' then '' else ' ' end || v_s;
      end if;
    end loop;
    r := r || jsonb_build_object('ok', false, 'soft_only', true, 'texto_saneado', case when length(v_san2) >= 25 then v_san2 end,
      'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || '"reapresentacao"'::jsonb);
  end if;
  if not coalesce((r ->> 'ok')::boolean, true) then /* saida_rascunho_bloqueado */
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (v_conv, 'ia', 'saida_rascunho_bloqueado',
            jsonb_build_object('motivos', r -> 'motivos', 'soft_only', r -> 'soft_only', 'rascunho', left(coalesce(p_texto, ''), 4000)),
            'bloqueado', 'private.agente_saida_segura');
    if not coalesce((r ->> 'soft_only')::boolean, false) or r ->> 'texto_saneado' is null then /* lote3_bloqueada */
      update public.agente_execucoes set motivo = left('bloqueada:' || (r -> 'motivos')::text, 200)
       where id = p_execucao and coalesce(motivo, '') not like 'descartada:%';
    end if;
  else
    update public.agente_execucoes set motivo = null where id = p_execucao and motivo like 'bloqueada:%';
  end if;
  return r;
end;
$function$;

-- ============================================================================================================
-- 8. buscar_produto: SKU fixo do anúncio em 1º lugar e aviso de troca de produto (crachá x credencial)
-- ============================================================================================================
do $$
declare v_def text;
begin
  if to_regprocedure('private.buscar_produto_pre_lote3(text,integer,jsonb)') is null then
    v_def := pg_get_functiondef('public.buscar_produto(text,integer,jsonb)'::regprocedure);
    v_def := replace(v_def, 'FUNCTION public.buscar_produto(', 'FUNCTION private.buscar_produto_pre_lote3(');
    execute v_def;
    execute 'revoke all on function private.buscar_produto_pre_lote3(text,integer,jsonb) from public, anon';
  end if;
end $$;

create or replace function public.buscar_produto(p_termo text, p_quantidade integer default null, p_filtros jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  r jsonb := private.buscar_produto_pre_lote3(p_termo, p_quantidade, p_filtros);
  v_conv uuid; a record; v_ad_fam text; v_fam text; v_ops jsonb; v_pad jsonb; v_rest jsonb; v_lote int; v_ad_nome text;
  v_comp boolean;
begin
  if (coalesce(p_filtros, '{}'::jsonb) ->> 'conversation_id') !~* '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$' then return r; end if;
  if jsonb_typeof(r) <> 'object' or coalesce((r ->> 'busca_por_sku')::boolean, false) then return r; end if;
  v_conv := (p_filtros ->> 'conversation_id')::uuid;
  select ap.sku, ap.familia, coalesce(cv.last_referral, ct.first_referral) ->> 'headline' as headline into a
    from public.conversations cv join public.contacts ct on ct.id = cv.contact_id
    left join public.anuncios_produtos ap on ap.ad_id = coalesce(cv.last_referral, ct.first_referral) ->> 'source_id' and ap.ativo
   where cv.id = v_conv;
  if not found then return r; end if;
  v_ad_fam := coalesce(a.familia, private.produto_familia(a.headline));
  if v_ad_fam is null then return r; end if;
  v_fam := private.produto_familia(p_termo);

  /* lote3_padrao_anuncio */
  if a.sku is not null and v_fam = v_ad_fam and nullif(btrim(coalesce(p_filtros ->> 'acabamento', '')), '') is null then
    select c.quantidade into v_lote from public.catalogo c where c.sku = a.sku and coalesce(c.vendavel, false);
    if v_lote is not null and (p_quantidade is null or p_quantidade in (0, 1) or p_quantidade = v_lote) then
      v_ops := coalesce(r -> 'opcoes', '[]'::jsonb);
      select x.o into v_pad from jsonb_array_elements(v_ops) x(o) where x.o ->> 'sku' = a.sku limit 1;
      if v_pad is null then
        v_pad := private.buscar_enriquecer_opcao(private.buscar_sku_exato(a.sku, p_quantidade) -> 'opcoes' -> 0);
      end if;
      if v_pad is not null and jsonb_typeof(v_pad) = 'object' then
        select coalesce(jsonb_agg(x.o order by x.i), '[]'::jsonb) into v_rest from jsonb_array_elements(v_ops) with ordinality x(o, i) where x.o ->> 'sku' is distinct from a.sku;
        r := jsonb_set(r, '{opcoes}', jsonb_build_array(v_pad || jsonb_build_object('padrao_anuncio', true)) || v_rest);
        r := r || jsonb_build_object('padrao_anuncio', true,
          'orientacao_anuncio', 'O cliente veio do anúncio: a PRIMEIRA opção (padrao_anuncio) é exatamente o produto e o preço do anúncio, no tamanho padrão 9,1 x 5,1 cm. Cote sempre essa primeiro e use esse SKU no montar_orcamento. Formato maior ou fora do padrão (ex.: 9,8 x 6 cm) só se o cliente pedir, sempre dizendo o tamanho e o preço dele.');
      end if;
    end if;
  end if;

  /* lote3_troca_de_produto */
  v_comp := (v_ad_fam in ('cracha', 'credencial') and v_fam = 'cordao') or (v_ad_fam = 'cordao' and v_fam in ('cracha', 'credencial'));
  if v_fam is not null and v_fam <> v_ad_fam and not v_comp then
    v_ad_nome := case v_ad_fam when 'cracha' then 'crachá' when 'credencial' then 'credencial' when 'cartao' then 'cartão de visita' when 'cordao' then 'cordão' else v_ad_fam end;
    r := r || jsonb_build_object('troca_de_produto', jsonb_build_object('anuncio', v_ad_fam, 'pedido', v_fam),
      'orientacao_troca', case
        when v_ad_fam = 'cracha' and v_fam = 'credencial' then 'ATENÇÃO: o cliente veio do anúncio de CRACHÁ, mas agora falou em CREDENCIAL, que é outro produto (maior, outro material, outro preço e outro prazo). Diga isso explicitamente em uma frase ("a credencial é diferente do crachá do anúncio") e confirme qual dos dois ele quer antes de orçar.'
        when v_ad_fam = 'credencial' and v_fam = 'cracha' then 'ATENÇÃO: o cliente veio do anúncio de CREDENCIAL, mas agora falou em CRACHÁ, que é outro produto (menor, outro material e outro preço). Diga isso explicitamente e confirme qual dos dois ele quer antes de orçar.'
        else 'ATENÇÃO: o cliente veio do anúncio de ' || v_ad_nome || ' e agora pediu outro produto. Diga com clareza que é um produto diferente do anúncio e confirme se ele quer além ou no lugar do produto do anúncio antes de orçar.' end);
  end if;
  return r;
end;
$function$;

-- ============================================================================================================
-- 9. montar_orcamento: lote de cordão (quantidade ajustada com aviso) e frete com a cotação exata do SKU
-- ============================================================================================================
do $$
declare v_def text;
begin
  if to_regprocedure('private.montar_orcamento_pre_lote3(uuid,jsonb,jsonb)') is null then
    v_def := pg_get_functiondef('public.montar_orcamento(uuid,jsonb,jsonb)'::regprocedure);
    v_def := replace(v_def, 'FUNCTION public.montar_orcamento(', 'FUNCTION private.montar_orcamento_pre_lote3(');
    execute v_def;
    execute 'revoke all on function private.montar_orcamento_pre_lote3(uuid,jsonb,jsonb) from public, anon';
  end if;
end $$;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  it jsonb; v_novos jsonb := '[]'::jsonb; cl record; v_un int; v_lotes int; v_aj int; v_outros text;
  v_ajustes jsonb := '[]'::jsonb; v_avisos text[] := '{}'; v_cord int := 0; v_ident int := 0;
  v_res jsonb; v_id uuid; q record; v_cot record; v_skus text[];
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  /* lote3_lote_cordao */
  if jsonb_typeof(p_itens) = 'array' then
    for it in select * from jsonb_array_elements(p_itens) loop
      select c.sku, c.quantidade, c.grupo_produto, c.descricao, c.especificacao_normalizada into cl
        from public.catalogo c where c.sku = upper(btrim(coalesce(it ->> 'sku', '')));
      v_un := case when coalesce(it ->> 'unidades', '') ~ '^\s*[0-9]+\s*$' then (it ->> 'unidades')::int end;
      if cl.sku is not null and coalesce(cl.grupo_produto, '') ~* 'cord' and coalesce(cl.quantidade, 1) > 1 and v_un is not null and v_un > 0
         and mod(v_un, cl.quantidade) <> 0 then
        v_lotes := ceil(v_un::numeric / cl.quantidade)::int;
        v_aj := v_lotes * cl.quantidade;
        select string_agg(distinct c2.quantidade::text, ', ' order by c2.quantidade::text) into v_outros from public.catalogo c2
         where c2.active and coalesce(c2.vendavel, false) and c2.grupo_produto = cl.grupo_produto
           and regexp_replace(coalesce(c2.especificacao_normalizada, ''), '\s[0-9]+$', '') = regexp_replace(coalesce(cl.especificacao_normalizada, ''), '\s[0-9]+$', '');
        it := it || jsonb_build_object('quantidade', v_lotes, 'unidades', v_aj);
        v_ajustes := v_ajustes || jsonb_build_object('item', left(cl.descricao, 60), 'pedido', v_un, 'quantidade_ajustada', v_aj, 'lote', cl.quantidade);
        v_avisos := array_append(v_avisos, format('O cordão é vendido em lotes de %s unidades: para %s unidades o orçamento saiu com %s (%s lote(s)). Diga isso ao cliente com clareza%s.',
          cl.quantidade, v_un, v_aj, v_lotes, case when v_outros is not null then ' (lotes deste modelo: ' || v_outros || ')' else '' end));
        v_un := v_aj;
      end if;
      if cl.sku is not null and v_un is not null then
        if coalesce(cl.grupo_produto, '') ~* 'cord' then v_cord := v_cord + v_un;
        elsif coalesce(cl.grupo_produto, '') || ' ' || coalesce(cl.descricao, '') ~* '(crach|credenc|identifica)' then v_ident := v_ident + v_un; end if;
      end if;
      v_novos := v_novos || jsonb_build_array(it);
    end loop;
    if v_cord > 0 and v_ident > 0 and v_cord <> v_ident then
      v_avisos := array_append(v_avisos, format('A quantidade de cordões (%s) é diferente da de crachás/credenciais (%s). Avise o cliente e confirme se é isso mesmo.', v_cord, v_ident));
    end if;
  else
    v_novos := p_itens;
  end if;

  v_res := private.montar_orcamento_pre_lote3(p_contact, v_novos, p_opcoes);

  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' then
    v_id := (v_res ->> 'orcamento_id')::uuid;
    /* lote3_frete_cotacao */
    select o.id, o.conversation_id, o.cep, o.frete_modo, o.frete_valor into q from public.orcamentos o where o.id = v_id;
    if found and q.frete_modo = 'correios' and q.cep is not null then
      select coalesce(array_agg(i.sku), '{}') into v_skus from public.orcamento_itens i where i.orcamento_id = v_id and i.sku is not null;
      select c.id, c.valor, c.skus into v_cot from public.frete_cotacoes c
       where c.conversation_id = q.conversation_id and c.cep = q.cep and c.servico = lower(coalesce(p_opcoes ->> 'frete_servico', ''))
         and c.valor = q.frete_valor and c.criado_em > now() - interval '3 days'
       order by (c.skus is not null and c.skus && v_skus) desc, c.criado_em desc limit 1;
      if found then
        update public.orcamentos set frete_cotacao_id = v_cot.id where id = v_id;
        if v_cot.skus is not null and not (v_cot.skus && v_skus) then
          v_avisos := array_append(v_avisos, 'O frete foi cotado para outro produto: chame verificar_frete com os itens deste orçamento antes de citar o valor do frete.');
        end if;
      end if;
    end if;
    if jsonb_array_length(v_ajustes) > 0 then v_res := v_res || jsonb_build_object('quantidade_ajustada', v_ajustes); end if;
    if cardinality(v_avisos) > 0 then v_res := v_res || jsonb_build_object('aviso_lote', array_to_string(v_avisos, ' ')); end if;
  end if;
  return v_res;
end $function$;

-- ============================================================================================================
-- 10. Cotação de frete guarda os SKUs (o valor citado ao cliente é o da cotação com o produto)
-- ============================================================================================================
comment on column public.frete_cotacoes.skus is 'SKUs usados na cotação (Lote 3). Cotação sem itens não é gravada: é só estimativa "a partir de".';
comment on column public.orcamentos.frete_cotacao_id is 'Cotação exata de frete usada no orçamento (Lote 3): o checkout mostra o mesmo valor.';
