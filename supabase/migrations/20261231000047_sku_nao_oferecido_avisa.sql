-- SKU que a busca não devolveu nesta conversa (08/12/2026). O filtro do Lote A aceitava qualquer SKU que o cliente teve em orçamento
-- nos últimos 7 dias, e foi assim que o SV1200 (cartão simples) entrou no lugar do GVLF1 (premium) no caso Rodrigo, e o CH4X4500C
-- (sem hot stamping) no caso Claudinei. Agora o montar_orcamento AVISA a Laura (sem bloquear) para ela conferir com buscar_produto e refazer.
create or replace function private.skus_nao_vistos(p_orcamento uuid)
returns text[] language sql stable security definer set search_path = '' as $$
  select coalesce(array_agg(distinct i.sku), '{}')
    from public.orcamentos o
    join public.orcamento_itens i on i.orcamento_id = o.id and i.sku is not null
   where o.id = p_orcamento and o.conversation_id is not null
     and exists (select 1 from public.agente_execucoes e where e.conversation_id = o.conversation_id and e.iniciado_em > now() - interval '48 hours' and cardinality(e.skus_vistos) > 0)
     and not exists (select 1 from public.agente_execucoes e
                      where e.conversation_id = o.conversation_id and e.iniciado_em > now() - interval '48 hours' and i.sku = any (e.skus_vistos));
$$;
revoke all on function private.skus_nao_vistos(uuid) from public, anon;

create or replace function public.montar_orcamento(p_contact uuid, p_itens jsonb, p_opcoes jsonb default '{}'::jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $function$
declare v_res jsonb; v_chk jsonb; v_id uuid; v_nv text[]; v_msg text := '';
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  v_res := private.montar_orcamento_pre_valor(p_contact, p_itens, p_opcoes);
  if jsonb_typeof(v_res) = 'object' and v_res ->> 'status' = 'ok' and (v_res ->> 'orcamento_id') is not null then
    v_id := (v_res ->> 'orcamento_id')::uuid;
    v_chk := private.valor_oferecido_conferir(v_id);
    if not coalesce((v_chk ->> 'ok')::boolean, true) then v_msg := private.valor_oferecido_texto(v_chk); end if;
    v_nv := private.skus_nao_vistos(v_id);
    if cardinality(v_nv) > 0 then
      v_msg := v_msg || ' O SKU ' || array_to_string(v_nv, ', ') || ' do orçamento não foi devolvido por buscar_produto nesta conversa: confirme com buscar_produto o produto, o acabamento e a tiragem exatos que o cliente escolheu e refaça se for outro. Não descreva ao cliente um acabamento que o item do orçamento não tem.';
    end if;
    if v_msg <> '' then
      insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
        select o.conversation_id, 'sistema', 'valor_diferente_do_oferecido_avisado',
               jsonb_build_object('orcamento', o.id, 'total', v_chk -> 'total', 'oferecido', v_chk -> 'oferecido', 'candidatos', v_chk -> 'candidatos', 'skus_nao_vistos', v_nv), 'aviso', 'public.montar_orcamento'
          from public.orcamentos o where o.id = v_id and o.conversation_id is not null;
      v_res := v_res || jsonb_build_object('aviso_valor', 'ATENÇÃO, NÃO cite este total ainda. ' || btrim(v_msg));
    end if;
  end if;
  return v_res;
end;
$function$;
revoke all on function public.montar_orcamento(uuid, jsonb, jsonb) from public, anon;
grant execute on function public.montar_orcamento(uuid, jsonb, jsonb) to authenticated, service_role;
