-- Lote B: disparo recusado depois pela Meta (status falhou) não consome a vaga do dia. Aditiva e idempotente.
set lock_timeout = '5s';
create or replace function private.prospeccao_disparos_hoje()
returns integer language sql stable security definer set search_path = '' as $$
  select count(*)::int from public.prospeccao_disparos
   where (criado_em at time zone 'America/Sao_Paulo')::date = (now() at time zone 'America/Sao_Paulo')::date
     and (status = 'enviado' or (status = 'reservado' and criado_em > now() - interval '10 minutes'));
$$;
