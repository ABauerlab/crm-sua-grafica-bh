-- Lote Final (04/12/2026): amarração, estabilidade e higiene depois do Lote 12 e dos Extras 1 e 2.
-- Aditiva e idempotente: funções novas com create or replace, wrappers por "renomear e embrulhar" guardados por to_regprocedure,
-- políticas recriadas com drop if exists, remoções só depois de conferir que não há uso.
--
-- 1. Nome do contato higienizado (private.fu_nome mais rígido + nome_saudacao no contexto da Laura + vocativo ruim corrigido na saída).
-- 2. Abertura humana: a trava de saída tira o carimbo de abertura (campanha longa + envio para o Brasil) quando o cliente não perguntou.
-- 3. Rodada já iniciada com o cliente (foto ou primeira parte enviada) não é mais descartada por mensagem nova: termina a rajada.
-- 4. IA devolvida com humano recente: se o cliente escreveu depois do humano, a IA responde; se não, só registra (sem alerta).
-- 5. Vigias: silêncio ignora reação, figurinha, "obrigado" e rodadas ignoradas de propósito, e dá alerta ALTO aos 15 min com a IA ligada;
--    agente_lento só a partir de 180 s.
-- 6. Resumo diário às 08h30 (substitui o cron meta-relatorio-diario, que falhava calado por falta do papel de servidor):
--    funil 24 h + pedidos parados em Pronto p/ Retirada e Pronto p/ Envio + CAPI. Mesma conta no topo do Painel (painel_ultimas_24h).
-- 7. Higiene: tabela vazia de cache de raspagem e as 2 funções do workflow arquivado no Lote 4 removidas; backup de preço de 24/11
--    sai do schema public; políticas RLS consolidadas (uma por ação) sem afrouxar nada.

set lock_timeout = '3s';
set statement_timeout = '120s';

-- ============================================================== 1. nome do contato
-- Só devolve o primeiro nome quando ele é claramente um nome próprio humano. Sem número, sem sigla de até 2 letras,
-- sem nome comercial (salão, loja, studio...), sem tratamento (sr, sra, dr) e sem palavra comum ("chama", "do", "oi").
create or replace function private.nome_humano(p_nome text)
returns text
language plpgsql
immutable
set search_path to ''
as $function$
declare
  v_full text := lower(btrim(coalesce(p_nome, '')));
  v_tok text;
  v_limpo text;
begin
  if v_full = '' then return null; end if;
  -- nome comercial em qualquer parte do nome do perfil
  if v_full ~ '(^|[^a-zà-ÿ])(sal[aã]o|loja|studio|est[uú]dio|gr[aá]fica|ateli[eê]|empresa|comercial|distribuidora|restaurante|lanchonete|igreja|cl[ií]nica|consult[oó]rio|escrit[oó]rio|oficina|barbearia|boutique|buffet|eventos|festas|store|shop|oficial|ltda|eireli|mei|me|epp|s\.?a\.?|representa[cç][oõ]es|servi[cç]os|imobili[aá]ria|construtora|transportes|advocacia|contabilidade|papelaria|mercado|padaria|pet|auto|motos?|bar|doces|bolos|confeitaria|moda|beleza|est[eé]tica|cosm[eé]ticos|arquitetura|engenharia|marketing|ag[eê]ncia|produ[cç][oõ]es|tattoo|tatuagem|academia|fitness|escola|col[eé]gio|cursos?|grupo|associa[cç][aã]o|instituto|funda[cç][aã]o|condom[ií]nio|clean|limpeza|borracharia|pizzaria|sorveteria|lavanderia|drogaria|farm[aá]cia|serralheria|marcenaria|vidra[cç]aria|floricultura|[oó]tica|joalheria|livraria|perfumaria|chaveiro|a[cç]ougue|hortifruti|cafeteria|hamburgueria|tabacaria|madeireira|lava\s*jato|personalizados|presentes|uniformes|camisetas|im[oó]veis|seguros|turismo|viagens|ve[ií]culos|celulares|inform[aá]tica|tecnologia|digital|m[oó]veis|decora[cç][aã]o|festa)([^a-zà-ÿ]|$)' then
    return null;
  end if;
  v_tok := split_part(v_full, ' ', 1);
  if v_tok ~ '[0-9@#_/\\]' then return null; end if;              -- "thiagoaulo87", "@loja"
  v_limpo := regexp_replace(v_tok, '[^a-zà-ÿ''-]', '', 'g');        -- tira emoji e símbolo
  if length(v_limpo) <= 2 then return null; end if;                  -- "Wr", "do", "JV"
  if v_limpo !~ '[aeiouáéíóúâêôãõà]' then return null; end if;       -- sigla sem vogal
  if v_limpo in ('chama', 'oi', 'ola', 'olá', 'sr', 'sra', 'srta', 'dr', 'dra', 'dona', 'seu', 'senhor', 'senhora', 'cliente',
                 'contato', 'atendimento', 'vendas', 'suporte', 'financeiro', 'admin', 'adm', 'usuario', 'usuário', 'user',
                 'whatsapp', 'business', 'wpp', 'tim', 'vivo', 'claro', 'bom', 'boa', 'dia', 'deus', 'jesus', 'amor',
                 'mae', 'mãe', 'pai', 'vida', 'familia', 'família', 'casa', 'meu', 'minha', 'teste', 'eu', 'nao', 'não',
                 'sem', 'nome', 'desconhecido', 'anonimo', 'anônimo', 'pessoal', 'equipe', 'time', 'do', 'da', 'de', 'dos', 'das',
                 'the', 'mr', 'mrs', 'ms', 'prof', 'profa', 'pastor', 'pr', 'irmao', 'irmão', 'irma', 'irmã', 'tia', 'tio', 'vovo', 'vovó')
  then return null; end if;
  return initcap(v_limpo);
end;
$function$;
revoke all on function private.nome_humano(text) from public, anon, authenticated;

-- fu_nome é usado por follow-ups, avisos de pedido, recuperação e confirmação de pagamento: passa a usar a regra acima.
create or replace function private.fu_nome(p_nome text)
returns text
language sql
immutable
set search_path to ''
as $function$ select private.nome_humano(p_nome); $function$;

-- Vocativo de nome ruim no começo de uma linha ("Oi, Chama!", "Oi, Wr!", "Oi, !") vira saudação sem nome ("Oi!").
create or replace function private.saudacao_corrigir(p_texto text, p_nome_contato text)
returns text
language plpgsql
immutable
set search_path to ''
as $function$
declare v text := coalesce(p_texto, ''); v_tok text; v_re text;
begin
  -- nome vazio: "Oi, !" / "Oi, ," / "Olá, ."
  v := regexp_replace(v, '(^|\n)(Oi|Olá|Ola|Bom dia|Boa tarde|Boa noite),\s*([!.,?])', '\1\2\3', 'gi');
  if private.nome_humano(p_nome_contato) is null and btrim(coalesce(p_nome_contato, '')) <> '' then
    v_tok := split_part(btrim(p_nome_contato), ' ', 1);
    v_tok := regexp_replace(v_tok, '([.*+?^${}()|\[\]\\])', '\\\1', 'g');
    v_re := '(^|\n)(Oi|Olá|Ola|Bom dia|Boa tarde|Boa noite),?\s+' || v_tok || '(\s+[^\s!,.?]{1,20}){0,2}\s*([!.,?])';
    v := regexp_replace(v, v_re, '\1\2\4', 'gi');
    -- apelido do perfil pescado no meio da saudação ("Oi, do salão!")
    v := regexp_replace(v, '(^|\n)(Oi|Olá|Ola),?\s+d[oae]s?\s+[^\s!,.?]{1,20}\s*([!.,?])', '\1\2\3', 'gi');
  end if;
  return v;
end;
$function$;
revoke all on function private.saudacao_corrigir(text, text) from public, anon, authenticated;

-- Contexto da Laura: primeiro_nome só quando é nome humano; nome_saudacao explícito; sem nome humano, "nome" volta a faltar.
do $$
begin
  if to_regprocedure('private.agente_contexto_pre_lf(uuid)') is null then
    alter function public.agente_contexto(uuid) rename to agente_contexto_pre_lf;
    alter function public.agente_contexto_pre_lf(uuid) set schema private;
  end if;
end $$;
revoke all on function private.agente_contexto_pre_lf(uuid) from public, anon, authenticated;

create or replace function public.agente_contexto(p_conversation uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  r jsonb := private.agente_contexto_pre_lf(p_conversation);
  v_ct jsonb; v_nome text; v_ja jsonb; v_falta jsonb; v_camp jsonb;
begin
  if r is null or jsonb_typeof(r -> 'contato') <> 'object' then return r; end if;
  v_ct := r -> 'contato';
  v_nome := private.nome_humano(v_ct ->> 'nome_completo');
  v_ct := v_ct || jsonb_build_object('primeiro_nome', v_nome, 'nome_saudacao', v_nome, 'nome_confiavel', v_nome is not null);
  if v_nome is null then
    v_ja := coalesce((select jsonb_agg(x) from jsonb_array_elements(v_ct -> 'campos_ja_cadastrados_nao_repetir_pergunta') x where x <> '"nome"'::jsonb), '[]'::jsonb);
    v_falta := coalesce(v_ct -> 'campos_faltantes_crm', '[]'::jsonb);
    if not v_falta @> '["nome"]'::jsonb then v_falta := '["nome"]'::jsonb || v_falta; end if;
    v_ct := v_ct || jsonb_build_object('campos_ja_cadastrados_nao_repetir_pergunta', v_ja, 'campos_faltantes_crm', v_falta);
  end if;
  r := jsonb_set(r, '{contato}', v_ct);
  -- campanha em meia frase (a Laura cita de leve, sem carimbo)
  v_camp := r -> 'campanha';
  if jsonb_typeof(v_camp) = 'object' and coalesce((v_camp ->> 'ativa')::boolean, false) and coalesce((v_camp ->> 'arte_gratis')::boolean, false)
     and (now() at time zone 'America/Sao_Paulo')::date between date '2026-12-01' and date '2026-12-31' then
    r := jsonb_set(r, '{campanha}', v_camp || jsonb_build_object('texto', 'arte grátis em dezembro', 'texto_curto', 'arte grátis em dezembro'));
  end if;
  return r || jsonb_build_object('abertura', jsonb_build_object(
    'primeira_resposta', not exists (select 1 from public.messages m where m.conversation_id = p_conversation and m.direction = 'out' and m.type = 'text' and m.sent_by is null),
    'regra', 'Abertura humana: no máximo 2 a 3 linhas por balão. Saudação curta (Oi! Tudo bem? Aqui é a Laura da Sua Gráfica BH), resposta direta ao que o cliente perguntou ou ao produto exato do anúncio, "arte grátis em dezembro" em meia frase e UMA pergunta simples. Envio para o Brasil e retirada na Praça Sete só se o cliente perguntar, no fechamento ou no follow-up. Use contato.nome_saudacao; se for nulo, cumprimente sem nome.'));
end;
$function$;
revoke all on function public.agente_contexto(uuid) from public, anon, authenticated;
grant execute on function public.agente_contexto(uuid) to service_role;

-- Aviso de pedido (pronto, saiu para entrega): sem "Oi, !" quando o nome não é humano.
do $$
begin
  if to_regprocedure('private.pedido_aviso_montar_pre_lf(uuid,timestamptz)') is null then
    alter function public.pedido_aviso_montar(uuid, timestamptz) rename to pedido_aviso_montar_pre_lf;
    alter function public.pedido_aviso_montar_pre_lf(uuid, timestamptz) set schema private;
  end if;
end $$;
revoke all on function private.pedido_aviso_montar_pre_lf(uuid, timestamptz) from public, anon, authenticated;

create or replace function public.pedido_aviso_montar(p_aviso uuid, p_agora timestamptz default now())
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare r jsonb := private.pedido_aviso_montar_pre_lf(p_aviso, p_agora); v_nome text;
begin
  if r ? 'texto' then
    select c.name into v_nome from public.pedido_avisos a join public.orders o on o.id = a.order_id join public.contacts c on c.id = o.contact_id where a.id = p_aviso;
    r := jsonb_set(r, '{texto}', to_jsonb(private.saudacao_corrigir(r ->> 'texto', v_nome)));
  end if;
  return r;
end;
$function$;
revoke all on function public.pedido_aviso_montar(uuid, timestamptz) from public, anon, authenticated;
grant execute on function public.pedido_aviso_montar(uuid, timestamptz) to service_role;

-- Pix direto (mensagem pronta para o atendente): mesmo cuidado com o nome.
do $$
begin
  if to_regprocedure('private.pix_direto_mensagem_pre_lf(uuid)') is null then
    alter function public.pix_direto_mensagem(uuid) rename to pix_direto_mensagem_pre_lf;
    alter function public.pix_direto_mensagem_pre_lf(uuid) set schema private;
  end if;
end $$;
revoke all on function private.pix_direto_mensagem_pre_lf(uuid) from public, anon, authenticated;

create or replace function public.pix_direto_mensagem(p_order uuid)
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare r jsonb := private.pix_direto_mensagem_pre_lf(p_order); v_nome text;
begin
  if r ? 'texto' then
    select c.name into v_nome from public.orders o join public.contacts c on c.id = o.contact_id where o.id = p_order;
    r := jsonb_set(r, '{texto}', to_jsonb(private.saudacao_corrigir(r ->> 'texto', v_nome)));
  end if;
  return r;
end;
$function$;
revoke all on function public.pix_direto_mensagem(uuid) from public, anon;
grant execute on function public.pix_direto_mensagem(uuid) to authenticated, service_role;

-- ============================================================== 2. abertura humana na trava de saída
-- Limpa o texto da Laura (não bloqueia): tira o carimbo de envio para o Brasil/entrega grátis quando o cliente não falou de
-- entrega, encurta o carimbo longo da campanha e corrige vocativo com nome ruim. Devolve null quando não há o que mudar.
create or replace function private.saida_abertura_limpar(p_conversation uuid, p_texto text)
returns text
language plpgsql
stable
set search_path to ''
as $function$
declare
  v text := coalesce(p_texto, ''); v_nome text;
  v_cliente_falou_entrega boolean;
begin
  if v = '' then return null; end if;
  select c.name into v_nome from public.conversations cv join public.contacts c on c.id = cv.contact_id where cv.id = p_conversation;
  v_cliente_falou_entrega := exists (
    select 1 from public.messages m where m.conversation_id = p_conversation and m.direction = 'in'
       and m.created_at > now() - interval '30 days'
       and coalesce(m.body, '') ~* '(envi|entreg|frete|correio|sedex|brasil|retir|outra cidade|interior|estado|cep|motoboy|uber)');
  -- carimbo longo da campanha -> meia frase
  v := regexp_replace(v, 'Cortesia de Fim de Ano( da Sua Gr[aá]fica BH)?\s*:\s*a cria[cç][aã]o da arte est[aá] saindo gr[aá]tis em pedidos fechados( e pagos)? em dezembro\.?', 'E em dezembro a arte sai grátis.', 'gi');
  if not v_cliente_falou_entrega then
    -- tira só a frase do carimbo (até o ponto), sem levar junto a saudação da mesma linha
    v := regexp_replace(v, '[^.!?\n]*(envi(amos|a)\s+para\s+todo\s+o\s+brasil|entrega\s+[ée]\s+gr[aá]tis\s+na\s+regi[aã]o\s+central)[^.!?\n]*[.!?]?', '', 'gi');
  end if;
  v := private.saudacao_corrigir(v, v_nome);
  v := regexp_replace(v, '[ \t]{2,}', ' ', 'g');
  v := regexp_replace(regexp_replace(v, '[ \t]+\n', E'\n', 'g'), '\n{3,}', E'\n\n', 'g');
  v := btrim(v);
  if v = btrim(coalesce(p_texto, '')) then return null; end if;
  if length(v) < 25 then return null; end if;
  return v;
end;
$function$;
revoke all on function private.saida_abertura_limpar(uuid, text) from public, anon, authenticated;

do $$
begin
  if to_regprocedure('private.agente_saida_segura_pre_lf(uuid,text)') is null then
    alter function public.agente_saida_segura(uuid, text) rename to agente_saida_segura_pre_lf;
    alter function public.agente_saida_segura_pre_lf(uuid, text) set schema private;
  end if;
end $$;
revoke all on function private.agente_saida_segura_pre_lf(uuid, text) from public, anon, authenticated;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  r jsonb := private.agente_saida_segura_pre_lf(p_execucao, p_texto);
  v_conv uuid; v_base text; v_limpo text;
begin
  select ex.conversation_id into v_conv from public.agente_execucoes ex where ex.id = p_execucao;
  if v_conv is null then return r; end if;
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then r ->> 'texto_saneado' end;
  if v_base is null then return r; end if;
  v_limpo := private.saida_abertura_limpar(v_conv, v_base);
  if v_limpo is null then return r; end if;
  return r || jsonb_build_object('ok', false, 'soft_only', true, 'texto_saneado', v_limpo,
    'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || '"abertura_humanizada"'::jsonb);
end;
$function$;
revoke all on function public.agente_saida_segura(uuid, text) from public, anon, authenticated;
grant execute on function public.agente_saida_segura(uuid, text) to service_role;

-- ============================================================== 3. rodada já iniciada termina a rajada
-- Caso Luciana (03/12 07:03): a rodada mandou a foto e "Oi, aqui é a Laura" e foi descartada por mensagem nova, deixando foto e
-- saudação sem o texto. Agora, se a rodada já falou com o cliente, ela termina o que começou; a mensagem nova vira a próxima rodada.
create or replace function public.agente_pode_enviar_rodada(p_conversation uuid, p_message uuid)
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare v_motivo text; m record; v_ex record;
begin
  v_motivo := public.agente_bloqueio(p_conversation);
  if v_motivo is null then
    select created_at, id into m from public.messages where id = p_message;
    if found and exists (select 1 from public.messages x where x.conversation_id = p_conversation and x.direction = 'in'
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
end $function$;
revoke all on function public.agente_pode_enviar_rodada(uuid, uuid) from public, anon, authenticated;
grant execute on function public.agente_pode_enviar_rodada(uuid, uuid) to service_role;

-- ============================================================== 4. IA devolvida com humano recente
-- 39 alertas ia_devolvida_cautela em 14 dias, quase todos sem nada pendente. Nova regra:
--  * o humano já respondeu a última mensagem do cliente -> nada a responder, só registra (sem alerta);
--  * o cliente escreveu depois do humano -> a IA assume e responde (ninguém fica no vácuo).
create or replace function private.agente_reprocessar_conversa(p_conv uuid, p_motivo text)
returns boolean
language plpgsql
security definer
set search_path to ''
as $function$
declare v_in timestamptz; v_h timestamptz;
begin
  if p_motivo = 'devolvida_para_ia' and exists (
       select 1 from public.messages h where h.conversation_id = p_conv and h.direction = 'out' and h.sent_by is not null
          and h.created_at > now() - interval '60 minutes') then
    select max(m.created_at) into v_in from public.messages m
     where m.conversation_id = p_conv and m.direction = 'in' and m.type not in ('reaction', 'sticker') and m.deleted_at is null;
    select max(h.created_at) into v_h from public.messages h where h.conversation_id = p_conv and h.direction = 'out' and h.sent_by is not null;
    if v_in is null or v_in <= v_h then
      insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
      values (p_conv, 'sistema', 'reprocessar_dispensado', jsonb_build_object('motivo', 'humano_ja_respondeu'), 'ok', 'private.agente_reprocessar_conversa');
      return false;
    end if;
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (p_conv, 'sistema', 'reprocessar_apos_humano', jsonb_build_object('motivo', 'cliente_escreveu_depois_do_humano'), 'ok', 'private.agente_reprocessar_conversa');
  end if;
  return private.agente_reprocessar_pre_lote_a(p_conv, p_motivo);
end $function$;
revoke all on function private.agente_reprocessar_conversa(uuid, text) from public, anon, authenticated;

-- ============================================================== 5. vigias calibrados
-- agente_lento: 53 alertas em 14 dias, quase todos entre 90 e 140 s. Alerta só a partir de 180 s.
create or replace function private.agente_alertar_lenta(p_execucao uuid, p_seg numeric)
returns void
language plpgsql
security definer
set search_path to ''
as $function$
declare ex record; v_nome text;
begin
  if coalesce(p_seg, 0) < 180 then return; end if; /* lote_final_180s */
  select e.id, e.conversation_id, e.contact_id, coalesce(e.teste, false) as teste into ex from public.agente_execucoes e where e.id = p_execucao;
  if not found or ex.teste then return; end if;
  select coalesce(c.name, c.wa_id) into v_nome from public.contacts c where c.id = ex.contact_id;
  perform public.alerta_criar('agente_lento', 'baixa', ex.contact_id, ex.conversation_id, null,
    'A Laura levou ' || round(p_seg)::text || ' s para responder ' || coalesce(v_nome, 'um cliente') || ' (limite de alerta: 180 s).',
    jsonb_build_object('execucao_id', ex.id, 'segundos', round(p_seg)), 'agente_lento:' || ex.id::text, array['push']);
exception when others then
  null;
end;
$function$;
revoke all on function private.agente_alertar_lenta(uuid, numeric) from public, anon, authenticated;

-- agente_silencio_vigiar: os 20 agente_falhou de 14 dias eram todos falso alarme (reação, figurinha, "obrigada" e mensagens
-- ignoradas de propósito por modo humano ou aguardando o dono). Agora só conta mensagem que pede resposta, e o alerta de
-- 15 min é ALTO quando a IA está ligada (lead realmente sem resposta).
create or replace function private.agente_silencio_vigiar()
returns integer
language plpgsql
security definer
set search_path to ''
as $function$
declare r record; n integer := 0; v_ia boolean;
begin
  v_ia := coalesce((select (value ->> 'enabled')::boolean from public.app_settings where key = 'agent'), false)
          and coalesce((select ia_ligada from public.agente_config where id = 1), true);
  for r in
    select c.id as conversation_id, c.contact_id, m.id as msg_id, m.created_at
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
       and not exists (select 1 from public.messages o where o.conversation_id = c.id and o.direction = 'out' and o.created_at >= m.created_at)
       and not exists (select 1 from public.agente_execucoes e where e.conversation_id = c.id and (e.status = 'rodando' and e.iniciado_em > now() - interval '5 minutes' or e.teste))
       and not exists (select 1 from public.agente_execucoes e where e.message_id = m.id and e.status = 'ignorada') /* lote_final_ignorada */
       and not private.msg_so_agradece(coalesce(m.body, ''))
       and not exists (select 1 from public.contacts ct where ct.id = c.contact_id and ct.is_teste)
  loop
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
end $function$;
revoke all on function private.agente_silencio_vigiar() from public, anon, authenticated;

-- ============================================================== 6. resumo diário (08h30) e topo do Painel
create or replace function public.painel_ultimas_24h()
returns jsonb
language plpgsql
stable
security definer
set search_path to ''
as $function$
declare
  v_ate timestamptz := now(); v_de timestamptz := now() - interval '24 hours';
  b jsonb; v_links integer; v_bruto numeric; v_lim jsonb;
  v_pr integer; v_pr_parado integer; v_pe integer; v_pe_parado integer;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  b := private.painel_bloco(v_de, v_ate);
  select count(distinct p.order_id) into v_links from public.pagamentos p join public.orders o on o.id = p.order_id
   where p.criado_em >= v_de and p.criado_em < v_ate and coalesce(o.teste, false) = false and o.excluido_em is null;
  select coalesce(sum(f.total - f.cost), 0) into v_bruto
    from public.orders o join public.order_financials f on f.order_id = o.id
   where (o.payment_status = 'aprovado' or o.payment_manual) and coalesce(o.teste, false) = false
     and o.excluido_em is null and o.arquivado_em is null
     and coalesce(o.paid_at, o.created_at) >= v_de and coalesce(o.paid_at, o.created_at) < v_ate;
  v_lim := coalesce((select value -> 'stage_limit_hours' from public.app_settings where key = 'kanban'), '{}'::jsonb);
  select count(*) filter (where o.stage = 'pronto'),
         count(*) filter (where o.stage = 'pronto' and o.stage_entered_at < now() - make_interval(hours => coalesce((v_lim ->> 'pronto')::int, 48))),
         count(*) filter (where o.stage = 'pronto_envio'),
         count(*) filter (where o.stage = 'pronto_envio' and o.stage_entered_at < now() - make_interval(hours => coalesce((v_lim ->> 'pronto_envio')::int, 48)))
    into v_pr, v_pr_parado, v_pe, v_pe_parado
    from public.orders o where o.excluido_em is null and o.arquivado_em is null and coalesce(o.teste, false) = false;
  return jsonb_build_object(
    'de', v_de, 'ate', v_ate,
    'leads', coalesce((b ->> 'leads')::int, 0),
    'links', coalesce(v_links, 0),
    'pedidos_criados', coalesce((b ->> 'pedidos_criados')::int, 0),
    'pagos', coalesce((b ->> 'pedidos_pagos')::int, 0),
    'conversao_pct', case when coalesce((b ->> 'leads')::int, 0) > 0 then round(100.0 * (b ->> 'pedidos_pagos')::numeric / (b ->> 'leads')::numeric, 1) end,
    'conversao_links_pct', case when coalesce(v_links, 0) > 0 then round(100.0 * (b ->> 'pedidos_pagos')::numeric / v_links, 1) end,
    'receita', round(coalesce((b ->> 'faturamento')::numeric, 0), 2),
    'lucro_bruto', round(coalesce(v_bruto, 0), 2),
    'lucro_liquido', round(coalesce((b ->> 'lucro_liquido')::numeric, 0), 2),
    'pronto_retirada', v_pr, 'pronto_retirada_parados', v_pr_parado,
    'pronto_envio', v_pe, 'pronto_envio_parados', v_pe_parado);
end;
$function$;
revoke all on function public.painel_ultimas_24h() from public, anon;
grant execute on function public.painel_ultimas_24h() to authenticated, service_role;

create or replace function private.resumo_diario_texto(f jsonb, p_capi text)
returns text
language sql
stable
set search_path to ''
as $function$
  select 'Resumo do dia (últimas 24 h)' || E'\n'
    || 'Leads: ' || (f ->> 'leads') || ' · Links enviados: ' || (f ->> 'links') || ' · Pagos: ' || (f ->> 'pagos')
    || ' · Conversão: ' || coalesce(replace(f ->> 'conversao_pct', '.', ',') || '%', '—') || E'\n'
    || 'Receita: ' || private.brl_milhar((f ->> 'receita')::numeric) || ' · Lucro bruto estimado: '
    || private.brl_milhar((f ->> 'lucro_bruto')::numeric) || E'\n'
    || 'Pronto p/ Retirada: ' || (f ->> 'pronto_retirada') || ' (' || (f ->> 'pronto_retirada_parados') || ' parado(s) além do limite)'
    || ' · Pronto p/ Envio: ' || (f ->> 'pronto_envio') || ' (' || (f ->> 'pronto_envio_parados') || ' parado(s) além do limite)'
    || coalesce(E'\n\n' || p_capi, '');
$function$;
revoke all on function private.resumo_diario_texto(jsonb, text) from public, anon, authenticated;

-- O cron roda sem JWT: o resumo assume o papel de servidor só dentro da própria transação (meta_relatorio exige service role;
-- por isso o meta-relatorio-diario nunca tinha gravado nenhum relatório).
create or replace function private.resumo_diario_enviar()
returns jsonb
language plpgsql
security definer
set search_path to ''
as $function$
declare
  v_dia date := (now() at time zone 'America/Sao_Paulo')::date;
  f jsonb; r jsonb; v_capi text; v_problema boolean := false; v_texto text; v_curto text; v_cfg jsonb := private.notif_cfg();
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  perform set_config('request.jwt.claim.role', 'service_role', true);
  f := public.painel_ultimas_24h();
  begin
    perform private.meta_reprocessar();
    r := public.meta_relatorio(v_dia - 1) || jsonb_build_object('origem', public.meta_relatorio_origem(v_dia - 1), 'funil_ad', public.meta_relatorio_funil_ad(v_dia - 1));
    insert into public.meta_relatorios (dia, dados) values (v_dia - 1, r) on conflict (dia) do update set dados = excluded.dados, criado_em = now();
    v_problema := jsonb_array_length(r -> 'pagos_7d_sem_envio') > 0 or (r ->> 'com_erro_agora')::int > 0;
    v_capi := private.meta_relatorio_texto(r);
  exception when others then
    raise warning 'resumo_diario_enviar (CAPI): %', sqlerrm;
    v_capi := null;
  end;
  v_texto := private.resumo_diario_texto(f, v_capi);
  v_curto := format('24 h: %s leads, %s links, %s pagos, receita %s, lucro bruto %s. Pronto p/ Retirada %s, Pronto p/ Envio %s.%s',
    f ->> 'leads', f ->> 'links', f ->> 'pagos', private.brl_milhar((f ->> 'receita')::numeric), private.brl_milhar((f ->> 'lucro_bruto')::numeric),
    f ->> 'pronto_retirada', f ->> 'pronto_envio', case when v_problema then ' CAPI com pendência.' else '' end);
  return public.alerta_criar('resumo_diario', 'alta', null, null, null, v_curto,
    jsonb_build_object('texto', v_texto, 'funil', f, 'capi_problema', v_problema, 'cliente', 'Resumo do dia',
                       'url', coalesce(v_cfg ->> 'url_base', 'https://crm.suagraficabh.com.br') || '/painel'),
    'resumo_diario:' || v_dia::text, null);
end;
$function$;
revoke all on function private.resumo_diario_enviar() from public, anon, authenticated;

do $$
begin
  if exists (select 1 from cron.job where jobname = 'meta-relatorio-diario') then
    perform cron.unschedule('meta-relatorio-diario');
  end if;
  if exists (select 1 from cron.job where jobname = 'resumo-diario') then
    perform cron.unschedule('resumo-diario');
  end if;
  -- 08h30 de Brasília = 11h30 UTC
  perform cron.schedule('resumo-diario', '30 11 * * *', 'select private.resumo_diario_enviar();');
end $$;

-- ============================================================== 7. higiene de schema e RLS
-- 7.1 Cache de raspagem antigo (vazio, só usado pelo workflow arquivado no Lote 4) e as 2 funções desse workflow.
--     O nome antigo carrega a marca do fornecedor; por isso a busca é por padrão, sem escrever o nome aqui.
do $$
declare r record; v_n bigint;
begin
  for r in select p.oid::regprocedure as fn from pg_proc p join pg_namespace n on n.oid = p.pronamespace
            where n.nspname = 'public' and (p.proname like 'gravar\_scraping\_%' or p.proname like 'obter\_url\_%\_produto') loop
    execute format('drop function if exists %s', r.fn);
  end loop;
  for r in select c.oid::regclass as t from pg_class c join pg_namespace n on n.oid = c.relnamespace
            where n.nspname = 'public' and c.relkind = 'r' and c.relname like '%\_scraping\_cache' loop
    execute format('select count(*) from %s', r.t) into v_n;
    if v_n = 0 then
      execute format('drop table if exists %s', r.t);
    else
      raise notice 'tabela % tem % linha(s): mantida', r.t, v_n;
    end if;
  end loop;
end $$;

-- 7.2 Backup de preços de 24/11 (20.390 linhas): sai do schema public (some da API), continua guardado no private.
do $$
begin
  if to_regclass('public._backup_preco_20261124') is not null and to_regclass('private._backup_preco_20261124') is null then
    alter table public._backup_preco_20261124 set schema private;
  end if;
end $$;
do $$ begin
  if to_regclass('private._backup_preco_20261124') is not null then
    execute 'revoke all on private._backup_preco_20261124 from anon, authenticated';
  end if;
end $$;

-- 7.3 Políticas: uma por ação (o "ALL" de escrita somava com o SELECT). Leitura continua para a equipe, escrita só admin.
do $$
declare t record;
begin
  for t in select * from (values
      ('checkout_combinacoes', 'checkout_combinacoes_escrita', 'checkout_combinacoes_select'),
      ('kits_agregados', 'kits_agregados_escrita', 'kits_agregados_leitura'),
      ('kits_agregados_componentes', 'kits_agregados_comp_escrita', 'kits_agregados_comp_leitura'),
      ('numeros_teste', 'numeros_teste_escrever', 'numeros_teste_ler')) v(tab, pol_all, pol_sel)
  loop
    if to_regclass('public.' || t.tab) is null then continue; end if;
    execute format('drop policy if exists %I on public.%I', t.pol_all, t.tab);
    execute format('drop policy if exists %I on public.%I', t.pol_sel, t.tab);
    execute format('drop policy if exists %I on public.%I', t.tab || '_ler', t.tab);
    execute format('drop policy if exists %I on public.%I', t.tab || '_inserir', t.tab);
    execute format('drop policy if exists %I on public.%I', t.tab || '_alterar', t.tab);
    execute format('drop policy if exists %I on public.%I', t.tab || '_apagar', t.tab);
    execute format('create policy %I on public.%I for select to authenticated using ((select private.is_staff()))', t.tab || '_ler', t.tab);
    execute format('create policy %I on public.%I for insert to authenticated with check ((select private.is_admin()))', t.tab || '_inserir', t.tab);
    execute format('create policy %I on public.%I for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()))', t.tab || '_alterar', t.tab);
    execute format('create policy %I on public.%I for delete to authenticated using ((select private.is_admin()))', t.tab || '_apagar', t.tab);
  end loop;
end $$;

-- produto_acabamentos: as duas políticas antigas eram "true" para qualquer autenticado (inclusive escrita).
-- Consolidado e APERTADO: leitura da equipe, escrita do admin. As funções que leem a tabela são SECURITY DEFINER e o n8n usa service role.
do $$
begin
  if to_regclass('public.produto_acabamentos') is not null then
    drop policy if exists "Leitura de acabamentos permitida para todos autenticados e serv" on public.produto_acabamentos;
    drop policy if exists "Leitura de acabamentos permitida para todos autenticados e service_role" on public.produto_acabamentos;
    drop policy if exists "Modificacao de acabamentos permitida para staff e service_role" on public.produto_acabamentos;
    drop policy if exists produto_acabamentos_ler on public.produto_acabamentos;
    drop policy if exists produto_acabamentos_inserir on public.produto_acabamentos;
    drop policy if exists produto_acabamentos_alterar on public.produto_acabamentos;
    drop policy if exists produto_acabamentos_apagar on public.produto_acabamentos;
    create policy produto_acabamentos_ler on public.produto_acabamentos for select to authenticated using ((select private.is_staff()));
    create policy produto_acabamentos_inserir on public.produto_acabamentos for insert to authenticated with check ((select private.is_admin()));
    create policy produto_acabamentos_alterar on public.produto_acabamentos for update to authenticated using ((select private.is_admin())) with check ((select private.is_admin()));
    create policy produto_acabamentos_apagar on public.produto_acabamentos for delete to authenticated using ((select private.is_admin()));
    revoke all on public.produto_acabamentos from anon;
  end if;
end $$;

-- 7.4 O cron black-friday-encerrar FICA: é ele que devolve a cobrança da arte (arte_valor 0 -> 39,90) depois de 31/12
--     (app_settings.black_friday.ate = 2026-12-31). Removê-lo deixaria a arte grátis para sempre.

reset statement_timeout;
reset lock_timeout;
