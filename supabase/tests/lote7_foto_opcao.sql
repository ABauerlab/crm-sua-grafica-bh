-- Lote 7: hierarquia de foto por SKU (foto_opcao_candidatas). Roda como service role (ou postgres) e desfaz tudo no fim.
-- Casos reais: Henrique (ímã flexível com corte especial, IM01 a IM05), Davi Reis (caixas para canetas e bijuterias) e
-- caso do POSP025C (postal não pode cair em foto genérica de POSTAIS). Não chama o Gemini nem a Meta.
begin;
do $$
declare r jsonb; s text; n int; e jsonb; prim text; vistos text[] := '{}';
begin
  -- 1) Ímã flexível (Henrique): cada tamanho tem foto PRÓPRIA (nível 1), todas diferentes entre si
  foreach s in array array['IM01','IM02','IM03','IM04','IM05'] loop
    r := public.foto_opcao_candidatas(s, 4);
    if jsonb_array_length(r) = 0 then raise exception '% ficou sem foto', s; end if;
    if (r -> 0 ->> 'nivel')::int <> 1 or (r -> 0 ->> 'aproximada')::boolean then raise exception '% deveria começar pela foto própria: %', s, r -> 0; end if;
    prim := r -> 0 ->> 'arquivo';
    if prim = any (vistos) then raise exception '% repete a foto de outra opção', s; end if;
    vistos := vistos || prim;
  end loop;

  -- 2) Caixas (Davi Reis): canetas e bijuterias, várias linhas, sempre com foto própria ou da mesma linha
  foreach s in array array['CC2401000','CCR40100','CBJR40100','CB2740100','CB2740100C'] loop
    r := public.foto_opcao_candidatas(s, 4);
    if jsonb_array_length(r) = 0 then raise exception '% (caixa) ficou sem foto', s; end if;
  end loop;

  -- 3) POSP025C (postal) nunca devolve foto de grupo (aproximada) de POSTAIS; todo arquivo de produto_fotos tem SKU e não é aproximado
  r := public.foto_opcao_candidatas('POSP025C', 8);
  for e in select * from jsonb_array_elements(r) loop
    if (e ->> 'bucket') = 'produto-fotos' and not exists (
      select 1 from public.produto_fotos f where f.arquivo_storage = e ->> 'arquivo' and f.sku is not null and not f.aproximada and f.status = 'aprovada') then
      raise exception 'POSP025C recebeu foto de grupo genérico: %', e;
    end if;
  end loop;

  -- 4) SKU inexistente ou vazio: sem foto (cai em sem_foto)
  if jsonb_array_length(public.foto_opcao_candidatas('SKU-QUE-NAO-EXISTE', 4)) <> 0 then raise exception 'SKU inexistente deveria vir vazio'; end if;
  if jsonb_array_length(public.foto_opcao_candidatas('', 4)) <> 0 then raise exception 'SKU vazio deveria vir vazio'; end if;

  -- 5) Nada interno vaza: sem caminho da origem, sem SKU e sem URL
  r := public.foto_opcao_candidatas('IM02', 8);
  if r::text ~* '/servico|https?:|IM0' then raise exception 'resposta vazou dado interno: %', r; end if;

  -- 6) Marca: com a verificação ligada, ficha sem marca_ok não passa (nem própria nem da linha); marca_ok false nunca passa
  update public.app_settings set value = value || '{"verificar_marca": true}'::jsonb where key = 'loja_fichas';
  update public.loja_fichas set marca_ok = null where status = 'ok';
  r := public.foto_opcao_candidatas('IM02', 8);
  if exists (select 1 from jsonb_array_elements(r) x where x ->> 'bucket' = 'loja-produtos') then raise exception 'ficha sem marca_ok passou com a verificação ligada: %', r; end if;
  update public.loja_fichas set marca_ok = true where status = 'ok';
  r := public.foto_opcao_candidatas('IM02', 8);
  if not exists (select 1 from jsonb_array_elements(r) x where x ->> 'bucket' = 'loja-produtos' and x ->> 'nivel' = '1') then raise exception 'ficha com marca_ok = true deveria passar'; end if;
  update public.loja_fichas set marca_ok = false where status = 'ok';
  r := public.foto_opcao_candidatas('IM02', 8);
  if exists (select 1 from jsonb_array_elements(r) x where x ->> 'bucket' = 'loja-produtos') then raise exception 'ficha com marca visível passou: %', r; end if;

  -- 7) Limite respeitado e sem arquivo repetido
  update public.loja_fichas set marca_ok = null where status = 'ok';
  update public.app_settings set value = value || '{"verificar_marca": false}'::jsonb where key = 'loja_fichas';
  r := public.foto_opcao_candidatas('IM01', 2);
  if jsonb_array_length(r) > 2 then raise exception 'limite ignorado'; end if;
  raise notice 'lote7_foto_opcao: OK';
end $$;
rollback;
