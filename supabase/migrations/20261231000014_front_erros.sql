-- Registro de erros de tela do CRM ("Algo deu errado nesta tela"). Antes o erro sumia no navegador e não dava para achar a causa.
-- Só texto técnico (mensagem, pilha curta, rota, versão do build). Nunca conteúdo de conversa. Aditiva e idempotente.
create table if not exists public.front_erros (
  id uuid primary key default gen_random_uuid(),
  criado_em timestamptz not null default now(),
  user_id uuid,
  rota text,
  mensagem text not null,
  pilha text,
  componente text,
  versao text,
  agente text
);
create index if not exists front_erros_criado_idx on public.front_erros (criado_em desc);
alter table public.front_erros enable row level security;

drop policy if exists front_erros_admin_select on public.front_erros;
create policy front_erros_admin_select on public.front_erros for select to authenticated using (private.is_admin());

-- Insere com limite: no máximo 20 por usuário por hora (um erro em loop não enche o banco).
create or replace function public.registrar_erro_front(p_rota text, p_mensagem text, p_pilha text, p_componente text, p_versao text, p_agente text)
returns void
language plpgsql security definer set search_path = public, private
as $$
begin
  if not private.is_staff() then return; end if;
  if (select count(*) from public.front_erros where user_id = auth.uid() and criado_em > now() - interval '1 hour') >= 20 then return; end if;
  insert into public.front_erros (user_id, rota, mensagem, pilha, componente, versao, agente)
  values (auth.uid(), left(p_rota, 200), left(coalesce(p_mensagem, '?'), 1000), left(p_pilha, 3000), left(p_componente, 3000), left(p_versao, 100), left(p_agente, 300));
end $$;
revoke execute on function public.registrar_erro_front(text, text, text, text, text, text) from public, anon;
grant execute on function public.registrar_erro_front(text, text, text, text, text, text) to authenticated;
