-- Lote 4 do plano de dezembro: opções do fornecedor com preço de venda do banco e alerta de sessão caída.
-- Roda como service role (ou postgres) e desfaz tudo no fim. Não chama o Gemini nem a VPS.
begin;
do $$
declare r jsonb; a jsonb; n int;
begin
  -- 1) Preço de venda do acabamento: 3x o custo terminando em ,90, acima do custo e de custo x 1,5
  if private.origem_acabamento_venda(70) <> 210.90 then raise exception 'venda de 70 deveria ser 210,90: %', private.origem_acabamento_venda(70); end if;
  if private.origem_acabamento_venda(0.5) <= 0.75 then raise exception 'venda abaixo de custo x 1,5'; end if;
  if not private.origem_acabamento_padrao('Corte reto') then raise exception 'corte reto é padrão (já incluso)'; end if;

  -- 2) Leitura conferida simulada (custo 70 no 1º lote, 30 por lote adicional, +2 dias)
  insert into public.origem_consultas (sku, caminho, status, custo_catalogo, detalhe)
  select c.sku, 'teste-lote4', 'confere', c.preco_base_custo,
         jsonb_build_object('quantidades', jsonb_build_array(1000), 'ficha', jsonb_build_object('Tamanho final', '9 x 5 cm'),
           'acabamentos', jsonb_build_array(
             jsonb_build_object('nome', 'FACA TESTE', 'valor', 70, 'subseq', 30, 'dias', 2),
             jsonb_build_object('nome', 'CORTE RETO', 'valor', 0, 'subseq', 0, 'dias', 0),
             jsonb_build_object('nome', 'ATENÇÃO - aviso', 'valor', 0, 'subseq', 0, 'dias', 0)))
    from public.catalogo c where c.sku = 'CV4X41000C';
  if not found then raise notice 'SKU CV4X41000C ausente: pulando blocos 2 e 3'; else
    r := public.origem_opcoes('CV4X41000C', 1000, 1);
    if not (r ->> 'ok')::boolean then raise exception 'origem_opcoes deveria achar a leitura: %', r; end if;
    if r::text ~* 'custo|"valor"|subseq' then raise exception 'origem_opcoes vazou custo: %', r; end if;
    if r::text ilike '%atenção%' then raise exception 'aviso da página virou acabamento: %', r; end if;
    select x into a from jsonb_array_elements(r -> 'acabamentos') x where x ->> 'nome' ilike 'faca%';
    if (a ->> 'preco_venda')::numeric <> 210.90 or (a ->> 'dias_adicionais')::int <> 2 then raise exception 'faca 1000 un deveria ser 210,90 e +2 dias: %', a; end if;
    -- 2000 unidades = 2 lotes: custo 100 -> venda 300,90
    r := public.origem_opcoes('CV4X41000C', 2000, 1);
    select x into a from jsonb_array_elements(r -> 'acabamentos') x where x ->> 'nome' ilike 'faca%';
    if (a ->> 'preco_venda')::numeric <> 300.90 then raise exception 'faca 2000 un deveria ser 300,90: %', a; end if;
  end if;

  -- 3) SKU inexistente não inventa opção
  r := public.origem_opcoes('SKUQUENAOEXISTEL4', 1000, 6);
  if (r ->> 'ok')::boolean or r ->> 'motivo' <> 'sku_inexistente' then raise exception 'SKU inexistente deveria dar sku_inexistente: %', r; end if;

  -- 4) Queda de sessão: na 3ª falha sai alerta alto na categoria origem_fornecedor; ao voltar, aviso baixo
  update public.origem_sessao set logado = true, falhas_seguidas = 0 where id = true;
  perform public.origem_sessao_registrar((select valor from public.app_segredos where chave = 'origem_sessao_token'), false, 'teste lote4');
  perform public.origem_sessao_registrar((select valor from public.app_segredos where chave = 'origem_sessao_token'), false, 'teste lote4');
  perform public.origem_sessao_registrar((select valor from public.app_segredos where chave = 'origem_sessao_token'), false, 'teste lote4');
  select count(*) into n from public.alertas where tipo = 'origem_sessao_expirada' and criado_em > now() - interval '1 minute';
  if n < 1 then raise exception 'sessão caída deveria gerar alerta ao dono'; end if;
  if private.alerta_categoria('origem_sessao_expirada') <> 'origem_fornecedor' then raise exception 'categoria errada'; end if;
  raise notice 'Lote 4: OK';
end $$;
rollback;
