-- Prompt 2: prévia protegida da arte no checkout /pagar/<token>.
-- O PDF original fica no bucket privado order-files (só atendente logado). O cliente só recebe imagens leves já
-- renderizadas com marca d'água nos pixels, no bucket privado arte-previas (URLs assinadas pela Edge Function).

insert into storage.buckets (id, name, public) values ('arte-previas', 'arte-previas', false)
on conflict (id) do nothing;

drop policy if exists arte_previas_select on storage.objects;
create policy arte_previas_select on storage.objects for select to authenticated
  using (bucket_id = 'arte-previas' and private.is_staff());
drop policy if exists arte_previas_insert on storage.objects;
create policy arte_previas_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'arte-previas' and private.is_staff());
drop policy if exists arte_previas_delete on storage.objects;
create policy arte_previas_delete on storage.objects for delete to authenticated
  using (bucket_id = 'arte-previas' and private.is_staff());

create table if not exists public.order_art_previews (
  id uuid primary key default gen_random_uuid(),
  order_id uuid not null references public.orders (id) on delete cascade,
  version integer not null,
  pages jsonb not null,                       -- [{ "n": 1, "rotulo": "Frente", "path": "<order>/..." }]
  original_file_id uuid references public.order_files (id) on delete set null,
  created_by uuid,
  created_at timestamptz not null default now(),
  approved_at timestamptz,
  unique (order_id, version)
);
alter table public.order_art_previews enable row level security;
drop policy if exists order_art_previews_select on public.order_art_previews;
create policy order_art_previews_select on public.order_art_previews for select to authenticated using (private.is_staff());
revoke insert, update, delete on public.order_art_previews from anon, authenticated;

-- Publica uma nova versão (v1, v2, v3...) sem tocar no link de pagamento; move arte_sem_pagamento para aguardando_pagamento.
create or replace function public.arte_previa_publicar(p_order uuid, p_paginas jsonb, p_original_path text, p_filename text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare o record; v_ver int; v_file uuid; v_n int; v_pg jsonb; v_i int := 0; v_pages jsonb := '[]'::jsonb; v_moveu boolean := false;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  select * into o from public.orders where id = p_order and excluido_em is null for update;
  if not found then return jsonb_build_object('ok', false, 'erro', 'pedido_inexistente'); end if;
  if o.stage not in ('arte_sem_pagamento', 'aguardando_pagamento', 'prova') then
    return jsonb_build_object('ok', false, 'erro', 'etapa_invalida', 'mensagem', 'A prévia só pode ser enviada em Arte s/ Pagamento, Aguardando pagamento ou Prova.');
  end if;
  if jsonb_typeof(p_paginas) <> 'array' then return jsonb_build_object('ok', false, 'erro', 'paginas_invalidas'); end if;
  v_n := jsonb_array_length(p_paginas);
  if v_n < 1 or v_n > 6 then return jsonb_build_object('ok', false, 'erro', 'paginas_invalidas', 'mensagem', 'A prévia aceita de 1 a 6 páginas.'); end if;
  if p_original_path is null or p_original_path not like p_order::text || '/%' then return jsonb_build_object('ok', false, 'erro', 'caminho_invalido'); end if;
  for v_pg in select * from jsonb_array_elements(p_paginas) loop
    v_i := v_i + 1;
    if coalesce(v_pg ->> 'path', '') not like p_order::text || '/%' then return jsonb_build_object('ok', false, 'erro', 'caminho_invalido'); end if;
    v_pages := v_pages || jsonb_build_array(jsonb_build_object('n', v_i, 'rotulo',
      case v_i when 1 then 'Frente' when 2 then 'Verso' else 'Página ' || v_i end, 'path', v_pg ->> 'path'));
  end loop;
  select coalesce(max(version), 0) + 1 into v_ver from public.order_art_previews where order_id = p_order;
  insert into public.order_files (order_id, kind, version, path, filename, status)
    values (p_order, 'arte', v_ver, p_original_path, left(coalesce(p_filename, 'arte.pdf'), 200), 'enviada') returning id into v_file;
  insert into public.order_art_previews (order_id, version, pages, original_file_id, created_by)
    values (p_order, v_ver, v_pages, v_file, auth.uid());
  if o.stage = 'arte_sem_pagamento' then
    update public.orders set stage = 'aguardando_pagamento' where id = p_order;
    v_moveu := true;
  end if;
  insert into public.order_events (order_id, kind, message)
    values (p_order, 'art', 'Prévia da arte v' || v_ver || ' publicada no checkout' || case when v_moveu then ' (pedido movido para Aguardando pagamento)' else '' end);
  return jsonb_build_object('ok', true, 'versao', v_ver, 'token', o.checkout_token, 'movido', v_moveu, 'pedido', o.number);
end;
$$;
revoke all on function public.arte_previa_publicar(uuid, jsonb, text, text) from public, anon;
grant execute on function public.arte_previa_publicar(uuid, jsonb, text, text) to authenticated;

-- Aprovação do cliente (idempotente, só a versão mais recente)
create or replace function public.checkout_aprovar_arte(p_token text, p_versao int) returns jsonb
language plpgsql security definer set search_path = '' as $$
declare o record; v record;
begin
  select * into o from public.orders where checkout_token = p_token and excluido_em is null;
  if not found then return jsonb_build_object('ok', false, 'erro', 'link_invalido'); end if;
  select * into v from public.order_art_previews where order_id = o.id order by version desc limit 1;
  if not found then return jsonb_build_object('ok', false, 'erro', 'sem_previa'); end if;
  if v.version <> p_versao then
    return jsonb_build_object('ok', false, 'erro', 'versao_desatualizada', 'mensagem', 'A arte foi atualizada. Confira a nova versão antes de aprovar.');
  end if;
  if v.approved_at is not null then return jsonb_build_object('ok', true, 'ja_aprovada', true, 'versao', v.version); end if;
  update public.order_art_previews set approved_at = now() where id = v.id;
  update public.orders set art_status = 'aprovada' where id = o.id and art_status <> 'aprovada';
  insert into public.order_events (order_id, kind, message) values (o.id, 'art', 'Cliente aprovou a prévia da arte v' || v.version || ' no checkout');
  return jsonb_build_object('ok', true, 'versao', v.version);
end;
$$;
revoke all on function public.checkout_aprovar_arte(text, int) from public, anon, authenticated;
grant execute on function public.checkout_aprovar_arte(text, int) to service_role;

-- O resumo público do checkout leva só os caminhos das imagens leves (a Edge Function troca por URL assinada).
-- O PDF original nunca entra aqui.
do $m$
begin
  if to_regprocedure('public.checkout_carregar_pre_previa(text)') is null then
    alter function public.checkout_carregar(text) rename to checkout_carregar_pre_previa;
  end if;
end $m$;
revoke all on function public.checkout_carregar_pre_previa(text) from public, anon, authenticated;
grant execute on function public.checkout_carregar_pre_previa(text) to service_role;

create or replace function public.checkout_carregar(p_token text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare r jsonb; v record;
begin
  r := public.checkout_carregar_pre_previa(p_token);
  if not coalesce((r ->> 'ok')::boolean, false) then return r; end if;
  select p.* into v from public.order_art_previews p join public.orders o on o.id = p.order_id
   where o.checkout_token = p_token order by p.version desc limit 1;
  if not found then return r; end if;
  return r || jsonb_build_object('previa', jsonb_build_object('versao', v.version, 'aprovada', v.approved_at is not null,
    'aprovada_em', v.approved_at, 'paginas', v.pages));
end;
$$;
revoke all on function public.checkout_carregar(text) from public, anon, authenticated;
grant execute on function public.checkout_carregar(text) to service_role;
