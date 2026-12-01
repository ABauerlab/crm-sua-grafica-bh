-- Prompt 3 (01/12/2026): caso Aldair. O cliente avisou que ia reunir a diretoria ("a tarde vemos qual melhor data") e a Laura
-- continuou cobrando ("Conseguiu alinhar com a diretoria?") e um follow-up F2 ficou agendado. Regras:
-- (1) "vou alinhar, reunir, consultar, te chamo depois" conta como encerramento (cancela F, Q e carrinho; PAG_ é preservado, como no agradecimento);
-- (2) se o cliente encerrou, a resposta da Laura não pode ter pergunta (a frase com "?" é removida pela trava de saída);
-- (3) limpeza: follow-ups pendentes de conversas encerradas são cancelados. Aditiva e idempotente.

create or replace function private.msg_vai_voltar(p text) returns boolean language sql immutable set search_path = '' as $$
  select coalesce(p, '') !~ '\?' and coalesce(p, '') ~* '(\m(vou|vamos|iremos|irei)\s+(\w+\s+){0,3}(alinhar|reunir|reuni[aã]o|conversar|marcar|decidir|definir|consultar|combinar)\M|\mmarcar\s+(uma\s+)?reuni[aã]o\M|\mreuni[aã]o\M|\mdiretoria\M|\ma\s+tarde\s+(a\s+gente\s+)?(vemos|vejo|te\s+falo|te\s+aviso|retorno)\M|\mvemos\s+(a\s+)?(melhor\s+)?(data|hor[aá]rio|dia)\M|\mte\s+(chamo|aviso|retorno)\M|\mqualquer\s+coisa\s+(eu\s+)?(te\s+)?(chamo|falo|aviso)\M|\massim\s+que\s+(eu\s+)?(tiver|definir|alinhar|conseguir|decidir)\M|\mvou\s+passar\s+pra\s+(minha|meu)\s+\w+)';
$$;

-- "só agradece" passa a incluir "vai voltar": mesmo efeito (cancela F, Q e carrinho; PAG_ continua valendo)
do $$
begin
  if to_regprocedure('private.msg_so_agradece_base(text)') is null then
    alter function private.msg_so_agradece(text) rename to msg_so_agradece_base;
  end if;
end $$;
create or replace function private.msg_so_agradece(p text) returns boolean language sql immutable set search_path = '' as $$
  select private.msg_so_agradece_base(p) or private.msg_vai_voltar(p);
$$;

-- a conversa está encerrada pelo cliente? (última mensagem de encerramento, ou só um cumprimento logo depois de um encerramento)
create or replace function private.cliente_encerrado(p_conversa uuid) returns boolean
language plpgsql stable security definer set search_path = '' as $$
declare v_ult text; v_ult_em timestamptz;
begin
  select m.body, m.created_at into v_ult, v_ult_em from public.messages m
   where m.conversation_id = p_conversa and m.direction = 'in' and m.type in ('text', 'audio') and m.body is not null
   order by m.created_at desc limit 1;
  if v_ult is null then return false; end if;
  if private.msg_encerra_conversa(v_ult) then return true; end if;
  if v_ult ~* '^\s*(oi|ol[aá]|bom dia|boa tarde|boa noite|tudo bem|tudo bom|e a[ií]|opa)([\s,.!]+(tudo (bem|bom))?)*\s*[.!]*\s*$' then
    return exists (select 1 from public.messages m
                    where m.conversation_id = p_conversa and m.direction = 'in' and m.type in ('text', 'audio') and m.body is not null
                      and m.created_at < v_ult_em and m.created_at > v_ult_em - interval '6 hours'
                      and private.msg_encerra_conversa(m.body));
  end if;
  return false;
end;
$$;
revoke all on function private.cliente_encerrado(uuid) from public, anon, authenticated;

-- trava de saída: cliente encerrou, a resposta não cobra nada (a frase com pergunta cai)
do $$
begin
  if to_regprocedure('private.saida_travas_extra_pre_encerrado(uuid,text)') is null then
    alter function private.saida_travas_extra(uuid, text) rename to saida_travas_extra_pre_encerrado;
  end if;
end $$;
create or replace function private.saida_travas_extra(p_execucao uuid, p_texto text) returns text[]
language plpgsql security definer set search_path = '' as $$
declare r text[]; v_conv uuid;
begin
  r := private.saida_travas_extra_pre_encerrado(p_execucao, p_texto);
  if p_execucao is not null and coalesce(p_texto, '') ~ '\?' then
    select ex.conversation_id into v_conv from public.agente_execucoes ex where ex.id = p_execucao;
    if v_conv is not null and private.cliente_encerrado(v_conv) then
      r := array_append(coalesce(r, '{}'::text[]), 'promessa:pergunta_apos_encerramento');
    end if;
  end if;
  return coalesce(r, '{}'::text[]);
end;
$$;
revoke all on function private.saida_travas_extra(uuid, text) from public, anon, authenticated;
revoke all on function private.saida_travas_extra_pre_encerrado(uuid, text) from public, anon, authenticated;
do $$ begin
  if exists (select 1 from pg_roles where rolname = 'service_role') then
    grant execute on function private.saida_travas_extra(uuid, text) to service_role;
    grant execute on function private.saida_travas_extra_pre_encerrado(uuid, text) to service_role;
  end if;
end $$;

-- limpeza única: follow-ups de conversa, orçamento e carrinho pendentes em conversas que o cliente já encerrou
update public.followup_fila f
   set status = 'cancelado', motivo = 'cliente_encerrou'
 where f.status = 'pendente' and f.regra_codigo ~ '^(F[1-4]|Q[1-2]|CARRINHO)'
   and f.conversation_id is not null and private.cliente_encerrado(f.conversation_id);
