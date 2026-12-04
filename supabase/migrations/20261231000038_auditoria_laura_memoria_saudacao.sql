-- Auditoria da Laura (04/12/2026): memória em rajadas, re-saudação, falso "cliente encerrou" e prazo urgente.
-- Aditiva e idempotente: funções novas em private, embrulhos por renomear-e-embrulhar (guardados), create or replace.
--
-- Caso Mayara (04/12 08:18): 6 mensagens seguidas da cliente encheram a janela de 6 do histórico; o WF2 corta as mensagens
-- do cliente do fim do histórico e o prompt ficou com "(primeira mensagem)", então a Laura cumprimentou de novo.
--  A. agente_config.historico_mensagens 6 -> 20 e a janela sempre inclui as 4 últimas respostas da Laura/equipe.
--  B. agente_contexto devolve "memoria" (ja_respondeu_6h, ultima_resposta_em, cliente_cumprimentou_agora, mensagens pendentes).
--  C. agente_saida_segura tira só a frase de saudação do começo quando já houve resposta nas últimas 6 h e o cliente não
--     cumprimentou de novo (cumprimento espelhado continua permitido; lead novo segue com abertura normal).
--  D. msg_recusa_forte sem falso positivo: "depois" e "não quero" soltos e mensagens com pergunta deixam de contar como
--     encerramento (19 falsos positivos em 30 dias; os 6 encerramentos reais continuam).
--  E. Prazo urgente: quando o cliente pede prazo que não dá e a Laura diz que não consegue, o dono recebe alerta alto
--     (tipo prazo_urgente, um por conversa por dia). O texto da Laura não muda.
set lock_timeout = '5s';

-- A. janela maior
update public.agente_config set historico_mensagens = 20 where coalesce(historico_mensagens, 0) < 20;

create or replace function private.agente_historico_janela(p_conversation uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_n int; v_desde timestamptz; v_hist jsonb;
begin
  select greatest(coalesce(c.historico_mensagens, 20), 1) into v_n from public.agente_config c limit 1;
  select cv.contexto_desde into v_desde from public.conversations cv where cv.id = p_conversation;
  select coalesce(jsonb_agg(
    jsonb_build_object(
      'direcao', m.direction,
      'texto', left(coalesce(m.body, ''), 1500),
      'tipo', m.type,
      'quando', m.created_at
    ) || case when q.id is not null or m.reply_to_wa_id is not null then
      jsonb_build_object('responde_a', jsonb_build_object(
        'quem', case q.direction when 'in' then 'cliente' when 'out' then 'voce' else null end,
        'texto', left(coalesce(nullif(btrim(q.body), ''), case q.type when 'image' then '[imagem]' when 'document' then '[documento]' when 'audio' then '[áudio]' else null end, '(mensagem antiga fora do histórico)'), 400)
      ))
    else '{}'::jsonb end
    order by m.created_at), '[]'::jsonb)
  into v_hist
  from public.messages m
  left join public.messages q on q.conversation_id = m.conversation_id and q.wa_message_id = m.reply_to_wa_id and m.reply_to_wa_id is not null
  where m.id in (
      (select x.id from public.messages x
        where x.conversation_id = p_conversation and (v_desde is null or x.created_at >= v_desde)
        order by x.created_at desc limit coalesce(v_n, 20))
      union
      -- auditoria_janela_com_respostas: rajada do cliente nunca expulsa as últimas respostas da Laura/equipe
      (select x.id from public.messages x
        where x.conversation_id = p_conversation and x.direction = 'out' and (v_desde is null or x.created_at >= v_desde)
        order by x.created_at desc limit 4));
  return v_hist;
end;
$function$;
revoke all on function private.agente_historico_janela(uuid) from public, anon, authenticated;

-- B. memória de saudação
create or replace function private.msg_cumprimento(p text)
returns boolean
language sql
immutable
set search_path to ''
as $function$
  select coalesce(p, '') ~* '(^\s*(oi+|ol[aá]+|opa|e a[ií]|eae|salve)\M|\mbom\W?dia\M|\mboa\W?tarde\M|\mboa\W?noite\M|\mtudo\s+(bem|bom|certo|joia|jóia)\s*\?)';
$function$;
revoke all on function private.msg_cumprimento(text) from public, anon, authenticated;

create or replace function private.agente_memoria(p_conversation uuid, p_ate timestamptz default null)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_desde timestamptz; v_ult_out timestamptz; v_pend int := 0; v_cumpr boolean := false;
begin
  select cv.contexto_desde into v_desde from public.conversations cv where cv.id = p_conversation;
  select max(m.created_at) into v_ult_out from public.messages m
   where m.conversation_id = p_conversation and m.direction = 'out' and m.deleted_at is null
     and (v_desde is null or m.created_at >= v_desde)
     and (p_ate is null or m.created_at < p_ate);  -- na saída, ignora o que a própria rodada já enviou (foto, 1º balão)
  if v_ult_out is not null then
    select count(*), coalesce(bool_or(private.msg_cumprimento(m.body)), false) into v_pend, v_cumpr
      from public.messages m
     where m.conversation_id = p_conversation and m.direction = 'in' and m.created_at > v_ult_out;
  end if;
  return jsonb_build_object(
    'ja_respondeu', v_ult_out is not null,
    'ja_respondeu_6h', v_ult_out is not null and v_ult_out > now() - interval '6 hours',
    'ultima_resposta_em', v_ult_out,
    'ultima_resposta_hora', to_char(v_ult_out at time zone 'America/Sao_Paulo', 'HH24:MI'),
    'mensagens_cliente_pendentes', v_pend,
    'cliente_cumprimentou_agora', v_cumpr);
end;
$function$;
revoke all on function private.agente_memoria(uuid, timestamptz) from public, anon, authenticated;

do $$
begin
  if to_regprocedure('private.agente_contexto_pre_aud(uuid)') is null then
    alter function public.agente_contexto(uuid) rename to agente_contexto_pre_aud;
    alter function public.agente_contexto_pre_aud(uuid) set schema private;
  end if;
end $$;
revoke all on function private.agente_contexto_pre_aud(uuid) from public, anon, authenticated;

create or replace function public.agente_contexto(p_conversation uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  r jsonb := private.agente_contexto_pre_aud(p_conversation);
  v_mem jsonb; v_hist jsonb;
begin
  if r is null or jsonb_typeof(r) <> 'object' or r ? 'erro' then return r; end if;
  begin
    v_hist := private.agente_historico_janela(p_conversation);
    v_mem := private.agente_memoria(p_conversation, null);
  exception when others then
    raise warning 'agente_contexto auditoria: %', sqlerrm;
    return r;
  end;
  r := r || jsonb_build_object('historico', coalesce(v_hist, r -> 'historico'), 'memoria', v_mem);
  if jsonb_typeof(r -> 'abertura') = 'object' and coalesce((v_mem ->> 'ja_respondeu')::boolean, false) then
    r := jsonb_set(r, '{abertura,primeira_resposta}', 'false'::jsonb);
  end if;
  return r;
end;
$function$;
revoke all on function public.agente_contexto(uuid) from public, anon, authenticated;
grant execute on function public.agente_contexto(uuid) to service_role;

-- D. encerramento sem falso positivo (usado também pelo cancelamento de follow-ups)
create or replace function private.msg_recusa_forte(p text)
returns boolean
language sql
immutable
set search_path to ''
as $function$
  select case
    -- desistência explícita vale mesmo com pergunta
    when coalesce(p, '') ~* '(\mdesist\w*|\mj[aá]\s+(fechei|resolvi|comprei|contratei)\M|\mj[aá]\s+tenho\s+(gr[aá]fica|fornecedor)\M)' then true
    -- auditoria_recusa_sem_pergunta: quem pergunta está conversando, não encerrando
    when coalesce(p, '') ~ '\?' then false
    else coalesce(p, '') ~* '(\magora\s+n[aã]o\M(?!\s+(tenho|sei|lembro|estou|t[oô]|consigo\s+ver))|\mno\s+momento\s+n[aã]o\M|\mpor\s+enquanto\s+n[aã]o\M|\mn[aã]o\s+por\s+enquanto\M|\mn[aã]o\s+quero\s*(mais|nada|fechar|seguir|comprar|continuar|n[aã]o|obrigad\w*)?\s*[.!,]*\s*$|\mn[aã]o\s+quero\s+(mais|nada|fechar|seguir|comprar|continuar)\M|\mn[aã]o\s+tenho\s+interesse\M|\mn[aã]o\s+(preciso|faz\s+sentido|vou\s+(querer|seguir|fechar|precisar))\M|\msem\s+interesse\M|\mdeixa\s+(pra\s+l[aá]|quieto|assim)\M|\mn[aã]o,?\s+obrigad[oa]\M|^\s*(t[aá]\s+|ok\s*,?\s*)?depois\s*[.!]*\s*$|\m(deixa|fica|vejo|falo|vemos|resolvo|retorno|volto|chamo|compro|fecho|decido|penso|olho)\s+(isso\s+|pra\s+|para\s+)?(mais\s+)?depois\M|\mdepois\s+(eu\s+|a\s+gente\s+|n[oó]s\s+)?(vejo|falo|vemos|resolvo|retorno|volto|chamo|compro|fecho|decido|penso|olho|te\s+(falo|chamo|aviso|retorno))\M|\mtalvez\s+mais\s+pra\s+frente\M|\mfica\s+(pra|para)\s+outra\s+vez\M|\mera\s+s[oó]\s+isso\M)'
  end;
$function$;

-- C. saída: tira a saudação repetida no meio da conversa
create or replace function private.saida_resaudacao_limpar(p_conversation uuid, p_texto text, p_inicio_rodada timestamptz default null)
returns text
language plpgsql
stable
set search_path to ''
as $function$
declare
  v text := btrim(coalesce(p_texto, '')); v_ant text; i int := 0; v_mem jsonb;
  v_re text := '^\s*((oi+|ol[aá]|opa|e a[ií]|bom dia|boa tarde|boa noite)\M[^.!?\n]{0,45}[.!?]*|tudo\s+(bem|bom|certo|[oó]timo)(\s+(com\s+voc[eê]|por\s+a[ií]))?\s*\?+|(aqui\s+[ée]|sou)\s+a\s+laura[^.!?\n]{0,40}[.!?]*)[ \t]*\n*';
begin
  if v = '' or v !~* v_re then return null; end if;
  v_mem := private.agente_memoria(p_conversation, p_inicio_rodada);
  if not coalesce((v_mem ->> 'ja_respondeu_6h')::boolean, false) then return null; end if;   -- lead novo: abertura normal
  if coalesce((v_mem ->> 'cliente_cumprimentou_agora')::boolean, false) then return null; end if; -- cumprimento espelhado
  loop
    exit when i >= 3 or v !~* v_re;
    v_ant := v;
    v := btrim(regexp_replace(v, v_re, '', 'i'));
    exit when v = v_ant;
    i := i + 1;
  end loop;
  if length(v) < 25 then return null; end if;  -- não mutila resposta que é só saudação
  v := upper(left(v, 1)) || substr(v, 2);
  return v;
end;
$function$;
revoke all on function private.saida_resaudacao_limpar(uuid, text, timestamptz) from public, anon, authenticated;

-- E. prazo urgente: alerta o dono quando a Laura diz que não consegue a data que o cliente pediu
create or replace function private.prazo_urgente_alertar(p_conversation uuid, p_texto text)
returns boolean
language plpgsql
security definer
set search_path to ''
as $function$
declare v_msg text; v_contato uuid;
begin
  if coalesce(p_texto, '') !~* '(n[aã]o\s+((vamos|vou|vai|iremos)\s+)?conseg\w*|n[aã]o\s+(d[aá]|daria)\s+tempo|n[aã]o\s+(fica|sai|ficaria|sairia)\s+pront|infelizmente[^.!?]{0,80}(prazo|hoje|amanh|a\s+tempo|data))' then
    return false;
  end if;
  select m.body into v_msg from public.messages m
   where m.conversation_id = p_conversation and m.direction = 'in' and m.created_at > now() - interval '3 hours'
     and coalesce(m.body, '') ~* '(\m(pra|para|at[eé])\s+(hoje|amanh[aã]|ontem)\M|\murgen(te|cia)\M|\murg[eê]ncia\M|\mhoje\s+mesmo\M|\mpreciso\s+(dele|dela|deles|delas|disso)?\s*(pra|para|at[eé])\s+(segunda|ter[cç]a|quarta|quinta|sexta|s[aá]bado|domingo|dia)\M|\mevento\M[^.?!]{0,40}\m(segunda|ter[cç]a|quarta|quinta|sexta|s[aá]bado|domingo|amanh[aã]|hoje|dia\s+\d))'
   order by m.created_at desc limit 1;
  if v_msg is null then return false; end if;
  select cv.contact_id into v_contato from public.conversations cv where cv.id = p_conversation;
  perform public.alerta_criar('prazo_urgente', 'alta', v_contato, p_conversation, null,
    'Cliente com prazo urgente que a Laura não conseguiu atender: "' || left(btrim(v_msg), 120) || '". Veja se dá pra encaixar.',
    jsonb_build_object('origem', 'agente_saida_segura'),
    'prazo_urgente:' || p_conversation::text || ':' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'));
  return true;
end;
$function$;
revoke all on function private.prazo_urgente_alertar(uuid, text) from public, anon, authenticated;

do $$
begin
  if to_regprocedure('private.agente_saida_segura_pre_aud(uuid,text)') is null then
    alter function public.agente_saida_segura(uuid, text) rename to agente_saida_segura_pre_aud;
    alter function public.agente_saida_segura_pre_aud(uuid, text) set schema private;
  end if;
end $$;
revoke all on function private.agente_saida_segura_pre_aud(uuid, text) from public, anon, authenticated;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  r jsonb := private.agente_saida_segura_pre_aud(p_execucao, p_texto);
  v_conv uuid; v_teste boolean; v_ini timestamptz; v_base text; v_limpo text;
begin
  select ex.conversation_id, coalesce(ex.teste, false), ex.iniciado_em into v_conv, v_teste, v_ini from public.agente_execucoes ex where ex.id = p_execucao;
  if v_conv is null then return r; end if;
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then r ->> 'texto_saneado' end;
  if v_base is null then return r; end if;
  if not v_teste then
    begin
      perform private.prazo_urgente_alertar(v_conv, v_base);
    exception when others then
      raise warning 'prazo_urgente_alertar: %', sqlerrm;
    end;
  end if;
  v_limpo := private.saida_resaudacao_limpar(v_conv, v_base, v_ini);
  if v_limpo is null then return r; end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (v_conv, 'ia', 'saida_resaudacao_removida', jsonb_build_object('execucao_id', p_execucao), 'ok', 'public.agente_saida_segura');
  return r || jsonb_build_object('ok', false, 'soft_only', true, 'texto_saneado', v_limpo,
    'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || '"resaudacao_removida"'::jsonb);
end;
$function$;
revoke all on function public.agente_saida_segura(uuid, text) from public, anon, authenticated;
grant execute on function public.agente_saida_segura(uuid, text) to service_role;
