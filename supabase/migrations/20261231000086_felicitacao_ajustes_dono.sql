-- Felicitação de fim de ano 2026, ajustes do dono (18/12/2026). Aditiva e idempotente.
-- 1) Sai o filtro conservador de reclamação aberta / needs_human: esses clientes pagaram e entram no disparo. Continuam bloqueados:
--    opt-out (e suprimidos), não pago/estornado/cancelado, luto, teste, sem telefone e quem já recebeu. exigir_optin segue false (opted_in e none).
-- 2) Cadastro: a correção do nome de um contato (nome da empresa colado no nome da pessoa) foi feita direto em produção, sem dado pessoal no repositório.
set lock_timeout = '5s';

create or replace function private.felicitacao_bloqueio(p_contact uuid, p_retentativa boolean default false)
returns text language plpgsql stable security definer set search_path = '' as $$
declare ct public.contacts%rowtype; cfg jsonb; v text[]; v_norm text; v_tpl text;
begin
  select value into cfg from public.app_settings where key = 'felicitacao_fim_ano_2026';
  v_tpl := coalesce(cfg ->> 'template', 'felicitacao_fim_de_ano_2026');
  select * into ct from public.contacts where id = p_contact;
  if not found then return 'contato_inexistente'; end if;
  v_norm := private.prospeccao_norm_telefone(ct.wa_id);
  if v_norm is null then return 'sem_telefone'; end if;
  v := private.prospeccao_variantes_tel(v_norm);
  if coalesce(ct.is_teste, false) or 'teste' = any (coalesce(ct.tags, '{}'))
     or exists (select 1 from public.numeros_teste n where private.avaliacao_chave(n.telefone) = private.avaliacao_chave(ct.wa_id)) then
    return 'teste';
  end if;
  if not exists (select 1 from public.orders o join public.contacts c on c.id = o.contact_id
                  where c.wa_id = any (v) and o.payment_status = 'aprovado' and o.paid_at is not null and coalesce(o.teste, false) = false
                    and o.cancelado_em is null and o.estornado_em is null and o.excluido_em is null and coalesce(o.reembolso_pendente, false) = false) then
    return 'sem_pedido_pago';
  end if;
  if exists (select 1 from public.contacts c where c.wa_id = any (v) and (coalesce(c.optout, false) or c.marketing_consent = 'opted_out'))
     or exists (select 1 from public.marketing_suppressions s where s.wa_id = any (v)) then
    return 'optout';
  end if;
  if coalesce((cfg ->> 'exigir_optin')::boolean, false)
     and not exists (select 1 from public.contacts c where c.wa_id = any (v) and c.marketing_consent = 'opted_in') then
    return 'sem_optin';
  end if;
  if exists (select 1 from public.contacts c join public.conversations cv on cv.contact_id = c.id
              where c.wa_id = any (v) and private.l5_conversa_luto(cv.id)) then
    return 'luto';
  end if;
  if exists (select 1 from public.felicitacao_fim_ano_envios e
              where e.telefone_chave = private.avaliacao_chave(ct.wa_id) and not (p_retentativa and e.status = 'falha_recuperavel'))
     or exists (select 1 from public.messages m join public.conversations cv on cv.id = m.conversation_id join public.contacts c2 on c2.id = cv.contact_id
                 where c2.wa_id = any (v) and m.direction = 'out' and m.template_name = v_tpl) then
    return 'ja_enviado';
  end if;
  return null;
end $$;

revoke all on function private.felicitacao_bloqueio(uuid, boolean) from public, anon, authenticated;
grant execute on function private.felicitacao_bloqueio(uuid, boolean) to service_role;
