-- Lote 6 do plano de dezembro (03/12/2026): recuperação de vendas com cadência validada de 3 toques.
-- Aditiva e idempotente. Tudo continua passando pelo mesmo motor (followup_agendar -> followup_reservar -> followup_montar
-- -> proativo-enviar -> followup_resultado), então valem as travas já existentes: opt-out imediato, 1 proativa por dia por
-- contato (private.proativas_hoje), modo humano, recusa/despedida e marketing_pausado (fora da janela de 24 h só template UTILITY).
--
-- Cadências novas (no máximo 3 toques por lead, e para depois do 3º):
--   Aguardando pagamento (link ativo e não pago):  REC_PAG_T1 (1 a 2 h, só texto livre com a janela aberta, até 40 palavras,
--     produto exato, "travou na arte, no prazo ou no pagamento?", aprovação da arte e retirada grátis no balcão da Praça Sete),
--     REC_PAG_T2 (24 h: Pix ou 2x sem juros, ou prévia da arte) e REC_PAG_T3 (48 h: última chamada educada).
--   Cotando/novos que travaram depois do preço (orçamento com valor, sem link, cliente em silêncio): REC_COT_T1 (1 a 2 h,
--     diagnóstico com opção de entrada ou revisão rápida), REC_COT_T2 (24 h) e REC_COT_T3 (48 h). 24 h depois do T3 sem
--     resposta, o orçamento e o pedido em aberto vão para perdido com motivo sem_resposta_ciclo.
-- As regras antigas que disputavam o mesmo lead (F1 a F4, PAG_20M, PAG_6H, PAG_24H, PAG_CHK e o teste F2_AD3H) são desligadas.

-- ------------------------------------------------------------------ 1. colunas
alter table public.orders add column if not exists recuperacao_toque smallint not null default 0;
alter table public.orders add column if not exists recuperacao_ultimo_em timestamptz;
alter table public.orders add column if not exists motivo_trava text;
alter table public.orders add column if not exists motivo_trava_em timestamptz;

alter table public.orders drop constraint if exists orders_recuperacao_toque_check;
alter table public.orders add constraint orders_recuperacao_toque_check check (recuperacao_toque between 0 and 3);
alter table public.orders drop constraint if exists orders_motivo_trava_check;
alter table public.orders add constraint orders_motivo_trava_check
  check (motivo_trava is null or motivo_trava in ('prazo', 'preco', 'arte', 'frete', 'desconfianca'));

comment on column public.orders.recuperacao_toque is 'Lote 6: último toque da cadência de recuperação enviado (0 a 3).';
comment on column public.orders.motivo_trava is 'Lote 6: onde o cliente travou, classificado no banco pela última resposta (prazo, preco, arte, frete, desconfianca).';

-- âncora do ciclo (link criado ou preço informado): o T1 só vale entre 1 e 2 h depois dela
alter table public.followup_fila add column if not exists ancora_em timestamptz;

-- perdido automático depois do ciclo
alter table public.orders drop constraint if exists orders_motivo_perda_check;
alter table public.orders add constraint orders_motivo_perda_check
  check (motivo_perda is null or motivo_perda in ('preco', 'prazo', 'sumiu', 'decidiu_depois', 'abandonou_checkout', 'outro', 'sem_resposta_ciclo'));
alter table public.orcamentos drop constraint if exists orcamentos_motivo_perda_check;
alter table public.orcamentos add constraint orcamentos_motivo_perda_check
  check (motivo_perda = any (array['preco', 'prazo', 'sumiu', 'decidiu_depois', 'abandonou_checkout', 'outro', 'sem_resposta_ciclo']));

-- ------------------------------------------------------------------ 2. regras
alter table public.followup_regras drop constraint if exists followup_regras_referencia_check;
alter table public.followup_regras add constraint followup_regras_referencia_check
  check (referencia = any (array['orcamento_enviado', 'link_pagamento', 'pedido_entregue', 'pedido_pago', 'conversa_parada', 'checkout_aberto',
                                 'anuncio_parado', 'recusa_preco', 'carrinho_abandonado', 'ad_3h', 'rec_pagamento', 'rec_cotacao']));

insert into public.followup_regras (codigo, descricao, referencia, atraso_minutos, template_janela_fechada, hora_min, hora_max, ativo, revisar) values
  ('REC_PAG_T1', 'Lote 6, aguardando pagamento, toque 1 (1 a 2 h depois do link): diagnóstico leve com o produto exato, aprovação da arte e retirada grátis no balcão da Praça Sete. Só texto livre com a janela aberta, até 40 palavras', 'rec_pagamento', 60, null, 8, 21, true, false),
  ('REC_PAG_T2', 'Lote 6, aguardando pagamento, toque 2 (24 h): facilidade (Pix ou 2x sem juros, ou prévia da arte antes de produzir). Fora da janela, template UTILITY pagamento_pendente', 'rec_pagamento', 1440, 'pagamento_pendente', 8, 20, true, false),
  ('REC_PAG_T3', 'Lote 6, aguardando pagamento, toque 3 (48 h): última chamada clara e educada; depois encerra. Fora da janela, template UTILITY pagamento_pendente', 'rec_pagamento', 2880, 'pagamento_pendente', 8, 20, true, false),
  ('REC_COT_T1', 'Lote 6, cotando/novo que travou depois do preço, toque 1 (1 a 2 h): diagnóstico com opção de entrada (tiragem menor) ou revisão rápida. Só texto livre com a janela aberta, até 40 palavras', 'rec_cotacao', 60, null, 8, 21, true, false),
  ('REC_COT_T2', 'Lote 6, cotando, toque 2 (24 h): aprovação da arte, Pix ou 2x sem juros. Fora da janela, template UTILITY orcamento_lembrete_pedido', 'rec_cotacao', 1440, 'orcamento_lembrete_pedido', 8, 20, true, false),
  ('REC_COT_T3', 'Lote 6, cotando, toque 3 (48 h): última chamada; 24 h sem resposta leva a perdido (sem_resposta_ciclo). Fora da janela, template UTILITY orcamento_lembrete_pedido', 'rec_cotacao', 2880, 'orcamento_lembrete_pedido', 8, 20, true, false)
on conflict (codigo) do update set descricao = excluded.descricao, referencia = excluded.referencia, atraso_minutos = excluded.atraso_minutos,
  template_janela_fechada = excluded.template_janela_fechada, hora_min = excluded.hora_min, hora_max = excluded.hora_max;

update public.followup_regras set ativo = false
 where codigo in ('F1', 'F2', 'F3', 'F4', 'PAG_20M', 'PAG_6H', 'PAG_24H', 'PAG_CHK', 'F2_AD3H') and ativo;
update public.followup_fila set status = 'cancelado', motivo = 'lote6_cadencia_3_toques'
 where status = 'pendente' and regra_codigo in ('F1', 'F2', 'F3', 'F4', 'PAG_20M', 'PAG_6H', 'PAG_24H', 'PAG_CHK', 'F2_AD3H');

-- ------------------------------------------------------------------ 3. motivo da trava (classificado pela última resposta)
create or replace function private.rec_classificar_trava(p text)
returns text language sql immutable set search_path = '' as $$
  with t as (select lower(extensions.unaccent(coalesce(p, ''))) as s)
  select case
    when s ~ '(golpe|confi(o|ar|avel|anca)|e seguro|seguranca|loja fisica|onde (fica|voces ficam|e a loja)|endereco de voces|cnpj|reclame ?aqui|medo de|nunca comprei|nao conheco|pagar antes|pagamento antecipado|adiantad|garantia|e se nao (chegar|entregar|ficar)|existe mesmo|e de verdade|posso (ir|passar) ai|presencial)' then 'desconfianca'
    when s ~ '(caro|salgad|preco|valor|desconto|barat|nao cabe|fora do (meu )?orcamento|puxado|abaixa|faz por|mais em conta|concorr|outra grafica|parcel)' then 'preco'
    when s ~ '(prazo|demora|urgen|a tempo|quando (fica|chega|sai|entrega)|fica pronto|pra (hoje|amanha|segunda|terca|quarta|quinta|sexta|sabado)|ate (amanha|segunda|terca|quarta|quinta|sexta|sabado|dia [0-9])|nao da tempo|quantos dias|dias uteis)' then 'prazo'
    when s ~ '(frete|taxa de entrega|entrega(m|r)? (em|no|na|pra|para|ate|aqui)|retir|buscar|correios|sedex|envio|enviam|cep|motoboy|uber)' then 'frete'
    when s ~ '(\marte\M|logo|design|layout|criar|criacao|desenh|arquivo|editavel|vetor|corel|canva|modelo|mockup|previa|prova)' then 'arte'
  end from t;
$$;

create or replace function private.rec_trava_trg()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_mot text;
begin
  if new.direction <> 'in' or new.body is null then return new; end if;
  v_mot := private.rec_classificar_trava(new.body);
  if v_mot is null then return new; end if;
  update public.orders o set motivo_trava = v_mot, motivo_trava_em = coalesce(new.created_at, now())
    from public.conversations cv
   where cv.id = new.conversation_id and o.contact_id = cv.contact_id and o.excluido_em is null and o.cancelado_em is null
     and o.payment_status <> 'aprovado' and not coalesce(o.payment_manual, false)
     and o.stage in ('novo', 'cotando', 'arte_sem_pagamento', 'aguardando_pagamento')
     and o.motivo_trava is distinct from v_mot;
  return new;
exception when others then
  return new; -- nunca bloqueia a entrada de mensagens
end $$;

drop trigger if exists messages_rec_trava on public.messages;
create trigger messages_rec_trava after insert on public.messages
  for each row when (new.direction = 'in') execute function private.rec_trava_trg();

-- ------------------------------------------------------------------ 4. helpers de texto
create or replace function private.rec_palavras(p text)
returns integer language sql immutable set search_path = '' as $$
  select coalesce(array_length(regexp_split_to_array(btrim(coalesce(p, '')), '\s+'), 1), 0);
$$;

-- Produto exato do pedido/orçamento ("1000 Cartão de visita couché 300g"), limitado a p_max palavras na descrição.
create or replace function private.rec_produto(p_orc uuid, p_order uuid, p_max integer default 8)
returns text language plpgsql stable security definer set search_path = '' as $$
declare v_desc text; v_qtd numeric; v_n integer := 0;
begin
  if p_orc is not null then
    select i.descricao, coalesce(i.unidades_cliente, i.quantidade) into v_desc, v_qtd
      from public.orcamento_itens i where i.orcamento_id = p_orc order by i.criado_em limit 1;
    select count(*) into v_n from public.orcamento_itens where orcamento_id = p_orc;
  end if;
  if v_desc is null and p_order is not null then
    select i.description, i.qty into v_desc, v_qtd from public.order_items i where i.order_id = p_order order by i.created_at limit 1;
    select count(*) into v_n from public.order_items where order_id = p_order;
  end if;
  if v_desc is null then return null; end if;
  v_desc := btrim(regexp_replace(v_desc, '\s+', ' ', 'g'));
  if v_desc = upper(v_desc) then v_desc := lower(v_desc); end if; -- o catálogo vem em maiúsculas; no chat fica em minúsculas
  v_desc := array_to_string((regexp_split_to_array(v_desc, ' '))[1:greatest(p_max, 1)], ' ');
  -- a quantidade do item costuma ser em lotes (1 = 1 lote); só entra quando há unidades do cliente ou mais de 1 e a descrição não começa com número
  if v_desc ~ '^[0-9]' or v_qtd is null or v_qtd <= 1 then v_qtd := null; end if;
  return btrim(case when v_qtd is not null then trim(to_char(v_qtd, 'FM999999990')) || ' ' else '' end || v_desc
    || case when v_n > 1 then ' e mais ' || (v_n - 1)::text || ' item(ns)' else '' end);
end $$;

-- ------------------------------------------------------------------ 5. agendador
create or replace function private.fu_agendar_rec(p_agora timestamptz default now())
returns integer language plpgsql security definer set search_path = '' as $$
declare r record; v_n integer; v_tot integer := 0;
begin
  -- Aguardando pagamento: um ciclo por pedido (chave REC_PAG_Tn:<pedido>), âncora = primeiro link ativo do pedido.
  for r in select * from public.followup_regras where ativo and referencia = 'rec_pagamento' loop
    insert into public.followup_fila (contact_id, conversation_id, orcamento_id, order_id, regra_codigo, chave, agendado_para, teste, produto, ancora_em)
    select ord.contact_id, cvx.id,
           (select oc.id from public.orcamentos oc where oc.order_id = ord.id order by oc.criado_em desc limit 1), ord.id,
           r.codigo, r.codigo || ':' || ord.id::text,
           private.fu_proxima_janela(l.ancora + make_interval(mins => r.atraso_minutos), r.hora_min, r.hora_max),
           coalesce(ord.teste, false),
           private.rec_produto((select oc.id from public.orcamentos oc where oc.order_id = ord.id order by oc.criado_em desc limit 1), ord.id),
           l.ancora
      from public.orders ord
      cross join lateral (select min(p.criado_em) as ancora from public.pagamentos p
                           where p.order_id = ord.id and p.eh_link and p.link_ativo and p.status = 'pendente' and (p.expira_em is null or p.expira_em > p_agora)) l
      cross join lateral (select c.id from public.conversations c where c.id = coalesce(ord.conversation_id, (select c0.id from public.conversations c0 where c0.contact_id = ord.contact_id limit 1))) cvx
     where l.ancora is not null and l.ancora > p_agora - interval '3 days'
       and ord.excluido_em is null and ord.cancelado_em is null and ord.payment_status <> 'aprovado' and not coalesce(ord.payment_manual, false)
       and ord.stage in ('novo', 'cotando', 'aguardando_pagamento')
       and not private.contato_bloqueado_proativo(ord.contact_id)
    on conflict (chave) do nothing;
    get diagnostics v_n = row_count; v_tot := v_tot + v_n;
  end loop;

  -- Cotando/novos que travaram depois do preço: o orçamento mais recente do contato, com valor, sem link ativo,
  -- a última mensagem da conversa é da loja (preço informado) e o cliente ficou em silêncio. Âncora = última mensagem da loja.
  for r in select * from public.followup_regras where ativo and referencia = 'rec_cotacao' loop
    insert into public.followup_fila (contact_id, conversation_id, orcamento_id, order_id, regra_codigo, chave, agendado_para, teste, produto, ancora_em)
    select o.contact_id, cv.id, o.id, o.order_id, r.codigo, r.codigo || ':' || o.id::text,
           private.fu_proxima_janela(ult.criado + make_interval(mins => r.atraso_minutos), r.hora_min, r.hora_max),
           coalesce(o.teste, false), private.rec_produto(o.id, o.order_id), ult.criado
      from public.orcamentos o
      join public.conversations cv on cv.id = coalesce(o.conversation_id, (select c0.id from public.conversations c0 where c0.contact_id = o.contact_id limit 1))
      join public.contacts ct on ct.id = o.contact_id
      cross join lateral (select m.created_at as criado, m.direction as dir from public.messages m
                           where m.conversation_id = cv.id and m.deleted_at is null order by m.created_at desc limit 1) ult
     where o.status in ('rascunho', 'enviado') and coalesce(o.total, 0) > 0 and o.origem_id is null
       and o.criado_em > p_agora - interval '3 days'
       and not exists (select 1 from public.orcamentos o2 where o2.contact_id = o.contact_id and o2.criado_em > o.criado_em)
       and ult.dir = 'out' and ult.criado >= o.criado_em and (cv.last_inbound_at is null or cv.last_inbound_at < ult.criado)
       and coalesce(cv.modo_atendimento, 'ia') = 'ia' and coalesce(cv.ai_handled, true)
       and not private.contato_bloqueado_proativo(o.contact_id) and coalesce(ct.status_lead, '') not in ('perdido', 'cliente')
       and not private.msg_encerra_conversa((select mi.body from public.messages mi where mi.conversation_id = cv.id and mi.direction = 'in' and mi.body is not null order by mi.created_at desc limit 1))
       and not exists (select 1 from public.orders x join public.pagamentos p on p.order_id = x.id
                        where x.contact_id = o.contact_id and x.excluido_em is null and p.eh_link and p.link_ativo and p.status = 'pendente' and (p.expira_em is null or p.expira_em > p_agora))
       and not exists (select 1 from public.orders x where x.contact_id = o.contact_id and x.excluido_em is null
                        and (x.payment_status = 'aprovado' or x.payment_manual or x.stage in ('pago', 'arte', 'prova', 'producao', 'pronto', 'entregue'))
                        and coalesce(x.paid_at, x.created_at) >= o.criado_em)
       and (o.order_id is null or exists (select 1 from public.orders x where x.id = o.order_id and x.excluido_em is null and x.stage in ('novo', 'cotando')))
    on conflict (chave) do nothing;
    get diagnostics v_n = row_count; v_tot := v_tot + v_n;
  end loop;
  return v_tot;
end $$;

create or replace function public.followup_agendar(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb; v_ad integer := 0; v_rc integer := 0; v_t integer := 0; v_rec integer := 0;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  v := private.followup_agendar_base(p_agora);
  begin v_ad := private.fu_agendar_anuncio(p_agora); exception when others then raise warning 'agendar anúncio: %', sqlerrm; end;
  begin v_rc := private.fu_agendar_recusa(p_agora); exception when others then raise warning 'agendar recusa: %', sqlerrm; end;
  begin v_t := private.fu_agendar_ad3h(p_agora); exception when others then raise warning 'agendar ad3h: %', sqlerrm; end;
  begin v_rec := private.fu_agendar_rec(p_agora); exception when others then raise warning 'agendar recuperação (lote 6): %', sqlerrm; end;
  return v || jsonb_build_object('anuncio', v_ad, 'recusa_preco', v_rc, 'ad_3h', v_t, 'recuperacao', v_rec);
end $$;

-- ------------------------------------------------------------------ 6. montagem dos 3 toques
create or replace function private.followup_montar_rec(p_fila uuid, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  f public.followup_fila%rowtype; o public.orcamentos%rowtype; ord public.orders%rowtype; ct public.contacts%rowtype; cv public.conversations%rowtype;
  v_pag boolean; v_toque integer; v_janela boolean; v_sauda text; n text; v_prod text; v_num text; v_link text; v_var integer;
  v_texto text; v_tpl text; v_params jsonb; v_max integer := 8; v_trava text; v_extra text; v_qtd text; v_itens integer;
begin
  select * into f from public.followup_fila where id = p_fila;
  if not found or f.regra_codigo !~ '^REC_(PAG|COT)_T[1-3]$' then return jsonb_build_object('ok', false, 'acao', 'pular', 'motivo', 'regra_sem_texto'); end if;
  v_pag := f.regra_codigo like 'REC\_PAG\_%';
  v_toque := right(f.regra_codigo, 1)::integer;
  select * into ct from public.contacts where id = f.contact_id;
  select * into cv from public.conversations where id = coalesce(f.conversation_id, (select id from public.conversations where contact_id = f.contact_id limit 1));
  select * into o from public.orcamentos where id = f.orcamento_id;
  select * into ord from public.orders where id = coalesce(f.order_id, o.order_id);
  if cv.id is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'sem_conversa'); end if;

  -- anti-spam (o reservar já confere; aqui é a última barreira antes de montar o texto)
  if private.contato_bloqueado_proativo(f.contact_id) then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'optout'); end if;
  if coalesce(ct.status_lead, '') = 'perdido' then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'contato_perdido'); end if;
  if private.proativas_hoje(f.contact_id, p_agora, f.id) >= 1 then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'trava_diaria'); end if;
  if (select count(*) from public.followup_fila x
       where x.contact_id = f.contact_id and x.id <> f.id and x.status = 'enviado'
         and x.regra_codigo ~ '^(REC_|F[1-4]$|PAG_|F2_AD3H$)' and x.enviado_em > p_agora - interval '7 days') >= 3 then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'limite_3_toques'); /* lote6_limite_3_toques */
  end if;
  if exists (select 1 from public.followup_fila x where x.contact_id = f.contact_id and x.id <> f.id and x.status = 'enviado'
              and x.regra_codigo ~ '^REC_(PAG|COT)_T3$' and x.enviado_em > p_agora - interval '7 days') then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'ciclo_encerrado');
  end if;

  if v_pag then
    if ord.id is null or ord.payment_status = 'aprovado' or coalesce(ord.payment_manual, false) then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'pago'); end if;
    select p.link into v_link from public.pagamentos p
     where p.order_id = ord.id and p.eh_link and p.link_ativo and p.status = 'pendente' and (p.expira_em is null or p.expira_em > p_agora)
     order by p.criado_em desc limit 1;
    if v_link is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'link_inativo'); end if;
  else
    if o.id is null or o.status not in ('rascunho', 'enviado') then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'orcamento_encerrado'); end if;
    if cv.last_inbound_at > coalesce(f.ancora_em, f.criado_em) then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_respondeu'); end if;
    if exists (select 1 from public.orders x join public.pagamentos p on p.order_id = x.id
                where x.contact_id = f.contact_id and x.excluido_em is null and p.eh_link and p.link_ativo and p.status = 'pendente') then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'virou_aguardando_pagamento');
    end if;
  end if;

  v_janela := cv.last_inbound_at is not null and cv.last_inbound_at + interval '24 hours' > p_agora;
  if v_toque = 1 then
    if not v_janela then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'janela_fechada'); end if;
    if f.ancora_em is not null and p_agora > f.ancora_em + interval '2 hours' then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 't1_fora_de_1a2h');
    end if;
  end if;

  n := private.fu_nome(ct.name);
  v_sauda := coalesce('Oi, ' || n, 'Oi');
  v_var := abs(hashtext(f.id::text)) % 2;
  v_num := coalesce(case when o.id is not null then private.orcamento_numero(o.numero) end,
                    case when ord.id is not null then private.orcamento_numero_do_pedido(ord.id) end,
                    case when ord.id is not null then 'SG-' || lpad(ord.number::text, 4, '0') end);
  v_trava := ord.motivo_trava;

  loop
    v_prod := coalesce(private.rec_produto(o.id, ord.id, v_max), f.produto, 'seu pedido');
    if v_pag and v_toque = 1 then
      v_texto := case v_var
        when 0 then format('%s! Você aprova a arte antes de imprimir e retira grátis no nosso balcão na Praça Sete. Travou algo no pedido de %s: arte, prazo ou pagamento?', v_sauda, v_prod)
        else format('%s! A arte só vai pra impressão depois do seu ok e a retirada no balcão da Praça Sete é grátis. O pedido de %s travou na arte, no prazo ou no pagamento?', v_sauda, v_prod) end;
    elsif v_toque = 1 then
      v_texto := format('%s! Sobre o orçamento de %s: travou no valor, no prazo ou na arte? Posso montar uma opção de entrada com tiragem menor ou revisar rapidinho. Qual prefere?', v_sauda, v_prod);
    end if;
    exit when v_toque <> 1 or private.rec_palavras(v_texto) <= 40 or v_max <= 2;
    v_max := v_max - 1;
  end loop;
  if v_toque = 1 and private.rec_palavras(v_texto) > 40 then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 't1_texto_longo'); end if;

  if v_pag and v_toque = 2 then
    v_extra := case v_trava
      when 'arte' then ' Se preferir, a gente te mostra a prévia da arte antes de produzir, no mesmo link.'
      when 'desconfianca' then ' Você aprova a arte antes de imprimir e retira grátis no nosso balcão na Praça Sete (Rua Rio de Janeiro, 462).'
      when 'prazo' then ' A produção começa assim que a arte for aprovada.'
      when 'frete' then ' A retirada no balcão da Praça Sete é grátis e a entrega também é grátis nos bairros centrais de BH.'
      else ' Se preferir, a gente te mostra a prévia da arte antes de produzir.' end;
    v_texto := format('%s! Seu pedido de %s (%s) continua reservado: %s Dá pra pagar no Pix, que cai na hora, ou no cartão em até 2x sem juros.%s Posso te ajudar a finalizar?',
                      v_sauda, v_prod, v_num, v_link, v_extra);
    v_tpl := 'pagamento_pendente'; v_params := jsonb_build_array(coalesce(n, 'você'), v_num, v_link);
  elsif v_pag and v_toque = 3 then
    v_texto := format('%s! Vou parar de te lembrar do pedido de %s pra não te incomodar. Se ainda quiser, o link segue aqui: %s Quer que eu mantenha o seu pedido?', v_sauda, v_prod, v_link);
    v_tpl := 'pagamento_pendente'; v_params := jsonb_build_array(coalesce(n, 'você'), v_num, v_link);
  elsif v_toque = 2 then
    v_texto := format('%s! O orçamento de %s ainda tá de pé. A arte passa pela sua aprovação antes de imprimir e dá pra pagar no Pix ou no cartão em até 2x sem juros. Quer que eu prepare o link pra fechar?', v_sauda, v_prod);
  elsif v_toque = 3 then
    v_texto := format('%s! Última mensagem sobre o orçamento de %s, pra não te incomodar. Se ainda fizer sentido, é só me responder que eu retomo na hora. Quer seguir?', v_sauda, v_prod);
  end if;

  -- cotação fora da janela: template UTILITY orcamento_lembrete_pedido (nome, número, produto, quantidade, valor, validade)
  if not v_pag and v_toque > 1 and o.id is not null and o.numero is not null then
    select count(*) into v_itens from public.orcamento_itens where orcamento_id = o.id;
    select trim(to_char(coalesce(i.unidades_cliente, i.quantidade), 'FM999999990')) into v_qtd from public.orcamento_itens i where i.orcamento_id = o.id order by i.criado_em limit 1;
    v_tpl := 'orcamento_lembrete_pedido';
    v_params := jsonb_build_array(coalesce(n, 'você'), private.orcamento_numero(o.numero), coalesce(private.rec_produto(o.id, null, 8), 'seu pedido'),
      case when v_itens > 1 then 'conforme o orçamento' else coalesce(v_qtd, 'conforme o orçamento') end, private.brl(o.total),
      case when o.validade_ate is not null and o.validade_ate > p_agora then to_char(o.validade_ate at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24"h"') else 'a confirmar na hora do fechamento' end);
  end if;

  if not v_janela and v_tpl is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'janela_fechada'); end if;
  if not v_janela and not exists (select 1 from public.templates_cache t where t.name = v_tpl and t.status = 'APPROVED' and upper(t.category) = 'UTILITY') then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'template_utility_indisponivel');
  end if;
  return jsonb_build_object('ok', true, 'acao', 'enviar', 'via', case when v_janela then 'livre' else 'template' end,
    'texto', v_texto, 'template', v_tpl, 'params', v_params, 'conversation_id', cv.id, 'regra', f.regra_codigo, 'toque', v_toque,
    'janela_ate', cv.last_inbound_at + interval '24 hours', 'com_condicao', false,
    'simular', 'teste' = any (coalesce(ct.tags, '{}')) or f.teste);
end $$;

-- invólucro público: REC_* vai para a montagem do Lote 6; o resto segue igual (despedida, limite de lembretes, marketing_pausado)
create or replace function public.followup_montar(p_fila uuid, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare f public.followup_fila%rowtype; v_ult text; v_cat text; r jsonb; v_pausa boolean;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into f from public.followup_fila where id = p_fila;
  if found and f.regra_codigo ~ '^(F[1-4]|Q[1-2]|PAG_|CARRINHO|REC_)' then
    select m.body into v_ult from public.messages m join public.conversations cv on cv.id = m.conversation_id
     where cv.contact_id = f.contact_id and m.direction = 'in' and m.body is not null order by m.created_at desc limit 1;
    if private.msg_encerra_conversa(v_ult) and not (f.regra_codigo ~ '^(PAG_|REC_PAG_)' and private.msg_so_agradece(v_ult)) then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_encerrou');
    end if;
    if private.fu_lembrete_estourou(p_fila) then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'limite_lembretes');
    end if;
  end if;
  if found and f.regra_codigo like 'REC\_%' then
    r := private.followup_montar_rec(p_fila, p_agora); /* lote6_rec */
  else
    r := private.followup_montar_pre_lote_a(p_fila, p_agora);
  end if;
  select coalesce((value ->> 'marketing_pausado')::boolean, false) into v_pausa from public.app_settings where key = 'followup';
  if v_pausa and r ->> 'acao' = 'enviar' and r ->> 'via' = 'template' then
    select upper(category) into v_cat from public.templates_cache where name = r ->> 'template' limit 1;
    if v_cat = 'MARKETING' then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'marketing_pausado'); end if;
  end if;
  return r;
end $$;

-- ------------------------------------------------------------------ 7. reservar: REC_ entra na família cadência, com recusa e conversa ativa
do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef('public.followup_reservar(text,integer,timestamptz)'::regprocedure) into d;
  if position('lote6_conversa_ativa' in d) > 0 then return; end if;
  novo := replace(d, $q$(v_cadencia and regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2])')$q$, $q$(v_cadencia and regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2]|REC_)')$q$);
  novo := replace(novo, $q$elsif v_cadencia and f.regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2])' and exists ($q$, $q$elsif v_cadencia and f.regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2]|REC_)' and exists ($q$);
  novo := replace(novo, $q$oo.status in ('enviado', 'aceito') and oo.criado_em > p_agora - interval '10 days') then v_motivo := 'orcamento_enviado';$q$,
    $q$(oo.status in ('enviado', 'aceito') or (oo.status = 'rascunho' and oo.total > 0 and oo.criado_em > p_agora - interval '3 days')) and oo.criado_em > p_agora - interval '10 days') then v_motivo := 'orcamento_enviado'; /* lote6_q_depois_do_preco */$q$);
  novo := replace(novo, $q$    elsif extract(hour from p_agora at time zone 'America/Sao_Paulo') < r.hora_min$q$,
    $q$    elsif f.regra_codigo like 'REC\_%' and cv.last_inbound_at > p_agora - interval '45 minutes' then v_novo := p_agora + interval '45 minutes'; /* lote6_conversa_ativa */
    elsif extract(hour from p_agora at time zone 'America/Sao_Paulo') < r.hora_min$q$);
  if position('|REC_)'')' in novo) = 0 or position('lote6_conversa_ativa' in novo) = 0 or position('lote6_q_depois_do_preco' in novo) = 0
     or (length(novo) - length(replace(novo, '|REC_)', ''))) / length('|REC_)') <> 2 then
    raise exception 'patch followup_reservar (lote 6) não aplicou';
  end if;
  execute novo;
end $mig$;

-- Q1/Q2 (antes do orçamento) não nascem depois que o preço foi dado: quem cuida é REC_COT.
do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef('private.followup_agendar_base(timestamptz)'::regprocedure) into d;
  if position('lote6_q_depois_do_preco' in d) > 0 then return; end if;
  novo := replace(d, $q$o.status in ('enviado', 'aceito', 'pago') and o.criado_em > p_agora - interval '10 days')$q$,
    $q$(o.status in ('enviado', 'aceito', 'pago') or (o.status = 'rascunho' and o.total > 0 and o.criado_em > p_agora - interval '3 days')) and o.criado_em > p_agora - interval '10 days') /* lote6_q_depois_do_preco */$q$);
  if position('lote6_q_depois_do_preco' in novo) = 0 then raise exception 'patch followup_agendar_base (lote 6) não aplicou'; end if;
  execute novo;
end $mig$;

-- Recusa ou despedida cancela também os toques REC_ pendentes (agradecimento simples não cancela a cadência de pagamento).
create or replace function private.trg_recusa_cancela_followups() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.direction = 'in' and new.body is not null and private.msg_encerra_conversa(new.body) then
    update public.followup_fila f set status = 'cancelado', motivo = 'cliente_recusou'
      from public.conversations cv
     where cv.id = new.conversation_id and f.contact_id = cv.contact_id and f.status = 'pendente'
       and f.regra_codigo ~ case when private.msg_so_agradece(new.body) then '^(F[1-4]|Q[1-2]|CARRINHO|REC_COT_)' else '^(F[1-4]|PAG_|Q[1-2]|CARRINHO|REC_)' end;
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- ------------------------------------------------------------------ 8. contador de toques no pedido e fim do ciclo
create or replace function private.rec_toque_registrar()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_toque integer := right(new.regra_codigo, 1)::integer; v_order uuid;
begin
  v_order := coalesce(new.order_id, (select o.order_id from public.orcamentos o where o.id = new.orcamento_id));
  if v_order is not null then
    update public.orders set recuperacao_toque = greatest(recuperacao_toque, v_toque), recuperacao_ultimo_em = coalesce(new.enviado_em, now())
     where id = v_order;
  end if;
  if v_toque = 3 then
    update public.followup_fila set status = 'cancelado', motivo = 'ciclo_encerrado'
     where contact_id = new.contact_id and id <> new.id and status = 'pendente' and regra_codigo like 'REC\_%';
  end if;
  return new;
exception when others then
  raise warning 'rec_toque_registrar: %', sqlerrm;
  return new;
end $$;

drop trigger if exists followup_fila_rec_toque on public.followup_fila;
create trigger followup_fila_rec_toque after update of status on public.followup_fila
  for each row when (new.status = 'enviado' and old.status is distinct from 'enviado' and new.regra_codigo ~ '^REC_(PAG|COT)_T[1-3]$')
  execute function private.rec_toque_registrar();

-- ------------------------------------------------------------------ 9. limpeza: cotação sem resposta 24 h depois do T3 vira perdido
create or replace function private.rec_limpar_ciclo(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare x record; v_orc integer := 0; v_ped integer := 0; v_ct integer := 0; v_n integer;
  v_obs constant text := 'Sem resposta depois dos 3 toques de recuperação (Lote 6).';
begin
  for x in
    select f.* from public.followup_fila f join public.orcamentos o on o.id = f.orcamento_id
     where f.regra_codigo = 'REC_COT_T3' and f.status = 'enviado' and coalesce(f.via, '') <> 'simulado'
       and f.enviado_em < p_agora - interval '24 hours' and f.enviado_em > p_agora - interval '10 days'
       and o.status in ('rascunho', 'enviado')
       and not exists (select 1 from public.messages m join public.conversations cv on cv.id = m.conversation_id
                        where cv.contact_id = f.contact_id and m.direction = 'in' and m.created_at > f.enviado_em)
  loop
    update public.orcamentos set status = 'perdido', motivo_perda = 'sem_resposta_ciclo', motivo_perda_em = p_agora, motivo_perda_obs = v_obs
     where id = x.orcamento_id and status in ('rascunho', 'enviado');
    get diagnostics v_n = row_count; v_orc := v_orc + v_n;
    begin
      update public.orders set stage = 'perdido', motivo_perda = 'sem_resposta_ciclo', motivo_perda_obs = v_obs, motivo_perda_em = p_agora
       where id = (select o.order_id from public.orcamentos o where o.id = x.orcamento_id)
         and excluido_em is null and cancelado_em is null and stage in ('novo', 'cotando')
         and payment_status <> 'aprovado' and not coalesce(payment_manual, false);
      get diagnostics v_n = row_count; v_ped := v_ped + v_n;
    exception when others then raise warning 'rec_limpar_ciclo pedido: %', sqlerrm;
    end;
    update public.contacts set status_lead = 'perdido', motivo_perda = 'sem_resposta_ciclo', perdido_em = p_agora
     where id = x.contact_id and coalesce(status_lead, '') not in ('cliente', 'perdido')
       and not private.contato_ja_pagou(x.contact_id)
       and not exists (select 1 from public.orders o where o.contact_id = x.contact_id and o.excluido_em is null and o.cancelado_em is null
                        and o.stage not in ('perdido', 'novo', 'cotando'));
    get diagnostics v_n = row_count; v_ct := v_ct + v_n;
  end loop;
  return jsonb_build_object('ok', true, 'orcamentos', v_orc, 'pedidos', v_ped, 'contatos', v_ct);
end $$;

do $cron$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule(jobid) from cron.job where jobname = 'recuperacao-limpar-ciclo';
    perform cron.schedule('recuperacao-limpar-ciclo', '7,37 * * * *', 'select private.rec_limpar_ciclo()');
  end if;
end $cron$;

-- ------------------------------------------------------------------ 10. permissões (funções internas: só o próprio banco)
do $perm$
declare f text;
begin
  foreach f in array array['private.rec_classificar_trava(text)', 'private.rec_trava_trg()', 'private.rec_palavras(text)', 'private.rec_produto(uuid,uuid,integer)',
                           'private.fu_agendar_rec(timestamptz)', 'private.followup_montar_rec(uuid,timestamptz)', 'private.rec_toque_registrar()', 'private.rec_limpar_ciclo(timestamptz)'] loop
    execute format('revoke all on function %s from public, anon, authenticated', f);
  end loop;
end $perm$;

create index if not exists orders_rec_trava_idx on public.orders (motivo_trava) where motivo_trava is not null and excluido_em is null;
