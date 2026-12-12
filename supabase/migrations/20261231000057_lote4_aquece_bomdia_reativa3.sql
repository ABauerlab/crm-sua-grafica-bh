-- Lote 4 (11/12/2026): AQUECE_2M, BOM_DIA_9H e reativação de pagamentos em aguardo com 3% (REATIVA_3).
-- Aditiva e idempotente. Nada de modelo de IA no cálculo: preço, desconto e piso são do banco.
set lock_timeout = '5s';

-- 1) Constraints ampliadas (motivo de perda, gatilho, referência da regra, degrau da política)
alter table public.orders drop constraint if exists orders_motivo_perda_check;
alter table public.orders add constraint orders_motivo_perda_check check (
  motivo_perda is null or motivo_perda = any (array['preco','prazo','sumiu','decidiu_depois','abandonou_checkout','outro','sem_resposta_ciclo','sem_resposta_reativacao']));
alter table public.orcamentos drop constraint if exists orcamentos_motivo_perda_check;
alter table public.orcamentos add constraint orcamentos_motivo_perda_check check (
  motivo_perda = any (array['preco','prazo','sumiu','decidiu_depois','abandonou_checkout','outro','sem_resposta_ciclo','sem_resposta_reativacao']));
alter table public.condicoes_especiais drop constraint if exists condicoes_especiais_gatilho_check;
alter table public.condicoes_especiais add constraint condicoes_especiais_gatilho_check check (
  gatilho = any (array['G1','G2','G3','RELAMPAGO','VOLTEI5','REATIVA_3']));
alter table public.followup_regras drop constraint if exists followup_regras_referencia_check;
alter table public.followup_regras add constraint followup_regras_referencia_check check (
  referencia = any (array['orcamento_enviado','link_pagamento','pedido_entregue','pedido_pago','conversa_parada','checkout_aberto','anuncio_parado','recusa_preco','carrinho_abandonado','ad_3h','rec_pagamento','rec_cotacao','retorno_agendado','aquece_preco','bom_dia']));
alter table public.politica_desconto drop constraint if exists politica_desconto_degrau_check;
alter table public.politica_desconto add constraint politica_desconto_degrau_check check (degrau >= 1 and degrau <= 4);
alter table public.politica_desconto drop constraint if exists politica_desconto_gatilhos_check;
alter table public.politica_desconto add constraint politica_desconto_gatilhos_check check (gatilhos <@ array['G1','G2','G3','REATIVA_3']);

-- 2) Marcas por pedido (a condição de 3% vale uma vez por pedido)
alter table public.orders add column if not exists reativa3_em timestamptz;
alter table public.orders add column if not exists reativa3_aplicada_em timestamptz;
alter table public.orders add column if not exists reativa3_valida_ate timestamptz;

-- 3) Política REATIVA_3: degrau 4, 3% fixo; copia intervalo e máximo do degrau 1 para não mudar o mínimo usado pelo G1 a G3
insert into public.politica_desconto (degrau, nome, tipo, percentual, gatilhos, fracao_gordura_max, desconto_max_reais, valor_minimo_reais,
                                      intervalo_dias_contato, max_condicoes_por_orcamento, validade_horas, ativo)
select 4, 'Reativação 3%', 'desconto', 3, array['REATIVA_3'], 1, 100000, 1, d.intervalo_dias_contato, d.max_condicoes_por_orcamento, 72, true
  from public.politica_desconto d where d.degrau = 1
on conflict (degrau) do nothing;

-- 4) Regras de follow-up (família própria: não consomem a trava diária de cadência)
insert into public.followup_regras (codigo, descricao, referencia, atraso_minutos, hora_min, hora_max, ativo, revisar)
values
  ('AQUECE_2M', 'Aquecimento 2 min depois do preço, lista ou PDF da Laura (janela aberta, 1 por orçamento)', 'aquece_preco', 2, 8, 20, true, false),
  ('BOM_DIA_9H', 'Bom dia às 9h para lead do dia anterior sem pagamento (só janela aberta, texto livre)', 'bom_dia', 0, 8, 20, true, false)
on conflict (codigo) do nothing;

-- 5) Anti-spam: a trava diária da cadência não conta as duas regras novas; elas têm contagem própria
create or replace function private.proativas_hoje(p_contact uuid, p_agora timestamptz default now(), p_excluir_fila uuid default null)
returns integer language sql stable security definer set search_path = '' as $$
  select (
    select count(*) from public.followup_fila x
     where x.contact_id = p_contact and x.status in ('enviado', 'reservado') and x.id is distinct from p_excluir_fila
       and x.regra_codigo not in ('AQUECE_2M', 'BOM_DIA_9H')
       and (coalesce(x.enviado_em, x.reservado_em) at time zone 'America/Sao_Paulo')::date = (p_agora at time zone 'America/Sao_Paulo')::date
  )::int + (
    select count(*) from public.reativacoes_enviadas r join public.conversations cv on cv.id = r.conversation_id
     where cv.contact_id = p_contact
       and (r.enviado_em at time zone 'America/Sao_Paulo')::date = (p_agora at time zone 'America/Sao_Paulo')::date
  )::int;
$$;

create or replace function private.proativas_hoje_total(p_contact uuid, p_agora timestamptz default now(), p_excluir_fila uuid default null)
returns integer language sql stable security definer set search_path = '' as $$
  select private.proativas_hoje(p_contact, p_agora, p_excluir_fila) + (
    select count(*) from public.followup_fila x
     where x.contact_id = p_contact and x.status in ('enviado', 'reservado') and x.id is distinct from p_excluir_fila
       and x.regra_codigo in ('AQUECE_2M', 'BOM_DIA_9H')
       and (coalesce(x.enviado_em, x.reservado_em) at time zone 'America/Sao_Paulo')::date = (p_agora at time zone 'America/Sao_Paulo')::date
  )::int;
$$;
revoke all on function private.proativas_hoje_total(uuid, timestamptz, uuid) from public, anon, authenticated;

-- 6) Agendamento
create or replace function private.fu_agendar_aquece(p_agora timestamptz default now())
returns integer language plpgsql security definer set search_path = '' as $$
declare v_n integer := 0;
begin
  -- primeira mensagem da Laura (sem template, sem equipe) com preço ou PDF depois de criado o orçamento; só nos últimos 15 min
  insert into public.followup_fila (contact_id, conversation_id, orcamento_id, order_id, regra_codigo, chave, agendado_para, ancora_em, teste)
  select o.contact_id, cv.id, o.id, o.order_id, 'AQUECE_2M', 'AQUECE_2M:' || o.id::text, a.t + interval '2 minutes', a.t, coalesce(o.teste, false)
    from public.orcamentos o
    join public.followup_regras r on r.codigo = 'AQUECE_2M' and r.ativo
    join public.conversations cv on cv.id = coalesce(o.conversation_id, (select c2.id from public.conversations c2 where c2.contact_id = o.contact_id limit 1))
    join public.contacts ct on ct.id = o.contact_id
    cross join lateral (
      select m.created_at as t from public.messages m
       where m.conversation_id = cv.id and m.direction = 'out' and m.sent_by is null and m.deleted_at is null and m.template_name is null
         and m.created_at >= o.criado_em and m.created_at > p_agora - interval '15 minutes'
         and (m.body ~* 'R\$ ?[0-9]' or m.type = 'document')
       order by m.created_at limit 1) a
   where o.status in ('rascunho', 'enviado', 'aceito') and o.total > 0 and coalesce(o.modo, 'padrao') = 'padrao'
     and coalesce(ct.status_lead, '') <> 'perdido'
     and not private.contato_bloqueado_proativo(o.contact_id)
     and (cv.last_inbound_at is null or cv.last_inbound_at <= a.t)
     and coalesce(cv.modo_atendimento, 'ia') = 'ia'
  on conflict (chave) do nothing;
  get diagnostics v_n = row_count;
  -- cancela na hora o que já perdeu o sentido (cliente respondeu ou a equipe entrou)
  update public.followup_fila f set status = 'cancelado', motivo = 'cliente_respondeu'
   where f.status = 'pendente' and f.regra_codigo = 'AQUECE_2M'
     and exists (select 1 from public.conversations cv where cv.contact_id = f.contact_id and cv.last_inbound_at > coalesce(f.ancora_em, f.criado_em));
  update public.followup_fila f set status = 'cancelado', motivo = 'mensagem_humana'
   where f.status = 'pendente' and f.regra_codigo = 'AQUECE_2M'
     and exists (select 1 from public.messages m join public.conversations cv on cv.id = m.conversation_id
                  where cv.contact_id = f.contact_id and m.direction = 'out' and m.sent_by is not null and m.deleted_at is null and m.created_at > coalesce(f.ancora_em, f.criado_em));
  return v_n;
end $$;
revoke all on function private.fu_agendar_aquece(timestamptz) from public, anon, authenticated;

create or replace function private.fu_agendar_bomdia(p_agora timestamptz default now())
returns integer language plpgsql security definer set search_path = '' as $$
declare v_n integer := 0; v_h integer := extract(hour from p_agora at time zone 'America/Sao_Paulo'); v_hoje date := (p_agora at time zone 'America/Sao_Paulo')::date;
begin
  if v_h < 9 or v_h >= 11 then return 0; end if;     -- só nasce perto das 9h de Brasília
  insert into public.followup_fila (contact_id, conversation_id, orcamento_id, order_id, regra_codigo, chave, agendado_para, ancora_em, teste)
  select ct.id, cv.id, o.id, o.order_id, 'BOM_DIA_9H', 'BOM_DIA_9H:' || ct.id::text || ':' || v_hoje::text,
         ((v_hoje + time '09:00') at time zone 'America/Sao_Paulo'), cv.last_inbound_at, coalesce(o.teste, false)
    from public.conversations cv
    join public.contacts ct on ct.id = cv.contact_id
    join public.followup_regras r on r.codigo = 'BOM_DIA_9H' and r.ativo
    cross join lateral (
      select x.* from public.orcamentos x
       where x.contact_id = ct.id and x.status in ('rascunho', 'enviado', 'aceito') and x.total > 0 and coalesce(x.modo, 'padrao') = 'padrao'
         and x.criado_em > p_agora - interval '3 days'
       order by x.criado_em desc limit 1) o
   where (cv.last_inbound_at at time zone 'America/Sao_Paulo')::date = v_hoje - 1
     and coalesce(ct.status_lead, '') <> 'perdido'
     and coalesce(cv.modo_atendimento, 'ia') = 'ia'
     and not private.contato_bloqueado_proativo(ct.id)
     and not private.contato_ja_pagou(ct.id)
     and not exists (select 1 from public.followup_fila q where q.contact_id = ct.id and q.regra_codigo = 'RETORNO' and q.status = 'pendente')
  on conflict (chave) do nothing;
  get diagnostics v_n = row_count;
  return v_n;
end $$;
revoke all on function private.fu_agendar_bomdia(timestamptz) from public, anon, authenticated;

create or replace function public.followup_agendar(p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v jsonb; v_ad integer := 0; v_rc integer := 0; v_t integer := 0; v_rec integer := 0; v_aq integer := 0; v_bd integer := 0;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  v := private.followup_agendar_base(p_agora);
  begin v_ad := private.fu_agendar_anuncio(p_agora); exception when others then raise warning 'agendar anúncio: %', sqlerrm; end;
  begin v_rc := private.fu_agendar_recusa(p_agora); exception when others then raise warning 'agendar recusa: %', sqlerrm; end;
  begin v_t := private.fu_agendar_ad3h(p_agora); exception when others then raise warning 'agendar ad3h: %', sqlerrm; end;
  begin v_rec := private.fu_agendar_rec(p_agora); exception when others then raise warning 'agendar recuperação (lote 6): %', sqlerrm; end;
  begin v_aq := private.fu_agendar_aquece(p_agora); exception when others then raise warning 'agendar aquece (lote 4): %', sqlerrm; end;
  begin v_bd := private.fu_agendar_bomdia(p_agora); exception when others then raise warning 'agendar bom dia (lote 4): %', sqlerrm; end;
  return v || jsonb_build_object('anuncio', v_ad, 'recusa_preco', v_rc, 'ad_3h', v_t, 'recuperacao', v_rec, 'aquece_2m', v_aq, 'bom_dia_9h', v_bd);
end $$;

-- 7) Reserva das duas regras (família própria, dentro da chamada 'cadencia' do WF6, sem mudar o n8n)
create or replace function private.followup_reservar_aquece(p_limite integer, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  f public.followup_fila%rowtype; r public.followup_regras%rowtype; o public.orcamentos%rowtype; ord public.orders%rowtype; ct public.contacts%rowtype; cv public.conversations%rowtype;
  v_itens jsonb := '[]'::jsonb; v_motivo text; v_h integer := extract(hour from p_agora at time zone 'America/Sao_Paulo'); v_aq boolean; v_ancora timestamptz;
begin
  for f in
    select * from public.followup_fila
     where status = 'pendente' and agendado_para <= p_agora and regra_codigo in ('AQUECE_2M', 'BOM_DIA_9H')
     order by agendado_para limit greatest(p_limite, 1) for update skip locked
  loop
    v_motivo := null; v_aq := f.regra_codigo = 'AQUECE_2M'; v_ancora := coalesce(f.ancora_em, f.criado_em);
    select * into r from public.followup_regras where codigo = f.regra_codigo;
    select * into ct from public.contacts where id = f.contact_id;
    select * into cv from public.conversations where id = coalesce(f.conversation_id, (select id from public.conversations where contact_id = f.contact_id limit 1));
    select * into o from public.orcamentos where id = f.orcamento_id;
    select * into ord from public.orders where id = coalesce(f.order_id, o.order_id);

    if not coalesce(r.ativo, false) then v_motivo := 'regra_inativa';
    elsif cv.id is null then v_motivo := 'sem_conversa';
    elsif private.contato_bloqueado_proativo(f.contact_id) then v_motivo := 'optout';
    elsif coalesce(ct.status_lead, '') = 'perdido' then v_motivo := 'contato_perdido';
    elsif cv.last_inbound_at > v_ancora then v_motivo := 'cliente_respondeu';
    elsif coalesce(cv.modo_atendimento, 'ia') <> 'ia' then v_motivo := 'modo_humano';
    elsif v_aq and exists (select 1 from public.messages m where m.conversation_id = cv.id and m.direction = 'out' and m.sent_by is not null and m.deleted_at is null and m.created_at > v_ancora) then v_motivo := 'mensagem_humana';
    elsif private.contato_ja_pagou(f.contact_id) or coalesce(o.status, '') = 'pago' or coalesce(ord.payment_status, '') = 'aprovado' then v_motivo := 'pago';
    elsif v_aq and (o.id is null or o.status not in ('rascunho', 'enviado', 'aceito')) then v_motivo := 'orcamento_encerrado';
    elsif v_aq and o.validade_ate is not null and o.validade_ate < p_agora then v_motivo := 'orcamento_vencido';
    elsif exists (select 1 from public.messages m where m.conversation_id = cv.id and m.direction = 'in' and m.deleted_at is null and m.created_at > p_agora - interval '3 days' and private.msg_recusa_forte(m.body)) then v_motivo := 'cliente_recusou';
    elsif not v_aq and exists (select 1 from public.followup_fila q where q.contact_id = f.contact_id and q.regra_codigo = 'RETORNO' and q.status = 'pendente') then v_motivo := 'retorno_agendado';
    elsif cv.last_inbound_at is null or (cv.last_inbound_at + interval '24 hours' < p_agora and coalesce(cv.ad_window_until, '-infinity'::timestamptz) < p_agora) then v_motivo := 'janela_fechada';
    elsif v_h < r.hora_min or v_h >= r.hora_max then v_motivo := 'fora_do_horario';
    elsif v_aq and private.proativas_hoje(f.contact_id, p_agora, f.id) >= 1 then v_motivo := 'anti_spam';
    elsif v_aq and exists (select 1 from public.followup_fila x where x.contact_id = f.contact_id and x.id <> f.id and x.regra_codigo in ('AQUECE_2M', 'BOM_DIA_9H') and x.status in ('enviado', 'reservado')
                             and coalesce(x.enviado_em, x.reservado_em) > p_agora - interval '30 minutes') then v_motivo := 'anti_spam';
    elsif not v_aq and private.proativas_hoje_total(f.contact_id, p_agora, f.id) >= 1 then v_motivo := 'proativa_hoje';
    end if;
    if v_motivo is not null then
      update public.followup_fila set status = case when v_motivo in ('modo_humano', 'janela_fechada', 'proativa_hoje', 'retorno_agendado') then 'pulado' else 'cancelado' end, motivo = v_motivo where id = f.id;
      continue;
    end if;
    if private.fu_pausada() then
      update public.followup_fila set agendado_para = p_agora + interval '60 minutes', motivo = 'adiado' where id = f.id;
      continue;
    end if;
    update public.followup_fila set status = 'reservado', reservado_em = p_agora, tentativas = tentativas + 1, motivo = null where id = f.id;
    v_itens := v_itens || jsonb_build_object('fila_id', f.id, 'regra', f.regra_codigo, 'tentativa', f.tentativas + 1, 'gatilho', null, 'precisa_condicao', false,
      'orcamento_id', f.orcamento_id, 'conversation_id', cv.id, 'contact_id', f.contact_id, 'simular', 'teste' = any (coalesce(ct.tags, '{}')) or f.teste);
  end loop;
  return jsonb_build_object('ok', true, 'itens', v_itens);
end $$;
revoke all on function private.followup_reservar_aquece(integer, timestamptz) from public, anon, authenticated;

do $$
begin
  if to_regprocedure('private.followup_reservar_pre_l4(text,integer,timestamptz)') is null then
    alter function public.followup_reservar(text, integer, timestamptz) set schema private;
    alter function private.followup_reservar(text, integer, timestamptz) rename to followup_reservar_pre_l4;
  end if;
end $$;
revoke all on function private.followup_reservar_pre_l4(text, integer, timestamptz) from public, anon, authenticated;

create or replace function public.followup_reservar(p_familia text, p_limite integer default 20, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb; a jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  r := private.followup_reservar_pre_l4(p_familia, p_limite, p_agora);
  if p_familia = 'cadencia' then
    begin   -- uma falha das regras novas nunca derruba a cadência existente
      a := private.followup_reservar_aquece(p_limite, p_agora);
      r := jsonb_set(r, '{itens}', coalesce(r -> 'itens', '[]'::jsonb) || coalesce(a -> 'itens', '[]'::jsonb));
    exception when others then raise warning 'reservar aquece (lote 4): %', sqlerrm; end;
  end if;
  return r;
end $$;
revoke all on function public.followup_reservar(text, integer, timestamptz) from public, anon, authenticated;
grant execute on function public.followup_reservar(text, integer, timestamptz) to service_role;

-- 8) Texto: variado, só texto livre, "arte grátis" só enquanto a campanha vigente existir
create or replace function private.followup_montar_aquece(p_fila uuid, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  f public.followup_fila%rowtype; o public.orcamentos%rowtype; ord public.orders%rowtype; ct public.contacts%rowtype; cv public.conversations%rowtype;
  n text; v_sauda text; v_bd text; v_num text; v_prod text; v_var integer; v_camp jsonb; v_arte text := ''; v_texto text;
begin
  select * into f from public.followup_fila where id = p_fila;
  if not found or f.regra_codigo not in ('AQUECE_2M', 'BOM_DIA_9H') then return jsonb_build_object('ok', false, 'acao', 'pular', 'motivo', 'regra_sem_texto'); end if;
  select * into ct from public.contacts where id = f.contact_id;
  select * into cv from public.conversations where id = coalesce(f.conversation_id, (select id from public.conversations where contact_id = f.contact_id limit 1));
  select * into o from public.orcamentos where id = f.orcamento_id;
  select * into ord from public.orders where id = coalesce(f.order_id, o.order_id);
  if cv.id is null then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'sem_conversa'); end if;
  if private.contato_bloqueado_proativo(f.contact_id) then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'optout'); end if;
  if cv.last_inbound_at is null or cv.last_inbound_at + interval '24 hours' < p_agora and coalesce(cv.ad_window_until, '-infinity'::timestamptz) < p_agora then
    return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'janela_fechada');      -- nunca template, nunca marketing
  end if;
  if cv.last_inbound_at > coalesce(f.ancora_em, f.criado_em) then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_respondeu'); end if;
  if o.id is null or o.status not in ('rascunho', 'enviado', 'aceito') then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'orcamento_encerrado'); end if;

  n := private.fu_nome(ct.name);
  v_sauda := coalesce('Oi, ' || n, 'Oi');
  v_bd := coalesce('Bom dia, ' || n || '!', 'Bom dia!');
  v_num := private.orcamento_numero(o.numero);
  v_prod := coalesce(private.rec_produto(o.id, ord.id, 6), 'seu pedido');
  v_var := abs(hashtext(f.id::text)) % 4;
  -- a menção à arte grátis vem da campanha vigente (loja_campanha); fora da vigência some sozinha
  v_camp := public.loja_campanha();
  if coalesce((v_camp ->> 'ativa')::boolean, false) and (v_camp ->> 'ate') is not null then
    v_arte := ' A criação da arte é grátis nos pedidos fechados até ' || to_char((v_camp ->> 'ate')::date, 'DD/MM') || '.';
  end if;

  if f.regra_codigo = 'AQUECE_2M' then
    v_texto := case v_var
      when 0 then format('%s! Deu pra dar uma olhada no orçamento %s de %s? Se ficou qualquer dúvida, me fala que eu te ajudo.%s Posso seguir com o pedido?', v_sauda, v_num, v_prod, v_arte)
      when 1 then format('%s! Passei só pra saber o que achou do orçamento %s (%s). Dá pra pagar no Pix, que cai na hora, ou no cartão em até 2x sem juros.%s Quer que eu mande o link pra fechar?', v_sauda, v_num, v_prod, v_arte)
      when 2 then format('%s! O orçamento %s de %s está certinho pra você? Se quiser ajustar quantidade, acabamento ou prazo, é só falar.%s Posso te mandar o link de pagamento?', v_sauda, v_num, v_prod, v_arte)
      else format('%s! Conseguiu ver o orçamento %s? Qualquer detalhe de %s eu acerto contigo rapidinho.%s Vamos fechar?', v_sauda, v_num, v_prod, v_arte) end;
  else
    v_texto := case v_var
      when 0 then format('%s Ontem a gente conversou sobre %s e o orçamento %s continua de pé.%s Posso te ajudar a fechar hoje?', v_bd, v_prod, v_num, v_arte)
      when 1 then format('%s Passando pra saber se ficou alguma dúvida sobre o orçamento %s (%s).%s Quer que eu siga com o pedido?', v_bd, v_num, v_prod, v_arte)
      when 2 then format('%s O orçamento %s de %s está te esperando. Dá pra pagar no Pix ou no cartão em até 2x sem juros.%s Quer que eu mande o link?', v_bd, v_num, v_prod, v_arte)
      else format('%s Lembrei de você: o orçamento %s (%s) segue válido.%s Posso te ajudar a finalizar?', v_bd, v_num, v_prod, v_arte) end;
  end if;

  return jsonb_build_object('ok', true, 'acao', 'enviar', 'via', 'livre', 'texto', v_texto, 'template', null, 'params', null, 'conversation_id', cv.id,
    'regra', f.regra_codigo, 'toque', 1, 'janela_ate', greatest(cv.last_inbound_at + interval '24 hours', cv.ad_window_until), 'com_condicao', false,
    'simular', 'teste' = any (coalesce(ct.tags, '{}')) or f.teste);
end $$;
revoke all on function private.followup_montar_aquece(uuid, timestamptz) from public, anon, authenticated;

do $$
begin
  if to_regprocedure('private.followup_montar_pre_l4(uuid,timestamptz)') is null then
    alter function public.followup_montar(uuid, timestamptz) set schema private;
    alter function private.followup_montar(uuid, timestamptz) rename to followup_montar_pre_l4;
  end if;
end $$;
revoke all on function private.followup_montar_pre_l4(uuid, timestamptz) from public, anon, authenticated;

create or replace function public.followup_montar(p_fila uuid, p_agora timestamptz default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if exists (select 1 from public.followup_fila where id = p_fila and regra_codigo in ('AQUECE_2M', 'BOM_DIA_9H')) then
    return private.followup_montar_aquece(p_fila, p_agora);
  end if;
  return private.followup_montar_pre_l4(p_fila, p_agora);
end $$;
revoke all on function public.followup_montar(uuid, timestamptz) from public, anon, authenticated;
grant execute on function public.followup_montar(uuid, timestamptz) to service_role;

-- 9) Reativar pagamentos em aguardo com 3% (REATIVA_3)
create or replace function public.reativa3_preparar(p_order uuid)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  o public.orders%rowtype; ct public.contacts%rowtype; cv public.conversations%rowtype; orc public.orcamentos%rowtype; pr public.parametros_comerciais%rowtype;
  v_janela boolean; v_opt boolean; v_ja boolean; v_aplicar boolean := false; v_num text; v_nome text; v_link text;
  v_gross numeric; v_cost numeric; v_antes numeric; v_novo numeric; v_desc numeric; v_lucro_antes numeric; v_lucro_depois numeric;
  v_valida timestamptz; v_modo text; v_g jsonb; v_chk jsonb; v_texto text; v_tpl text; v_vars jsonb; v_cat text; v_cond uuid; v_val text; v_tax numeric; v_fee numeric;
begin
  if not (private.is_staff() or private.dono_ou_servidor()) then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order for update;
  if not found or o.excluido_em is not null or o.cancelado_em is not null then return jsonb_build_object('ok', false, 'motivo', 'pedido_indisponivel'); end if;
  if o.payment_status = 'aprovado' or coalesce(o.payment_manual, false) then return jsonb_build_object('ok', false, 'motivo', 'ja_pago'); end if;
  if o.stage <> 'aguardando_pagamento' then return jsonb_build_object('ok', false, 'motivo', 'fora_de_aguardando_pagamento'); end if;
  select * into ct from public.contacts where id = o.contact_id;
  select * into cv from public.conversations where id = o.conversation_id;
  if cv.id is null then return jsonb_build_object('ok', false, 'motivo', 'sem_conversa'); end if;
  perform pg_advisory_xact_lock(hashtext('proativa:' || o.contact_id::text));
  if private.contato_bloqueado_proativo(o.contact_id) then return jsonb_build_object('ok', false, 'motivo', 'opted_out'); end if;
  if private.contato_ja_pagou(o.contact_id) then return jsonb_build_object('ok', false, 'motivo', 'ja_pagou'); end if;
  if private.reativacoes_hoje(o.contact_id) >= 1 then return jsonb_build_object('ok', false, 'motivo', 'ja_reativado_hoje'); end if;
  if private.proativas_hoje(o.contact_id) >= 1 then return jsonb_build_object('ok', false, 'motivo', 'trava_diaria'); end if;
  if (select count(*) from public.reativacoes_enviadas r where r.order_id = o.id) >= 2 then return jsonb_build_object('ok', false, 'motivo', 'limite_reativacoes'); end if;
  v_link := coalesce(o.payment_link, (select p.link from public.pagamentos p where p.order_id = o.id and p.eh_link and p.link_ativo order by p.criado_em desc limit 1));
  if v_link is null then return jsonb_build_object('ok', false, 'motivo', 'sem_link'); end if;

  select * into orc from public.orcamentos x where x.order_id = o.id and x.status in ('rascunho', 'enviado', 'aceito') and coalesce(x.modo, 'padrao') <> 'comparativo' order by x.criado_em desc limit 1;
  v_num := coalesce(case when orc.id is not null then private.orcamento_numero(orc.numero) end, private.orcamento_numero_do_pedido(o.id), 'SG-' || lpad(o.number::text, 4, '0'));
  v_nome := private.fu_nome(ct.name);
  v_janela := (cv.last_inbound_at is not null and cv.last_inbound_at + interval '24 hours' > now()) or coalesce(cv.ad_window_until, '-infinity'::timestamptz) > now();
  v_opt := coalesce(ct.marketing_consent, 'none') = 'opted_in';
  v_ja := o.reativa3_aplicada_em is not null or exists (select 1 from public.condicoes_especiais c join public.orcamentos x on x.id = c.orcamento_id
                                                       where x.order_id = o.id and c.gatilho = 'REATIVA_3' and c.resultado <> 'cancelada');
  select total into v_antes from public.order_financials where order_id = o.id;

  -- WABA: o 3% só é aplicado (e citado) onde a mensagem pode carregá-lo: janela aberta (texto livre) ou template de marketing com opt-in
  if not v_ja then
    if v_janela then v_aplicar := true;
    elsif v_opt and exists (select 1 from public.templates_cache t where t.name = 'condicao_especial_orcamento' and t.status = 'APPROVED') then v_aplicar := true;
    end if;
  end if;

  if v_aplicar then
    if coalesce(o.discount_pct, 0) > 0 or (orc.id is not null and coalesce(orc.desconto_valor, 0) > 0) then return jsonb_build_object('ok', false, 'motivo', 'pedido_ja_tem_desconto'); end if;
    select * into pr from public.parametros_comerciais where id = 1;
    select coalesce(sum(qty * unit_price), 0), coalesce(sum(qty * unit_cost), 0) into v_gross, v_cost from public.order_items where order_id = o.id;
    v_novo := round(v_gross * 0.97, 2);
    v_desc := round(v_antes - v_novo, 2);
    if v_gross <= 0 or v_cost <= 0 then return jsonb_build_object('ok', false, 'motivo', 'sem_custo_para_conferir'); end if;
    v_tax := o.tax_pct; v_fee := o.payment_fee_pct;
    if v_novo - v_cost < pr.lucro_bruto_minimo or v_novo < round(v_cost * pr.multiplicador_piso, 2)
       or round(v_novo * (1 - (v_tax + v_fee) / 100), 2) < v_cost then
      return jsonb_build_object('ok', false, 'motivo', 'abaixo_do_piso', 'mensagem', 'O desconto de 3% deixaria o pedido abaixo do piso. Nenhuma condição foi aplicada.');
    end if;
    v_valida := now() + interval '72 hours';
    v_modo := private.checkout_modo_atual(o.id);
    begin
      v_lucro_antes := (select net_profit from public.order_financials where order_id = o.id);
      update public.orders set discount_pct = 3 where id = o.id;                      -- o gatilho orders_validar_desconto confere o piso duro
      if orc.id is not null then
        update public.orcamentos set desconto_valor = coalesce(desconto_valor, 0) + v_desc where id = orc.id;
        v_chk := public.validar_margem(orc.id);
        if coalesce(v_chk ->> 'status', 'ok') <> 'ok' and private.checkout_trava_lucro(o.id) is not null then raise exception 'Condição recusada pela trava de lucro.' using errcode = 'P0001'; end if;
      end if;
      v_g := public.checkout_link_garantir(o.id, v_modo);                              -- mesmo link, valor novo
      if coalesce((v_g ->> 'ok')::boolean, false) is not true then raise exception 'Condição recusada: %', coalesce(v_g ->> 'motivo', 'link') using errcode = 'P0001'; end if;
      update public.pagamentos set expira_em = greatest(coalesce(expira_em, v_valida), v_valida) where order_id = o.id and eh_link and link_ativo;
      v_lucro_depois := (select net_profit from public.order_financials where order_id = o.id);
      if orc.id is not null then
        insert into public.condicoes_especiais (orcamento_id, contact_id, degrau, gatilho, tipo, valor, texto_curto, valida_ate, resultado, desconto_reais,
                                                pct_anterior_pedido, pct_aplicado_pedido, link_pagamento, lucro_liquido_antes, lucro_liquido_depois)
        values (orc.id, o.contact_id, 4, 'REATIVA_3', 'desconto', v_desc, 'desconto único de 3% (' || private.brl(v_desc) || ')', v_valida, 'oferecida', v_desc, 0, 3, v_link, v_lucro_antes, v_lucro_depois)
        returning id into v_cond;
      end if;
      update public.orders set reativa3_aplicada_em = now(), reativa3_valida_ate = v_valida where id = o.id;
    exception when others then
      if sqlerrm like 'Desconto recusado%' or sqlerrm like 'Condição recusada%' or sqlstate in ('P0001', '23514') then
        return jsonb_build_object('ok', false, 'motivo', 'abaixo_do_piso', 'mensagem', sqlerrm);
      end if;
      raise;
    end;
    v_ja := true;
  end if;

  update public.orders set reativa3_em = coalesce(reativa3_em, now()) where id = o.id;
  select total into v_novo from public.order_financials where order_id = o.id;
  v_val := to_char(coalesce(v_valida, o.reativa3_valida_ate) at time zone 'America/Sao_Paulo', 'DD/MM "às" HH24"h"');

  if v_janela then
    if v_aplicar then
      v_texto := format('%s! Consegui uma condição única pra você: 3%% de desconto no orçamento %s, que sai de %s por %s. Vale até %s e é só pagar no mesmo link: %s Dá pra pagar no Pix, que cai na hora, ou no cartão em até 2x sem juros. Posso te ajudar a finalizar?',
                        coalesce('Oi, ' || v_nome, 'Oi'), v_num, private.brl(v_antes), private.brl(v_novo), v_val, v_link);
    elsif v_ja then
      v_texto := format('%s! O orçamento %s segue com a condição de 3%% que combinamos, no valor de %s, no mesmo link: %s Posso te ajudar a finalizar?', coalesce('Oi, ' || v_nome, 'Oi'), v_num, private.brl(v_novo), v_link);
    else
      v_texto := format('%s! Seu orçamento %s está reservado no mesmo link: %s Dá pra pagar no Pix ou no cartão em até 2x sem juros. Posso te ajudar a finalizar?', coalesce('Oi, ' || v_nome, 'Oi'), v_num, v_link);
    end if;
    return jsonb_build_object('ok', true, 'via', 'livre', 'texto', v_texto, 'template', null, 'variaveis', null, 'desconto_aplicado', v_aplicar, 'ja_aplicado', v_ja and not v_aplicar,
                              'total_antes', v_antes, 'total_novo', v_novo, 'order_id', o.id);
  end if;
  -- janela fechada: marketing só com opt-in; senão utilidade SEM desconto
  if v_aplicar then
    v_tpl := 'condicao_especial_orcamento';
    v_vars := jsonb_build_array(coalesce(v_nome, 'tudo bem'), v_num, '3% de desconto: de ' || private.brl(v_antes) || ' por ' || private.brl(v_novo), v_val);
  else
    v_tpl := 'pagamento_pendente';
    v_vars := jsonb_build_array(coalesce(v_nome, 'tudo bem'), v_num, v_link);
    select upper(t.category) into v_cat from public.templates_cache t where t.name = v_tpl and t.status = 'APPROVED';
    if v_cat is distinct from 'UTILITY' then return jsonb_build_object('ok', false, 'motivo', 'template_indisponivel'); end if;
  end if;
  return jsonb_build_object('ok', true, 'via', 'template', 'texto', null, 'template', v_tpl, 'variaveis', v_vars, 'desconto_aplicado', v_aplicar, 'ja_aplicado', v_ja and not v_aplicar,
                            'total_antes', v_antes, 'total_novo', v_novo, 'order_id', o.id);
end $$;
revoke all on function public.reativa3_preparar(uuid) from public, anon;
grant execute on function public.reativa3_preparar(uuid) to authenticated, service_role;

-- 10) Cron: 3 dias sem resposta e sem pagamento vão para Perdido; com resposta o pedido segue aberto, sem novo desconto
create or replace function public.reativacao_perder_3d_executar(p_agora timestamptz default now())
returns integer language plpgsql security definer set search_path = '' as $$
declare r record; v_n integer := 0;
begin
  for r in
    select o.id, o.contact_id from public.orders o
     where o.reativa3_em is not null and o.reativa3_em <= p_agora - interval '3 days'
       and o.stage = 'aguardando_pagamento' and o.payment_status <> 'aprovado' and not coalesce(o.payment_manual, false)
       and o.excluido_em is null and o.cancelado_em is null
       and not exists (select 1 from public.conversations cv where cv.id = o.conversation_id and cv.last_inbound_at > o.reativa3_em)
     for update of o skip locked
  loop
    update public.orders set stage = 'perdido', motivo_perda = 'sem_resposta_reativacao', motivo_perda_em = p_agora,
           motivo_perda_obs = 'Sem resposta e sem pagamento 3 dias depois da reativação.' where id = r.id;
    update public.orcamentos set status = 'perdido', motivo_perda = 'sem_resposta_reativacao', motivo_perda_em = p_agora where order_id = r.id and status in ('rascunho', 'enviado', 'aceito');
    update public.followup_fila set status = 'cancelado', motivo = 'sem_resposta_reativacao' where contact_id = r.contact_id and status in ('pendente', 'reservado');
    v_n := v_n + 1;
  end loop;
  return v_n;
end $$;
revoke all on function public.reativacao_perder_3d_executar(timestamptz) from public, anon, authenticated;
grant execute on function public.reativacao_perder_3d_executar(timestamptz) to service_role;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule('reativacao-perder-3d', '10 * * * *', 'select public.reativacao_perder_3d_executar()');
  end if;
end $$;
