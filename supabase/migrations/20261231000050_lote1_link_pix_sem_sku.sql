-- Lote 1 (11/12/2026): dinheiro travado e informação errada de pagamento.
-- 1) /pagar nunca abre "vencido" para pedido em aberto: o link é renovado no momento da cobrança.
-- 2) Orçamento com item sem SKU (pedido manual rápido) deixa de travar a troca de status.
-- 3) Pix só na chave oficial (e-mail); CNPJ sai do texto do Pix direto e da resposta rápida.
-- 4) Sem pagamento na entrega / sinal na retirada.
-- 5) Pós-pagamento sem invenção: frete de corrida inventado e "comprovante recebido" sem confirmação no banco.
-- Aditiva e idempotente.

set lock_timeout = '5s';

-- =====================================================================================
-- 1) Link de pagamento sempre válido para pedido em aberto
-- =====================================================================================

-- Trava de lucro isolada (a mesma de validar_antes_de_cobrar, mas olhando também o orçamento vencido):
-- devolve o motivo quando o pedido NÃO pode ser cobrado pelo valor atual; null quando pode.
create or replace function private.checkout_trava_lucro(p_order uuid)
 returns text
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare v_orc uuid; v_val jsonb;
begin
  select o.id into v_orc from public.orcamentos o
   where o.order_id = p_order and o.status in ('rascunho', 'enviado', 'aceito', 'expirado') and coalesce(o.modo, 'padrao') <> 'comparativo'
   order by o.criado_em desc limit 1;
  if v_orc is null then return null; end if;
  v_val := public.validar_margem(v_orc);
  if coalesce(v_val ->> 'status', 'ok') <> 'ok' then
    return 'Orçamento recusado pela trava de lucro (' || coalesce(v_val ->> 'motivo', 'prejuízo') || ').';
  end if;
  return null;
exception when others then
  raise warning 'checkout_trava_lucro: %', sqlerrm;
  return null;
end;
$function$;
revoke all on function private.checkout_trava_lucro(uuid) from public, anon, authenticated;

-- Modo do Mercado Pago em uso (o servidor decide por MP_MODO; o banco segue o último link criado).
create or replace function private.checkout_modo_atual(p_order uuid)
 returns text
 language sql
 stable security definer
 set search_path to ''
as $function$
  select coalesce(
    (select p.modo from public.pagamentos p where p.order_id = p_order and p.eh_link and p.modo in ('teste', 'producao') order by p.criado_em desc limit 1),
    (select p.modo from public.pagamentos p where p.eh_link and p.modo in ('teste', 'producao') order by p.criado_em desc limit 1),
    'producao');
$function$;
revoke all on function private.checkout_modo_atual(uuid) from public, anon, authenticated;

-- Garante a linha de link ativo em pagamentos (mesmo desenho de mp-criar-link no checkout próprio).
-- Chamada ao abrir o /pagar (checkout_carregar_base) e pelo servidor na cobrança (checkout-mp-processar).
create or replace function public.checkout_link_garantir(p_order uuid, p_modo text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  o public.orders%rowtype; v_total numeric; v_recusa text; v_ativo public.pagamentos%rowtype; v_exp timestamptz := now() + interval '48 hours';
begin
  if p_modo not in ('teste', 'producao') then return jsonb_build_object('ok', false, 'motivo', 'modo_invalido'); end if;
  select * into o from public.orders where id = p_order for update;
  if not found or o.excluido_em is not null or o.cancelado_em is not null then
    return jsonb_build_object('ok', false, 'motivo', 'pedido_indisponivel');
  end if;
  if o.payment_status = 'aprovado' then return jsonb_build_object('ok', false, 'motivo', 'ja_pago'); end if;
  select total into v_total from public.order_financials where order_id = o.id;
  if coalesce(v_total, 0) <= 0 then return jsonb_build_object('ok', false, 'motivo', 'sem_valor'); end if;
  v_recusa := private.checkout_trava_lucro(o.id);
  if v_recusa is not null then return jsonb_build_object('ok', false, 'motivo', 'trava_lucro', 'mensagem', v_recusa); end if;

  select * into v_ativo from public.pagamentos where order_id = o.id and modo = p_modo and eh_link and link_ativo limit 1;
  if found then
    if v_ativo.expira_em is not null and v_ativo.expira_em > now() + interval '1 hour' and v_ativo.valor = v_total then
      return jsonb_build_object('ok', true, 'renovado', false, 'pagamento_id', v_ativo.id, 'expira_em', v_ativo.expira_em);
    end if;
    update public.pagamentos
       set valor = v_total, expira_em = greatest(coalesce(expira_em, now()), v_exp), status = 'pendente', atualizado_em = now()
     where id = v_ativo.id;
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (o.conversation_id, 'sistema', 'checkout_link_renovado', jsonb_build_object('order_id', o.id, 'valor', v_total), 'ok', 'public.checkout_link_garantir');
    return jsonb_build_object('ok', true, 'renovado', true, 'pagamento_id', v_ativo.id, 'expira_em', v_exp);
  end if;

  insert into public.pagamentos (order_id, eh_link, link_ativo, link, valor, status, modo, expira_em)
  values (o.id, true, true, o.payment_link, v_total, 'pendente', p_modo, v_exp)
  on conflict do nothing;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (o.conversation_id, 'sistema', 'checkout_link_criado', jsonb_build_object('order_id', o.id, 'valor', v_total), 'ok', 'public.checkout_link_garantir');
  return jsonb_build_object('ok', true, 'renovado', true, 'expira_em', v_exp);
end;
$function$;
revoke all on function public.checkout_link_garantir(uuid, text) from public, anon, authenticated;
grant execute on function public.checkout_link_garantir(uuid, text) to service_role;

-- A tela /pagar só mostra "vencido" quando a trava de lucro recusa o valor atual.
create or replace function private.checkout_carregar_base(p_token text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  o public.orders%rowtype; c public.contacts%rowtype; orc public.orcamentos%rowtype; pr public.parametros_comerciais%rowtype;
  v_fin record; v_link record; v_pag record; v_estado text; v_itens jsonb; v_arte_atual text; v_arte_inclusa boolean := false; v_faltando text[] := '{}';
  v_total numeric; v_gross numeric; v_ent text; v_doc text;
begin
  o := private.checkout_pedido(p_token);
  if o.id is null then return jsonb_build_object('ok', false, 'erro', 'link_invalido'); end if;
  select * into c from public.contacts where id = o.contact_id;
  select * into pr from public.parametros_comerciais where id = 1;
  select * into orc from public.orcamentos where order_id = o.id order by criado_em desc limit 1;
  select gross, total into v_fin from public.order_financials where order_id = o.id;
  v_total := coalesce(v_fin.total, 0); v_gross := coalesce(v_fin.gross, 0);
  select expira_em, criado_em into v_link from public.pagamentos where order_id = o.id and eh_link and link_ativo order by criado_em desc limit 1;
  select status, metodo, aprovado_em into v_pag from public.pagamentos where order_id = o.id and status in ('aprovado', 'em_analise') order by (status = 'aprovado') desc, criado_em desc limit 1;

  -- Lote 1: pedido em aberto sem link ativo (ou com link vencido) ganha o link renovado na hora, pelo mesmo valor.
  -- "Vencido" só sobra quando a trava de lucro recusa o valor atual (o dono precisa refazer o orçamento).
  if o.payment_status is distinct from 'aprovado' and o.cancelado_em is null and o.excluido_em is null
     and (v_link.expira_em is null or v_link.expira_em <= now()) then
    begin
      perform public.checkout_link_garantir(o.id, private.checkout_modo_atual(o.id));
    exception when others then
      raise warning 'checkout_link_garantir: %', sqlerrm;
    end;
    select expira_em, criado_em into v_link from public.pagamentos where order_id = o.id and eh_link and link_ativo order by criado_em desc limit 1;
  end if;

  v_estado := case
    when o.payment_status = 'aprovado' then 'pago'
    when o.cancelado_em is not null or o.excluido_em is not null then 'cancelado'
    when v_link.expira_em is null or v_link.expira_em <= now() then 'expirado'
    when v_pag.status = 'em_analise' then 'em_analise'
    else 'aberto' end;

  select coalesce(jsonb_agg(jsonb_build_object(
      'id', case when oi.checkout_extra then oi.id end, 'descricao', oi.description, 'quantidade', oi.qty,
      'unitario', oi.unit_price, 'subtotal', round(oi.qty * oi.unit_price, 2), 'extra', oi.checkout_extra,
      'tipo', case when oi.description ~* '^(cria[cç][aã]o de arte|confer[eê]ncia e ajuste)' then 'arte' else 'produto' end) order by oi.created_at), '[]'::jsonb)
    into v_itens from public.order_items oi where oi.order_id = o.id;

  select case when exists (select 1 from public.order_items where order_id = o.id and description ~* '^cria[cç][aã]o de arte') then 'criacao'
              when exists (select 1 from public.order_items where order_id = o.id and description ~* '^confer[eê]ncia e ajuste') then 'conferencia'
              else 'pronta' end into v_arte_atual;
  if v_arte_atual = 'pronta' and (o.art_mode = 'criamos' or orc.arte_modo in ('paga', 'com_frete')) then v_arte_atual := 'criacao'; v_arte_inclusa := true; end if;

  v_doc := regexp_replace(coalesce(c.document, ''), '\D', '', 'g');
  if length(btrim(coalesce(c.name, ''))) < 3 then v_faltando := array_append(v_faltando, 'nome'); end if;
  if coalesce(c.email, '') !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then v_faltando := array_append(v_faltando, 'email'); end if;
  if length(v_doc) not in (11, 14) then v_faltando := array_append(v_faltando, 'documento'); end if;

  v_ent := case
    when orc.frete_modo = 'uber_cliente' or o.delivery_method = 'uber' then 'Entrega combinada pelo WhatsApp'
    when orc.entrega in ('bike', 'uber') then 'Entrega na região central' || coalesce(' (' || nullif(orc.bairro, '') || ')', '')
    else 'Retirada agendada no balcão da Praça Sete' end;

  if v_estado = 'aberto' and not exists (select 1 from public.checkout_eventos where order_id = o.id and tipo = 'aberto' and criado_em > now() - interval '10 minutes') then
    perform private.checkout_evento(o.id, 'aberto', '{}'::jsonb);
  end if;

  return jsonb_build_object(
    'ok', true, 'estado', v_estado,
    'pedido', jsonb_build_object('numero', 'SG-' || lpad(o.number::text, 4, '0'), 'criado_em', o.created_at, 'teste', o.teste),
    'itens', v_itens,
    'subtotal', v_gross, 'desconto_valor', round(v_gross - v_total, 2), 'desconto_pct', o.discount_pct, 'total', v_total,
    'entrega', jsonb_build_object('texto', v_ent, 'frete_gratis', true),
    'prazo', jsonb_build_object('data_prevista', coalesce(o.due_date, orc.data_prevista),
              'texto', 'O prazo conta a partir da aprovação da arte. Pagou até 10h30 em dia útil, a produção começa no mesmo dia.'),
    'validade_ate', v_link.expira_em,
    'cliente', jsonb_build_object('nome', c.name, 'email', c.email, 'documento_final', case when length(v_doc) in (11, 14) then right(v_doc, 3) end,
              'tem_documento', length(v_doc) in (11, 14), 'whatsapp_final', right(regexp_replace(coalesce(c.wa_id, ''), '\D', '', 'g'), 4)),
    'faltando', to_jsonb(v_faltando), 'quantidades', case when v_estado in ('aberto', 'em_analise') then private.checkout_quantidades(o.id) else '[]'::jsonb end,
    'pagamento', jsonb_build_object('pix', v_total, 'max_parcelas', 12, 'parcelas_sem_juros', least(coalesce(pr.parcelas_sem_juros_max, 2), 2),
              'parcelas', jsonb_build_array(jsonb_build_object('n', 1, 'valor', v_total), jsonb_build_object('n', 2, 'valor', round(v_total / 2, 2))),
              'metodo_pago', v_pag.metodo, 'parcelas_pagas', o.parcelas),
    'arte', jsonb_build_object('atual', v_arte_atual, 'inclusa', v_arte_inclusa, 'opcoes', jsonb_build_array(
        jsonb_build_object('codigo', 'pronta', 'titulo', 'Já tenho a arte pronta', 'texto', 'Você envia o arquivo e a gente imprime do jeito que veio.', 'valor', 0),
        jsonb_build_object('codigo', 'conferencia', 'titulo', 'Conferir e ajustar meu arquivo', 'texto', 'Revisamos medidas, sangria e resolução para a impressão sair certa.', 'valor', pr.arte_conferencia_valor),
        jsonb_build_object('codigo', 'criacao', 'titulo', 'Criar a arte pra mim', 'texto', 'Nossa equipe desenha a sua arte do zero com a sua marca. Prazo conta da aprovação.', 'valor', pr.arte_valor))),
    'sugestoes', case when v_estado in ('aberto', 'em_analise') then private.checkout_sugestoes(o.id) else '[]'::jsonb end,
    'whatsapp', '5531975618243');
end;
$function$;

-- =====================================================================================
-- 2) Orçamento com item sem SKU não trava mais a troca de status
-- =====================================================================================
create or replace function private.precos_praticados_sincronizar()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  i record; v_resultado text; v_cond record;
begin
  if new.teste then return new; end if;
  v_resultado := case new.status when 'pago' then 'ganho' when 'perdido' then 'perdido' when 'expirado' then 'expirado' when 'cancelado' then 'perdido' else 'aberto' end;
  if new.origem_id is not null then
    -- orçamento atualizado por condição especial: o resultado vai para o orçamento original (uma conversão só)
    select c.id, c.tipo, c.valor into v_cond from public.condicoes_especiais c where c.orcamento_id = new.origem_id and c.resultado <> 'cancelada' order by c.criado_em desc limit 1;
    if tg_op = 'INSERT' then
      update public.precos_praticados set condicao_especial_id = v_cond.id, condicao_tipo = v_cond.tipo where orcamento_id = new.origem_id;
    elsif new.status is distinct from old.status and new.status = 'pago' then
      update public.precos_praticados set resultado = 'ganho', fechado_em = now(), condicao_especial_id = v_cond.id, condicao_tipo = v_cond.tipo,
             desconto_valor = new.desconto_valor, margem_liquida_pct = coalesce(new.margem_liquida_pct, margem_liquida_pct)
       where orcamento_id = new.origem_id;
    end if;
    return new;
  end if;
  if tg_op = 'INSERT' or new.status is distinct from old.status then
    -- Lote 1: item manual sem SKU (pedido manual rápido) não entra no histórico de preço praticado
    for i in select oi.*, c.grupo_produto, c.especificacao_normalizada as espec
               from public.orcamento_itens oi left join public.catalogo c on c.sku = oi.sku
              where oi.orcamento_id = new.id and oi.sku is not null loop
      insert into public.precos_praticados (orcamento_id, contact_id, sku, grupo_produto, especificacao_normalizada, quantidade, preco_total, margem_liquida_pct, regra_preco, resultado, fechado_em)
      values (new.id, new.contact_id, i.sku, coalesce(i.grupo_produto, ''), i.espec, i.quantidade, i.preco_unitario * i.quantidade, i.margem_liquida_pct, i.regra_preco,
              v_resultado, case when v_resultado = 'aberto' then null else now() end)
      on conflict (orcamento_id, sku) do update
        set resultado = excluded.resultado, fechado_em = excluded.fechado_em, preco_total = excluded.preco_total, margem_liquida_pct = excluded.margem_liquida_pct;
    end loop;
  end if;
  return new;
end;
$function$;

-- Reconciliação dos orçamentos presos em rascunho por item sem SKU (nada é apagado):
-- pedido pago -> pago; pedido perdido/cancelado -> perdido; pedido aberto com PDF enviado -> enviado.
do $do$
declare r record; v_novo text; v_ok int := 0; v_falha int := 0;
begin
  for r in
    select o.id, o.numero, od.payment_status, od.stage, od.cancelado_em, od.excluido_em, o.pdf_hash
      from public.orcamentos o join public.orders od on od.id = o.order_id
     where o.status = 'rascunho' and coalesce(o.modo, 'padrao') <> 'comparativo' and not o.teste
       and exists (select 1 from public.orcamento_itens i where i.orcamento_id = o.id and i.sku is null)
  loop
    v_novo := case
      when r.payment_status = 'aprovado' then 'pago'
      when r.stage = 'perdido' or r.cancelado_em is not null or r.excluido_em is not null then 'perdido'
      when r.pdf_hash is not null then 'enviado'
      end;
    continue when v_novo is null;
    begin
      update public.orcamentos set status = v_novo where id = r.id and status = 'rascunho';
      v_ok := v_ok + 1;
    exception when others then
      v_falha := v_falha + 1;
      raise warning 'reconciliar orçamento %: %', r.numero, sqlerrm;
    end;
  end loop;
  raise notice 'Lote 1: % orçamentos destravados, % com falha', v_ok, v_falha;
end $do$;

-- =====================================================================================
-- 3) Pix só na chave oficial (e-mail). CNPJ fora do texto do Pix direto e da resposta rápida.
-- =====================================================================================
update public.app_settings set value = value - 'documento'
 where key = 'pix_direto' and value ? 'documento';

update public.quick_replies
   set body = replace(body, E'Sua Gráfica BH · CNPJ 58.481.181/0001-03', 'Titular: Sua Gráfica BH')
 where body like '%Sua Gráfica BH · CNPJ 58.481.181/0001-03%';

-- Fato oficial de pagamento no contexto da Laura
create or replace function public.agente_contexto(p_conversation uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  r jsonb := private.agente_contexto_pre_aud(p_conversation);
  v_mem jsonb; v_hist jsonb; v_pix jsonb;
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
  -- Lote 1: regra oficial de pagamento (a única chave Pix é o e-mail; nada na entrega)
  select value into v_pix from public.app_settings where key = 'pix_direto';
  r := r || jsonb_build_object('pagamento_oficial', jsonb_build_object(
    'chave_pix', coalesce(v_pix ->> 'chave', 'pagamento@suagraficabh.com.br'),
    'tipo_chave', 'e-mail',
    'titular', coalesce(v_pix ->> 'titular', 'Sua Gráfica BH'),
    'regras', jsonb_build_array(
      'A ÚNICA chave Pix é o e-mail informado em chave_pix. Nunca passe CNPJ, CPF ou telefone como chave Pix.',
      'Pagamento 100% antecipado: Pix ou cartão em até 2x sem juros pelo link. Não existe sinal, entrada, pagamento na retirada nem na entrega.',
      'Nunca diga que vai ver com o dono ou com o responsável sobre forma de pagamento: a regra é fixa.',
      'Só diga que o pagamento foi recebido ou confirmado quando o CRM mostrar o pedido como pago.',
      'Frete só com o valor da ferramenta verificar_frete; nunca informe valor de corrida, motoboy ou Uber de cabeça.')));
  return r;
end;
$function$;

-- =====================================================================================
-- 4) Sem pagamento na entrega: conhecimento 70/30 desativado e trecho oficial
-- =====================================================================================
update public.conhecimento set ativo = false, atualizado_em = now(), substituido_por = 'pagamento-100-antecipado'
 where ativo and (titulo ilike '%Sinal de 70%%30%% na Retirada%' or id = '31595ce5-e837-4a2c-ba75-d556ffac16a1');

insert into public.conhecimento (titulo, conteudo, categoria, tags, fonte, ativo, revisar, slug, quando_usar, resposta_pronta, fatos, proximo_passo)
select 'Forma de pagamento: 100% antecipado (Pix ou cartão em até 2x sem juros)',
       'A Sua Gráfica BH trabalha só com pagamento 100% antecipado, antes da produção: Pix (chave e-mail pagamento@suagraficabh.com.br, titular Sua Gráfica BH) ou cartão em até 2x sem juros pelo link de pagamento. Não existe sinal, entrada, metade na retirada, pagamento na entrega, fiado nem boleto a prazo. Essa regra é fixa e não depende do responsável.',
       'pagamento', array['pagamento', 'pix', 'cartao', 'entrega', 'sinal', 'entrada'], 'Decisão do dono 11/12/2026', true, false,
       'pagamento-100-antecipado',
       'Cliente pergunta se pode pagar na entrega, na retirada, metade antes e metade depois, sinal, entrada, fiado ou boleto a prazo.',
       'Aqui o pagamento é 100% antecipado, tá? Pode ser no Pix ou no cartão em até 2x sem juros pelo link. Assim que confirmar, o pedido já entra na produção.',
       'Pix só na chave e-mail pagamento@suagraficabh.com.br. Cartão em até 2x sem juros. Sem sinal, sem pagamento na entrega ou retirada.',
       'Oferecer o link de pagamento (Pix primeiro) e perguntar se pode fechar.'
where not exists (select 1 from public.conhecimento where slug = 'pagamento-100-antecipado');

-- =====================================================================================
-- 5) Travas de saída novas (Pix errado, pagamento na entrega, frete inventado, confirmação falsa)
-- =====================================================================================
create or replace function private.saida_travas_pagamento(p_conv uuid, p_texto text)
 returns text[]
 language plpgsql
 stable security definer
 set search_path to ''
as $function$
declare
  v text[] := '{}'; s text; v_chave text; v_email text; v_pago boolean;
begin
  if coalesce(p_texto, '') = '' then return v; end if;
  select coalesce(value ->> 'chave', 'pagamento@suagraficabh.com.br') into v_chave from public.app_settings where key = 'pix_direto';
  v_chave := lower(coalesce(v_chave, 'pagamento@suagraficabh.com.br'));

  -- Pix em chave que não é o e-mail oficial
  if p_texto ~* '\mpix\M' then
    if p_texto ~* 'chave[^.!?\n]{0,40}(cnpj|cpf|telefone|celular|\d{2}\.?\d{3}\.?\d{3}/?\d{4}-?\d{2}|\(?\d{2}\)?\s?9?\d{4}-?\d{4})'
       or p_texto ~* '(cnpj|cpf)[^.!?\n]{0,30}(chave|pix)' then
      v := array_append(v, 'pagamento:pix_chave_errada');
    else
      for v_email in select lower(m[1]) from regexp_matches(p_texto, '([A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\.[A-Za-z]{2,})', 'g') m loop
        if v_email <> v_chave then v := array_append(v, 'pagamento:pix_chave_errada'); exit; end if;
      end loop;
    end if;
  end if;

  -- frases avaliadas uma a uma (negação na mesma frase libera: "não trabalhamos com pagamento na entrega")
  for s in select btrim(x) from regexp_split_to_table(p_texto, '[.!?\n]+') x loop
    continue when s = '';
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

-- Invólucro: o corpo atual de agente_saida_segura vira private.agente_saida_segura_pre_l1
do $do$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace
                  where n.nspname = 'private' and p.proname = 'agente_saida_segura_pre_l1') then
    execute $f$
create function private.agente_saida_segura_pre_l1(p_execucao uuid, p_texto text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $b$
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
    begin perform private.prazo_urgente_alertar(v_conv, v_base);
    exception when others then raise warning 'prazo_urgente_alertar: %', sqlerrm; end;
  end if;
  v_limpo := private.saida_resaudacao_limpar(v_conv, v_base, v_ini);
  if v_limpo is null then return r; end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (v_conv, 'ia', 'saida_resaudacao_removida', jsonb_build_object('execucao_id', p_execucao), 'ok', 'public.agente_saida_segura');
  return r || jsonb_build_object('ok', false, 'soft_only', true, 'texto_saneado', v_limpo,
    'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || '"resaudacao_removida"'::jsonb);
end;
$b$;
$f$;
  end if;
end $do$;
revoke all on function private.agente_saida_segura_pre_l1(uuid, text) from public, anon, authenticated;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  r jsonb := private.agente_saida_segura_pre_l1(p_execucao, p_texto);
  v_conv uuid; v_base text; v_novos text[];
begin
  select ex.conversation_id into v_conv from public.agente_execucoes ex where ex.id = p_execucao;
  if v_conv is null then return r; end if;
  -- confere o texto que de fato sairia (o original ou o saneado)
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then r ->> 'texto_saneado'
                 else p_texto end;
  v_novos := private.saida_travas_pagamento(v_conv, v_base);
  if coalesce(array_length(v_novos, 1), 0) = 0 then return r; end if;
  insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
  values (v_conv, 'ia', 'saida_trava_pagamento', jsonb_build_object('execucao_id', p_execucao, 'motivos', to_jsonb(v_novos)), 'bloqueado', 'public.agente_saida_segura');
  -- bloqueio duro: o rascunho volta para o modelo reescrever com os motivos
  return r || jsonb_build_object('ok', false, 'soft_only', false, 'texto_saneado', null,
    'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || to_jsonb(v_novos));
end;
$function$;
