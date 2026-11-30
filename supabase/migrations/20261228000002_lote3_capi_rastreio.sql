-- Lote 3 (item #14): qualidade de correspondência (EMQ) do Pixel e da Conversions API.
-- O checkout do site passa a guardar _fbp, _fbc, IP e navegador (só com consentimento, LGPD) no pedido, e o Purchase
-- gerado no banco leva esses campos para a Meta. A deduplicação não muda (1 Purchase por pagamento, event_id fixo).
alter table public.orders add column if not exists meta_tracking jsonb;

create or replace function private.meta_tracking_user_data(p jsonb)
 returns jsonb language sql immutable set search_path to ''
as $f$
  select coalesce(jsonb_strip_nulls(jsonb_build_object(
    'fbp', nullif(left(p ->> 'fbp', 120), ''), 'fbc', nullif(left(p ->> 'fbc', 300), ''),
    'client_ip_address', nullif(left(p ->> 'client_ip_address', 64), ''), 'client_user_agent', nullif(left(p ->> 'client_user_agent', 400), ''))), '{}'::jsonb);
$f$;

-- Grava o rastreio uma única vez, só em pedido do site. Valida o formato (cookie da Meta e IP) e descarta o que não bate.
create or replace function public.pedido_registrar_rastreio(p_pedido uuid, p_rastreio jsonb)
 returns jsonb language plpgsql security definer set search_path to ''
as $f$
declare v jsonb; n integer;
begin
  v := jsonb_strip_nulls(jsonb_build_object(
    'fbp', case when (p_rastreio ->> 'fbp') ~ '^fb\.[0-9]+\.[0-9]+\.[A-Za-z0-9_-]+$' then left(p_rastreio ->> 'fbp', 120) end,
    'fbc', case when (p_rastreio ->> 'fbc') ~ '^fb\.[0-9]+\.[0-9]+\.[A-Za-z0-9_-]+$' then left(p_rastreio ->> 'fbc', 300) end,
    'client_ip_address', case when (p_rastreio ->> 'client_ip_address') ~ '^[0-9a-fA-F:.]{3,45}$' then p_rastreio ->> 'client_ip_address' end,
    'client_user_agent', nullif(left(p_rastreio ->> 'client_user_agent', 400), ''),
    'event_source_url', nullif(left(p_rastreio ->> 'event_source_url', 500), ''),
    'registrado_em', now()));
  if v = '{}'::jsonb then return jsonb_build_object('ok', false, 'erro', 'sem_dados'); end if;
  update public.orders set meta_tracking = v where id = p_pedido and meta_tracking is null and canal = 'site';
  get diagnostics n = row_count;
  return jsonb_build_object('ok', n = 1, 'campos', (select jsonb_agg(k) from jsonb_object_keys(v) k where k <> 'registrado_em'));
end;
$f$;
revoke all on function public.pedido_registrar_rastreio(uuid, jsonb) from public, anon, authenticated;
grant execute on function public.pedido_registrar_rastreio(uuid, jsonb) to service_role;

-- O Purchase do site leva fbp, fbc, IP e navegador do checkout. Pedido de WhatsApp (business_messaging) não usa esses campos.
do $do$
declare v_def text;
  v_old text := 'private.meta_user_data(c.id, v_ctwa),';
  v_new text := $n$private.meta_user_data(c.id, v_ctwa) || case when v_src <> 'business_messaging' then private.meta_tracking_user_data(new.meta_tracking) else '{}'::jsonb end, /* rastreio_site */$n$;
begin
  select pg_get_functiondef('private.meta_purchase_do_pedido()'::regprocedure) into v_def;
  if position('rastreio_site' in v_def) > 0 then return; end if;
  if position(v_old in v_def) = 0 then raise exception 'meta_purchase_do_pedido: trecho esperado não encontrado'; end if;
  execute replace(v_def, v_old, v_new);
end $do$;
