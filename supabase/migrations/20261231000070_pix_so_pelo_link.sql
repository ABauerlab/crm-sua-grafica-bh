-- Pix da Laura SÓ pelo link /pagar (Pix Copia e Cola oficial do Mercado Pago, com baixa automática).
-- Motivo (14/12/2026): a chave manual (e-mail) faz bancos como o Santander mostrarem "Alerta de golpe!" ao cliente.
-- Aditiva e idempotente: nada é apagado; o botão "Pix direto" do operador (config app_settings.pix_direto) segue como está.
set lock_timeout = '5s';

-- 1) Contexto da Laura: sem chave Pix; a regra de pagamento vira "Pix pelo link"
do $$ begin
  if to_regprocedure('private.agente_contexto_pre_pix(uuid)') is null then
    alter function public.agente_contexto(uuid) rename to agente_contexto_pre_pix;
    alter function public.agente_contexto_pre_pix(uuid) set schema private;
  end if;
end $$;

create or replace function public.agente_contexto(p_conversation uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare r jsonb := private.agente_contexto_pre_pix(p_conversation);
begin
  if r is null or jsonb_typeof(r) <> 'object' or r ? 'erro' then return r; end if;
  r := r || jsonb_build_object('pagamento_oficial', jsonb_build_object(
    'pix_via', 'link_pagar',
    'regras', jsonb_build_array(
      'O Pix é SEMPRE gerado no link de pagamento /pagar (Pix Copia e Cola oficial do Mercado Pago, com baixa automática). NUNCA envie chave Pix, e-mail de Pix, CNPJ, CPF, telefone nem código copia e cola no chat, nem como alternativa quando o cliente tiver dificuldade.',
      'Pagamento 100% antecipado: Pix ou cartão em até 2x sem juros pelo link. Não existe sinal, entrada, pagamento na retirada nem na entrega.',
      'Se o cliente disser que não consegue abrir ou pagar pelo link (não abre, erro, travou, não achou o Pix, banco mostrou alerta), chame chamar_dono (gravidade alta) e diga que a equipe já vai ajudar; não ofereça outra forma de pagar.',
      'Nunca diga que vai ver com o dono ou com o responsável sobre forma de pagamento: a regra é fixa.',
      'Só diga que o pagamento foi recebido ou confirmado quando o CRM mostrar o pedido como pago.',
      'Frete só com o valor da ferramenta verificar_frete; nunca informe valor de corrida, motoboy ou Uber de cabeça.')));
  return r;
end $function$;
revoke all on function public.agente_contexto(uuid) from public, anon, authenticated;
grant execute on function public.agente_contexto(uuid) to service_role;
revoke all on function private.agente_contexto_pre_pix(uuid) from public, anon, authenticated;

-- 2) Trava de saída: qualquer chave Pix manual bloqueia a resposta (o rascunho volta ao modelo para reescrever)
create or replace function private.saida_travas_pagamento(p_conv uuid, p_texto text)
 returns text[]
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v text[] := '{}'; s text; v_pago boolean;
begin
  if coalesce(p_texto, '') = '' then return v; end if;

  -- a chave oficial antiga (e-mail) nunca mais sai, em nenhum contexto
  if p_texto ~* 'pagamento@suagraficabh' then v := array_append(v, 'pagamento:pix_chave_manual'); end if;
  -- código Pix copia e cola solto (BR Code começa com 000201): o código oficial só existe dentro do link
  if p_texto ~ '000201\d{2}\d*(br\.gov\.bcb|BR\.GOV\.BCB)' or p_texto ~* '\m00020126\d{2}' then v := array_append(v, 'pagamento:pix_chave_manual'); end if;

  -- frases avaliadas uma a uma (o ponto só separa frase quando vem espaço depois: e-mails e valores como 1.234,56 ficam inteiros)
  for s in select btrim(x) from regexp_split_to_table(p_texto, '[.!?]+(\s+|$)|\n+') x loop
    continue when s = '';
    -- Pix/chave com e-mail, ou "chave" com CNPJ/CPF/telefone/aleatória: chave manual
    if s ~* '\m(pix|chave)\M'
       and (s ~* '[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,}'
            or (s ~* '\mchave\M' and (s ~* '\d{2}\.?\d{3}\.?\d{3}/?\d{4}-?\d{2}' or s ~* '\d{3}\.?\d{3}\.?\d{3}-?\d{2}' or s ~* '\(?\d{2}\)?\s?9?\d{4}-?\d{4}')))
    then v := array_append(v, 'pagamento:pix_chave_manual'); end if;
    if s ~* '\mchave\M[^.!?\n]{0,40}(cnpj|cpf|telefone|celular|aleat[oó]ria|e-?mail)' or s ~* '(cnpj|cpf)[^.!?\n]{0,30}\mchave\M' then
      -- "não tem chave", "sem chave", "não precisa de chave" explica o link e fica liberado
      if s !~* '(\mn[aã]o\M|\msem\M|\mnunca\M)[^.!?\n]{0,25}\mchave\M' then v := array_append(v, 'pagamento:pix_chave_manual'); end if;
    end if;

    if (s ~* '(sinal|entrada|metade|restante|saldo|\m\d{2} ?%)[^.!?]{0,60}(retirada|retirar|na entrega|entregar|buscar|na hora|quando (vier|for|chegar))'
        or s ~* 'pag(a|ar|amento|ue)[^.!?]{0,20}(na|no ato da|depois da|ap[oó]s a) (entrega|retirada)'
        or s ~* '\mfiado\M' or s ~* 'boleto[^.!?]{0,15}a prazo'
        or s ~* '(sinal|entrada|metade|\m\d{2} ?%)[^.!?]{0,60}(pro|para o|ao|com o) (respons[aá]vel|dono|gerente)')
       and s !~* '\m(n[aã]o|nunca)\M' and s !~* '\msem (sinal|entrada|pagamento)' then
      v := array_append(v, 'pagamento:na_entrega');
    end if;
    if s ~* '(corrida|motoboy|uber|\m99 ?(pop|t[aá]xi|moto|entrega)\M|frete|entrega)[^.!?]{0,40}(deu|ficou|fica|sai|saiu|custa|custou|[eé] de|vai dar)[^.!?]{0,15}r\$ ?\d'
       and s ~* '(corrida|motoboy|uber|\m99 ?(pop|t[aá]xi|moto|entrega)\M)' then
      v := array_append(v, 'frete:valor_inventado');
    end if;
    if s ~* '(comprovante|pagamento|pix|transfer[eê]ncia)[^.!?]{0,30}(recebid|confirmad|caiu|compensad|identificad|aprovad)'
       and s !~* '(assim que|quando|depois que|ap[oó]s|\mse\M|aguard|vou conferir|confer)' then
      select exists (select 1 from public.orders o where o.conversation_id = p_conv and o.payment_status = 'aprovado'
                       and coalesce(o.paid_at, o.updated_at) > now() - interval '30 days') into v_pago;
      if not coalesce(v_pago, false) then v := array_append(v, 'pagamento:confirmacao_sem_banco'); end if;
    end if;
  end loop;
  return (select coalesce(array_agg(distinct x), '{}') from unnest(v) x);
end;
$function$;
revoke all on function private.saida_travas_pagamento(uuid, text) from public, anon, authenticated;

-- 3) Conhecimento oficial sem a chave (a busca do agente não pode devolver o e-mail)
update public.conhecimento
   set conteudo = 'A Sua Gráfica BH trabalha só com pagamento 100% antecipado, antes da produção: Pix (gerado no link de pagamento, com Pix Copia e Cola oficial do Mercado Pago e baixa automática) ou cartão em até 2x sem juros pelo mesmo link. Não existe sinal, entrada, metade na retirada, pagamento na entrega, fiado nem boleto a prazo. Não passamos chave Pix pelo WhatsApp: o Pix sai sempre pelo link. Essa regra é fixa e não depende do responsável.',
       fatos = 'Pix só pelo link de pagamento (Pix Copia e Cola do Mercado Pago, baixa automática). Cartão em até 2x sem juros. Sem sinal, sem pagamento na entrega ou retirada. Nunca enviar chave Pix, e-mail, CNPJ ou telefone como chave.',
       resposta_pronta = 'Aqui o pagamento é 100% antecipado, tá? Pode ser no Pix ou no cartão em até 2x sem juros, tudo pelo link de pagamento. Assim que confirmar, o pedido já entra na produção.',
       embedding = null, embedding_em = null, atualizado_em = now()
 where slug = 'pagamento-100-antecipado'
   and (conteudo ~* 'pagamento@' or fatos ~* 'pagamento@');
