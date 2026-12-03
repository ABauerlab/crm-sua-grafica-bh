-- Lote Extra 1 (03/12/2026): catálogo enriquecido + cultura "proibido perder venda" + João Victor.
-- Roda como service role (ou postgres) e desfaz tudo no fim. Não chama o Gemini.
begin;
select set_config('request.jwt.claims', '{"role":"service_role"}', true);
do $$
declare r jsonb; n int; v_conv uuid; v_ct uuid; v_msg uuid; v_orc uuid; v_cond jsonb; v_custo numeric; v_total numeric;
begin
  -- 1) Nome do fornecedor em nenhum dado novo (mesmo padrão do teste do repositório)
  select count(*) into n from (
    select descricao t from public.catalogo union all select titulo from public.ecommerce_products
    union all select nome from public.kits_comerciais union all select coalesce(palavras_chave, '') from public.kits_comerciais
    union all select termo || ' ' || categoria from public.termos_categoria union all select rotulo || ' ' || orientacao from public.pivos_tecnicos
    union all select coalesce(formato_popular, '') || ' ' || array_to_string(tags, ' ') || ' ' || coalesce(cores_traduzido, '') from public.catalogo_uso
    union all select canonico || ' ' || coalesce(nota, '') from public.sinonimos_canonicos) z
   where z.t ~* 'z[._*-]{0,2}[a4@][._*-]{0,2}p(?!pier)';
  if n > 0 then raise exception 'nome do fornecedor apareceu em % linha(s)', n; end if;

  -- 2) Nenhum SKU ativo e vendável abaixo do piso (custo x 1,5 e custo + lucro bruto mínimo)
  select count(*) into n from public.catalogo c, public.parametros_comerciais p
   where p.id = 1 and c.active and c.vendavel and c.custo is not null and c.preco_venda is not null
     and c.preco_venda < greatest(c.custo * p.multiplicador_piso, c.custo + p.lucro_bruto_minimo) - 0.01;
  if n > 0 then raise exception '% SKU(s) abaixo do piso', n; end if;

  -- 3) Campos de frete intactos em relação ao backup do lote (quando o backup existir)
  if to_regclass('private.bkp_lx1_catalogo') is not null then
    execute $q$select count(*) from public.catalogo c join private.bkp_lx1_catalogo b using (sku)
      where c.peso_g is distinct from b.peso_g or c.peso_frete_kg is distinct from b.peso_frete_kg or c.tipo_embalagem is distinct from b.tipo_embalagem
         or c.embalagem_cm is distinct from b.embalagem_cm or c.cabe_na_bike is distinct from b.cabe_na_bike or c.active is distinct from b.active$q$ into n;
    if n > 0 then raise exception '% SKU(s) perderam campo de frete ou status', n; end if;
  end if;
  if to_regclass('private.bkp_lx1_ecommerce_products') is not null then
    execute $q$select count(*) from public.ecommerce_products e join private.bkp_lx1_ecommerce_products b on b.sku = e.sku
      where e.sku_slug is distinct from b.sku_slug or e.titulo is distinct from b.titulo or e.categoria is distinct from b.categoria
         or e.fotos is distinct from b.fotos or e.ativo is distinct from b.ativo or e.oculto is distinct from b.oculto or e.preco < b.preco$q$ into n;
    if n > 0 then raise exception '% produto(s) da loja mudaram slug, foto, categoria, status ou baixaram preço', n; end if;
  end if;

  -- 4) Campeões intactos e CVL1000 ativo (anomalia de tiragem não esconde)
  if not exists (select 1 from public.catalogo where sku = 'CVL1000' and active) then raise exception 'CVL1000 deveria seguir ativo'; end if;
  if (select preco_venda from public.catalogo where sku = 'SV1200') <> 131.99 then raise exception 'SV1200 (anúncio) mudou de preço'; end if;

  -- 5) Kits: 7 regras antigas intactas e todos os kits comerciais com lucro >= mínimo
  if (select count(*) from public.kits_agregados) <> 7 then raise exception 'kits_agregados deveria ter as 7 regras'; end if;
  select count(*) into n from public.kits_comerciais k where k.ativo and not coalesce((private.kit_comercial_avaliar(k.id) ->> 'ok')::boolean, false);
  if n > 0 then raise exception '% kit(s) ativo(s) com SKU inválido ou lucro abaixo do mínimo', n; end if;

  -- 6) Buscas novas
  r := public.buscar_produto('totem papelao chao', 1, '{}');
  if jsonb_array_length(r -> 'opcoes') = 0 or r::text !~* 'polionda' then raise exception 'totem de papelão deveria achar polionda: %', left(r::text, 300); end if;
  r := public.buscar_produto('cordao', 10, '{}');
  if coalesce(r ->> 'orientacao_quantidade', '') not like 'Fazemos sim as 10 unidades!%' then raise exception 'cordão 10 un deveria dizer Fazemos sim: %', r ->> 'orientacao_quantidade'; end if;
  r := public.buscar_produto('credencial evento 10x15', 5, '{}');
  if r -> 'pivos' is null then raise exception 'credencial 5 un deveria trazer o pivô em PS'; end if;
  r := public.buscar_produto('etiqueta que pode molhar freezer', 1000, '{}');
  if not coalesce((r -> 'restricao_uso' ->> 'atendida')::boolean, false) then raise exception 'etiqueta que molha deveria filtrar material resistente'; end if;
  r := public.buscar_produto('kit cracha e cordao', 50, '{}');
  if r -> 'kits_sugeridos' is null then raise exception 'kit crachá + cordão deveria sugerir kit pronto'; end if;
  r := public.buscar_produto('foguete espacial', 1, '{}');
  if coalesce(r ->> 'orientacao_sem_produto', '') not like 'NUNCA diga que não fazemos%' then raise exception 'busca vazia deveria orientar a nunca dizer não'; end if;
  if private.traduzir_especificacao('4x0', 30, '900 x 1000', 'POLIONDA') ~* 'papel fino' then raise exception 'polionda não é papel fino'; end if;

  -- 7) Quantidade abaixo do pacote: valor do pacote, unidades exatas no orçamento
  select c.contact_id into v_ct from public.conversations c
   where not exists (select 1 from public.agente_execucoes e where e.conversation_id = c.id and e.iniciado_em > now() - interval '48 hours')
   order by c.created_at desc limit 1;
  r := public.montar_orcamento(v_ct, '[{"sku":"CDD025","quantidade":1,"unidades":5}]'::jsonb);
  if r ->> 'status' = 'ok' then
    if (r -> 'itens' -> 0 ->> 'unidades')::int <> 5 then raise exception 'orçamento deveria registrar 5 unidades: %', r -> 'itens'; end if;
    if (public.orcamento_documento((r ->> 'orcamento_id')::uuid) -> 'itens' -> 0 ->> 'especificacao') not like '5 un.%' then raise exception 'PDF deveria mostrar 5 un.'; end if;
  end if;
  -- 8) Condição especial (G2) nunca abaixo do lucro mínimo, medido pelo custo do catálogo
  r := public.montar_orcamento(v_ct, '[{"sku":"ROLLUP001","quantidade":1}]'::jsonb);
  if r ->> 'status' = 'ok' then
    update public.orcamentos set status = 'enviado' where id = (r ->> 'orcamento_id')::uuid;
    v_cond := public.oferecer_condicao_especial((r ->> 'orcamento_id')::uuid, 'G2');
    v_orc := coalesce((v_cond ->> 'orcamento_id')::uuid, (r ->> 'orcamento_id')::uuid);
    select sum(c.custo * i.quantidade) into v_custo from public.orcamento_itens i join public.catalogo c on c.sku = i.sku where i.orcamento_id = v_orc;
    select total into v_total from public.orcamentos where id = v_orc;
    if v_total - v_custo < 65 - 0.01 then raise exception 'condição especial furou o lucro mínimo: total %, custo %', v_total, v_custo; end if;
  else
    raise notice 'montar_orcamento não ok (%), pulando o bloco 8', r ->> 'motivo';
  end if;

  -- 9) Cliente chamou o João Victor: alerta alto, orientação no contexto e pausa depois da resposta
  if not private.cliente_chamou_joao('quero falar com o João') or not private.cliente_chamou_joao('João Victor')
     or private.cliente_chamou_joao('o joão me indicou vcs') or private.cliente_chamou_joao('quanto fica o cartão?') then
    raise exception 'detector de "chamou o João" errado';
  end if;
  select c.id into v_conv from public.conversations c order by c.created_at desc limit 1;
  update public.conversations set ai_handled = true, needs_human = false where id = v_conv;
  insert into public.messages (conversation_id, direction, body) values (v_conv, 'in', 'quero falar com o João Victor') returning id into v_msg;
  r := public.agente_entrada(v_msg, true);
  if coalesce((r ->> 'processar')::boolean, false) then
    if not exists (select 1 from public.alertas where tipo = 'cliente_chamou_joao' and conversation_id = v_conv and gravidade = 'alta') then raise exception 'alerta cliente_chamou_joao não registrado'; end if;
    if public.agente_contexto(v_conv) ->> 'orientacao_joao' is null then raise exception 'contexto sem orientacao_joao'; end if;
    insert into public.messages (conversation_id, direction, body) values (v_conv, 'out', 'Claro! Vou passar pro João Victor.');
    if not (select needs_human from public.conversations where id = v_conv) then raise exception 'IA deveria pausar depois da resposta'; end if;
  end if;
  if private.alerta_categoria('cliente_chamou_joao') <> 'cliente_chamou_joao' then raise exception 'categoria do alerta errada'; end if;
  if not exists (select 1 from public.app_settings where key = 'notificacoes' and value -> 'tipos' ? 'cliente_chamou_joao') then raise exception 'preferência do alerta ausente'; end if;

  raise notice 'lote_extra1: ok';
end $$;
rollback;
