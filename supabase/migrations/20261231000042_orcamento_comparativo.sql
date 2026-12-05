-- Orçamento comparativo (05/12/2026): várias opções x tiragens no mesmo orçamento, sem somar cenários.
-- Aditiva e idempotente. Funções existentes: renomear-e-embrulhar (`*_pre_comp`) ou "replace guardado por âncora".
-- O fluxo padrão (soma de itens), o Fechamento Híbrido, o piso de R$ 65 e os orçamentos antigos (inclusive `alternativas`) não mudam.
--
-- Desenho:
--   * orcamentos.modo = 'padrao' | 'comparativo'. Comparativo fica SEMPRE em rascunho, com subtotal/total 0 (nenhum KPI soma cenário)
--     e sem pedido ligado; o banco recusa passar para enviado/aceito/pago enquanto for comparativo.
--   * Tabela dedicada `orcamento_cenarios` (a `orcamento_opcoes` tem rótulos fixos econômica/intermediária/premium e alimenta
--     a view `opcoes_conversao` da Laura; misturar quebraria essas métricas e `orcamento_opcao_escolher`, que segue intacta).
--   * Cada cenário = SKU real + pacotes, com preço, lucro e prazo calculados por `calcular_preco`/`calcular_prazo` (planilha oficial,
--     piso custo x 1,5 e lucro bruto mínimo de R$ 65 por cenário, porque cada cenário vira um pedido sozinho).
--   * `orcamento_comparativo_escolher` promove o cenário para `orcamento_itens`, recalcula tudo, volta o modo para 'padrao' e o
--     orçamento segue o fluxo normal (PDF final + link /pagar/<token>).

set lock_timeout = '5s';

-- 1. Modo do orçamento
alter table public.orcamentos add column if not exists modo text not null default 'padrao';
alter table public.orcamentos add column if not exists comparativo_enviado_em timestamptz;
do $$ begin
  if not exists (select 1 from pg_constraint where conname = 'orcamentos_modo_check' and conrelid = 'public.orcamentos'::regclass) then
    alter table public.orcamentos add constraint orcamentos_modo_check check (modo in ('padrao', 'comparativo'));
  end if;
end $$;
comment on column public.orcamentos.modo is 'padrao: soma dos itens (fluxo normal). comparativo: cenários em orcamento_cenarios, sem total; escolher um cenário volta para padrao.';
comment on column public.orcamentos.comparativo_enviado_em is 'Quando o PDF comparativo foi enviado ao cliente (guardado antes de escolher, que zera pdf_enviado_em para o PDF final).';

-- 2. Cenários
create table if not exists public.orcamento_cenarios (
  id uuid primary key default gen_random_uuid(),
  orcamento_id uuid not null references public.orcamentos(id) on delete cascade,
  grupo_opcao smallint not null check (grupo_opcao between 1 and 6),
  titulo_opcao text not null check (char_length(titulo_opcao) between 1 and 80),
  ordem smallint not null default 1,
  recomendada boolean not null default false,
  sku text not null,
  descricao text,
  especificacao text,
  acabamento text,
  quantidade integer not null default 1 check (quantidade between 1 and 100),
  unidades integer,
  valor_unitario numeric(12, 4),
  preco_total numeric(12, 2) not null,
  custo_total numeric(12, 2),
  lucro_liquido numeric(12, 2),
  lucro_bruto numeric(12, 2),
  piso numeric(12, 2),
  prazo_dias integer,
  data_pronto date,
  escolhido_em timestamptz,
  criado_em timestamptz not null default now()
);
create index if not exists orcamento_cenarios_orcamento_idx on public.orcamento_cenarios (orcamento_id, grupo_opcao, ordem);
alter table public.orcamento_cenarios enable row level security;
drop policy if exists orcamento_cenarios_ler on public.orcamento_cenarios;
create policy orcamento_cenarios_ler on public.orcamento_cenarios for select to authenticated using ((select private.is_staff()));
revoke insert, update, delete, truncate on public.orcamento_cenarios from anon, authenticated;
revoke all on public.orcamento_cenarios from anon;
grant select on public.orcamento_cenarios to authenticated;
comment on table public.orcamento_cenarios is 'Cenários do orçamento comparativo (opção x tiragem). Escrita só pelas RPCs orcamento_comparativo_*. Custo e lucro só para o dono (nunca no PDF).';

-- 3. Trava no próprio orçamento: comparativo não vira enviado/aceito/pago e não soma total.
create or replace function private.orcamentos_validar()
 returns trigger
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  pr public.parametros_comerciais%rowtype;
  f jsonb;
begin
  if coalesce(new.modo, 'padrao') = 'comparativo' then
    -- comparativo: o valor fica nos cenários; o orçamento não tem total e não pode ser cobrado
    if new.status in ('enviado', 'aceito', 'pago') then
      raise exception 'Escolha uma opção do comparativo antes de gerar o link de pagamento.' using errcode = 'P0001';
    end if;
    new.subtotal := 0; new.desconto_valor := 0;
    new.total := new.subtotal + new.arte_valor + new.frete_valor - new.desconto_valor;
    new.atualizado_em := now();
    return new;
  end if;
  new.total := new.subtotal + new.arte_valor + new.frete_valor - new.desconto_valor;
  new.atualizado_em := now();
  select * into pr from public.parametros_comerciais where id = 1;
  if new.status = 'enviado' and new.validade_ate is null then
    new.validade_ate := now() + make_interval(days => pr.validade_orcamento_dias);
  end if;
  if tg_op = 'UPDATE' and new.status in ('enviado', 'aceito', 'pago')
     and (old.status = 'rascunho' or new.subtotal is distinct from old.subtotal or new.total is distinct from old.total
          or new.desconto_valor is distinct from old.desconto_valor or new.frete_valor is distinct from old.frete_valor) then
    -- o cálculo usa os itens gravados; subtotal e desconto novos entram pela própria linha
    f := private.orcamento_financeiro(new.id);
    if (f ->> 'itens')::integer = 0 and old.status = 'rascunho' then
      raise exception 'Orçamento sem itens não pode ser enviado.' using errcode = 'P0001';
    end if;
    if (f ->> 'itens')::integer > 0
       and private.lucro(new.subtotal - new.desconto_valor + new.arte_valor + new.frete_valor, (f ->> 'custo')::numeric, (f ->> 'extra')::numeric, new.metodo_previsto) < 0 then
      raise exception 'Orçamento recusado: o preço total daria prejuízo (abaixo do piso duro).' using errcode = 'P0001';
    end if;
  end if;
  return new;
end;
$function$;

-- 4. Cálculo de um cenário (só regra oficial). Nunca grava nada.
create or replace function private.orcamento_cenario_calcular(p_sku text, p_pacotes integer)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  c public.catalogo%rowtype; pr public.parametros_comerciais%rowtype; v_pr jsonb; v_pz jsonb;
  v_total numeric; v_unid integer; v_lb numeric;
begin
  select * into c from public.catalogo where sku = btrim(p_sku);
  if not found then return jsonb_build_object('ok', false, 'motivo', 'sku_inexistente', 'sku', p_sku); end if;
  if not (c.active and c.vendavel) then return jsonb_build_object('ok', false, 'motivo', 'sku_nao_vendavel', 'sku', c.sku); end if;
  if p_pacotes is null or p_pacotes < 1 or p_pacotes > 100 then return jsonb_build_object('ok', false, 'motivo', 'quantidade_invalida', 'sku', c.sku); end if;
  select * into pr from public.parametros_comerciais where id = 1;
  v_pr := public.calcular_preco(c.sku, p_pacotes, '{}'::jsonb);
  if not coalesce((v_pr ->> 'ok')::boolean, false) then
    return jsonb_build_object('ok', false, 'motivo', coalesce(v_pr ->> 'motivo', 'sem_preco'), 'sku', c.sku);
  end if;
  v_total := (v_pr ->> 'preco_total')::numeric;
  v_lb := (v_pr ->> 'lucro_bruto')::numeric;
  -- piso de tabela e lucro mínimo por cenário: cada cenário vira um pedido sozinho
  if v_total < coalesce((v_pr ->> 'piso')::numeric, 0) - 0.005
     or not coalesce((v_pr ->> 'lucro_ok')::boolean, true)
     or (pr.fonte_preco = 'planilha' and v_lb is not null and v_lb < pr.lucro_bruto_minimo - 0.005)
     or coalesce((v_pr ->> 'lucro_liquido')::numeric, 0) < 0 then
    return jsonb_build_object('ok', false, 'motivo', 'abaixo_do_piso', 'sku', c.sku, 'piso', (v_pr ->> 'piso')::numeric);
  end if;
  v_unid := greatest(coalesce(c.quantidade, 1), 1) * p_pacotes;
  v_pz := public.calcular_prazo(c.sku, now(), false);
  return jsonb_build_object('ok', true, 'sku', c.sku, 'descricao', c.descricao, 'especificacao', private.especificacao_publica(c.sku),
    'quantidade', p_pacotes, 'unidades', v_unid, 'preco_total', v_total, 'valor_unitario', round(v_total / v_unid, 4),
    'custo_total', round(coalesce(c.custo, 0) * p_pacotes, 2), 'lucro_liquido', (v_pr ->> 'lucro_liquido')::numeric, 'lucro_bruto', v_lb,
    'piso', (v_pr ->> 'piso')::numeric, 'prazo_dias', coalesce(c.prazo_cliente_dias, c.prazo_dias_uteis),
    'data_pronto', case when coalesce((v_pz ->> 'ok')::boolean, false) then (v_pz ->> 'data_pronto')::date end,
    'regra', v_pr ->> 'regra', 'confianca', v_pr ->> 'confianca', 'margem_liquida_pct', (v_pr ->> 'margem_liquida_pct')::numeric,
    'piso_duro', (v_pr ->> 'piso_duro')::numeric);
end;
$function$;
revoke all on function private.orcamento_cenario_calcular(text, integer) from public, anon, authenticated;

-- 5. Criar ou editar (recalcular) um comparativo.
-- p_opcoes: [{ "titulo": "Talão numerado", "recomendada": true, "tiragens": [{ "sku": "X", "quantidade": 1 }, ...] }, ...]
create or replace function public.orcamento_comparativo_salvar(p_contact uuid, p_opcoes jsonb, p_orcamento uuid default null)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  pr public.parametros_comerciais%rowtype; o public.orcamentos%rowtype;
  v_conv uuid; v_id uuid; v_num bigint; op jsonb; t jsonb; r jsonb; v_g integer := 0; v_ord integer; v_n integer := 0;
  v_titulo text; v_erros text[] := '{}'; v_min numeric; v_max numeric; v_teste boolean; v_linhas jsonb := '[]'::jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if p_opcoes is null or jsonb_typeof(p_opcoes) <> 'array' or jsonb_array_length(p_opcoes) not between 1 and 6 then
    raise exception 'Monte de 1 a 6 opções no comparativo.' using errcode = 'P0001';
  end if;
  select * into pr from public.parametros_comerciais where id = 1;

  if p_orcamento is not null then
    select * into o from public.orcamentos where id = p_orcamento for update;
    if not found then raise exception 'Orçamento não encontrado.' using errcode = 'P0001'; end if;
    if o.modo <> 'comparativo' then raise exception 'Este orçamento não é comparativo.' using errcode = 'P0001'; end if;
    if o.status not in ('rascunho', 'expirado') then raise exception 'Este orçamento já foi encerrado.' using errcode = 'P0001'; end if;
    v_id := o.id; v_num := o.numero;
  else
    if not exists (select 1 from public.contacts where id = p_contact) then raise exception 'Contato não encontrado.' using errcode = 'P0001'; end if;
    select id into v_conv from public.conversations where contact_id = p_contact limit 1;
    v_teste := false;
  end if;

  -- valida e calcula tudo antes de gravar
  for op in select * from jsonb_array_elements(p_opcoes) loop
    v_g := v_g + 1; v_ord := 0;
    v_titulo := left(nullif(btrim(coalesce(op ->> 'titulo', '')), ''), 80);
    if v_titulo is null then v_titulo := 'Opção ' || v_g; end if;
    if jsonb_typeof(op -> 'tiragens') <> 'array' or jsonb_array_length(op -> 'tiragens') not between 1 and 6 then
      raise exception 'A opção % precisa de 1 a 6 tiragens.', v_g using errcode = 'P0001';
    end if;
    for t in select * from jsonb_array_elements(op -> 'tiragens') loop
      v_ord := v_ord + 1; v_n := v_n + 1;
      r := private.orcamento_cenario_calcular(t ->> 'sku', coalesce(nullif(t ->> 'quantidade', '')::integer, 1));
      if not coalesce((r ->> 'ok')::boolean, false) then
        v_erros := array_append(v_erros, format('%s (%s)', coalesce(r ->> 'sku', t ->> 'sku', '?'),
          case r ->> 'motivo' when 'sku_inexistente' then 'SKU não existe' when 'sku_nao_vendavel' then 'fora de venda'
            when 'abaixo_do_piso' then 'abaixo do piso de lucro' when 'quantidade_invalida' then 'quantidade inválida' else 'sem preço oficial' end));
      else
        v_linhas := v_linhas || jsonb_build_array(jsonb_build_object('g', v_g, 'titulo', v_titulo, 'rec', coalesce((op ->> 'recomendada')::boolean, false), 'ord', v_ord, 'calc', r));
      end if;
    end loop;
  end loop;
  if cardinality(v_erros) > 0 then
    raise exception 'Cenários recusados: %.', array_to_string(v_erros, '; ') using errcode = 'P0001';
  end if;
  if v_n > 24 then raise exception 'No máximo 24 cenários por comparativo.' using errcode = 'P0001'; end if;

  if v_id is null then
    insert into public.orcamentos (contact_id, conversation_id, status, modo, arte_modo, frete_modo, validade_ate, teste, regra_preco, confianca_preco)
    values (p_contact, v_conv, 'rascunho', 'comparativo', 'nenhuma', 'retirada', now() + make_interval(hours => pr.validade_orcamento_horas), v_teste,
            'planilha', 'alta')
    returning id, numero into v_id, v_num;
  else
    delete from public.orcamento_cenarios where orcamento_id = v_id;
    update public.orcamentos set status = 'rascunho', validade_ate = now() + make_interval(hours => pr.validade_orcamento_horas),
           pdf_hash = null where id = v_id;
  end if;

  insert into public.orcamento_cenarios (orcamento_id, grupo_opcao, titulo_opcao, ordem, recomendada, sku, descricao, especificacao, quantidade, unidades,
                                         valor_unitario, preco_total, custo_total, lucro_liquido, lucro_bruto, piso, prazo_dias, data_pronto)
  select v_id, (e ->> 'g')::smallint, e ->> 'titulo', (e ->> 'ord')::smallint, (e ->> 'rec')::boolean, e -> 'calc' ->> 'sku', (e -> 'calc') ->> 'descricao', (e -> 'calc') ->> 'especificacao', ((e -> 'calc') ->> 'quantidade')::integer,
         ((e -> 'calc') ->> 'unidades')::integer, ((e -> 'calc') ->> 'valor_unitario')::numeric, ((e -> 'calc') ->> 'preco_total')::numeric, ((e -> 'calc') ->> 'custo_total')::numeric,
         ((e -> 'calc') ->> 'lucro_liquido')::numeric, ((e -> 'calc') ->> 'lucro_bruto')::numeric, ((e -> 'calc') ->> 'piso')::numeric, ((e -> 'calc') ->> 'prazo_dias')::integer,
         ((e -> 'calc') ->> 'data_pronto')::date
    from jsonb_array_elements(v_linhas) e;

  select min(preco_total), max(preco_total) into v_min, v_max from public.orcamento_cenarios where orcamento_id = v_id;
  return jsonb_build_object('ok', true, 'orcamento_id', v_id, 'numero', private.orcamento_numero(v_num), 'cenarios', v_n, 'opcoes', v_g,
                            'faixa', jsonb_build_object('min', v_min, 'max', v_max));
end;
$function$;
revoke all on function public.orcamento_comparativo_salvar(uuid, jsonb, uuid) from public, anon;
grant execute on function public.orcamento_comparativo_salvar(uuid, jsonb, uuid) to authenticated, service_role;

-- 6. Escolher um cenário: vira orçamento padrão com 1 item, recalculado pela regra oficial.
create or replace function public.orcamento_comparativo_escolher(p_orcamento uuid, p_cenario_id uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare
  o public.orcamentos%rowtype; cen public.orcamento_cenarios%rowtype; r jsonb; v_unit numeric; v_val jsonb; v_fin jsonb; v_atualizado boolean;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orcamentos where id = p_orcamento for update;
  if not found then raise exception 'Orçamento não encontrado.' using errcode = 'P0001'; end if;
  if o.modo <> 'comparativo' then raise exception 'Este orçamento não está em modo comparativo.' using errcode = 'P0001'; end if;
  if o.status <> 'rascunho' then raise exception 'Este orçamento já foi encerrado.' using errcode = 'P0001'; end if;
  if o.validade_ate is not null and o.validade_ate <= now() then
    raise exception 'O comparativo venceu. Recalcule as opções antes de escolher.' using errcode = 'P0001';
  end if;
  select * into cen from public.orcamento_cenarios where id = p_cenario_id and orcamento_id = p_orcamento;
  if not found then raise exception 'Cenário não encontrado neste orçamento.' using errcode = 'P0001'; end if;

  -- preço de agora, pela regra oficial (a planilha pode ter mudado desde o comparativo)
  r := private.orcamento_cenario_calcular(cen.sku, cen.quantidade);
  if not coalesce((r ->> 'ok')::boolean, false) then
    raise exception 'Este cenário não passa mais na regra de preço (%). Recalcule o comparativo.', r ->> 'motivo' using errcode = 'P0001';
  end if;
  v_atualizado := abs((r ->> 'preco_total')::numeric - cen.preco_total) > 0.005;

  -- sai do modo comparativo antes de mexer nos itens (os gatilhos de itens recalculam o subtotal)
  update public.orcamentos set modo = 'padrao', comparativo_enviado_em = coalesce(comparativo_enviado_em, pdf_enviado_em),
         pdf_enviado_em = null, pdf_hash = null, itens_exibicao = null where id = p_orcamento;
  delete from public.orcamento_itens where orcamento_id = p_orcamento;
  v_unit := ceil((r ->> 'preco_total')::numeric / cen.quantidade * 100) / 100;
  insert into public.orcamento_itens (orcamento_id, sku, descricao, quantidade, preco_unitario, regra_preco, confianca_preco, margem_liquida_pct,
                                      piso, piso_duro, lucro_liquido, especificacao, unidades_cliente)
  values (p_orcamento, cen.sku, coalesce(r ->> 'descricao', cen.descricao), cen.quantidade, v_unit, r ->> 'regra', r ->> 'confianca',
          (r ->> 'margem_liquida_pct')::numeric, (r ->> 'piso')::numeric, (r ->> 'piso_duro')::numeric, (r ->> 'lucro_liquido')::numeric,
          r ->> 'especificacao', (r ->> 'unidades')::integer);

  v_val := public.validar_margem(p_orcamento);
  if v_val ->> 'status' <> 'ok' then
    raise exception 'A opção escolhida não passou na trava de lucro (%). Nada foi alterado.', v_val ->> 'motivo' using errcode = 'P0001';
  end if;
  v_fin := private.orcamento_financeiro(p_orcamento);
  update public.orcamentos
     set custo_total = (v_fin ->> 'custo')::numeric + (v_fin ->> 'extra')::numeric,
         lucro_liquido = (v_fin ->> 'lucro')::numeric,
         margem_liquida_pct = round((v_fin ->> 'lucro')::numeric / nullif((v_fin ->> 'receita')::numeric, 0) * 100, 1),
         data_prevista = (r ->> 'data_pronto')::date, regra_preco = r ->> 'regra', confianca_preco = coalesce(r ->> 'confianca', confianca_preco)
   where id = p_orcamento;
  update public.orcamento_cenarios set escolhido_em = case when id = p_cenario_id then now() end where orcamento_id = p_orcamento;
  select * into o from public.orcamentos where id = p_orcamento;
  return jsonb_build_object('ok', true, 'orcamento_id', o.id, 'numero', private.orcamento_numero(o.numero), 'modo', o.modo,
                            'total', o.total, 'lucro_liquido', o.lucro_liquido, 'data_prevista', o.data_prevista, 'preco_atualizado', v_atualizado);
end;
$function$;
revoke all on function public.orcamento_comparativo_escolher(uuid, uuid) from public, anon;
grant execute on function public.orcamento_comparativo_escolher(uuid, uuid) to authenticated, service_role;

-- 7. Link de pagamento bloqueado enquanto for comparativo (as duas portas: a trava da Laura e a preparação do link)
do $$ begin
  if to_regprocedure('public.orcamento_link_permitido_pre_comp(uuid)') is null then
    alter function public.orcamento_link_permitido(uuid) rename to orcamento_link_permitido_pre_comp;
  end if;
  if to_regprocedure('public.preparar_link_pagamento_pre_comp(uuid)') is null then
    alter function public.preparar_link_pagamento(uuid) rename to preparar_link_pagamento_pre_comp;
  end if;
  if to_regprocedure('public.orcamento_documento_pre_comp(uuid)') is null then
    alter function public.orcamento_documento(uuid) rename to orcamento_documento_pre_comp;
  end if;
  if to_regprocedure('public.orcamento_marcar_enviado_pre_comp(uuid)') is null then
    alter function public.orcamento_marcar_enviado(uuid) rename to orcamento_marcar_enviado_pre_comp;
  end if;
end $$;
revoke all on function public.orcamento_link_permitido_pre_comp(uuid) from public, anon, authenticated;
revoke all on function public.preparar_link_pagamento_pre_comp(uuid) from public, anon, authenticated;
revoke all on function public.orcamento_documento_pre_comp(uuid) from public, anon, authenticated;
revoke all on function public.orcamento_marcar_enviado_pre_comp(uuid) from public, anon, authenticated;

create or replace function public.orcamento_link_permitido(p_orcamento uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if exists (select 1 from public.orcamentos where id = p_orcamento and modo = 'comparativo') then
    return jsonb_build_object('permitido', false, 'motivo', 'orcamento_comparativo',
                              'mensagem', 'Escolha uma opção do comparativo antes de gerar o link de pagamento.');
  end if;
  return public.orcamento_link_permitido_pre_comp(p_orcamento);
end;
$function$;
revoke all on function public.orcamento_link_permitido(uuid) from public, anon, authenticated;
grant execute on function public.orcamento_link_permitido(uuid) to service_role;

create or replace function public.preparar_link_pagamento(p_orcamento uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if exists (select 1 from public.orcamentos where id = p_orcamento and modo = 'comparativo') then
    return jsonb_build_object('ok', false, 'motivo', 'orcamento_comparativo',
                              'alternativa', 'Escolha uma opção do comparativo antes de gerar o link de pagamento.');
  end if;
  return public.preparar_link_pagamento_pre_comp(p_orcamento);
end;
$function$;
revoke all on function public.preparar_link_pagamento(uuid) from public, anon, authenticated;
grant execute on function public.preparar_link_pagamento(uuid) to service_role;

-- 8. Marcar enviado: comparativo nunca vira "enviado" nem cria pedido; guarda só quando o PDF comparativo saiu.
create or replace function public.orcamento_marcar_enviado(p_orcamento uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if exists (select 1 from public.orcamentos where id = p_orcamento and modo = 'comparativo') then
    return jsonb_build_object('ok', true, 'status', 'rascunho', 'modo', 'comparativo');
  end if;
  return public.orcamento_marcar_enviado_pre_comp(p_orcamento);
end;
$function$;
revoke all on function public.orcamento_marcar_enviado(uuid) from public, anon;
grant execute on function public.orcamento_marcar_enviado(uuid) to authenticated, service_role;

-- 9. Trava de lucro antes do envio: no comparativo, cada cenário é conferido de novo pela regra oficial.
create or replace function public.orcamento_validar_margem(p_orcamento uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare v_ruins text[]; v_n integer;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if exists (select 1 from public.orcamentos where id = p_orcamento and modo = 'comparativo') then
    select count(*), array_agg(c.sku) filter (where not coalesce((x.r ->> 'ok')::boolean, false)
                                              or abs((x.r ->> 'preco_total')::numeric - c.preco_total) > 0.005)
      into v_n, v_ruins
      from public.orcamento_cenarios c cross join lateral (select private.orcamento_cenario_calcular(c.sku, c.quantidade) r) x
     where c.orcamento_id = p_orcamento;
    if v_n = 0 then return jsonb_build_object('status', 'bloqueado', 'motivo', 'comparativo_sem_cenarios'); end if;
    if cardinality(coalesce(v_ruins, '{}')) > 0 then
      return jsonb_build_object('status', 'bloqueado', 'motivo', 'comparativo_desatualizado', 'skus', to_jsonb(v_ruins),
                                'alternativa', 'Recalcule o comparativo no CRM antes de enviar.');
    end if;
    return jsonb_build_object('status', 'ok', 'modo', 'comparativo', 'cenarios', v_n);
  end if;
  return public.validar_margem(p_orcamento);
end;
$function$;

-- 10. Documento público: modo e cenários agrupados por opção (sem custo, lucro nem piso)
create or replace function public.orcamento_documento(p_orcamento uuid)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare base jsonb; v_modo text; v_opcoes jsonb; v_min numeric; v_max numeric;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  base := public.orcamento_documento_pre_comp(p_orcamento);
  if base is null then return null; end if;
  select coalesce(modo, 'padrao') into v_modo from public.orcamentos where id = p_orcamento;
  if v_modo <> 'comparativo' then
    -- padrão: mesmo documento e mesmo hash de antes (o PDF não é regerado por causa disso)
    return base || jsonb_build_object('modo', 'padrao');
  end if;
  select coalesce(jsonb_agg(jsonb_build_object('grupo', g.grupo_opcao, 'titulo', g.titulo, 'recomendada', g.rec, 'tiragens', g.tiragens) order by g.grupo_opcao), '[]'::jsonb)
    into v_opcoes
    from (select c.grupo_opcao, min(c.titulo_opcao) titulo, bool_or(c.recomendada) rec,
                 jsonb_agg(jsonb_build_object('id', c.id, 'sku', c.sku, 'descricao', c.descricao, 'especificacao', c.especificacao,
                                              'quantidade', coalesce(c.unidades, c.quantidade), 'valor_unitario', c.valor_unitario,
                                              'valor_total', c.preco_total, 'prazo_dias', c.prazo_dias, 'data_pronto', c.data_pronto)
                           order by c.ordem, coalesce(c.unidades, c.quantidade)) tiragens
            from public.orcamento_cenarios c where c.orcamento_id = p_orcamento group by c.grupo_opcao) g;
  select min(preco_total), max(preco_total) into v_min, v_max from public.orcamento_cenarios where orcamento_id = p_orcamento;
  base := (base - 'hash') || jsonb_build_object('modo', 'comparativo', 'itens', '[]'::jsonb, 'opcoes', v_opcoes,
                                               'faixa', jsonb_build_object('min', v_min, 'max', v_max), 'subtotal', 0, 'total', 0, 'upsell', null);
  return (base - 'vencido' - 'status') || jsonb_build_object('hash', md5((base - 'vencido' - 'status')::text), 'vencido', base -> 'vencido', 'status', base -> 'status');
end;
$function$;
revoke all on function public.orcamento_documento(uuid) from public, anon;
grant execute on function public.orcamento_documento(uuid) to authenticated, service_role;

-- 11. Cérebro da Laura ignora comparativo (sem total, não é o orçamento "da vez"). Replace guardado por âncora.
do $$
declare d text; a text := 'q.status in (''rascunho'', ''enviado'', ''pago'') order by q.criado_em desc limit 1';
begin
  d := pg_get_functiondef('private.cerebro_recalcular(uuid)'::regprocedure);
  if position('coalesce(q.modo, ''padrao'') = ''padrao''' in d) > 0 then
    raise notice 'cerebro_recalcular já ignora comparativo';
  elsif position(a in d) > 0 then
    execute replace(d, a, 'q.status in (''rascunho'', ''enviado'', ''pago'') and coalesce(q.modo, ''padrao'') = ''padrao'' order by q.criado_em desc limit 1');
  else
    raise notice 'âncora do cerebro_recalcular não encontrada; nada alterado';
  end if;
end $$;

-- 12. Faixa de valores para a listagem do CRM (staff)
create or replace function public.orcamento_comparativo_faixas(p_orcamentos uuid[])
 returns table (orcamento_id uuid, valor_min numeric, valor_max numeric, cenarios integer, opcoes integer)
 language sql
 stable
 security invoker
 set search_path to ''
as $function$
  select c.orcamento_id, min(c.preco_total), max(c.preco_total), count(*)::integer, count(distinct c.grupo_opcao)::integer
    from public.orcamento_cenarios c where c.orcamento_id = any(p_orcamentos) group by c.orcamento_id;
$function$;
revoke all on function public.orcamento_comparativo_faixas(uuid[]) from public, anon;
grant execute on function public.orcamento_comparativo_faixas(uuid[]) to authenticated, service_role;
