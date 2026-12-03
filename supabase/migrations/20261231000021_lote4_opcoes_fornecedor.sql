-- Lote 4 (03/12/2026): consulta ao vivo de acabamentos e opções no fornecedor, com preço de venda calculado NO BANCO.
-- * private.origem_acabamento_venda: venda = 3x o custo terminando em ,90 (mesma regra de acabamentos_extras), nunca
--   abaixo de custo x 1,5 nem com prejuízo. O custo nunca sai do banco.
-- * public.origem_opcoes(sku, quantidade em UNIDADES, max_horas): lê o cache de origem_consultas (padrão 6 h) e devolve nome,
--   dias adicionais e preço de venda de cada acabamento para a quantidade pedida. Sem custo, sem endereço, sem SKU do fornecedor.
-- * private.origem_acabamento_linha: o mesmo preço, usado por montar_orcamento (o acabamento escolhido entra no total
--   pelo preço de venda) e pelo gatilho que grava o custo do acabamento no item (o financeiro e a trava de margem contam).
-- * public.origem_consulta_falhou_alertar: alerta ao dono quando a Laura precisa confirmar acabamento/medida com a produção.
-- * Sessão caída: categoria própria no painel de alertas (origem_fornecedor) e aviso de "sessão voltou".
-- Aditiva e idempotente.

-- 1) Preço de venda de um acabamento (custo -> venda). Interno.
create or replace function private.origem_acabamento_venda(p_custo numeric)
returns numeric language sql immutable set search_path = '' as $$
  select case when coalesce(p_custo, 0) <= 0 then 0::numeric
    else greatest(ceil(p_custo * 3 + 0.10) - 0.10, ceil(p_custo * 1.5 * 100) / 100, p_custo + 0.01) end;
$$;
revoke all on function private.origem_acabamento_venda(numeric) from public;

-- Acabamentos que já fazem parte do produto (não são vendidos à parte)
create or replace function private.origem_acabamento_padrao(p_nome text)
returns boolean language sql immutable set search_path = '' as $$
  select coalesce(lower(btrim(p_nome)), '') ~ '^(corte reto|refile|sem acabamento|nenhum)$';
$$;
revoke all on function private.origem_acabamento_padrao(text) from public;

-- Normaliza nome para comparar (sem acento, minúsculo, só letras e números)
create or replace function private.origem_nome_cmp(p text)
returns text language sql stable set search_path = '' as $$
  select btrim(regexp_replace(lower(extensions.unaccent(coalesce(p, ''))), '[^a-z0-9]+', ' ', 'g'));
$$;
revoke all on function private.origem_nome_cmp(text) from public;

-- 2) Linhas de acabamento precificadas para um SKU e quantidade (em pacotes do SKU, igual a montar_orcamento;
--    com p_em_unidades, a quantidade é a do cliente em unidades e vira pacotes arredondando para cima).
--    Só vale leitura que conferiu com o SKU (página certa); avisos da página que não são acabamento ficam de fora.
drop function if exists private.origem_acabamentos_precificados(text, integer, numeric);
create or replace function private.origem_acabamentos_precificados(p_sku text, p_quantidade integer, p_max_horas numeric, p_em_unidades boolean default false)
returns table (nome text, dias integer, custo_total numeric, venda_total numeric, padrao boolean, consultado_em timestamptz, unidades integer)
language plpgsql stable security definer set search_path = '' as $$
declare
  v_sku text := upper(btrim(coalesce(p_sku, '')));
  v_lote integer; v_qtd integer := greatest(coalesce(p_quantidade, 1), 1); v_un integer; v_passo integer; v_lotes integer;
  q record;
begin
  select coalesce(c.quantidade, 1) into v_lote from public.catalogo c where c.sku = v_sku;
  if not found then return; end if;
  if p_em_unidades then v_qtd := greatest(ceil(v_qtd::numeric / greatest(v_lote, 1))::integer, 1);
  elsif v_lote >= 5 and v_qtd >= v_lote and mod(v_qtd, v_lote) = 0 then v_qtd := v_qtd / v_lote; end if;
  v_un := v_qtd * v_lote;
  select o.detalhe, o.consultado_em into q from public.origem_consultas o
   where o.sku = v_sku and (o.status in ('confere', 'custo_subiu', 'custo_caiu') or (o.status = 'inconclusivo' and o.detalhe ->> 'motivo' = 'variacao_fora_da_faixa'))
     and jsonb_typeof(o.detalhe -> 'acabamentos') = 'array'
     and o.consultado_em > now() - make_interval(secs => (coalesce(p_max_horas, 6) * 3600)::double precision)
   order by o.consultado_em desc limit 1;
  if not found then return; end if;
  -- passo do lote da origem = primeira quantidade da tabela (ex.: 1000 cartões, 5 crachás); sem tabela, o lote do SKU
  v_passo := coalesce(nullif((q.detalhe -> 'quantidades' ->> 0), '')::integer, v_lote, 1);
  if v_passo <= 0 then v_passo := 1; end if;
  v_lotes := greatest(ceil(v_un::numeric / v_passo)::integer, 1);
  return query
  select x.nome, x.dias, x.custo, case when x.padrao then 0::numeric else private.origem_acabamento_venda(x.custo) end, x.padrao, q.consultado_em, v_un
    from (select distinct on (upper(btrim(a ->> 'nome'))) btrim(a ->> 'nome') as nome,
                 greatest(coalesce(nullif(a ->> 'dias', '')::integer, 0), 0) as dias,
                 round(coalesce(nullif(a ->> 'valor', '')::numeric, 0) + coalesce(nullif(a ->> 'subseq', '')::numeric, nullif(a ->> 'valor', '')::numeric, 0) * (v_lotes - 1), 2) as custo,
                 private.origem_acabamento_padrao(a ->> 'nome') as padrao
            from jsonb_array_elements(q.detalhe -> 'acabamentos') a
           where nullif(btrim(a ->> 'nome'), '') is not null and length(a ->> 'nome') <= 80
             and private.origem_nome_cmp(a ->> 'nome') !~ '^(atencao|obs|observacao|importante|veja|entenda|aviso)'
             and coalesce(nullif(a ->> 'valor', '')::numeric, -1) >= 0) x
   order by x.padrao desc, x.custo, x.nome;
end $$;
revoke all on function private.origem_acabamentos_precificados(text, integer, numeric, boolean) from public;

-- 3) Uma linha (o acabamento que o cliente escolheu), para montar_orcamento e para o gatilho do item.
--    Vale a leitura dos últimos 3 dias (o cliente pode fechar no dia seguinte ao da consulta).
create or replace function private.origem_acabamento_linha(p_sku text, p_quantidade integer, p_nome text)
returns table (nome text, dias integer, custo_total numeric, venda_total numeric)
language sql stable security definer set search_path = '' as $$
  select a.nome, a.dias, a.custo_total, a.venda_total
    from private.origem_acabamentos_precificados(p_sku, p_quantidade, 72) a
   where not a.padrao and private.origem_nome_cmp(p_nome) <> ''
     and (private.origem_nome_cmp(a.nome) = private.origem_nome_cmp(p_nome)
          or private.origem_nome_cmp(a.nome) like '%' || private.origem_nome_cmp(p_nome) || '%'
          or private.origem_nome_cmp(p_nome) like '%' || private.origem_nome_cmp(a.nome) || '%')
   order by (private.origem_nome_cmp(a.nome) = private.origem_nome_cmp(p_nome)) desc,
            abs(length(private.origem_nome_cmp(a.nome)) - length(private.origem_nome_cmp(p_nome))), a.venda_total
   limit 1;
$$;
revoke all on function private.origem_acabamento_linha(text, integer, text) from public;

-- 4) Leitura do cache para o agente (via Edge Function origem-consultar). Nunca devolve custo.
create or replace function public.origem_opcoes(p_sku text, p_quantidade integer default null, p_max_horas numeric default 6)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare
  v_sku text := upper(btrim(coalesce(p_sku, ''))); v_ac jsonb; v_em timestamptz; v_un integer; d jsonb; v_ficha jsonb := '{}'::jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if not exists (select 1 from public.catalogo c where c.sku = v_sku) then return jsonb_build_object('ok', false, 'motivo', 'sku_inexistente'); end if;
  select coalesce(jsonb_agg(jsonb_build_object('nome', initcap(lower(a.nome)), 'dias_adicionais', a.dias,
           'preco_venda', case when a.padrao then null else a.venda_total end, 'ja_incluso', a.padrao,
           'sem_acrescimo', (not a.padrao and a.venda_total = 0))
           order by a.padrao desc, a.venda_total, a.nome), '[]'::jsonb), max(a.consultado_em), max(a.unidades)
    into v_ac, v_em, v_un
    from private.origem_acabamentos_precificados(v_sku, p_quantidade, p_max_horas, true) a;
  if v_em is null then
    -- Consulta recente sem acabamentos (produto sem opção extra) também é resposta válida
    select o.consultado_em, o.detalhe into v_em, d from public.origem_consultas o
     where o.sku = v_sku and (o.status in ('confere', 'custo_subiu', 'custo_caiu') or (o.status = 'inconclusivo' and o.detalhe ->> 'motivo' = 'variacao_fora_da_faixa')) and o.detalhe ? 'ficha'
       and o.consultado_em > now() - make_interval(secs => (coalesce(p_max_horas, 6) * 3600)::double precision)
     order by o.consultado_em desc limit 1;
    if v_em is null then return jsonb_build_object('ok', false, 'motivo', 'sem_cache'); end if;
  else
    select o.detalhe into d from public.origem_consultas o where o.sku = v_sku and o.consultado_em = v_em limit 1;
  end if;
  -- Ficha pública (sem referência do fornecedor nem peso)
  select coalesce(jsonb_object_agg(k.chave, d -> 'ficha' ->> k.orig) filter (where nullif(d -> 'ficha' ->> k.orig, '') is not null), '{}'::jsonb) into v_ficha
    from (values ('tamanho_final', 'Tamanho final'), ('material', 'Papel/Material'), ('gramatura', 'Gramatura'), ('cores', 'Cores'), ('enobrecimento', 'Enobrecimento'),
                 ('tamanho_arte_com_sangria', 'Tamanho da arte com sangria')) k(chave, orig);
  return jsonb_build_object('ok', true, 'fonte', 'cache', 'consultado_ha_min', round(extract(epoch from now() - v_em) / 60),
    'unidades_consideradas', v_un, 'acabamentos', v_ac, 'ficha', v_ficha,
    'orientacao', 'Valores de venda calculados pelo banco para a quantidade informada. Ofereça só os acabamentos da lista; ja_incluso já vem no produto; sem_acrescimo é opção sem acréscimo (ex.: bastão do banner). Se o cliente escolher um, chame montar_orcamento com o campo acabamento igual ao nome da lista: o valor entra no total e o prazo ganha os dias adicionais.');
end $$;
revoke all on function public.origem_opcoes(text, integer, numeric) from public, anon, authenticated;
grant execute on function public.origem_opcoes(text, integer, numeric) to service_role;

-- 5) Alerta ao dono quando a consulta não respondeu a tempo (a Laura diz "vou confirmar com a produção").
create or replace function public.origem_consulta_falhou_alertar(p_conversation uuid, p_sku text, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_ct uuid; v_sku text := upper(left(btrim(coalesce(p_sku, '')), 40));
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select contact_id into v_ct from public.conversations where id = p_conversation;
  return public.alerta_criar('origem_consulta_falhou', 'alta', v_ct, p_conversation, null,
    'A Laura precisou confirmar acabamento, corte ou medida' || case when v_sku <> '' then ' do SKU ' || v_sku else '' end
      || ' com a produção (a consulta ao fornecedor não respondeu: ' || coalesce(left(p_motivo, 60), 'sem resposta') || '). Confira e responda o cliente.',
    jsonb_build_object('sku', v_sku, 'motivo', left(p_motivo, 120)),
    'origem_falha:' || coalesce(p_conversation::text, '-') || ':' || v_sku || ':' || to_char(now() at time zone 'America/Sao_Paulo', 'YYYYMMDDHH24'), null);
end $$;
revoke all on function public.origem_consulta_falhou_alertar(uuid, text, text) from public, anon, authenticated;
grant execute on function public.origem_consulta_falhou_alertar(uuid, text, text) to service_role;

-- 6) Custo do acabamento no item do orçamento (o financeiro e validar_margem passam a contar)
alter table public.orcamento_itens add column if not exists acabamento_custo_fornecedor numeric(12,2);

create or replace function private.orcamento_item_acabamento_custo()
returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.acabamento is not null and new.sku is not null and new.acabamento_custo_fornecedor is null then
    select a.custo_total into new.acabamento_custo_fornecedor from private.origem_acabamento_linha(new.sku, new.quantidade, new.acabamento) a;
  end if;
  return new;
end $$;
revoke all on function private.orcamento_item_acabamento_custo() from public;
drop trigger if exists orcamento_itens_acabamento_custo on public.orcamento_itens;
create trigger orcamento_itens_acabamento_custo before insert on public.orcamento_itens
  for each row execute function private.orcamento_item_acabamento_custo();

-- 7) montar_orcamento: o acabamento lido do fornecedor entra pelo PREÇO DE VENDA (antes era pela tabela fixa).
do $m$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('private.montar_orcamento_base(uuid,jsonb,jsonb)'::regprocedure);
  if position('lote4_acabamento_origem' in v_def) > 0 then return; end if;
  v_novo := replace(v_def,
    E'    if v_acab_nome is not null then\n      select nome, coalesce(custo_adicional, 0.00), coalesce(dias_uteis_adicionais, 0)',
    E'    if v_acab_nome is not null then /* lote4_acabamento_origem */\n      select a.nome, round(a.venda_total / v_qtd, 4), a.dias into v_acab_real, v_acab_custo, v_acab_dia\n        from private.origem_acabamento_linha(v_sku, v_qtd, v_acab_nome) a;\n      if not found then\n      select nome, coalesce(custo_adicional, 0.00), coalesce(dias_uteis_adicionais, 0)');
  v_novo := replace(v_novo,
    E'        v_acab_real := v_acab_nome;\n      end if;\n    end if;',
    E'        v_acab_real := v_acab_nome;\n      end if;\n      end if;\n    end if;');
  if v_novo = v_def or (length(v_novo) - length(v_def)) < 200 then
    raise exception 'montar_orcamento_base mudou: trecho do acabamento não encontrado';
  end if;
  execute v_novo;
end $m$;

do $f$
declare v_def text; v_novo text;
begin
  v_def := pg_get_functiondef('private.orcamento_financeiro(uuid)'::regprocedure);
  if position('acabamento_custo_fornecedor' in v_def) > 0 then return; end if;
  v_novo := replace(v_def,
    'coalesce(sum(coalesce(case when i.sku is null then i.custo_unitario end, p.cost) * i.quantidade), 0)',
    'coalesce(sum(coalesce(case when i.sku is null then i.custo_unitario end, p.cost) * i.quantidade + coalesce(i.acabamento_custo_fornecedor, 0)), 0)');
  if v_novo = v_def then raise exception 'orcamento_financeiro mudou: soma de custo não encontrada'; end if;
  execute v_novo;
end $f$;

-- 8) Alertas da origem com categoria própria no painel (Configurações > Notificações)
create or replace function private.alerta_categoria(p_tipo text)
returns text language sql immutable set search_path = '' as $$
  select case
    when p_tipo = 'pedido_pago' then 'pedido_pago'
    when p_tipo = 'novo_lead' then 'novo_lead'
    when p_tipo = 'arte_sem_pagamento' then 'arte_sem_pagamento'
    when p_tipo = 'cliente_quer_ligar' then 'cliente_quer_ligar'
    when p_tipo = 'cliente_enviou_arte' then 'cliente_enviou_arte'
    when p_tipo = 'cliente_quer_ver_arte' then 'cliente_quer_ver_arte'
    when p_tipo = 'nova_mensagem_humano' then 'nova_mensagem_humano'
    when p_tipo = 'pagamento_pendente_demora' then 'pagamento_pendente'
    when p_tipo = 'pedido_sem_arte' then 'pedido_sem_arte'
    when p_tipo like 'padrao_desconto%' then 'politica_desconto'
    when p_tipo = 'resumo' then 'resumo'
    when p_tipo = 'pagamento_problema' then 'pagamento_problema'
    when p_tipo = 'erro_workflow' then 'erro_sistema'
    when p_tipo = 'pedido_fora_das_regras' then 'pedido_regras'
    when p_tipo = 'orcamento_valor_alto' then 'orcamento_valor_alto'
    when p_tipo in ('origem_sessao_expirada', 'origem_sessao_voltou', 'origem_custo_atualizado', 'origem_divergencia') then 'origem_fornecedor'
    else 'atencao_agente' end;
$$;

update public.app_settings
   set value = jsonb_set(value, '{tipos,origem_fornecedor}', '{"push": true, "whatsapp": true, "fura_silencio": false}'::jsonb, true)
 where key = 'notificacoes' and not (value -> 'tipos' ? 'origem_fornecedor');

-- 9) Sessão: alerta na 3ª falha (já existia) + aviso de que voltou
create or replace function public.origem_sessao_registrar(p_token text, p_logado boolean, p_motivo text default null)
returns jsonb language plpgsql security definer set search_path = ''
as $$
declare v_ok text; v_antes boolean; v_falhas integer; v_agora boolean;
begin
  select valor into v_ok from public.app_segredos where chave = 'origem_sessao_token';
  if v_ok is null or p_token is distinct from v_ok then return jsonb_build_object('ok', false); end if;
  select logado, falhas_seguidas into v_antes, v_falhas from public.origem_sessao where id;
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  if p_logado then
    update public.origem_sessao set logado = true, motivo = left(p_motivo, 200), atualizado_em = now(), falhas_seguidas = 0 where id;
    if v_antes is false then
      perform public.alerta_criar('origem_sessao_voltou', 'baixa', null, null, null,
        'A sessão no site do fornecedor voltou. A Laura já confere acabamentos, corte e medida ao vivo de novo.',
        '{}'::jsonb, null, null);
    end if;
    return jsonb_build_object('ok', true, 'antes', v_antes, 'agora', true);
  end if;
  v_falhas := coalesce(v_falhas, 0) + 1;
  v_agora := case when v_falhas >= 3 then false else coalesce(v_antes, true) end;
  update public.origem_sessao set logado = v_agora, motivo = left(p_motivo, 200), atualizado_em = now(), falhas_seguidas = v_falhas where id;
  if v_falhas = 3 then
    perform public.alerta_criar('origem_sessao_expirada', 'alta', null, null, null,
      'A sessão logada no site do fornecedor caiu (3 verificações seguidas falharam). Abra o navegador da VPS e entre de novo. Enquanto isso, a Laura responde "vou confirmar com a produção" quando o cliente pedir acabamento, corte ou medida fora do catálogo.',
      jsonb_build_object('motivo', left(p_motivo, 200)), null, null);
  end if;
  return jsonb_build_object('ok', true, 'antes', v_antes, 'agora', v_agora, 'falhas_seguidas', v_falhas);
end $$;
revoke all on function public.origem_sessao_registrar(text, boolean, text) from public;
grant execute on function public.origem_sessao_registrar(text, boolean, text) to anon, authenticated, service_role;
