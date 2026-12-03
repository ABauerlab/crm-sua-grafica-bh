-- Lote 8 (dezembro): PDF do orçamento com Ref./SKU por linha e prazo do acabamento somado na data final.
-- Aditiva e idempotente: create or replace de funções; montar_orcamento_base recebe só a troca da frase de prazo.
set lock_timeout = '3s';

-- Frase de prazo com a data final certa: troca o "fica pronto na <dia>" da frase de calcular_prazo pela nova data.
create or replace function private.prazo_frase_data(p_frase text, p_data date)
returns text
language sql
immutable
set search_path = ''
as $$
  select case
    when p_data is null then p_frase
    when p_frase is null or p_frase !~ 'fica pronto (na|no) ' then
      'fica pronto ' || case when extract(dow from p_data) in (0, 6) then 'no' else 'na' end || ' '
        || (array['domingo', 'segunda', 'terça', 'quarta', 'quinta', 'sexta', 'sábado'])[extract(dow from p_data)::integer + 1]
        || ', dia ' || extract(day from p_data)::integer
    else regexp_replace(p_frase, 'fica pronto (na|no) .*$',
      'fica pronto ' || case when extract(dow from p_data) in (0, 6) then 'no' else 'na' end || ' '
        || (array['domingo', 'segunda', 'terça', 'quarta', 'quinta', 'sexta', 'sábado'])[extract(dow from p_data)::integer + 1]
        || ', dia ' || extract(day from p_data)::integer)
  end
$$;
revoke all on function private.prazo_frase_data(text, date) from public, anon, authenticated;

-- SKUs (Ref./SKU público) de uma linha consolidada do PDF.
create or replace function private.orcamento_skus_da_linha(p_orcamento uuid, p_descricao text, p_especificacao text)
returns text
language sql
stable
set search_path = ''
as $$
  select coalesce(
    (select string_agg(distinct i.sku, ' + ') from public.orcamento_itens i
      where i.orcamento_id = p_orcamento and i.sku is not null and i.descricao = p_descricao
        and coalesce(i.especificacao, '') = coalesce(p_especificacao, '')),
    (select string_agg(distinct i.sku, ' + ') from public.orcamento_itens i
      where i.orcamento_id = p_orcamento and i.sku is not null and i.descricao = p_descricao))
$$;
revoke all on function private.orcamento_skus_da_linha(uuid, text, text) from public, anon, authenticated;

create or replace function public.orcamento_documento(p_orcamento uuid)
returns jsonb
language plpgsql
security definer
set search_path = ''
as $$declare
  o public.orcamentos%rowtype; pr public.parametros_comerciais%rowtype;
  v_cli text; v_emp jsonb; v_itens jsonb; v_cond record; v_cond_json jsonb := null;
  v_pronto date; v_frase text; pz jsonb; s text; v_versao integer; v_doc jsonb; v_opc jsonb := null;
  v_skus text[]; v_vencido boolean; v_inicio date; v_exib numeric; v_dias_acab integer := 0;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orcamentos where id = p_orcamento;
  if not found then return null; end if;
  select * into pr from public.parametros_comerciais where id = 1;
  select coalesce(nullif(btrim(c.name), ''), 'Cliente') into v_cli from public.contacts c where c.id = o.contact_id;
  select value into v_emp from public.app_settings where key = 'company';

  -- Lote 8: o Ref./SKU (público desde 10/11/2026, o mesmo da loja) vai em cada linha; custo, margem e fornecedor continuam fora.
  select coalesce(jsonb_agg(jsonb_build_object('descricao', i.descricao, 'especificacao', i.especificacao, 'quantidade', i.quantidade, 'sku', i.sku,
                                               'valor_unitario', i.preco_unitario, 'valor_total', round(i.quantidade * i.preco_unitario, 2)) order by i.criado_em, i.id), '[]'::jsonb),
         array_agg(i.sku) filter (where i.sku is not null),
         coalesce(max(i.acabamento_dias_adicionais), 0)
    into v_itens, v_skus, v_dias_acab from public.orcamento_itens i where i.orcamento_id = p_orcamento;

  if o.itens_exibicao is not null then
    select coalesce(sum((e ->> 'valor_total')::numeric), 0) into v_exib from jsonb_array_elements(o.itens_exibicao) e;
    if round(v_exib, 2) = round(coalesce(o.subtotal, 0), 2) then
      -- linha consolidada: os SKUs das linhas internas do mesmo produto (mesma especificação; senão, mesmo nome)
      select coalesce(jsonb_agg(case when coalesce(e ->> 'sku', '') <> '' then e
                                     else e || jsonb_build_object('sku', private.orcamento_skus_da_linha(p_orcamento, e ->> 'descricao', e ->> 'especificacao')) end
                                order by n), '[]'::jsonb)
        into v_itens from jsonb_array_elements(o.itens_exibicao) with ordinality as x(e, n);
    end if;
  end if;

  foreach s in array coalesce(v_skus, '{}') loop
    pz := public.calcular_prazo(s, now(), false);
    if coalesce((pz ->> 'ok')::boolean, false) and (v_pronto is null or (pz ->> 'data_pronto')::date > v_pronto) then
      v_pronto := (pz ->> 'data_pronto')::date; v_frase := pz ->> 'frase'; v_inicio := (pz ->> 'inicio_contagem')::date;
    end if;
  end loop;

  -- Lote 8: os dias úteis do acabamento entram na data final (nada de "data antiga + N dia útil")
  if v_dias_acab > 0 and v_pronto is not null then
    v_pronto := public.add_business_days(v_pronto, v_dias_acab);
    v_frase := private.prazo_frase_data(v_frase, v_pronto);
  end if;

  select c.valida_ate, c.tipo, c.texto_curto into v_cond from public.condicoes_especiais c
   where c.orcamento_novo_id = p_orcamento and c.resultado in ('oferecida', 'aceita') order by c.criado_em desc limit 1;
  if found then
    v_cond_json := jsonb_build_object('valida_ate', v_cond.valida_ate, 'tipo', v_cond.tipo, 'total', o.total,
                                      'texto', case v_cond.tipo when 'arte_gratis' then 'Arte grátis neste pedido'
                                                                when 'frete_gratis' then 'Frete grátis neste pedido'
                                                                else 'Desconto especial já aplicado ao total' end);
  end if;

  if o.arte_modo = 'nenhuma' then
    v_opc := jsonb_build_array(
      jsonb_build_object('texto', 'Só a arte', 'valor', pr.arte_valor),
      jsonb_build_object('texto', 'Arte com frete grátis na região central', 'valor', pr.arte_frete_valor));
  end if;

  with recursive cadeia as (select id, origem_id from public.orcamentos where id = p_orcamento
                            union all select p.id, p.origem_id from public.orcamentos p join cadeia c on p.id = c.origem_id)
  select count(*) into v_versao from cadeia;
  v_vencido := o.validade_ate is not null and o.validade_ate < now();

  v_doc := jsonb_build_object(
    'numero', private.orcamento_numero(o.numero), 'versao', v_versao,
    'data', (o.criado_em at time zone 'America/Sao_Paulo')::date,
    'validade_ate', o.validade_ate,
    'cliente', jsonb_build_object('nome', v_cli),
    'itens', v_itens, 'subtotal', o.subtotal,
    'arte', jsonb_build_object('modo', o.arte_modo, 'valor', o.arte_valor, 'opcoes', v_opc),
    'frete', jsonb_build_object('modo', o.frete_modo, 'valor', o.frete_valor),
    'desconto', o.desconto_valor, 'total', o.total,
    'condicao_especial', v_cond_json,
    'data_prevista', v_pronto, 'prazo_frase', v_frase, 'prazo_inicio', v_inicio,
    'hoje', (now() at time zone 'America/Sao_Paulo')::date, 'corte_hora', pr.corte_producao_hora,
    'upsell', case when o.upsell_texto is not null then jsonb_build_object('tipo', o.upsell_tipo, 'texto', o.upsell_texto) end,
    'alternativas', o.alternativas,
    'empresa', jsonb_build_object(
      'nome', coalesce(v_emp ->> 'name', 'Sua Gráfica BH'), 'cnpj', coalesce(v_emp ->> 'cnpj', '58.481.181/0001-03'),
      'telefone', nullif(v_emp ->> 'phone', ''), 'email', nullif(v_emp ->> 'email', ''),
      'instagram', nullif(v_emp ->> 'instagram', ''), 'site', nullif(v_emp ->> 'site', '')));
  return v_doc || jsonb_build_object('hash', md5(v_doc::text), 'vencido', v_vencido, 'status', o.status);
end;
$$;

-- montar_orcamento_base: a frase de prazo passa a trazer a data final já somada (o agente lê esta frase).
do $do$
declare
  v_def text := pg_get_functiondef('private.montar_orcamento_base(uuid,jsonb,jsonb)'::regprocedure);
  v_old text := $t$v_frase := coalesce(v_frase, '') || ' (+ ' || v_dias_max_acab || ' dia útil do acabamento)';$t$;
  v_new text := $t$v_frase := private.prazo_frase_data(v_frase, v_pronto);$t$;
begin
  if position(v_old in v_def) > 0 then
    execute replace(v_def, v_old, v_new);
  end if;
end;
$do$;
