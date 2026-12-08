-- Alerta ao dono quando o orçamento errado é descartado 2 vezes na mesma conversa (nunca bloqueia o atendimento).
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
      if v_agente and v_conv is not null and (select count(*) from public.agent_logs l where l.conversation_id = v_conv and l.action = 'orcamento_errado_descartado' and l.created_at > now() - interval '24 hours') >= 2 then
        begin
          perform public.alerta_criar('agente_chamado', 'baixa', (select o.contact_id from public.orcamentos o where o.id = v_id), v_conv, null,
            'A Laura montou orçamento com valor ou item diferente do oferecido 2 vezes nesta conversa. Vale conferir o atendimento.',
            jsonb_build_object('motivo', v_motivo), 'orcamento_errado_repetido:' || v_conv::text);
        exception when others then null;
        end;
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
