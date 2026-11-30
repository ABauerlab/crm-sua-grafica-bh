-- Lote A (30/11/2026), ajuste 2: quando o cliente escolheu um valor, o orçamento não troca o item pelo "lote maior mais barato"
-- (a regra comparava só a descrição e podia trocar CVL1000 R$ 181,42 por outro produto de 2.000 un.).

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_cv uuid; v_vistos text[] := '{}'; v_exec_n integer := 0; v_valores numeric[] := '{}'; it jsonb; v_novos jsonb := '[]'::jsonb;
  v_sku text; v_qtd numeric; v_lote integer; v_preco numeric; v_cands text[]; v_ajuste text := null;
  v_escolha boolean := false; v_sig text; o public.orcamentos%rowtype; v_res jsonb; v_id uuid;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;

  if jsonb_typeof(p_itens) = 'array' then
    select id into v_cv from public.conversations where contact_id = p_contact order by created_at limit 1;
    -- SKUs que a Laura realmente viu nesta conversa (buscas das últimas 48 h) e os de orçamentos recentes do contato.
    select coalesce(array_agg(distinct s), '{}') into v_vistos from (
      select unnest(e.skus_vistos) s from public.agente_execucoes e where e.conversation_id = v_cv and e.iniciado_em > now() - interval '48 hours'
      union
      select i.sku from public.orcamento_itens i join public.orcamentos oo on oo.id = i.orcamento_id
       where oo.contact_id = p_contact and oo.criado_em > now() - interval '7 days' and i.sku is not null) z where s is not null;
    select count(*) into v_exec_n from public.agente_execucoes e where e.conversation_id = v_cv and e.iniciado_em > now() - interval '48 hours' and cardinality(e.skus_vistos) > 0;
    -- valores em reais que o cliente digitou nas últimas mensagens (ex.: "144,99").
    -- valores em reais da mensagem MAIS RECENTE do cliente que cita preço (ex.: "144,99"), nos últimos 90 minutos.
    select coalesce(array_agg(distinct (replace(g[1], '.', '') || '.' || g[2])::numeric), '{}') into v_valores from (
      select regexp_matches(m.body, '(\d{1,3}(?:\.\d{3})*|\d+),(\d{2})(?!\d)', 'g') g
        from (select x.body from public.messages x where x.conversation_id = v_cv and x.direction = 'in' and x.type = 'text' and x.body ~ '\d,\d{2}(\D|$)'
                 and x.created_at > now() - interval '90 minutes' order by x.created_at desc limit 1) m) q;

    for it in select * from jsonb_array_elements(p_itens) loop
      v_sku := upper(btrim(coalesce(it ->> 'sku', '')));
      if v_sku <> '' then
        select c.quantidade into v_lote from public.catalogo c where c.sku = v_sku;
        v_qtd := coalesce(nullif(regexp_replace(coalesce(it ->> 'quantidade', ''), '[^0-9.]', '', 'g'), '')::numeric, 1);
        select c.preco_venda into v_preco from public.catalogo c where c.sku = v_sku;
        if v_preco is not null and cardinality(v_valores) > 0 and (it ->> 'unidades') is null and round(v_preco * v_qtd, 2) = any (v_valores) then v_escolha := true; end if;
        if v_lote is not null and v_preco is not null and cardinality(v_valores) > 0 and (it ->> 'unidades') is null
           and not (round(v_preco * v_qtd, 2) = any (v_valores)) then
          select array_agg(c.sku order by c.sku) into v_cands from public.catalogo c
           where c.sku = any (v_vistos) and c.sku <> v_sku and c.quantidade = v_lote and coalesce(c.vendavel, false)
             and c.preco_venda is not null and round(c.preco_venda * v_qtd, 2) = any (v_valores);
          if v_cands is not null and cardinality(v_cands) = 1 then
            v_ajuste := coalesce(v_ajuste, '') || format('item alinhado ao valor que o cliente escolheu (%s). ', (select to_char(c.preco_venda * v_qtd, 'FM999G990D00') from public.catalogo c where c.sku = v_cands[1]));
            it := it || jsonb_build_object('sku', v_cands[1]);
            v_sku := v_cands[1];
            v_escolha := true;
          elsif v_cands is not null and cardinality(v_cands) > 1 then
            return jsonb_build_object('status', 'bloqueado', 'motivo', 'valor_ambiguo',
              'alternativa', 'O cliente citou um valor que bate com mais de uma opção. Confirme com ele qual opção quer (diferencial ou acabamento) antes de montar o orçamento.');
          end if;
        end if;
        if v_exec_n > 0 and not (v_sku = any (v_vistos)) and exists (select 1 from public.catalogo c where c.sku = v_sku) then
          return jsonb_build_object('status', 'bloqueado', 'motivo', 'item_nao_conferido',
            'alternativa', 'Este item não foi o que você buscou nesta conversa. Rode buscar_produto de novo e use só uma opção devolvida na busca, com o valor que o cliente escolheu.');
        end if;
      end if;
      v_novos := v_novos || jsonb_build_array(it);
    end loop;
  else
    v_novos := p_itens;
  end if;

  -- Idempotência: mesmo contato, mesmos itens e opções nos últimos 15 minutos reaproveita o orçamento (e o link).
  v_sig := md5((select coalesce(jsonb_agg(e order by e::text), '[]'::jsonb)::text from jsonb_array_elements(case when jsonb_typeof(v_novos) = 'array' then v_novos else '[]'::jsonb end) e) || coalesce(p_opcoes, '{}'::jsonb)::text);
  select * into o from public.orcamentos x
   where x.contact_id = p_contact and x.assinatura_pedido = v_sig and x.criado_em > now() - interval '15 minutes'
     and x.status in ('rascunho', 'enviado') and x.resposta_montar is not null
   order by x.criado_em desc limit 1;
  if found then
    return o.resposta_montar || jsonb_build_object('reutilizado', true,
      'orientacao_reuso', 'Este orçamento já foi montado há pouco para o mesmo pedido. Mantive o mesmo número e o mesmo link. Não gere outro.');
  end if;

  -- Cliente escolheu um valor específico: o orçamento não troca o item por outro "lote maior mais barato" de acabamento diferente.
  v_res := private.montar_orcamento_pre_lote_a(p_contact, v_novos, case when v_escolha then coalesce(p_opcoes, '{}'::jsonb) || jsonb_build_object('nao_otimizar_lote', 'true') else p_opcoes end);
  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' then
    v_id := (v_res ->> 'orcamento_id')::uuid;
    update public.orcamentos set assinatura_pedido = v_sig, resposta_montar = v_res where id = v_id;
    if v_ajuste is not null then v_res := v_res || jsonb_build_object('aviso_ajuste', btrim(v_ajuste)); end if;
  end if;
  return v_res;
end $$;

revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;
