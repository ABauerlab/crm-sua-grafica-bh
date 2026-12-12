-- Lote 6: funil da loja e ecommerce_resumo. Rodar em produção: nada é gravado (termina em exception).
do $$
declare v_s text := 'lote6test-' || replace(gen_random_uuid()::text, '-', ''); v_r jsonb; v_o uuid; v_antes jsonb; v_dep jsonb;
begin
  perform set_config('request.jwt.claims', (select jsonb_build_object('sub', p.id, 'role', 'authenticated', 'email', (select value ->> 'email' from public.app_settings where key = 'owner'))::text from public.profiles p limit 1), true);
  if (public.loja_evento_registrar(jsonb_build_object('tipo', 'purchase', 'event_id', 'x-' || v_s, 'sessao', v_s)) ->> 'ok')::boolean then raise exception 'LOTE6 FALHA: anon registrou purchase'; end if;
  if (public.loja_evento_registrar(jsonb_build_object('tipo', 'page_view', 'event_id', 'a', 'sessao', v_s)) ->> 'ok')::boolean then raise exception 'LOTE6 FALHA: event_id curto aceito'; end if;
  if (public.loja_evento_registrar(jsonb_build_object('tipo', 'page_view', 'event_id', 'pv-' || v_s, 'sessao', 'curta')) ->> 'ok')::boolean then raise exception 'LOTE6 FALHA: sessao curta aceita'; end if;
  v_antes := public.ecommerce_resumo(now() - interval '1 day', now() + interval '1 minute');
  perform public.loja_evento_registrar(jsonb_build_object('tipo', 'page_view', 'event_id', 'pv-' || v_s, 'sessao', v_s, 'url', 'https://x.com.br/p?nome=Maria#z'));
  perform public.loja_evento_registrar(jsonb_build_object('tipo', 'page_view', 'event_id', 'pv-' || v_s, 'sessao', v_s));  -- idempotente
  perform public.loja_evento_registrar(jsonb_build_object('tipo', 'add_to_cart', 'event_id', 'ac-' || v_s, 'sessao', v_s, 'ref', '1da998309dac', 'valor', 121.99));
  perform public.loja_evento_registrar(jsonb_build_object('tipo', 'begin_checkout', 'event_id', 'bc-' || v_s, 'sessao', v_s, 'valor', 121.99));
  if exists (select 1 from public.loja_eventos where sessao = v_s and url like '%?%') then raise exception 'LOTE6 FALHA: query string guardada'; end if;
  v_dep := public.ecommerce_resumo(now() - interval '1 day', now() + interval '1 minute');
  if (v_dep ->> 'visitas')::int <> (v_antes ->> 'visitas')::int + 1 or (v_dep ->> 'carrinhos')::int <> (v_antes ->> 'carrinhos')::int + 1
     or (v_dep ->> 'checkouts')::int <> (v_antes ->> 'checkouts')::int + 1 then raise exception 'LOTE6 FALHA: contagem %', v_dep; end if;
  -- pedido do site pago gera purchase; teste sai das métricas
  select id into v_o from public.orders where origin_label in ('site', 'ecommerce') limit 1;
  if v_o is not null then
    insert into public.carrinhos_abandonados (sessao, whatsapp, nome, itens, status, pedido_id) values (v_s, '31900000000', 'Teste', '[]'::jsonb, 'recuperado', v_o);
    update public.orders set teste = false where id = v_o and teste;
    update public.orders set payment_status = 'aprovado' where id = v_o and payment_status is distinct from 'aprovado';
    if not exists (select 1 from public.loja_eventos where tipo = 'purchase' and pedido_id = v_o) then raise exception 'LOTE6 FALHA: purchase nao nasceu'; end if;
    update public.orders set teste = true where id = v_o;
    v_r := public.ecommerce_resumo(now() - interval '1 day', now() + interval '1 minute');
    if (v_r ->> 'visitas')::int <> (v_antes ->> 'visitas')::int or (v_r ->> 'pagos')::int <> (v_antes ->> 'pagos')::int then raise exception 'LOTE6 FALHA: teste vazou nas metricas %', v_r; end if;
  end if;
  raise exception 'LOTE6 EVENTOS OK funil, idempotencia, sem query string, purchase, teste excluido';
end $$;
