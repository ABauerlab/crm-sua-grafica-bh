-- Recesso de fim de ano 2026: nenhum prazo, retirada ou disparo cai em 24/12, 25/12, 31/12 ou 01/01.
-- Rodar como um bloco; termina com exceção (nada é gravado). Resultado esperado: erro "RECESSO OK".
do $$
declare d date; r jsonb; v_dia date; v_pronto date;
begin
  -- 1) calendário
  foreach d in array array['2026-12-24','2026-12-25','2026-12-31','2027-01-01']::date[] loop
    if public.is_business_day(d) then raise exception 'dia fechado contado como útil: %', d; end if;
  end loop;
  foreach d in array array['2026-12-21','2026-12-22','2026-12-23','2026-12-28','2026-12-29','2026-12-30','2027-01-04']::date[] loop
    if not public.is_business_day(d) then raise exception 'dia de funcionamento marcado como fechado: %', d; end if;
  end loop;

  -- 2) pedido com 2 dias úteis aprovado em 22/12 pula 24 e 25 e cai em 28/12
  v_pronto := public.add_business_days('2026-12-22', 2);
  if v_pronto <> '2026-12-28' then raise exception 'cenario 1: esperado 2026-12-28, veio %', v_pronto; end if;
  if public.add_business_days('2026-12-22', 1) <> '2026-12-23' then raise exception 'cenario 1b: 1 dia útil deveria ser 23/12'; end if;
  if public.add_business_days('2026-12-22', 3) <> '2026-12-29' then raise exception 'cenario 1c: 3 dias úteis deveriam ser 29/12'; end if;

  -- 3) pedido aprovado em 30/12 pula 31/12 e 01/01 e cai a partir de 04/01/2027
  if public.add_business_days('2026-12-30', 1) <> '2027-01-04' then raise exception 'cenario 2: 1 dia útil deveria ser 04/01/2027, veio %', public.add_business_days('2026-12-30', 1); end if;
  if public.add_business_days('2026-12-30', 2) <> '2027-01-05' then raise exception 'cenario 2b: 2 dias úteis deveriam ser 05/01/2027'; end if;

  -- 4) corte das 10h30: pago depois do corte em 23/12 começa em 28/12 (e não em 24/12); pago em 30/12 depois do corte começa em 04/01
  if private.inicio_contagem('2026-12-23 14:00:00-03') <> '2026-12-28' then raise exception 'inicio_contagem 23/12 tarde: %', private.inicio_contagem('2026-12-23 14:00:00-03'); end if;
  if private.inicio_contagem('2026-12-30 14:00:00-03') <> '2027-01-04' then raise exception 'inicio_contagem 30/12 tarde: %', private.inicio_contagem('2026-12-30 14:00:00-03'); end if;
  if private.inicio_contagem('2026-12-24 09:00:00-03') <> '2026-12-28' then raise exception 'inicio_contagem 24/12 (fechado) deveria ir a 28/12'; end if;
  if private.inicio_contagem('2026-12-22 09:00:00-03') <> '2026-12-22' then raise exception 'inicio_contagem 22/12 antes do corte deveria ser o mesmo dia'; end if;

  -- 5) prazo de um SKU real (se houver) por calcular_prazo, em dois momentos, nunca em dia fechado
  for v_dia in select unnest(array['2026-12-22','2026-12-23','2026-12-29','2026-12-30']::date[]) loop
    select public.calcular_prazo(p.code, (v_dia::text || ' 08:00:00-03')::timestamptz, false) into r
      from public.products p where p.active and p.lead_days is not null order by p.code limit 1;
    if r is not null and coalesce((r ->> 'ok')::boolean, false) then
      v_pronto := (r ->> 'data_pronto')::date;
      if v_pronto in ('2026-12-24','2026-12-25','2026-12-31','2027-01-01') then raise exception 'calcular_prazo caiu em dia fechado (%): %', v_dia, v_pronto; end if;
    end if;
  end loop;

  -- 6) disparos automáticos respeitam o recesso
  if private.prospeccao_horario_comercial('2026-12-24 10:00:00-03') then raise exception 'prospecção liberada em 24/12'; end if;
  if private.prospeccao_horario_comercial('2026-12-31 10:00:00-03') then raise exception 'prospecção liberada em 31/12'; end if;
  if not private.prospeccao_horario_comercial('2026-12-23 10:00:00-03') then raise exception 'prospecção bloqueada em dia normal (23/12)'; end if;

  -- 7) conhecimento ativo e revisado, com resposta pronta (vetor é refeito pela função conhecimento)
  if not exists (select 1 from public.conhecimento where slug = 'empresa-recesso-fim-de-ano-2026' and ativo and not revisar and nullif(btrim(resposta_pronta), '') is not null) then
    raise exception 'trecho de recesso ausente, inativo ou sem resposta pronta';
  end if;

  raise exception 'RECESSO OK';
end $$;
