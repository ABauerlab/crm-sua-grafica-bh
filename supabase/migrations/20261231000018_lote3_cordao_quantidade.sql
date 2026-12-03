-- Lote 3 (02/12/2026), ajuste do montar_orcamento: o aviso de cordão x crachá/credencial também vale quando o item vem só
-- com "quantidade" (lotes), como no caso Filipe (1 credencial de 20 + 1 cordão de 12), e os lotes do modelo saem em ordem numérica.
create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare
  it jsonb; v_novos jsonb := '[]'::jsonb; cl record; v_un int; v_lotes int; v_aj int; v_outros text;
  v_ajustes jsonb := '[]'::jsonb; v_avisos text[] := '{}'; v_cord int := 0; v_ident int := 0;
  v_res jsonb; v_id uuid; q record; v_cot record; v_skus text[]; v_un_lote int;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  /* lote3_lote_cordao */
  if jsonb_typeof(p_itens) = 'array' then
    for it in select * from jsonb_array_elements(p_itens) loop
      select c.sku, c.quantidade, c.grupo_produto, c.descricao, c.especificacao_normalizada into cl
        from public.catalogo c where c.sku = upper(btrim(coalesce(it ->> 'sku', '')));
      v_un := case when coalesce(it ->> 'unidades', '') ~ '^\s*[0-9]+\s*$' then (it ->> 'unidades')::int end;
      v_un_lote := case when v_un is null and coalesce(it ->> 'quantidade', '') ~ '^\s*[0-9]+\s*$' and cl.sku is not null
                        then (it ->> 'quantidade')::int * coalesce(cl.quantidade, 1) end;
      if cl.sku is not null and coalesce(cl.grupo_produto, '') ~* 'cord' and coalesce(cl.quantidade, 1) > 1 and v_un is not null and v_un > 0
         and mod(v_un, cl.quantidade) <> 0 then
        v_lotes := ceil(v_un::numeric / cl.quantidade)::int;
        v_aj := v_lotes * cl.quantidade;
        select string_agg(x.q::text, ', ' order by x.q) into v_outros from (select distinct c2.quantidade q from public.catalogo c2
         where c2.active and coalesce(c2.vendavel, false) and c2.grupo_produto = cl.grupo_produto
           and regexp_replace(coalesce(c2.especificacao_normalizada, ''), '\s[0-9]+$', '') = regexp_replace(coalesce(cl.especificacao_normalizada, ''), '\s[0-9]+$', '')) x;
        it := it || jsonb_build_object('quantidade', v_lotes, 'unidades', v_aj);
        v_ajustes := v_ajustes || jsonb_build_object('item', left(cl.descricao, 60), 'pedido', v_un, 'quantidade_ajustada', v_aj, 'lote', cl.quantidade);
        v_avisos := array_append(v_avisos, format('O cordão é vendido em lotes de %s unidades: para %s unidades o orçamento saiu com %s (%s lote(s)). Diga isso ao cliente com clareza%s.',
          cl.quantidade, v_un, v_aj, v_lotes, case when v_outros is not null then ' (lotes deste modelo: ' || v_outros || ')' else '' end));
        v_un := v_aj;
      end if;
      if cl.sku is not null and coalesce(v_un, v_un_lote) is not null then
        if coalesce(cl.grupo_produto, '') ~* 'cord' then v_cord := v_cord + coalesce(v_un, v_un_lote);
        elsif coalesce(cl.grupo_produto, '') || ' ' || coalesce(cl.descricao, '') ~* '(crach|credenc|identifica)' then v_ident := v_ident + coalesce(v_un, v_un_lote); end if;
      end if;
      v_novos := v_novos || jsonb_build_array(it);
    end loop;
    if v_cord > 0 and v_ident > 0 and v_cord <> v_ident then
      v_avisos := array_append(v_avisos, format('A quantidade de cordões (%s) é diferente da de crachás/credenciais (%s). Avise o cliente e confirme se é isso mesmo.', v_cord, v_ident));
    end if;
  else
    v_novos := p_itens;
  end if;

  v_res := private.montar_orcamento_pre_lote3(p_contact, v_novos, p_opcoes);

  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' then
    v_id := (v_res ->> 'orcamento_id')::uuid;
    /* lote3_frete_cotacao */
    select o.id, o.conversation_id, o.cep, o.frete_modo, o.frete_valor into q from public.orcamentos o where o.id = v_id;
    if found and q.frete_modo = 'correios' and q.cep is not null then
      select coalesce(array_agg(i.sku), '{}') into v_skus from public.orcamento_itens i where i.orcamento_id = v_id and i.sku is not null;
      select c.id, c.valor, c.skus into v_cot from public.frete_cotacoes c
       where c.conversation_id = q.conversation_id and c.cep = q.cep and c.servico = lower(coalesce(p_opcoes ->> 'frete_servico', ''))
         and c.valor = q.frete_valor and c.criado_em > now() - interval '3 days'
       order by (c.skus is not null and c.skus && v_skus) desc, c.criado_em desc limit 1;
      if found then
        update public.orcamentos set frete_cotacao_id = v_cot.id where id = v_id;
        if v_cot.skus is not null and not (v_cot.skus && v_skus) then
          v_avisos := array_append(v_avisos, 'O frete foi cotado para outro produto: chame verificar_frete com os itens deste orçamento antes de citar o valor do frete.');
        end if;
      end if;
    end if;
    if jsonb_array_length(v_ajustes) > 0 then v_res := v_res || jsonb_build_object('quantidade_ajustada', v_ajustes); end if;
    if cardinality(v_avisos) > 0 then v_res := v_res || jsonb_build_object('aviso_lote', array_to_string(v_avisos, ' ')); end if;
  end if;
  return v_res;
end $function$;

