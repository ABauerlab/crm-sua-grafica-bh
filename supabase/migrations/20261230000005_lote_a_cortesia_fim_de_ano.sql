-- Virada automática da campanha (decisão do dono, 30/11/2026): até 30/11 Black Friday; a partir de 01/12 a Cortesia de Fim de Ano mantém a criação de arte grátis nos pedidos fechados em dezembro.
-- A arte já está zerada; só adiamos o encerramento (cron black-friday-encerrar às 00h05 de 01/12) para 31/12 e deixamos o texto público por data.
update public.app_settings
   set value = value || jsonb_build_object(
         'ate', '2026-12-31',
         'cortesia_inicio', '2026-12-01',
         'titulo', 'Black Friday Sua Gráfica BH',
         'titulo_dezembro', 'Cortesia de Fim de Ano Sua Gráfica BH',
         'argumento', 'Até 30/11: Black Friday, criação de arte grátis em pedido fechado e pago. De 01/12 a 31/12: Cortesia de Fim de Ano, criação de arte grátis em pedido fechado em dezembro, com a agenda de produção de fim de ano e fechamento até 10h30. Depois de 31/12 a arte volta a ser cobrada.')
 where key = 'black_friday';

create or replace function public.loja_campanha() returns jsonb
language sql stable security definer set search_path = ''
as $$
  select case when private.black_friday_ativa() then
    case when (now() at time zone 'America/Sao_Paulo')::date < coalesce((value ->> 'cortesia_inicio')::date, (value ->> 'ate')::date + 1) then
      jsonb_build_object('ativa', true, 'titulo', value ->> 'titulo', 'ate', '2026-11-30',
        'dias_restantes', ('2026-11-30'::date - (now() at time zone 'America/Sao_Paulo')::date) + 1,
        'texto', 'Arte grátis em qualquer pedido até 30/11')
    else
      jsonb_build_object('ativa', true, 'titulo', coalesce(value ->> 'titulo_dezembro', value ->> 'titulo'), 'ate', value ->> 'ate',
        'dias_restantes', ((value ->> 'ate')::date - (now() at time zone 'America/Sao_Paulo')::date) + 1,
        'texto', 'Cortesia de Fim de Ano: arte grátis em pedidos fechados em dezembro')
    end
  else jsonb_build_object('ativa', false) end
  from public.app_settings where key = 'black_friday';
$$;
grant execute on function public.loja_campanha() to anon, authenticated, service_role;
