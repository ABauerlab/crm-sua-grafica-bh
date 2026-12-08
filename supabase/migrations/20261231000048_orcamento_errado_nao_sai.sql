-- Orçamento errado não sai (08/12/2026, decisão do dono: o erro tem de ser impossível, sem parar o atendimento).
-- Para as chamadas da Laura (service role) o montar_orcamento passa a DESCARTAR o orçamento quando (a) o total não é um dos valores
-- oferecidos antes da escolha do cliente ou (b) algum SKU não foi devolvido por buscar_produto nesta conversa. Em vez do orçamento,
-- a Laura recebe status 'bloqueado' com o caminho de volta (SKUs oferecidos ou "rode buscar_produto") e NENHUM total para citar.
-- O orçamento descartado vira 'cancelado' e não serve para PDF, link nem pagamento. O dono logado (edição manual) segue só com aviso.
-- PDF e link repetem a conferência de SKU como segunda barreira.

create or replace function private.tags_acabamento(p_sku text)
returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce((select array_agg(t order by t) from public.catalogo_acabamento a, unnest(a.tags) t where a.sku = p_sku), '{}'::text[]);
$$;
revoke all on function private.tags_acabamento(text) from public, anon;

-- Composição de lotes: o SKU pedido nunca é trocado por outro de acabamento diferente.
create or replace function private.orcamento_composicao_lotes(p_sku text, p_unidades integer)
returns table (sku text, pacotes integer, lote integer)
language plpgsql stable security definer set search_path = '' as $$
declare
  qs integer[]; ps numeric[]; ks text[]; v_m integer; v_n integer; v_dp numeric[]; v_pk integer[]; v_cnt integer[];
  u integer; j integer; v_custo numeric; v_alvo integer; v_best numeric;
begin
  if p_unidades is null or p_unidades < 1 or p_unidades > 50000 then return; end if;
  v_n := p_unidades;
  select array_agg(z.q order by z.q), array_agg(z.p order by z.q), array_agg(z.k order by z.q)
    into qs, ps, ks
    from (select distinct on (x.quantidade) x.quantidade as q, x.preco_venda as p, x.sku as k
            from public.catalogo c
            join public.catalogo x on x.categoria = c.categoria and x.descricao = c.descricao
                                  and x.cores is not distinct from c.cores and x.tamanho_mm is not distinct from c.tamanho_mm
           where c.sku = upper(btrim(p_sku)) and x.active and x.vendavel and x.preco_venda is not null and coalesce(x.quantidade, 0) >= 1
             -- 08/12/2026: só combina SKUs do MESMO acabamento (verniz, laminação, hot stamping...). Antes pegava o mais barato de qualquer
             -- acabamento e trocava o produto pedido pelo simples (caso Rodrigo: GVLF1 R$ 144,99 virou SV1200 R$ 131,99).
             and (x.sku = c.sku or private.tags_acabamento(x.sku) = private.tags_acabamento(c.sku))
           order by x.quantidade, (x.sku = c.sku) desc, x.preco_venda, x.sku) z;
  if qs is null then return; end if;
  v_m := qs[array_upper(qs, 1)];
  v_dp := array_fill(null::numeric, array[v_n + v_m + 1]);
  v_pk := array_fill(0, array[v_n + v_m + 1]);
  v_dp[1] := 0;
  for u in 1 .. v_n + v_m loop
    for j in 1 .. array_length(qs, 1) loop
      if u >= qs[j] and v_dp[u - qs[j] + 1] is not null then
        v_custo := v_dp[u - qs[j] + 1] + ps[j];
        if v_dp[u + 1] is null or v_custo < v_dp[u + 1] then v_dp[u + 1] := v_custo; v_pk[u + 1] := j; end if;
      end if;
    end loop;
  end loop;
  if v_dp[v_n + 1] is not null then
    v_alvo := v_n;
  else
    for u in v_n + 1 .. v_n + v_m loop
      if v_dp[u + 1] is not null and (v_best is null or v_dp[u + 1] < v_best) then v_best := v_dp[u + 1]; v_alvo := u; end if;
    end loop;
  end if;
  if v_alvo is null then return; end if;
  v_cnt := array_fill(0, array[array_length(qs, 1)]);
  u := v_alvo;
  while u > 0 loop j := v_pk[u + 1]; v_cnt[j] := v_cnt[j] + 1; u := u - qs[j]; end loop;
  for j in 1 .. array_length(qs, 1) loop
    if v_cnt[j] > 0 then sku := ks[j]; pacotes := v_cnt[j]; lote := qs[j]; return next; end if;
  end loop;
end $$;

-- As conferências acham a conversa pelo contato quando o orçamento ainda não tem conversation_id.
create or replace function private.valor_oferecido_conferir(p_orcamento uuid)
returns jsonb language plpgsql stable security definer set search_path = '' as $function$
declare
  o record; v_choice record; v_prev record; v_q numeric[]; v_ok boolean; v_cand jsonb;
begin
  select q.id, coalesce(q.conversation_id, (select cv.id from public.conversations cv where cv.contact_id = q.contact_id limit 1)) as conversation_id, q.total, q.subtotal, q.frete_valor, q.criado_em into o from public.orcamentos q where q.id = p_orcamento;
  if not found or o.conversation_id is null or coalesce(o.total, 0) <= 0 then return jsonb_build_object('ok', true); end if;

  select m.id, m.created_at, m.body into v_choice from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'in' and m.type in ('text', 'audio') and m.deleted_at is null
     and m.created_at < o.criado_em + interval '1 minute' and m.created_at > o.criado_em - interval '12 hours'
   order by m.created_at desc limit 1;
  if not found or not private.msg_confirma_pedido(regexp_replace(coalesce(v_choice.body, ''), '^\[[áa]udio\]\s*', '')) then
    return jsonb_build_object('ok', true);
  end if;

  select m.body into v_prev from public.messages m
   where m.conversation_id = o.conversation_id and m.direction = 'out' and m.deleted_at is null
     and m.created_at < v_choice.created_at and m.created_at > v_choice.created_at - interval '12 hours'
     and cardinality(private.valores_citados(m.body)) > 0
   order by m.created_at desc limit 1;
  if not found then return jsonb_build_object('ok', true); end if;

  v_q := private.valores_citados(v_prev.body);
  v_ok := exists (select 1 from unnest(v_q) q
                  where abs(q - o.total) < 0.01 or abs(q - coalesce(o.subtotal, o.total)) < 0.01
                     or abs(q - (o.total - coalesce(o.frete_valor, 0))) < 0.01);
  if v_ok then return jsonb_build_object('ok', true); end if;

  -- SKUs que a busca devolveu nas últimas rodadas e cujo preço é um dos valores oferecidos
  select coalesce(jsonb_agg(jsonb_build_object('valor', t.preco_venda, 'sku', t.sku, 'descricao', t.descricao) order by t.preco_venda, t.sku), '[]'::jsonb)
    into v_cand
    from (select distinct c.sku, c.preco_venda, left(c.descricao, 60) descricao
            from public.agente_execucoes e
            cross join lateral jsonb_array_elements_text(to_jsonb(e.skus_vistos)) s(sku)
            join public.catalogo c on c.sku = s.sku
           where e.conversation_id = o.conversation_id and e.iniciado_em > o.criado_em - interval '12 hours' and e.iniciado_em < o.criado_em
             and exists (select 1 from unnest(v_q) q where abs(q - c.preco_venda) < 0.01)) t;
  return jsonb_build_object('ok', false, 'total', o.total, 'oferecido', to_jsonb(v_q), 'candidatos', v_cand);
end;
$function$;

revoke all on function private.valor_oferecido_conferir(uuid) from public, anon;

create or replace function private.skus_nao_vistos(p_orcamento uuid)
returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(distinct i.sku), '{}')
    from (select q.id, coalesce(q.conversation_id, (select cv.id from public.conversations cv where cv.contact_id = q.contact_id limit 1)) as conversation_id
            from public.orcamentos q where q.id = p_orcamento) o
    join public.orcamento_itens i on i.orcamento_id = o.id and i.sku is not null
   where o.conversation_id is not null
     and exists (select 1 from public.agente_execucoes e where e.conversation_id = o.conversation_id and e.iniciado_em > now() - interval '48 hours' and cardinality(e.skus_vistos) > 0)
     and not exists (select 1 from public.agente_execucoes e
                      where e.conversation_id = o.conversation_id and e.iniciado_em > now() - interval '48 hours' and i.sku = any (e.skus_vistos));
$$;

revoke all on function private.skus_nao_vistos(uuid) from public, anon;

create or replace function private.chamada_do_agente()
returns boolean language sql stable set search_path = '' as $$
  select coalesce(nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'role', current_setting('request.jwt.claim.role', true), '') = 'service_role';
$$;
revoke all on function private.chamada_do_agente() from public, anon;

-- SKUs do orçamento que NÃO foram pedidos e são gêmeos (mesma descrição, cores e tamanho) de um pedido com outro acabamento.
create or replace function private.itens_trocados(p_orcamento uuid, p_itens jsonb)
returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(distinct i.sku), '{}')
    from public.orcamento_itens i
    join public.catalogo s on s.sku = i.sku
   where i.orcamento_id = p_orcamento and i.sku is not null and jsonb_typeof(p_itens) = 'array'
     and not exists (select 1 from jsonb_array_elements(p_itens) e where upper(btrim(coalesce(e ->> 'sku', ''))) = i.sku)
     and exists (select 1 from jsonb_array_elements(p_itens) e
                   join public.catalogo r on r.sku = upper(btrim(coalesce(e ->> 'sku', '')))
                  where r.categoria = s.categoria and r.descricao = s.descricao and r.cores is not distinct from s.cores and r.tamanho_mm is not distinct from s.tamanho_mm)
     and not exists (select 1 from jsonb_array_elements(p_itens) e
                   join public.catalogo r on r.sku = upper(btrim(coalesce(e ->> 'sku', '')))
                  where r.categoria = s.categoria and r.descricao = s.descricao and r.cores is not distinct from s.cores and r.tamanho_mm is not distinct from s.tamanho_mm
                    and private.tags_acabamento(r.sku) = private.tags_acabamento(s.sku));
$$;
revoke all on function private.itens_trocados(uuid, jsonb) from public, anon;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_res jsonb; v_chk jsonb; v_id uuid; v_nv text[]; v_msg text := ''; v_motivo text; v_conv uuid; v_tr text[]; v_agente boolean := private.chamada_do_agente();
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  v_res := private.montar_orcamento_pre_valor(p_contact, p_itens, p_opcoes);
  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' and (v_res ->> 'orcamento_id') is not null then
    v_id := (v_res ->> 'orcamento_id')::uuid;
    v_chk := private.valor_oferecido_conferir(v_id);
    v_nv := private.skus_nao_vistos(v_id);
    v_tr := private.itens_trocados(v_id, p_itens);
    if cardinality(v_tr) > 0 then
      v_msg := 'Um item saiu com acabamento diferente do pedido (SKU ' || array_to_string(v_tr, ', ') || '). Monte o orçamento de novo com o SKU exato da opção que o cliente escolheu.';
      v_motivo := 'item_trocado';
    end if;
    if not coalesce((v_chk ->> 'ok')::boolean, true) then v_msg := private.valor_oferecido_texto(v_chk); v_motivo := 'valor_diferente_do_oferecido'; end if;
    if cardinality(v_nv) > 0 then
      v_msg := btrim(v_msg || ' O SKU ' || array_to_string(v_nv, ', ') || ' não foi devolvido por buscar_produto nesta conversa. Rode buscar_produto para o produto, o papel, o acabamento e a tiragem exatos que o cliente escolheu, use só o SKU que ele devolver e monte o orçamento de novo.');
      v_motivo := coalesce(v_motivo, 'item_nao_conferido');
    end if;
    if v_msg <> '' then
      select coalesce(o.conversation_id, (select cv.id from public.conversations cv where cv.contact_id = o.contact_id limit 1)) into v_conv from public.orcamentos o where o.id = v_id;
      if v_conv is not null then
        insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
          values (v_conv, 'sistema', case when v_agente then 'orcamento_errado_descartado' else 'valor_diferente_do_oferecido_avisado' end,
                  jsonb_build_object('orcamento', v_id, 'motivo', v_motivo, 'total', v_chk -> 'total', 'oferecido', v_chk -> 'oferecido', 'candidatos', v_chk -> 'candidatos', 'skus_nao_vistos', v_nv),
                  case when v_agente then 'bloqueado' else 'aviso' end, 'public.montar_orcamento');
      end if;
      if v_agente then
        update public.orcamentos set status = 'cancelado' where id = v_id and status in ('rascunho', 'enviado');
        return jsonb_build_object('status', 'bloqueado', 'motivo', v_motivo,
          'alternativa', 'Este orçamento foi descartado e NÃO existe valor para citar ao cliente. ' || v_msg
            || ' Se ficou dúvida do que o cliente quer, pergunte citando o valor de cada opção. Não diga ao cliente que houve bloqueio.');
      end if;
      v_res := v_res || jsonb_build_object('aviso_valor', 'ATENÇÃO: ' || v_msg);
    end if;
  end if;
  return v_res;
end;
$function$;
revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;

-- PDF e link: segunda barreira também para SKU que a busca não devolveu (só chamadas da Laura).
create or replace function public.orcamento_valor_confirmado(p_orcamento uuid)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare c jsonb; o record; v_nv text[];
begin
  select conversation_id into o from public.orcamentos where id = p_orcamento;
  c := private.valor_oferecido_conferir(p_orcamento);
  if not coalesce((c ->> 'ok')::boolean, true) then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
      values (o.conversation_id, 'sistema', 'valor_diferente_do_oferecido_bloqueado',
              jsonb_build_object('orcamento', p_orcamento, 'total', c -> 'total', 'oferecido', c -> 'oferecido', 'candidatos', c -> 'candidatos'), 'bloqueado', 'public.orcamento_valor_confirmado');
    return jsonb_build_object('permitido', false, 'motivo', 'valor_diferente_do_oferecido',
      'orientacao', 'Antes de enviar PDF ou link: ' || private.valor_oferecido_texto(c) || ' Não diga ao cliente que houve bloqueio.');
  end if;
  if private.chamada_do_agente() then
    v_nv := private.skus_nao_vistos(p_orcamento);
    if cardinality(v_nv) > 0 then
      insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
        values (o.conversation_id, 'sistema', 'sku_nao_conferido_bloqueado', jsonb_build_object('orcamento', p_orcamento, 'skus', v_nv), 'bloqueado', 'public.orcamento_valor_confirmado');
      return jsonb_build_object('permitido', false, 'motivo', 'item_nao_conferido',
        'orientacao', 'Antes de enviar PDF ou link: o SKU ' || array_to_string(v_nv, ', ') || ' não foi devolvido por buscar_produto nesta conversa. Rode buscar_produto para o produto exato que o cliente escolheu, monte o orçamento de novo com o SKU devolvido e só então envie. Não diga ao cliente que houve bloqueio.');
    end if;
  end if;
  return jsonb_build_object('permitido', true);
end;
$function$;
revoke all on function public.orcamento_valor_confirmado(uuid) from public, anon;
grant execute on function public.orcamento_valor_confirmado(uuid) to service_role;
