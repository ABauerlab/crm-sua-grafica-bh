-- Auditoria dos 6 atendimentos reais da Laura (16/12/2026): aditiva e idempotente.
-- 1) Sinônimos da busca: raspadinha/raspe e ganhe/tinta raspável -> Cartão Premiado; baralho/cartas terapêuticas/tarot -> Baralhos.
-- 2) Trava de saída (agente_saida_segura): promessa de foto sem imagem, resposta seca, espera sem ação, mandar comprar fora,
--    "não trabalhamos" sem busca alternativa. As travas de pagamento (Pix só pelo /pagar) continuam intactas, pois a nova camada
--    só ACRESCENTA motivos ao resultado da camada anterior.
-- 3) verificar_frete_conversa: frete olha o pedido da conversa (valor, itens, pedido já pago), então "pedido pronto para envio" no
--    Centro de BH recebe o frete grátis certo.
-- 4) Vigia de silêncio: a frase neutra que a trava manda ("um minutinho...") deixa de contar como resposta; uma retomada automática.
set lock_timeout = '5s';

-- 1) Sinônimos (sem duplicar) ---------------------------------------------------------------------------------------------
insert into public.sinonimos (grupo, termo)
select v.grupo, v.termo
  from (values
    ('cartao premiado', 'raspadinhas'),
    ('cartao premiado', 'raspe e ganhe'),
    ('cartao premiado', 'tinta raspavel'),
    ('cartao premiado', 'cartao raspavel'),
    ('cartao premiado', 'cartao de raspar'),
    ('cartao premiado', 'cupom raspavel'),
    ('cartao premiado', 'cartoes premiados'),
    ('baralho', 'baralho'),
    ('baralho', 'baralhos'),
    ('baralho', 'cartas terapeuticas'),
    ('baralho', 'carta terapeutica'),
    ('baralho', 'cartas de baralho'),
    ('baralho', 'jogo de cartas'),
    ('baralho', 'tarot'),
    ('baralho', 'oraculo'),
    ('baralho', 'deck de cartas')
  ) v (grupo, termo)
 on conflict (grupo, termo) do nothing;

-- 2) Camada nova da trava de saída -----------------------------------------------------------------------------------------
-- Devolve {motivos: text[], orientacao: text}. Pura em relação ao tempo: p_ate permite validar contra mensagens históricas.
create or replace function private.laura_auditoria_motivos(p_conv uuid, p_texto text, p_ferr jsonb, p_ate timestamptz default now())
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  t text := lower(extensions.unaccent(coalesce(p_texto, '')));
  f jsonb := case when jsonb_typeof(p_ferr) = 'object' then p_ferr else '{}'::jsonb end;
  v_mot text[] := '{}'; v_ori text[] := '{}';
  s text; v_dono boolean; v_busca int; v_img boolean; v_doc boolean; v_ult_out timestamptz; v_pend boolean;
  v_foto_passado boolean := false; v_foto_futuro boolean := false; v_doc_passado boolean := false; v_espera boolean := false;
  v_fora boolean := false; v_nega boolean := false; v_norm text;
begin
  if t = '' then return jsonb_build_object('motivos', '[]'::jsonb, 'orientacao', ''); end if;
  v_dono := coalesce((f ->> 'chamar_dono')::int, 0) > 0;
  v_busca := coalesce((f ->> 'buscar_produto')::int, 0);

  -- frase a frase (o ponto só separa quando vem espaço depois; frase com pergunta é oferta, não afirmação)
  for s in select btrim(x) from regexp_split_to_table(t, '(?<=[.!?])\s+|\n+') x where btrim(x) <> '' loop
    continue when s ~ '\?' or s ~ '\mnao\M';
    if s ~ '\m(foto|fotos|fotografia|fotografias|imagem|imagens)\M'
       and (s ~ '\m(acabei de (te )?(enviar|mandar)|te (enviei|mandei)|enviei|mandei|estou (te )?(enviando|mandando)|ja (te )?(enviei|mandei)|foram enviadas?)\M'
            or s ~ '\mseguem?\M (a|as|uma|umas|aqui|abaixo|acima|ai|logo)\M[^.!?]{0,12}\m(foto|fotos|imagem|imagens)\M') then
      v_foto_passado := true;
    end if;
    if s ~ '\m(vou|vamos|irei|posso|ja|logo)\M[^.!?]{0,30}\m(enviar|mandar|passar)\M[^.!?]{0,40}\m(foto|fotos|imagem|imagens)\M'
       or s ~ '\m(separando|separar|separo|buscando)\M[^.!?]{0,40}\m(foto|fotos|exemplos|imagens)\M' then
      v_foto_futuro := true;
    end if;
    if s ~ '\m(pdf|orcamento formal|proposta formal|resumo formal)\M'
       and s ~ '\m(acabei de (te )?(enviar|mandar)|te (enviei|mandei)|enviei|mandei|ja (te )?(enviei|mandei))\M' then
      v_doc_passado := true;
    end if;
  end loop;

  if v_foto_passado or v_foto_futuro then
    select exists (select 1 from public.messages m where m.conversation_id = p_conv and m.direction = 'out' and m.type = 'image'
                    and m.created_at between p_ate - interval '15 minutes' and p_ate) into v_img;
    if (v_foto_passado and not v_img) or (v_foto_futuro and not v_img and not v_dono) then
      v_mot := array_append(v_mot, 'foto:prometida_sem_envio');
      v_ori := array_append(v_ori, 'Você falou em foto enviada ou a enviar, mas nenhuma imagem foi realmente enviada agora. Nunca diga que enviou ou vai mandar foto se a ferramenta enviar_foto_produto não devolveu enviadas maior que zero (ou fotos_enviadas maior que zero) nesta rodada. Se não houve foto, não prometa: chame enviar_foto_produto ou, sem foto disponível, chame chamar_dono (gravidade baixa) pedindo a foto desse produto e diga só que a equipe vai mandar a foto, sem inventar prazo. Siga com a próxima pergunta de avanço.');
    end if;
  end if;

  if v_doc_passado then
    select exists (select 1 from public.messages m where m.conversation_id = p_conv and m.direction = 'out' and m.type = 'document'
                    and m.created_at between p_ate - interval '15 minutes' and p_ate) into v_doc;
    if not v_doc then
      v_mot := array_append(v_mot, 'documento:prometido_sem_envio');
      v_ori := array_append(v_ori, 'Você disse que enviou o PDF ou o orçamento, mas nenhum documento foi enviado agora. Só diga que enviou depois de gerar_pdf_orcamento devolver o envio; caso contrário chame a ferramenta ou não fale do envio.');
    end if;
  end if;

  -- resposta seca: só um "ok" para quem fez pergunta ou pediu algo e ainda não recebeu resposta
  v_norm := btrim(regexp_replace(t, '[^a-z0-9 ]', '', 'g'));
  if v_norm in ('ok', 'okay', 'oks', 'certo', 'beleza', 'blz', 'ta', 'ta bom', 'combinado', 'show', 'entendi', 'entendido', 'perfeito', 'otimo', 'por nada', 'de nada', 'disponha', 'fechado', 'claro', 'sim', 'isso') then
    select max(o.created_at) into v_ult_out from public.messages o
     where o.conversation_id = p_conv and o.direction = 'out' and o.type <> 'reaction' and o.created_at < p_ate;
    select exists (select 1 from public.messages i
                    where i.conversation_id = p_conv and i.direction = 'in' and i.deleted_at is null
                      and i.type in ('text', 'audio', 'document', 'image')
                      and i.created_at > coalesce(v_ult_out, 'epoch'::timestamptz) and i.created_at <= p_ate
                      and (i.body ~ '\?' or lower(extensions.unaccent(coalesce(i.body, ''))) ~ '\m(quanto|valor|preco|orcamento|faz|fazem|tem|temos|entrega|entregam|prazo|quando|qual|quais|como|onde|pode|consegue|quero|queria|preciso|gostaria|quer\w*)\M')
                      and not private.msg_so_agradece(coalesce(i.body, ''))) into v_pend;
    if v_pend then
      v_mot := array_append(v_mot, 'espera:resposta_seca');
      v_ori := array_append(v_ori, 'Responder só "ok" deixa a pergunta do cliente sem resposta. Responda de verdade o que ele perguntou ou pediu (use buscar_produto, buscar_conhecimento, montar_orcamento ou verificar_frete) e termine com uma pergunta de avanço. Se for preciso a equipe, chame chamar_dono e diga o que vai acontecer.');
    end if;
  end if;

  -- espera sem ação concreta: "um minutinho que já te respondo", "já te dou um retorno" sem chamar o dono
  for s in select btrim(x) from regexp_split_to_table(t, '(?<=[.!?])\s+|\n+') x where btrim(x) <> '' loop
    if s ~ '\m((um|1) minut(inho|o)|so um (instante|segundo|minuto|momento|minutinho)|ja (te )?(respondo|retorno|volto|dou (um )?retorno|dou (uma )?resposta)|volto ja|deixa eu (confirmar|ver|checar|verificar)|vou (confirmar|verificar|checar|consultar|ver com|ver isso|ver se)|assim que (a producao|a equipe|o responsavel))\M' then
      v_espera := true;
    end if;
  end loop;
  if v_espera and not v_dono then
    v_mot := array_append(v_mot, 'espera:protelatoria_sem_acao');
    v_ori := array_append(v_ori, 'Não prometa retorno ("um minutinho", "já te respondo", "já te dou um retorno", "vou confirmar") sem fazer nada. Resolva agora com a ferramenta certa (buscar_produto, montar_orcamento, verificar_frete, buscar_conhecimento) e responda com o resultado. Se só a equipe resolve, chame chamar_dono nesta mesma rodada e diga o que vai acontecer e o que você já adiantou. Frete: chame verificar_frete com o CEP ou bairro; no Centro de BH a entrega é grátis e vale também para pedido já pronto.');
  end if;

  -- mandar o cliente comprar fora da empresa
  for s in select btrim(x) from regexp_split_to_table(t, '(?<=[.!?])\s+|\n+') x where btrim(x) <> '' loop
    if s ~ '\m(papelaria|papelarias|armarinho|armarinhos|aviamento|aviamentos|mercado livre|shopee|amazon|aliexpress|olx|elo7|galeria do ouvidor|rua tupis|rua curitiba)\M'
       and s ~ '\m(compr\w*|pegar|pegue|pega|achar|acha|ache|encontr\w*|procur\w*|busque|buscar|consegue\w*|sai(r|em)? bem barat\w*)\M'
       and s !~ '\mnao (somos|vendemos|temos|e |trabalhamos)' then
      v_fora := true;
    end if;
  end loop;
  if v_fora then
    v_mot := array_append(v_mot, 'compra:fora_da_empresa');
    v_ori := array_append(v_ori, 'Nunca mande o cliente comprar em papelaria, armarinho, marketplace ou qualquer lugar fora da Sua Gráfica BH. Cordão, trava, estojo e outros acessórios do pedido: consulte consultar_opcoes_fornecedor e buscar_produto e ofereça o que existir (o cordão personalizado entra no orçamento). Se não existir, diga que vai confirmar com a equipe e chame chamar_dono. Nada de indicar loja externa.');
  end if;

  -- "não trabalhamos" sem busca alternativa e sem chamar o dono
  for s in select btrim(x) from regexp_split_to_table(t, '(?<=[.!?])\s+|\n+') x where btrim(x) <> '' loop
    if s ~ '\mnao (trabalhamos|fazemos|produzimos|oferecemos)\M' and s !~ '\?' then v_nega := true; end if;
  end loop;
  if v_nega and v_busca < 2 and not v_dono then
    v_mot := array_append(v_mot, 'catalogo:nega_sem_busca_alternativa');
    v_ori := array_append(v_ori, 'Não diga "não trabalhamos" nem "não fazemos" para item gráfico plausível sem antes tentar uma busca alternativa em buscar_produto (outro nome comercial ou sinônimo: raspadinha e raspe e ganhe é Cartão Premiado; cartas terapêuticas e tarot são Baralhos; cordão e lanyard é cordão). Se a busca alternativa também voltar vazia, chame chamar_dono e diga que vai confirmar uma cotação personalizada com a equipe, sem dispensar o cliente.');
  end if;

  return jsonb_build_object('motivos', to_jsonb(v_mot), 'orientacao', array_to_string(v_ori, ' '));
end $$;
revoke all on function private.laura_auditoria_motivos(uuid, text, jsonb, timestamptz) from public, anon, authenticated;

-- Wrapper público: a camada anterior continua intacta e esta só ACRESCENTA motivos (nunca remove um bloqueio).
do $$
begin
  if to_regprocedure('private.agente_saida_segura_pre_aud6(uuid,text)') is null then
    alter function public.agente_saida_segura(uuid, text) rename to agente_saida_segura_pre_aud6;
    alter function public.agente_saida_segura_pre_aud6(uuid, text) set schema private;
  end if;
end $$;
revoke all on function private.agente_saida_segura_pre_aud6(uuid, text) from public, anon, authenticated;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$
declare
  r jsonb := private.agente_saida_segura_pre_aud6(p_execucao, p_texto);
  ex record; v_base text; a jsonb; v_mot text[];
begin
  select e.id, e.conversation_id, e.ferramentas into ex from public.agente_execucoes e where e.id = p_execucao;
  if ex.conversation_id is null or r is null then return r; end if;
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then coalesce(r ->> 'texto_saneado', p_texto)
                 else p_texto end;
  a := private.laura_auditoria_motivos(ex.conversation_id, v_base, ex.ferramentas, now());
  v_mot := array(select jsonb_array_elements_text(a -> 'motivos'));
  if cardinality(v_mot) > 0 then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (ex.conversation_id, 'ia', 'saida_trava_auditoria', jsonb_build_object('execucao_id', p_execucao, 'motivos', to_jsonb(v_mot)), 'bloqueado', 'public.agente_saida_segura');
    r := r || jsonb_build_object('ok', false, 'soft_only', false, 'texto_saneado', null,
      'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || to_jsonb(v_mot),
      'orientacao', concat_ws(' ', r ->> 'orientacao', a ->> 'orientacao'),
      'texto_seguro', private.l2_frase_neutra(p_execucao::text));
  end if;
  return r;
end $$;
grant execute on function public.agente_saida_segura(uuid, text) to service_role;

-- 3) Frete olhando o pedido da conversa -----------------------------------------------------------------------------------
-- Sem itens ou valor informados, usa o pedido da conversa: o pago e ainda não entregue (o mínimo do frete grátis já foi cumprido
-- no fechamento e o aviso de pronto oferece entrega grátis nos bairros centrais) ou, na falta dele, o orçamento aberto mais recente.
create or replace function public.verificar_frete_conversa(p_conversation uuid, p_cep_ou_bairro text, p_itens jsonb default '[]'::jsonb,
                                                           p_valor_pedido numeric default null, p_pacote_arte boolean default false)
returns jsonb
language plpgsql
stable
security definer
set search_path = ''
as $$
declare
  v_orc record; v_itens jsonb := coalesce(p_itens, '[]'::jsonb); v_valor numeric := p_valor_pedido; v_pago boolean := false;
  v_pacote boolean := coalesce(p_pacote_arte, false); r jsonb; v_numero int := null; v_etapa text := null;
begin
  if not private.atendente_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_conversation is not null and (jsonb_typeof(v_itens) <> 'array' or jsonb_array_length(v_itens) = 0 or coalesce(v_valor, 0) <= 0) then
    select o.id, o.numero, o.total, o.status, ord.stage, (ord.payment_status = 'aprovado') as pago
      into v_orc
      from public.orcamentos o
      left join public.orders ord on ord.id = o.order_id
     where o.conversation_id = p_conversation and o.status <> 'cancelado'
       and (ord.id is null or (ord.excluido_em is null and ord.cancelado_em is null and ord.stage <> 'entregue'))
     order by (coalesce(ord.payment_status = 'aprovado', false)) desc, o.criado_em desc
     limit 1;
    if found then
      v_pago := coalesce(v_orc.pago, false);
      v_numero := v_orc.numero; v_etapa := v_orc.stage;
      if jsonb_typeof(v_itens) <> 'array' or jsonb_array_length(v_itens) = 0 then
        select coalesce(jsonb_agg(jsonb_build_object('sku', i.sku, 'quantidade', greatest(coalesce(i.quantidade, 1), 1))), '[]'::jsonb)
          into v_itens from public.orcamento_itens i where i.orcamento_id = v_orc.id and i.sku is not null;
      end if;
      if coalesce(v_valor, 0) <= 0 then v_valor := v_orc.total; end if;
      if v_pago then v_pacote := true; end if;
    end if;
  end if;
  r := public.verificar_frete(p_cep_ou_bairro, v_itens, v_valor, v_pacote);
  if v_numero is not null then
    r := r || jsonb_build_object('pedido_da_conversa', jsonb_build_object('numero', v_numero, 'etapa', v_etapa, 'pago', v_pago));
  end if;
  return r;
end $$;
revoke all on function public.verificar_frete_conversa(uuid, text, jsonb, numeric, boolean) from public, anon;
grant execute on function public.verificar_frete_conversa(uuid, text, jsonb, numeric, boolean) to authenticated, service_role;

-- 4) Vigia de silêncio: a frase neutra da trava não é resposta; uma retomada automática, depois alerta ao dono ---------------
create or replace function private.agente_silencio_vigiar()
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare r record; n integer := 0; v_ia boolean;
begin
  v_ia := coalesce((select (value ->> 'enabled')::boolean from public.app_settings where key = 'agent'), false)
          and coalesce((select ia_ligada from public.agente_config where id = 1), true);
  for r in
    select c.id as conversation_id, c.contact_id, m.id as msg_id, m.created_at,
           exists (select 1 from public.agent_logs l where l.conversation_id = c.id and l.action = 'retomada' and l.detail ->> 'message_id' = m.id::text) as ja_retomada
      from public.conversations c
      join lateral (
        select m1.id, m1.created_at, m1.body from public.messages m1
         where m1.conversation_id = c.id and m1.direction = 'in' and m1.deleted_at is null
           and m1.type not in ('reaction', 'sticker', 'system', 'unsupported', 'other')
         order by m1.created_at desc limit 1
      ) m on true
     where c.modo_atendimento = 'ia'
       and coalesce(c.ai_handled, true)
       and m.created_at between now() - interval '12 hours' and now() - interval '150 seconds' /* vigia_150s */
       and not exists (select 1 from public.messages o where o.conversation_id = c.id and o.direction = 'out' and o.created_at >= m.created_at
                         /* auditoria_16_12: a frase neutra da trava de saída não conta como resposta */
                         and not (o.sent_by is null and o.type = 'text' and o.body in ('Já te passo certinho em 1 minutinho, tá?', 'Só um instante que já te mando certinho.',
                                  'Um minutinho que já te respondo direitinho.', 'Já te retorno aqui em instantes, tá bom?',
                                  'Deixa eu confirmar isso certinho aqui e já te respondo, tá?')))
       and not exists (select 1 from public.agente_execucoes e where e.conversation_id = c.id and (e.status = 'rodando' and e.iniciado_em > now() - interval '5 minutes' or e.teste))
       and not exists (select 1 from public.agente_execucoes e where e.message_id = m.id and e.status = 'ignorada') /* lote_final_ignorada */
       and not private.msg_so_agradece(coalesce(m.body, ''))
       and not exists (select 1 from public.contacts ct where ct.id = c.contact_id and ct.is_teste)
  loop
    -- com a frase neutra já enviada, a retomada automática acontece UMA vez; depois só o alerta ao dono
    if exists (select 1 from public.messages o where o.conversation_id = r.conversation_id and o.direction = 'out' and o.created_at >= r.created_at)
       and r.ja_retomada then
      if r.created_at < now() - interval '15 minutes' then
        perform public.alerta_criar('lead_sem_resposta', case when v_ia then 'alta' else 'baixa' end, r.contact_id, r.conversation_id, null,
          'Cliente ficou só com a frase neutra da trava e a retomada automática não resolveu. Responda pela conversa.',
          jsonb_build_object('mensagem_id', r.msg_id, 'origem', 'vigia_silencio_neutra'), 'silencio:' || r.msg_id, null);
        n := n + 1;
      end if;
      continue;
    end if;
    if private.agente_rodada_reprocessar(r.conversation_id, 'vigia') then
      n := n + 1;
    elsif r.created_at < now() - interval '15 minutes' then
      perform public.alerta_criar('lead_sem_resposta', case when v_ia then 'alta' else 'baixa' end, r.contact_id, r.conversation_id, null,
        'Cliente sem resposta há mais de 15 min com a IA ligada e a retomada automática não resolveu. Responda pela conversa.',
        jsonb_build_object('mensagem_id', r.msg_id, 'origem', 'vigia_silencio'), 'silencio:' || r.msg_id, null);
      n := n + 1;
    end if;
  end loop;
  return n;
end $$;
