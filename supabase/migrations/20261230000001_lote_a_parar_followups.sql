-- Lote A (30/11/2026): emergência de reputação do número (6% de PARAR em 7 dias) e follow-ups educados.
-- Causa dos 3 PARAR (Marcos 22/11, Paulo e TEIA 27/11): todos responderam ao botão "Parar promoções" do template
-- pos_venda_avaliacao (MARKETING), disparado 1 dia depois da entrega (regra POS_ENTREGA).
-- Aditiva e idempotente.

-- 1) Entrega: aviso puramente transacional (pos_venda_satisfacao, UTILITY, sem botão de parar, sem promoção).
update public.followup_regras
   set template_janela_fechada = 'pos_venda_satisfacao',
       descricao = 'Pós-entrega: aviso transacional de entrega (UTILITY), sem promoção e sem pedido de avaliação'
 where codigo = 'POS_ENTREGA';

do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'private' and p.proname = 'followup_montar_base';
  if position('lote_a_pos_entrega_utility' in d) > 0 then return; end if;
  novo := replace(d,
    $q$v_texto := format('%s! Seu pedido %s foi entregue. Obrigado pela confiança! Deu tudo certo? Se puder, avalie a Sua Gráfica BH no Google, leva 1 minuto: https://g.page/r/CZ6eNNGjdgO4EAE/review %s Vamos te avisar por aqui de novidades e promoções. Se não quiser, é só responder PARAR.', v_sauda, v_ped, v_up);$q$,
    $q$v_texto := format('%s! Seu pedido %s foi entregue. Deu tudo certo? Se precisar de mais alguma coisa, é só chamar por aqui.', v_sauda, v_ped); /* lote_a_pos_entrega_utility */$q$);
  novo := replace(novo, $q$v_tpl := 'pos_venda_avaliacao'; v_params := jsonb_build_array(n, v_ped);$q$, $q$v_tpl := 'pos_venda_satisfacao'; v_params := jsonb_build_array(n, v_ped);$q$);
  if position('lote_a_pos_entrega_utility' in novo) = 0 or position('pos_venda_avaliacao' in novo) > 0 then raise exception 'patch POS_ENTREGA nao aplicou'; end if;
  execute novo;
end $mig$;

-- Entregar o pedido não vira mais consentimento de promoção (era o que alimentava o template de marketing).
create or replace function private.orders_entregue_consentimento() returns trigger language plpgsql security definer set search_path = ''
as $$ begin return new; end $$;

-- 2) Pausa dos disparos automáticos de marketing até a reputação do número se estabilizar.
update public.followup_regras set ativo = false where codigo like 'RECOMPRA\_%' escape '\' and ativo;
update public.followup_fila set status = 'cancelado', motivo = 'marketing_pausado'
 where status = 'pendente' and regra_codigo like 'RECOMPRA\_%' escape '\';
update public.app_settings set value = value || '{"marketing_pausado": true}'::jsonb where key = 'followup';

-- 3) Cliente que se despede ou recusa: nada mais é enviado (Q1, Q2, F e PAG).
create or replace function private.msg_so_agradece(p text) returns boolean language sql immutable as $$
  select coalesce(p, '') ~* '^\W*(muito\s+)?(obrigad[oa]|valeu|vlw|grat[oa])(\s+(mesmo|viu|pela\s+aten[cç][aã]o))?\W*$';
$$;

create or replace function private.msg_encerra_conversa(p text) returns boolean language sql immutable as $$
  select private.msg_recusa_forte(p)
      or private.msg_so_agradece(p)
      or (coalesce(p, '') !~ '\?' and coalesce(p, '') ~* '(\mn[aã]o\s+(daria|d[aá]\s+tempo|vou\s+conseguir)\M|\mvou\s+(olhar|ver|analisar|pensar|avaliar)\s+(e|com|isso|melhor)\M|\mdepois\s+(eu\s+)?(vejo|falo|te\s+falo|te\s+chamo|retorno)\M|\mte\s+(falo|aviso|retorno)\s+(depois|se)\M|\magrade[cç]o\M|\magradecid[oa]\M)');
$$;

create or replace function private.trg_recusa_cancela_followups() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.direction = 'in' and new.body is not null and private.msg_encerra_conversa(new.body) then
    update public.followup_fila f set status = 'cancelado', motivo = 'cliente_recusou'
      from public.conversations cv
     where cv.id = new.conversation_id and f.contact_id = cv.contact_id and f.status = 'pendente'
       and f.regra_codigo ~ case when private.msg_so_agradece(new.body) then '^(F[1-4]|Q[1-2]|CARRINHO)' else '^(F[1-4]|PAG_|Q[1-2]|CARRINHO)' end;
  end if;
  return new;
exception when others then
  return new;
end;
$$;

-- 4) Agendador: depois de uma despedida, não nasce Q1/Q2 novo ("tô por aqui..." / "Última chamada") para essa conversa.
do $mig$
declare d text; novo text;
begin
  select pg_get_functiondef(p.oid) into d from pg_proc p join pg_namespace n on n.oid = p.pronamespace
   where n.nspname = 'private' and p.proname = 'followup_agendar_base';
  if position('lote_a_despedida' in d) > 0 then return; end if;
  novo := replace(d, $q$and not coalesce(ct.optout, false)
       and not exists (select 1 from public.orcamentos o where o.contact_id = cv.contact_id and o.status in ('enviado', 'aceito', 'pago') and o.criado_em > p_agora - interval '10 days')$q$,
    $q$and not coalesce(ct.optout, false)
       and not private.msg_encerra_conversa((select mi.body from public.messages mi where mi.conversation_id = cv.id and mi.direction = 'in' and mi.body is not null order by mi.created_at desc limit 1)) /* lote_a_despedida */
       and not exists (select 1 from public.orcamentos o where o.contact_id = cv.contact_id and o.status in ('enviado', 'aceito', 'pago') and o.criado_em > p_agora - interval '10 days')$q$);
  if position('lote_a_despedida' in novo) = 0 then raise exception 'patch agendar_base nao aplicou'; end if;
  execute novo;
end $mig$;

-- 5) Guarda final na montagem de cada follow-up (cobre os que já estavam na fila):
--    despedida do cliente, limite de 2 lembretes por orçamento (espaçados 20 h) e pausa de templates de marketing.
do $mig$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'followup_montar_pre_lote_a') then
    alter function public.followup_montar(uuid, timestamptz) set schema private;
    alter function private.followup_montar(uuid, timestamptz) rename to followup_montar_pre_lote_a;
  end if;
end $mig$;

create or replace function private.fu_lembrete_estourou(p_fila uuid) returns boolean language sql stable security definer set search_path = '' as $$
  with f as (select * from public.followup_fila where id = p_fila),
  env as (
    select x.enviado_em from public.followup_fila x, f
     where x.id <> f.id and x.status = 'enviado'
       and x.regra_codigo in ('PAG_20M', 'PAG_CHK', 'PAG_6H', 'PAG_24H', 'F2', 'F3', 'F4')
       and ((f.orcamento_id is not null and x.orcamento_id = f.orcamento_id) or (f.order_id is not null and x.order_id = f.order_id))
  )
  select exists (select 1 from f where f.regra_codigo in ('PAG_20M', 'PAG_CHK', 'PAG_6H', 'PAG_24H', 'F2', 'F3', 'F4'))
     and ((select count(*) from env) >= 2 or exists (select 1 from env where enviado_em > now() - interval '20 hours'));
$$;

create or replace function public.followup_montar(p_fila uuid, p_agora timestamptz default now()) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare f public.followup_fila%rowtype; v_ult text; v_cat text; r jsonb; v_pausa boolean;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into f from public.followup_fila where id = p_fila;
  if found and f.regra_codigo ~ '^(F[1-4]|Q[1-2]|PAG_|CARRINHO)' then
    select m.body into v_ult from public.messages m join public.conversations cv on cv.id = m.conversation_id
     where cv.contact_id = f.contact_id and m.direction = 'in' and m.body is not null order by m.created_at desc limit 1;
    if private.msg_encerra_conversa(v_ult) and not (f.regra_codigo like 'PAG\_%' escape '\' and private.msg_so_agradece(v_ult)) then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'cliente_encerrou');
    end if;
    if private.fu_lembrete_estourou(p_fila) then
      return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'limite_lembretes');
    end if;
  end if;
  r := private.followup_montar_pre_lote_a(p_fila, p_agora);
  select coalesce((value ->> 'marketing_pausado')::boolean, false) into v_pausa from public.app_settings where key = 'followup';
  if v_pausa and r ->> 'acao' = 'enviar' and r ->> 'via' = 'template' then
    select upper(category) into v_cat from public.templates_cache where name = r ->> 'template' limit 1;
    if v_cat = 'MARKETING' then return jsonb_build_object('ok', true, 'acao', 'pular', 'motivo', 'marketing_pausado'); end if;
  end if;
  return r;
end $$;

revoke all on function public.followup_montar(uuid, timestamptz) from public, anon, authenticated;
grant execute on function public.followup_montar(uuid, timestamptz) to service_role;
revoke all on function private.followup_montar_pre_lote_a(uuid, timestamptz) from public, anon, authenticated;
revoke all on function private.fu_lembrete_estourou(uuid) from public, anon, authenticated;

-- 6) Cancela agora o que já está na fila para quem se despediu.
update public.followup_fila f set status = 'cancelado', motivo = 'cliente_recusou'
 where f.status = 'pendente' and f.regra_codigo ~ '^(F[1-4]|PAG_|Q[1-2]|CARRINHO)'
   and private.msg_encerra_conversa((select m.body from public.messages m join public.conversations cv on cv.id = m.conversation_id
        where cv.contact_id = f.contact_id and m.direction = 'in' and m.body is not null order by m.created_at desc limit 1))
   and not (f.regra_codigo like 'PAG\_%' escape '\' and private.msg_so_agradece((select m.body from public.messages m join public.conversations cv on cv.id = m.conversation_id
        where cv.contact_id = f.contact_id and m.direction = 'in' and m.body is not null order by m.created_at desc limit 1)));
