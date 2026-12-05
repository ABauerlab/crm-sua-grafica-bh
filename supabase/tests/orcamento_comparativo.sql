-- Orçamento comparativo (05/12/2026): 2 opções x 3 tiragens, trava do link, escolha e regressão do orçamento padrão.
-- Roda contra produção sem deixar rastro (begin/rollback, contato de teste). Sem Gemini, sem Meta, sem Mercado Pago.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

-- 3 tiragens reais (mesmo produto, quantidades diferentes) que passam na regra oficial, de um grupo diferente de p_fora
create or replace function pg_temp.tiragens(p_fora text) returns jsonb language plpgsql as $$
declare g text; v jsonb;
begin
  for g in select c.grupo_produto from public.catalogo c
            where c.active and c.vendavel and c.grupo_produto is not null and c.grupo_produto is distinct from p_fora
            group by c.grupo_produto having count(distinct c.quantidade) >= 3 order by c.grupo_produto loop
    select jsonb_agg(jsonb_build_object('sku', x.sku, 'quantidade', 1) order by x.quantidade) into v from (
      select distinct on (c.quantidade) c.sku, c.quantidade from public.catalogo c
       where c.grupo_produto = g and c.active and c.vendavel
         and coalesce((private.orcamento_cenario_calcular(c.sku, 1) ->> 'ok')::boolean, false)
       order by c.quantidade, c.sku) x;
    if jsonb_array_length(coalesce(v, '[]')) >= 3 then
      return jsonb_build_object('grupo', g, 'tiragens', (select jsonb_agg(e) from (select e from jsonb_array_elements(v) e limit 3) y));
    end if;
  end loop;
  return null;
end $$;

do $$
declare
  v_ct uuid; v_cv uuid; o1 jsonb; o2 jsonb; r jsonb; v_orc uuid; v_doc jsonb; v_cen uuid; v_pad record; v_n int;
  v_err text; v_min numeric; v_max numeric; v_lb numeric;
begin
  insert into public.contacts (wa_id, name, tags, is_teste)
  values ('550000008' || floor(random() * 1e6)::text, 'Teste Comparativo', array['teste'], true) returning id into v_ct;
  insert into public.conversations (contact_id, ai_handled) values (v_ct, false) returning id into v_cv;

  o1 := pg_temp.tiragens(null);
  o2 := pg_temp.tiragens(o1 ->> 'grupo');
  perform pg_temp.chk(o1 is not null and o2 is not null, 'catálogo tem 2 produtos com 3 tiragens válidas');

  -- 1. criação: 2 opções x 3 tiragens
  r := public.orcamento_comparativo_salvar(v_ct, jsonb_build_array(
         jsonb_build_object('titulo', 'Opção A', 'recomendada', true, 'tiragens', o1 -> 'tiragens'),
         jsonb_build_object('titulo', 'Opção B', 'tiragens', o2 -> 'tiragens')));
  v_orc := (r ->> 'orcamento_id')::uuid;
  perform pg_temp.chk((r ->> 'ok')::boolean and (r ->> 'cenarios')::int = 6 and (r ->> 'opcoes')::int = 2, 'cria comparativo com 2 opções x 3 tiragens');
  perform pg_temp.chk((select modo = 'comparativo' and status = 'rascunho' and total = 0 and subtotal = 0 and order_id is null and conversation_id = v_cv
                         from public.orcamentos where id = v_orc), 'comparativo nasce em rascunho, total 0 e sem pedido');
  perform pg_temp.chk((select count(*) from public.orcamento_cenarios where orcamento_id = v_orc) = 6, '6 cenários gravados');
  perform pg_temp.chk(not exists (select 1 from public.orcamento_itens where orcamento_id = v_orc), 'nenhum item somado no comparativo');
  -- cada cenário pela regra oficial e com lucro mínimo
  perform pg_temp.chk(not exists (
      select 1 from public.orcamento_cenarios c, lateral (select public.calcular_preco(c.sku, c.quantidade, '{}'::jsonb) p) x
       where c.orcamento_id = v_orc and (abs((x.p ->> 'preco_total')::numeric - c.preco_total) > 0.005 or c.preco_total < (x.p ->> 'piso')::numeric)),
    'cenários com o preço de calcular_preco e acima do piso');
  select min(lucro_bruto) into v_lb from public.orcamento_cenarios where orcamento_id = v_orc;
  perform pg_temp.chk(v_lb >= (select lucro_bruto_minimo from public.parametros_comerciais where id = 1) - 0.005, 'todo cenário com lucro bruto >= R$ 65');
  perform pg_temp.chk((select count(*) filter (where recomendada) from public.orcamento_cenarios where orcamento_id = v_orc) = 3, 'opção recomendada marcada');

  -- SKU inexistente é recusado com mensagem clara
  begin
    perform public.orcamento_comparativo_salvar(v_ct, '[{"titulo":"X","tiragens":[{"sku":"NAO-EXISTE-123"}]}]'::jsonb);
    v_err := null;
  exception when others then v_err := sqlerrm; end;
  perform pg_temp.chk(v_err like 'Cenários recusados%SKU não existe%', 'SKU inexistente recusado');

  -- 2. documento: modo, opções agrupadas, sem total somado, sem custo
  v_doc := public.orcamento_documento(v_orc);
  perform pg_temp.chk(v_doc ->> 'modo' = 'comparativo' and jsonb_array_length(v_doc -> 'opcoes') = 2, 'documento traz modo e 2 opções');
  perform pg_temp.chk((select bool_and(jsonb_array_length(e -> 'tiragens') = 3) from jsonb_array_elements(v_doc -> 'opcoes') e), 'cada opção com 3 tiragens');
  perform pg_temp.chk((v_doc ->> 'total')::numeric = 0 and jsonb_array_length(v_doc -> 'itens') = 0, 'documento não soma cenários');
  perform pg_temp.chk(v_doc::text !~* '(custo|lucro|piso|margem)', 'documento sem custo, lucro, piso nem margem');
  perform pg_temp.chk((v_doc -> 'opcoes' -> 0 ->> 'recomendada')::boolean, 'opção recomendada no documento');
  select min(preco_total), max(preco_total) into v_min, v_max from public.orcamento_cenarios where orcamento_id = v_orc;
  perform pg_temp.chk((v_doc -> 'faixa' ->> 'min')::numeric = v_min and (v_doc -> 'faixa' ->> 'max')::numeric = v_max, 'faixa "a partir de" correta');
  perform pg_temp.chk(v_doc ->> 'hash' = (public.orcamento_documento(v_orc) ->> 'hash'), 'hash estável');

  -- 3. bloqueios enquanto comparativo
  r := public.orcamento_link_permitido(v_orc);
  perform pg_temp.chk(not (r ->> 'permitido')::boolean and r ->> 'motivo' = 'orcamento_comparativo'
                      and r ->> 'mensagem' = 'Escolha uma opção do comparativo antes de gerar o link de pagamento.', 'orcamento_link_permitido bloqueia comparativo');
  r := public.preparar_link_pagamento(v_orc);
  perform pg_temp.chk(not (r ->> 'ok')::boolean and r ->> 'motivo' = 'orcamento_comparativo', 'preparar_link_pagamento bloqueia comparativo');
  r := public.orcamento_marcar_enviado(v_orc);
  perform pg_temp.chk((r ->> 'ok')::boolean and (select status = 'rascunho' and order_id is null from public.orcamentos where id = v_orc), 'marcar enviado não cria pedido nem muda status');
  begin
    update public.orcamentos set status = 'enviado' where id = v_orc;
    v_err := null;
  exception when others then v_err := sqlerrm; end;
  perform pg_temp.chk(v_err = 'Escolha uma opção do comparativo antes de gerar o link de pagamento.', 'banco recusa comparativo como enviado');
  perform pg_temp.chk((public.orcamento_validar_margem(v_orc) ->> 'status') = 'ok', 'trava de lucro aprova o comparativo válido');

  -- edição (recalcular) mantém o mesmo número
  r := public.orcamento_comparativo_salvar(v_ct, jsonb_build_array(
         jsonb_build_object('titulo', 'Opção A', 'recomendada', true, 'tiragens', o1 -> 'tiragens'),
         jsonb_build_object('titulo', 'Opção B', 'tiragens', o2 -> 'tiragens')), v_orc);
  perform pg_temp.chk((r ->> 'orcamento_id')::uuid = v_orc and (r ->> 'cenarios')::int = 6, 'recalcular reaproveita o orçamento');

  -- 4. escolha: vira padrão com 1 item, total = cenário, lucro >= mínimo, link liberado
  update public.orcamentos set pdf_enviado_em = now() - interval '5 minutes' where id = v_orc; -- comparativo já enviado ao cliente
  select id into v_cen from public.orcamento_cenarios where orcamento_id = v_orc and grupo_opcao = 2 and ordem = 2;
  r := public.orcamento_comparativo_escolher(v_orc, v_cen);
  perform pg_temp.chk((r ->> 'ok')::boolean and r ->> 'modo' = 'padrao', 'escolher converte para padrão');
  perform pg_temp.chk((select o.total = c.preco_total and o.subtotal = c.preco_total
                         from public.orcamentos o join public.orcamento_cenarios c on c.id = v_cen where o.id = v_orc), 'total = valor do cenário escolhido');
  perform pg_temp.chk((select count(*) from public.orcamento_itens i join public.orcamento_cenarios c on c.id = v_cen
                        where i.orcamento_id = v_orc and i.sku = c.sku and i.quantidade = c.quantidade) = 1
                      and (select count(*) from public.orcamento_itens where orcamento_id = v_orc) = 1, 'cenário promovido para orcamento_itens');
  perform pg_temp.chk((public.validar_margem(v_orc) ->> 'status') = 'ok', 'validar_margem ok depois da escolha');
  perform pg_temp.chk((select (private.orcamento_financeiro(v_orc) ->> 'receita_itens_liquida')::numeric - (private.orcamento_financeiro(v_orc) ->> 'custo')::numeric
                         >= (select lucro_bruto_minimo from public.parametros_comerciais where id = 1) - 0.005), 'lucro bruto do pedido >= R$ 65');
  perform pg_temp.chk((select lucro_liquido is not null and custo_total is not null and data_prevista is not null from public.orcamentos where id = v_orc), 'lucro, custo e data prevista recalculados');
  perform pg_temp.chk((select escolhido_em is not null from public.orcamento_cenarios where id = v_cen)
                      and (select count(*) from public.orcamento_cenarios where orcamento_id = v_orc and escolhido_em is not null) = 1, 'cenário marcado como escolhido');
  perform pg_temp.chk((select pdf_enviado_em is null and comparativo_enviado_em is not null from public.orcamentos where id = v_orc), 'PDF final volta a ser exigido; envio do comparativo guardado');
  r := public.orcamento_link_permitido(v_orc);
  perform pg_temp.chk((r ->> 'permitido')::boolean, 'link liberado depois da escolha');
  r := public.orcamento_marcar_enviado(v_orc);
  perform pg_temp.chk((r ->> 'ok')::boolean and (select status = 'enviado' and order_id is not null from public.orcamentos where id = v_orc), 'fluxo normal: enviado cria o pedido');
  update public.orcamentos set pdf_enviado_em = now() where id = v_orc;
  r := public.preparar_link_pagamento(v_orc);
  perform pg_temp.chk((r ->> 'ok')::boolean and (r ->> 'total')::numeric = (select preco_total from public.orcamento_cenarios where id = v_cen), 'preparar_link_pagamento libera com o valor do cenário');
  begin
    perform public.orcamento_comparativo_escolher(v_orc, v_cen);
    v_err := null;
  exception when others then v_err := sqlerrm; end;
  perform pg_temp.chk(v_err is not null, 'não escolhe de novo depois de convertido');

  -- 5. regressão: orçamento padrão (como os antigos, inclusive com alternativas) não muda
  select id into v_pad from public.orcamentos where modo = 'padrao' and status in ('enviado', 'pago') and alternativas is not null order by criado_em desc limit 1;
  if v_pad.id is not null then
    v_doc := public.orcamento_documento(v_pad.id);
    perform pg_temp.chk(v_doc ->> 'modo' = 'padrao' and v_doc ->> 'hash' = (public.orcamento_documento_pre_comp(v_pad.id) ->> 'hash')
                        and v_doc -> 'alternativas' is not null and jsonb_typeof(v_doc -> 'alternativas') = 'array', 'orçamento antigo com alternativas: mesmo documento e hash');
  end if;
  perform pg_temp.chk(not exists (select 1 from public.orcamentos where criado_em < now() - interval '1 hour' and modo <> 'padrao'), 'nenhum orçamento histórico virou comparativo');

  -- permissões
  perform pg_temp.chk(not has_function_privilege('anon', 'public.orcamento_comparativo_salvar(uuid,jsonb,uuid)', 'execute'), 'anon não cria comparativo');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.orcamento_comparativo_escolher(uuid,uuid)', 'execute'), 'anon não escolhe cenário');
  perform pg_temp.chk(not has_function_privilege('authenticated', 'public.orcamento_link_permitido(uuid)', 'execute'), 'authenticated não chama a trava do link');
  perform pg_temp.chk(not has_table_privilege('authenticated', 'public.orcamento_cenarios', 'insert'), 'front não grava cenário direto');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ', ') filter (where not ok)
  end as resultado
from _t;
rollback;
