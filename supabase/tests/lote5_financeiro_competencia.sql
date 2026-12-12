-- Lote 5: financeiro por competência, retirada de sócio e gasto Meta real sem dupla contagem.
-- Tudo em 2031 (isolado dos dados reais) e desfeito com rollback.
begin;
do $$
declare v_admin uuid; r jsonb; a jsonb; n int;
begin
  select id into v_admin from public.profiles where role = 'admin' limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_admin, 'role', 'authenticated')::text, true);
  perform set_config('role', 'authenticated', true);

  -- gasto Meta real de dezembro de 2031 e um lançamento manual "Anúncios" do mesmo mês
  insert into public.ad_daily (ad_id, day, spend) values ('TESTE_L5', date '2031-12-05', 400.00), ('TESTE_L5', date '2031-12-06', 23.45);
  -- pró-labore pago em 30/11 e em 02/12 (competência de novembro nos dois), cadastrado como "despesa" (o banco converte)
  insert into public.financeiro_lancamentos (tipo, categoria, valor, data, origem) values ('despesa', 'Salários e pró-labore', 1000, date '2031-11-30', 'manual');
  insert into public.financeiro_lancamentos (tipo, categoria, valor, data, competencia, origem) values ('despesa', 'Salários e pró-labore', 1000, date '2031-12-02', date '2031-11-15', 'manual');
  insert into public.financeiro_lancamentos (tipo, categoria, valor, data, origem) values ('despesa', 'Anúncios', 180.68, date '2031-12-07', 'manual');
  insert into public.financeiro_lancamentos (tipo, categoria, valor, data, origem) values ('despesa', 'Outros', 100, date '2031-12-10', 'manual');
  insert into public.financeiro_lancamentos (tipo, categoria, valor, data, origem) values ('receita', 'Venda no balcão', 300, date '2031-12-11', 'manual');
  -- mês sem gasto real: o lançamento manual de Anúncios continua valendo
  insert into public.financeiro_lancamentos (tipo, categoria, valor, data, origem) values ('despesa', 'Anúncios', 50, date '2031-10-15', 'manual');

  -- 1) o banco converte pró-labore em retirada e normaliza a competência
  select count(*) into n from public.financeiro_lancamentos where tipo = 'retirada_socio' and categoria = 'Pró-labore' and competencia = date '2031-11-01' and data between '2031-11-30' and '2031-12-02';
  if n <> 2 then raise exception 'pro-labore nao virou retirada com competencia de novembro (%)', n; end if;

  -- 2) competência: novembro tem as 2 retiradas, dezembro nenhuma
  r := public.financeiro_resumo(date '2031-11-01', date '2031-11-30', 'competencia');
  if (r ->> 'retiradas')::numeric <> 2000 then raise exception 'competencia nov: retiradas %', r ->> 'retiradas'; end if;
  if (r ->> 'lucro_operacional')::numeric <> 0 then raise exception 'competencia nov: lucro operacional % (retirada nao e despesa)', r ->> 'lucro_operacional'; end if;
  if (r ->> 'resultado_apos_retiradas')::numeric <> -2000 then raise exception 'competencia nov: apos retiradas %', r ->> 'resultado_apos_retiradas'; end if;
  r := public.financeiro_resumo(date '2031-12-01', date '2031-12-31', 'competencia');
  if (r ->> 'retiradas')::numeric <> 0 then raise exception 'competencia dez: retiradas %', r ->> 'retiradas'; end if;

  -- 3) caixa: 30/11 cai em novembro e 02/12 em dezembro
  r := public.financeiro_resumo(date '2031-11-01', date '2031-11-30', 'caixa');
  if (r ->> 'retiradas')::numeric <> 1000 then raise exception 'caixa nov: retiradas %', r ->> 'retiradas'; end if;
  r := public.financeiro_resumo(date '2031-12-01', date '2031-12-31', 'caixa');
  if (r ->> 'retiradas')::numeric <> 1000 then raise exception 'caixa dez: retiradas %', r ->> 'retiradas'; end if;

  -- 4) dezembro: Meta real 423,45; o manual "Anúncios" (180,68) não duplica; despesa operacional = 100
  r := public.financeiro_resumo(date '2031-12-01', date '2031-12-31', 'competencia');
  a := r -> 'anuncios';
  if (a ->> 'meta_real')::numeric <> 423.45 then raise exception 'meta real %', a ->> 'meta_real'; end if;
  if (a ->> 'total')::numeric <> 423.45 then raise exception 'total de anuncios % (duplicou?)', a ->> 'total'; end if;
  if (a ->> 'lancamentos_ignorados')::numeric <> 180.68 then raise exception 'lancamento manual nao ignorado %', a ->> 'lancamentos_ignorados'; end if;
  if (r #>> '{manual,despesas}')::numeric <> 100 then raise exception 'despesas operacionais % (esperado 100)', r #>> '{manual,despesas}'; end if;
  -- lucro operacional = 0 pedidos + 300 receitas - 100 despesas - 423,45 Meta
  if (r ->> 'lucro_operacional')::numeric <> 300 - 100 - 423.45 then raise exception 'lucro operacional %', r ->> 'lucro_operacional'; end if;
  if (r ->> 'resultado_apos_retiradas')::numeric <> (r ->> 'lucro_operacional')::numeric then raise exception 'dezembro sem retiradas deve igualar'; end if;

  -- 5) mês sem gasto real mantém o lançamento manual
  r := public.financeiro_resumo(date '2031-10-01', date '2031-10-31', 'competencia');
  if (r #>> '{manual,despesas}')::numeric <> 50 or (r #>> '{anuncios,total}')::numeric <> 0 then raise exception 'outubro: fallback manual quebrou %', r; end if;

  -- 6) a chamada antiga de 2 argumentos continua devolvendo as chaves de antes
  r := public.financeiro_resumo(date '2031-12-01', date '2031-12-31');
  if not (r ? 'pedidos' and r ? 'manual' and r ? 'categorias' and r ? 'meses' and r ? 'resultado') then raise exception 'contrato antigo quebrado'; end if;

  -- 7) mudar a classificação gera auditoria
  perform set_config('app.motivo', 'teste lote 5', true);
  update public.financeiro_lancamentos set competencia = date '2031-10-01' where valor = 1000 and data = date '2031-11-30';
  select count(*) into n from public.financeiro_lancamentos_log l join public.financeiro_lancamentos f on f.id = l.lancamento_id where f.data = date '2031-11-30' and l.motivo = 'teste lote 5' and (l.depois ->> 'competencia') = '2031-10-01';
  if n <> 1 then raise exception 'auditoria nao gravou (%)', n; end if;

  -- 8) o saldo do caixa continua descontando a retirada
  if pg_get_functiondef('public.financeiro_saldo_manual()'::regprocedure) not like '%retirada_socio%'
     or pg_get_functiondef('public.financeiro_painel()'::regprocedure) not like '%retirada_socio%' then raise exception 'saldo nao desconta retirada'; end if;

  -- 9) o lançamento real de R$ 2.000 foi reclassificado (aditivo, com log)
  perform set_config('role', 'postgres', true);
  select count(*) into n from public.financeiro_lancamentos where id = '8a0f0a66-4a35-4ae0-900c-9177d3de91f9' and tipo = 'retirada_socio' and competencia = date '2026-11-01' and valor = 2000;
  if n <> 1 then raise exception 'pro-labore real nao reclassificado'; end if;
  select count(*) into n from public.financeiro_lancamentos_log where lancamento_id = '8a0f0a66-4a35-4ae0-900c-9177d3de91f9' and motivo like 'Lote 5%';
  if n < 1 then raise exception 'sem log da reclassificacao'; end if;

  raise exception 'LOTE5 OK todos os checks (financeiro)';
end $$;
rollback;
