-- Lote 6: conversa de luto (missa de 7º dia, falecimento, velório) não recebe NENHUM follow-up comercial automático.
-- Critério único: private.l5_conversa_luto (Lote 5). Aditiva e idempotente.
set lock_timeout = '5s';

-- 1) Bloqueio proativo geral (aquece, bom dia, rec, retorno, carrinho abandonado, reativação, reativa3 já chamam esta função).
create or replace function private.contato_bloqueado_proativo(p_contact uuid)
returns boolean language sql stable security definer set search_path = '' as $$
  select coalesce((select c.optout or c.marketing_consent = 'opted_out' from public.contacts c where c.id = p_contact), false)
      or exists (select 1 from public.conversations v where v.contact_id = p_contact and private.l5_conversa_luto(v.id));
$$;
revoke all on function private.contato_bloqueado_proativo(uuid) from public, anon, authenticated;

-- 2) Cadência (Q1/Q2/REC que não usam a função acima): cancela o que estiver na fila de conversa de luto antes de reservar.
create or replace function public.followup_reservar(p_familia text, p_limite integer default 20, p_agora timestamp with time zone default now())
returns jsonb language plpgsql security definer set search_path = '' as $$
declare r jsonb; a jsonb;
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  begin
    update public.followup_fila f set status = 'cancelado', motivo = 'luto'
     where f.status = 'pendente' and f.conversation_id is not null and private.l5_conversa_luto(f.conversation_id);
  exception when others then raise warning 'luto fila (lote 6): %', sqlerrm; end;
  r := private.followup_reservar_pre_l4(p_familia, p_limite, p_agora);
  if p_familia = 'cadencia' then
    begin
      a := private.followup_reservar_aquece(p_limite, p_agora);
      r := jsonb_set(r, '{itens}', coalesce(r -> 'itens', '[]'::jsonb) || coalesce(a -> 'itens', '[]'::jsonb));
    exception when others then raise warning 'reservar aquece (lote 4): %', sqlerrm; end;
  end if;
  return r;
end $$;
