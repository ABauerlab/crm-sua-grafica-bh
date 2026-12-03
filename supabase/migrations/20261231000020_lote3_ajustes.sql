-- Lote 3 (02/12/2026), ajustes achados nos testes com rollback:
-- 1) arte_sem_pagamento_abrir: o pedido nasce em aguardando_pagamento (orcamento_para_pedido), então "PDF/link enviados"
--    passa a olhar só pdf_enviado_em e link_pagamento do orçamento.
-- 2) agente_saida_segura: a saudação única vale pelo texto original (a trava de repetição pode ter tirado só o nome e deixado o "Oi, tudo bem?").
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
  v_enviado := exists (select 1 from public.orcamentos q where q.order_id = o.id and (q.pdf_enviado_em is not null or q.link_pagamento is not null));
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
  if v_base is not null and coalesce(p_texto, '') ~* v_re_apres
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
