-- Lote 8 do plano de dezembro: PDF do orçamento com Ref./SKU e prazo do acabamento somado na data final.
-- Roda como service role (ou postgres) e desfaz tudo no fim. Não chama o Gemini, a VPS nem o Gotenberg.
begin;
do $$
declare
  v_contato uuid; r jsonb; d jsonb; v_orc uuid; pz jsonb; v_esperada date; v_txt text; it jsonb; n int;
begin
  -- 1) Frase de prazo: troca só a data final, mantém o começo
  v_txt := private.prazo_frase_data('se pagar e mandar a arte até 10h30 de sexta, dia 4, fica pronto na quinta, dia 10', date '2026-12-14');
  if v_txt <> 'se pagar e mandar a arte até 10h30 de sexta, dia 4, fica pronto na segunda, dia 14' then raise exception 'frase errada: %', v_txt; end if;
  if private.prazo_frase_data('fica pronto na quinta, dia 10', date '2026-12-12') <> 'fica pronto no sábado, dia 12' then raise exception 'no/na errado'; end if;
  if private.prazo_frase_data(null, date '2026-12-14') <> 'fica pronto na segunda, dia 14' then raise exception 'frase nula'; end if;

  insert into public.contacts (wa_id, name) values ('550000000000801', 'Teste Lote 8') returning id into v_contato;

  -- 2) Orçamento com acabamento que soma 2 dias úteis (leitura conferida simulada, como no Lote 4)
  insert into public.origem_consultas (sku, caminho, status, custo_catalogo, detalhe)
  select c.sku, 'teste-lote8', 'confere', c.preco_base_custo,
         jsonb_build_object('quantidades', jsonb_build_array(1000), 'ficha', jsonb_build_object('Tamanho final', '9 x 5 cm'),
           'acabamentos', jsonb_build_array(jsonb_build_object('nome', 'FACA TESTE', 'valor', 70, 'subseq', 30, 'dias', 2)))
    from public.catalogo c where c.sku = 'CV4X41000C';
  if not found then raise notice 'SKU CV4X41000C ausente: pulando o bloco do acabamento'; else
    r := public.montar_orcamento(v_contato, jsonb_build_array(jsonb_build_object('sku', 'CV4X41000C', 'quantidade', 1000, 'acabamento', 'FACA TESTE')),
                                 jsonb_build_object('teste', true, 'arte', 'cliente'));
    if r::text like '%dia útil do acabamento%' then raise exception 'frase antiga "(+ N dia útil do acabamento)" voltou: %', r; end if;
    select id into v_orc from public.orcamentos where contact_id = v_contato order by criado_em desc limit 1;
    if v_orc is null then raise exception 'montar_orcamento não criou orçamento: %', r; end if;
    if (select max(acabamento_dias_adicionais) from public.orcamento_itens where orcamento_id = v_orc) <> 2 then
      raise exception 'acabamento sem os 2 dias: %', r;
    end if;
    pz := public.calcular_prazo('CV4X41000C', now(), false);
    v_esperada := public.add_business_days((pz ->> 'data_pronto')::date, 2);
    if (select data_prevista from public.orcamentos where id = v_orc) <> v_esperada then raise exception 'data do orçamento sem os dias do acabamento'; end if;

    d := public.orcamento_documento(v_orc);
    if (d ->> 'data_prevista')::date <> v_esperada then raise exception 'PDF com data antiga: % (esperada %)', d ->> 'data_prevista', v_esperada; end if;
    if d ->> 'prazo_frase' like '%(+%' or d ->> 'prazo_frase' not like '%' || extract(day from v_esperada)::int then raise exception 'frase do PDF errada: %', d ->> 'prazo_frase'; end if;
    if d -> 'itens' -> 0 ->> 'sku' is distinct from 'CV4X41000C' then raise exception 'PDF sem Ref./SKU na linha: %', d -> 'itens'; end if;
    if d::text ~* '"(custo|piso|piso_duro|margem[a-z_]*|lucro[a-z_]*|fornecedor)"' then raise exception 'documento com dado interno: %', d; end if;

    -- 3) Linha consolidada (itens_exibicao) recebe os SKUs das linhas internas
    update public.orcamentos set itens_exibicao = jsonb_build_array(
      jsonb_build_object('descricao', (select descricao from public.orcamento_itens where orcamento_id = v_orc limit 1), 'especificacao', 'outra spec',
                         'quantidade', 1000, 'valor_unitario', subtotal / 1000, 'valor_total', subtotal))
     where id = v_orc;
    d := public.orcamento_documento(v_orc);
    if d -> 'itens' -> 0 ->> 'sku' is distinct from 'CV4X41000C' then raise exception 'linha consolidada sem SKU: %', d -> 'itens'; end if;
  end if;

  -- 4) Sem acabamento a data continua a de calcular_prazo
  select sku into v_txt from public.catalogo c where c.vendavel and c.sku <> 'CV4X41000C' and c.preco_venda > 0 and c.quantidade = 1
     and exists (select 1 from public.products p where p.code = c.sku and p.active and p.lead_days is not null) limit 1;
  if v_txt is not null then
    r := public.montar_orcamento(v_contato, jsonb_build_array(jsonb_build_object('sku', v_txt, 'quantidade', 1)), jsonb_build_object('teste', true, 'arte', 'cliente'));
    select id into v_orc from public.orcamentos where contact_id = v_contato order by criado_em desc limit 1;
    if (select coalesce(max(acabamento_dias_adicionais), 0) from public.orcamento_itens where orcamento_id = v_orc) = 0 then
      d := public.orcamento_documento(v_orc);
      if (d ->> 'data_prevista')::date is distinct from (public.calcular_prazo(v_txt, now(), false) ->> 'data_pronto')::date then
        raise exception 'sem acabamento a data mudou: %', d ->> 'data_prevista';
      end if;
    end if;
  end if;

  -- 5) Permissões: as funções novas não ficam para anon/authenticated
  select count(*) into n from pg_proc p join pg_namespace s on s.oid = p.pronamespace
   where s.nspname = 'private' and p.proname in ('prazo_frase_data', 'orcamento_skus_da_linha')
     and (has_function_privilege('anon', p.oid, 'execute') or has_function_privilege('authenticated', p.oid, 'execute'));
  if n > 0 then raise exception 'função nova exposta'; end if;
  raise notice 'Lote 8: OK';
end $$;
rollback;

-- Bloco 2: pedido manual + arte em uma ação, sempre no mesmo /pagar/<checkout_token> (roda como o dono logado)
begin;
do $$
declare v_c uuid; v_o uuid; v_o2 uuid; v_tok text; r jsonb; p jsonb; v_sku text := 'CV4X41000C'; v_n int; v_st text; v_orc text; v_dono uuid;
begin
  select pf.id into v_dono from public.profiles pf join auth.users u on u.id = pf.id
   where lower(u.email) = lower((select value ->> 'email' from public.app_settings where key = 'owner')) limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_dono, 'role', 'authenticated')::text, true);
  insert into public.contacts (wa_id, name) values ('550000000000802', 'Teste Lote 8 arte') returning id into v_c;
  insert into public.orders (contact_id, title, stage, teste) values (v_c, 'Pedido manual teste', 'novo', true) returning id, checkout_token into v_o, v_tok;
  p := public.calcular_preco(v_sku, 1, '{}'::jsonb);
  insert into public.order_items (order_id, code, description, qty, unit_cost, unit_price)
    select v_o, v_sku, c.descricao, 1, c.custo, (p ->> 'preco_total')::numeric from public.catalogo c where c.sku = v_sku;
  r := public.arte_previa_publicar(v_o, jsonb_build_array(jsonb_build_object('path', v_o::text || '/x-p1.jpg')), v_o::text || '/arte-x.pdf', 'arte.pdf');
  if not (r ->> 'ok')::boolean then raise exception 'publicar falhou: %', r; end if;
  if r ->> 'token' <> v_tok then raise exception 'token novo: % <> %', r ->> 'token', v_tok; end if;
  select stage, checkout_token into v_st, v_orc from public.orders where id = v_o;
  if v_st <> 'aguardando_pagamento' or v_orc <> v_tok then raise exception 'etapa/token: % %', v_st, v_orc; end if;
  select string_agg(status, ',') into v_orc from public.orcamentos where order_id = v_o;
  if v_orc is distinct from 'enviado' then raise exception 'orçamento do pedido (trava de lucro): %', v_orc; end if;
  r := public.arte_previa_publicar(v_o, jsonb_build_array(jsonb_build_object('path', v_o::text || '/y-p1.jpg')), v_o::text || '/arte-y.pdf', 'arte2.pdf');
  if (r ->> 'versao')::int <> 2 or r ->> 'token' <> v_tok then raise exception 'v2 com outro link: %', r; end if;
  select count(*) into v_n from public.orders where contact_id = v_c;
  if v_n <> 1 then raise exception 'pedido duplicado: %', v_n; end if;
  insert into public.orders (contact_id, title, stage, teste) values (v_c, 'Vazio', 'novo', true) returning id into v_o2;
  r := public.arte_previa_publicar(v_o2, jsonb_build_array(jsonb_build_object('path', v_o2::text || '/z.jpg')), v_o2::text || '/a.pdf', 'a.pdf');
  if r ->> 'erro' <> 'sem_itens' then raise exception 'sem itens deveria recusar: %', r; end if;
  raise notice 'Lote 8 (arte no mesmo link): OK';
end $$;
rollback;
