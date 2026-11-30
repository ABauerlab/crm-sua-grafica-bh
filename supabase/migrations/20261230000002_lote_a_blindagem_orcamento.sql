-- Lote A (30/11/2026): blindagem do orçamento.
-- 1) O SKU/valor que o cliente escolheu é o que vira orçamento (casos Guilherme SG-0675/76/77, Michel SG-0659, Wellington SG-0671:
--    a Laura passou SV1200 (R$ 131,99) mesmo com o cliente escolhendo R$ 144,99 ou R$ 181,42, SKUs que ela mesma tinha buscado).
-- 2) Idempotência: o mesmo item/quantidade/opções nos últimos 15 minutos reaproveita o orçamento (e o link), sem cancelar o anterior.
-- 3) IA devolvida com conversa humana recente não reprocessa sozinha a última mensagem (caso Guilherme, 7 min depois do dono).
-- 4) Checkout /pagar mostra o percentual do desconto especial (ex.: "Desconto (3%)").
-- Aditiva e idempotente.

alter table public.orcamentos add column if not exists assinatura_pedido text;
alter table public.orcamentos add column if not exists resposta_montar jsonb;
create index if not exists orcamentos_assinatura_idx on public.orcamentos (contact_id, assinatura_pedido, criado_em desc) where assinatura_pedido is not null;

do $mig$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'montar_orcamento_pre_lote_a') then
    alter function public.montar_orcamento(uuid, jsonb, jsonb) set schema private;
    alter function private.montar_orcamento(uuid, jsonb, jsonb) rename to montar_orcamento_pre_lote_a;
  end if;
end $mig$;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare
  v_cv uuid; v_vistos text[] := '{}'; v_exec_n integer := 0; v_valores numeric[] := '{}'; it jsonb; v_novos jsonb := '[]'::jsonb;
  v_sku text; v_qtd numeric; v_lote integer; v_preco numeric; v_cands text[]; v_ajuste text := null;
  v_sig text; o public.orcamentos%rowtype; v_res jsonb; v_id uuid;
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
    select coalesce(array_agg(distinct (replace(g[1], '.', '') || '.' || g[2])::numeric), '{}') into v_valores from (
      select regexp_matches(m.body, '(\d{1,3}(?:\.\d{3})*|\d+),(\d{2})(?!\d)', 'g') g
        from (select x.body from public.messages x where x.conversation_id = v_cv and x.direction = 'in' and x.type = 'text' and x.body is not null
                 and x.created_at > now() - interval '90 minutes' order by x.created_at desc limit 3) m) q;

    for it in select * from jsonb_array_elements(p_itens) loop
      v_sku := upper(btrim(coalesce(it ->> 'sku', '')));
      if v_sku <> '' then
        select c.quantidade into v_lote from public.catalogo c where c.sku = v_sku;
        v_qtd := coalesce(nullif(regexp_replace(coalesce(it ->> 'quantidade', ''), '[^0-9.]', '', 'g'), '')::numeric, 1);
        select c.preco_venda into v_preco from public.catalogo c where c.sku = v_sku;
        if v_lote is not null and v_preco is not null and cardinality(v_valores) > 0 and (it ->> 'unidades') is null
           and not (round(v_preco * v_qtd, 2) = any (v_valores)) then
          select array_agg(c.sku order by c.sku) into v_cands from public.catalogo c
           where c.sku = any (v_vistos) and c.sku <> v_sku and c.quantidade = v_lote and coalesce(c.vendavel, false)
             and c.preco_venda is not null and round(c.preco_venda * v_qtd, 2) = any (v_valores);
          if v_cands is not null and cardinality(v_cands) = 1 then
            v_ajuste := coalesce(v_ajuste, '') || format('item alinhado ao valor que o cliente escolheu (%s). ', (select to_char(c.preco_venda * v_qtd, 'FM999G990D00') from public.catalogo c where c.sku = v_cands[1]));
            it := it || jsonb_build_object('sku', v_cands[1]);
            v_sku := v_cands[1];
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

  v_res := private.montar_orcamento_pre_lote_a(p_contact, v_novos, p_opcoes);
  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' then
    v_id := (v_res ->> 'orcamento_id')::uuid;
    update public.orcamentos set assinatura_pedido = v_sig, resposta_montar = v_res where id = v_id;
    if v_ajuste is not null then v_res := v_res || jsonb_build_object('aviso_ajuste', btrim(v_ajuste)); end if;
  end if;
  return v_res;
end $$;

revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;
revoke all on function private.montar_orcamento_pre_lote_a(uuid, jsonb, jsonb) from public, anon, authenticated;

-- 3) Devolver a conversa para a IA não reprocessa sozinho a última mensagem se um humano falou há menos de 60 min.
do $mig$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'agente_reprocessar_pre_lote_a') then
    alter function private.agente_reprocessar_conversa(uuid, text) rename to agente_reprocessar_pre_lote_a;
  end if;
end $mig$;

create or replace function private.agente_reprocessar_conversa(p_conv uuid, p_motivo text) returns boolean
language plpgsql security definer set search_path = '' as $$
begin
  if p_motivo = 'devolvida_para_ia' and exists (
       select 1 from public.messages h where h.conversation_id = p_conv and h.direction = 'out' and h.sent_by is not null
          and h.created_at > now() - interval '60 minutes') then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (p_conv, 'sistema', 'reprocessar_bloqueado', jsonb_build_object('motivo', 'humano_recente'), 'ok', 'private.agente_reprocessar_conversa');
    begin
      perform public.agente_chamar_dono(p_conv, 'IA devolvida com conversa humana recente: a última mensagem do cliente NÃO foi respondida pela IA. Responda você ou espere a próxima mensagem.', 'baixa', 'ia_devolvida_cautela');
    exception when others then null;
    end;
    return false;
  end if;
  return private.agente_reprocessar_pre_lote_a(p_conv, p_motivo);
end $$;
revoke all on function private.agente_reprocessar_conversa(uuid, text) from public, anon, authenticated;
revoke all on function private.agente_reprocessar_pre_lote_a(uuid, text) from public, anon, authenticated;

-- 4) Checkout: o desconto especial aparece com o percentual (o rótulo já existe no front: "Desconto (3%)").
do $mig$
begin
  if not exists (select 1 from pg_proc p join pg_namespace n on n.oid = p.pronamespace where n.nspname = 'private' and p.proname = 'checkout_carregar_pre_lote_a') then
    alter function public.checkout_carregar(text) set schema private;
    alter function private.checkout_carregar(text) rename to checkout_carregar_pre_lote_a;
  end if;
end $mig$;

create or replace function public.checkout_carregar(p_token text) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare r jsonb;
begin
  r := private.checkout_carregar_pre_lote_a(p_token);
  if coalesce((r ->> 'ok')::boolean, false) and coalesce((r ->> 'desconto_valor')::numeric, 0) > 0
     and coalesce((r ->> 'subtotal')::numeric, 0) > 0 and coalesce((r ->> 'desconto_pct')::numeric, 0) = 0 then
    r := jsonb_set(r, '{desconto_pct}', to_jsonb(round((r ->> 'desconto_valor')::numeric * 100 / (r ->> 'subtotal')::numeric, 1)));
  end if;
  return r;
end $$;
revoke all on function public.checkout_carregar(text) from public, anon, authenticated;
grant execute on function public.checkout_carregar(text) to service_role;
revoke all on function private.checkout_carregar_pre_lote_a(text) from public, anon, authenticated;
