-- Orçamento comparativo (05/12/2026): prévia de um cenário no editor do CRM (preço oficial, prazo, lucro e indicador de piso).
-- Só lê: mesma conta de private.orcamento_cenario_calcular, que é a usada para gravar. Aditiva e idempotente.
set lock_timeout = '5s';

create or replace function public.orcamento_cenario_previa(p_sku text, p_quantidade integer default 1)
 returns jsonb
 language plpgsql
 security definer
 set search_path to ''
as $function$
declare r jsonb;
begin
  if not private.is_staff() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  r := private.orcamento_cenario_calcular(p_sku, coalesce(p_quantidade, 1));
  -- o editor mostra o lucro e o piso (só o dono vê o CRM); o custo unitário não sai daqui
  return r - 'custo_total' - 'piso_duro';
end;
$function$;
revoke all on function public.orcamento_cenario_previa(text, integer) from public, anon;
grant execute on function public.orcamento_cenario_previa(text, integer) to authenticated, service_role;
