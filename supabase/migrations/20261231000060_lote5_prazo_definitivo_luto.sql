-- Lote 5 (12/12/2026): o prazo de produção (calcular_prazo) é definitivo. Caso real: Helinho (11/12, 18:50).
-- A Laura disse "já deixei avisado ao responsável para verificar se existiria alguma possibilidade de encaixe",
-- passando pela trava do Lote 2 porque chamou o dono de verdade. Na raiz:
--   1. trava de saída que bloqueia qualquer promessa de encaixe, prioridade, furar fila ou antecipar prazo;
--   2. agente_chamar_dono recusa chamado cujo motivo é encaixe/adiantar prazo (nada vai ao dono);
--   3. o alerta automático "prazo_urgente" deixa de pedir encaixe (baixa gravidade, informativo);
--   4. conversa de luto (missa de 7º dia, falecimento, velório) nunca recebe catálogo comercial de despedida.
-- Aditiva e idempotente.
set lock_timeout = '5s';

-- 1) detecção de promessa de encaixe/prioridade (validada contra 14 dias de mensagens reais: 0 falsos positivos)
create or replace function private.l5_promete_encaixe(p_texto text)
returns boolean language sql immutable set search_path to '' as $$
  select p_texto is not null and (
    (p_texto ~* '(possibilidade|ver\s+se|verificar|consegu\w+|d[aá]\s+(pra|para)|poss[ií]vel)\W+(\w+\W+){0,6}encaix'
      and p_texto ~* '(respons[aá]vel|produ[cç][aã]o|f[aá]brica|equipe|dono|antecip|adiant|prazo)')
    or p_texto ~* 'encaix\w*\W+(\w+\W+){0,8}(na|da)\s+(produ[cç][aã]o|grade|f[aá]brica)'
    or (p_texto ~* '\m(prioridade|prioriz\w+)\M' and p_texto ~* '(pedido|produ[cç][aã]o|f[aá]brica)')
    or p_texto ~* '\mfur(ar|o|amos|e)\s+(a\s+)?fila|passar\s+na\s+frente'
    or p_texto ~* '(avis\w+|deixei\s+avisado|falei|conversei|perguntei|pedi|refor[cç]\w+|passei)\W+(\w+\W+){0,8}(respons[aá]vel|dono|produ[cç][aã]o|equipe)\W+(\w+\W+){0,10}(possibilidade|ver\s+se|verificar|adiantar|antecipar|encaix|mais\s+r[aá]pid|prazo\s+menor|priori)'
    or p_texto ~* 'possibilidade\s+de\s+(encaix|adiant|antecip)'
    or p_texto ~* '\m(adiantar|antecipar|agilizar|acelerar)\s+(o\s+|a\s+|seu\s+|sua\s+)?(prazo|pedido|produ[cç][aã]o|entrega|data)')
$$;
revoke all on function private.l5_promete_encaixe(text) from public, anon, authenticated;

-- motivo de chamado ao dono que só pede encaixe/antecipação (reclamação, defeito, estorno etc. continuam passando)
create or replace function private.l5_motivo_encaixe(p_motivo text, p_tipo text default 'agente_chamado')
returns boolean language sql immutable set search_path to '' as $$
  select coalesce(p_tipo, 'agente_chamado') in ('agente_chamado', 'duvida_venda', 'prazo_urgente')
     and p_motivo ~* '(encaix|adiant\w+|antecip\w+|fur(ar|o)\s+(a\s+)?fila|passar\s+na\s+frente|prioridade|prioriz\w+|agiliz\w+|acelerar|prazo\s+menor|mais\s+r[aá]pid)'
     and p_motivo !~* '(reclama|estorno|reembolso|defeito|cancel|pagou\s+e|n[aã]o\s+chegou|atrasad|atraso\s+na|erro\s+no|falha)'
$$;
revoke all on function private.l5_motivo_encaixe(text, text) from public, anon, authenticated;

-- 2) conversa de luto: missa de sétimo dia, falecimento, velório...
create or replace function private.l5_conversa_luto(p_conv uuid)
returns boolean language sql stable security definer set search_path to '' as $$
  select exists (
    select 1 from public.messages m
     where m.conversation_id = p_conv and m.direction = 'in' and m.deleted_at is null and m.created_at > now() - interval '30 days'
       and concat_ws(' ', m.body, m.meta ->> 'transcricao') ~* '(missa\s+de\s+(7|s[eé]timo|s[eé]tima|trig[eé]sim|um\s+m[eê]s|30)|\m7\s*[ºo°]?\s*dia\M|s[eé]timo\s+dia|santinhos?\s+de\s+(falecimento|luto|missa|[oó]bito)|\mfalecimento\M|\mfalec(eu|ido|ida)\M|vel[oó]rio|enterro|sepultamento|\mluto\M|[oó]bito|cremaç|p[eê]sames|em\s+mem[oó]ria\s+de|lembran[cç]a\s+de\s+(falecimento|missa))')
$$;
revoke all on function private.l5_conversa_luto(uuid) from public, anon, authenticated;

-- 3) trava de saída: encaixe / prioridade / antecipar prazo
do $$ begin
  if to_regprocedure('private.agente_saida_segura_pre_l5(uuid,text)') is null then
    alter function public.agente_saida_segura(uuid, text) rename to agente_saida_segura_pre_l5;
    alter function public.agente_saida_segura_pre_l5(uuid, text) set schema private;
  end if;
end $$;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  r jsonb := private.agente_saida_segura_pre_l5(p_execucao, p_texto);
  ex record; v_base text;
begin
  select e.id, e.conversation_id into ex from public.agente_execucoes e where e.id = p_execucao;
  if ex.conversation_id is null or r is null then return r; end if;
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then coalesce(r ->> 'texto_saneado', p_texto)
                 else p_texto end;
  if private.l5_promete_encaixe(v_base) then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (ex.conversation_id, 'ia', 'saida_trava_l5', jsonb_build_object('execucao_id', p_execucao, 'motivos', jsonb_build_array('prazo:encaixe_proibido')), 'bloqueado', 'public.agente_saida_segura');
    r := r || jsonb_build_object('ok', false, 'soft_only', false, 'texto_saneado', null,
      'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || '"prazo:encaixe_proibido"'::jsonb,
      'orientacao', concat_ws(' ', r ->> 'orientacao',
        'O prazo de produção que a ferramenta devolveu é DEFINITIVO. Não existe encaixe, prioridade, "furar a fila" nem consultar o responsável para adiantar prazo, e você não avisa ninguém sobre isso. Se a data do cliente (missa, festa, evento) vem antes do prazo real, e nenhum produto mais rápido do catálogo atende, diga com transparência e gentileza a data real mais rápida (a da ferramenta), sem prometer nada além disso e sem chamar o dono, e encerre com educação deixando a porta aberta.'),
      'texto_seguro', private.l2_frase_neutra(p_execucao::text));
  end if;
  return r;
end $$;
revoke all on function public.agente_saida_segura(uuid, text) from public, anon, authenticated;
grant execute on function public.agente_saida_segura(uuid, text) to service_role;
revoke all on function private.agente_saida_segura_pre_l5(uuid, text) from public, anon, authenticated;

-- 4) chamar o dono por encaixe/antecipação não existe (as duas assinaturas)
do $$ begin
  if to_regprocedure('private.agente_chamar_dono_pre_l5(uuid,text,text,text)') is null then
    alter function public.agente_chamar_dono(uuid, text, text, text) rename to agente_chamar_dono_pre_l5;
    alter function public.agente_chamar_dono_pre_l5(uuid, text, text, text) set schema private;
  end if;
  if to_regprocedure('private.agente_chamar_dono_pre_l5(uuid,text,text)') is null then
    alter function public.agente_chamar_dono(uuid, text, text) rename to agente_chamar_dono_pre_l5;
    alter function public.agente_chamar_dono_pre_l5(uuid, text, text) set schema private;
  end if;
end $$;
revoke all on function private.agente_chamar_dono_pre_l5(uuid, text, text, text) from public, anon, authenticated;
revoke all on function private.agente_chamar_dono_pre_l5(uuid, text, text) from public, anon, authenticated;

create or replace function public.agente_chamar_dono(p_conversation uuid, p_motivo text, p_gravidade text default 'baixa', p_tipo text default 'agente_chamado')
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if private.l5_motivo_encaixe(p_motivo, p_tipo) then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (p_conversation, 'ia', 'chamar_dono_prazo_recusado', jsonb_build_object('tipo', p_tipo), 'bloqueado', 'public.agente_chamar_dono');
    return jsonb_build_object('ok', false, 'motivo', 'prazo_definitivo',
      'mensagem', 'O prazo de produção é definitivo: não existe encaixe nem antecipação, e ninguém foi avisado. Informe ao cliente a data real mais rápida da ferramenta, com transparência, e encerre com educação.');
  end if;
  return private.agente_chamar_dono_pre_l5(p_conversation, p_motivo, p_gravidade, p_tipo);
end $$;

create or replace function public.agente_chamar_dono(p_conversation uuid, p_motivo text, p_gravidade text default 'baixa')
returns jsonb language plpgsql security definer set search_path = '' as $$
begin
  if private.l5_motivo_encaixe(p_motivo, 'agente_chamado') then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (p_conversation, 'ia', 'chamar_dono_prazo_recusado', '{}'::jsonb, 'bloqueado', 'public.agente_chamar_dono');
    return jsonb_build_object('ok', false, 'motivo', 'prazo_definitivo',
      'mensagem', 'O prazo de produção é definitivo: não existe encaixe nem antecipação, e ninguém foi avisado. Informe ao cliente a data real mais rápida da ferramenta, com transparência, e encerre com educação.');
  end if;
  return private.agente_chamar_dono_pre_l5(p_conversation, p_motivo, p_gravidade);
end $$;
revoke all on function public.agente_chamar_dono(uuid, text, text, text) from public, anon, authenticated;
revoke all on function public.agente_chamar_dono(uuid, text, text) from public, anon, authenticated;
grant execute on function public.agente_chamar_dono(uuid, text, text, text) to service_role;
grant execute on function public.agente_chamar_dono(uuid, text, text) to service_role, authenticated;

-- 5) alerta automático de prazo urgente: informativo, sem pedir encaixe
create or replace function private.prazo_urgente_alertar(p_conversation uuid, p_texto text)
returns boolean language plpgsql security definer set search_path to '' as $function$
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
  perform public.alerta_criar('prazo_urgente', 'baixa', v_contato, p_conversation, null,
    'Cliente com data fixa que o prazo de produção não atende: "' || left(btrim(v_msg), 120) || '". A Laura informou o prazo real. Sem encaixe: o prazo é definitivo.',
    jsonb_build_object('origem', 'agente_saida_segura'),
    'prazo_urgente:' || p_conversation::text || ':' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYY-MM-DD'));
  return true;
end;
$function$;
revoke all on function private.prazo_urgente_alertar(uuid, text) from public, anon, authenticated;

-- 6) luto: o catálogo comercial de despedida (automático e pela ferramenta da Laura) é pulado
do $$ begin
  if to_regprocedure('private.catalogo_despedida_reservar_pre_l5(uuid)') is null then
    alter function public.catalogo_despedida_reservar(uuid) rename to catalogo_despedida_reservar_pre_l5;
    alter function public.catalogo_despedida_reservar_pre_l5(uuid) set schema private;
  end if;
  if to_regprocedure('private.catalogo_envio_reservar_pre_l5(uuid,text,text,uuid)') is null then
    alter function public.catalogo_envio_reservar(uuid, text, text, uuid) rename to catalogo_envio_reservar_pre_l5;
    alter function public.catalogo_envio_reservar_pre_l5(uuid, text, text, uuid) set schema private;
  end if;
end $$;
revoke all on function private.catalogo_despedida_reservar_pre_l5(uuid) from public, anon, authenticated;
revoke all on function private.catalogo_envio_reservar_pre_l5(uuid, text, text, uuid) from public, anon, authenticated;

create or replace function public.catalogo_despedida_reservar(p_fila uuid)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare f record;
begin
  select * into f from public.catalogo_despedida_fila where id = p_fila for update;
  if found and f.status = 'pendente' and private.l5_conversa_luto(f.conversation_id) then
    update public.catalogo_despedida_fila set status = 'pulado', motivo = 'luto', processado_em = now() where id = f.id;
    return jsonb_build_object('ok', false, 'motivo', 'luto', 'mensagem', 'Catálogo de despedida não enviado: conversa de luto.');
  end if;
  return private.catalogo_despedida_reservar_pre_l5(p_fila);
end $$;
revoke all on function public.catalogo_despedida_reservar(uuid) from public, anon, authenticated;
grant execute on function public.catalogo_despedida_reservar(uuid) to service_role;

create or replace function public.catalogo_envio_reservar(p_conversation uuid, p_origem text, p_cenario text default 'manual', p_por uuid default null)
returns jsonb language plpgsql security definer set search_path to '' as $$
begin
  if p_origem = 'laura' and private.l5_conversa_luto(p_conversation) then
    return jsonb_build_object('ok', false, 'motivo', 'luto', 'mensagem', 'Conversa de luto: não envie catálogo comercial. Seja gentil e objetiva com o pedido.');
  end if;
  return private.catalogo_envio_reservar_pre_l5(p_conversation, p_origem, p_cenario, p_por);
end $$;
revoke all on function public.catalogo_envio_reservar(uuid, text, text, uuid) from public, anon, authenticated;
grant execute on function public.catalogo_envio_reservar(uuid, text, text, uuid) to service_role;
