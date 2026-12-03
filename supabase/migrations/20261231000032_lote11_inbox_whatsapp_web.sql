-- Lote 11 (dezembro): Inbox com experiência de WhatsApp Web.
-- Aditiva e idempotente: coluna nova em contacts, bucket privado de fotos do contato,
-- função de busca dentro da conversa (SECURITY INVOKER, o RLS de messages vale) e
-- seed das 4 respostas rápidas (on conflict do nothing: não sobrescreve o que o dono editou).
set lock_timeout = '3s';

-- 1) Foto/logo manual do cliente (a Cloud API oficial não expõe a foto de perfil do WhatsApp).
--    Guarda o caminho dentro do bucket privado contato-avatares; a tela pede URL assinada.
alter table public.contacts add column if not exists avatar_path text;
comment on column public.contacts.avatar_path is
  'Lote 11: caminho da foto/logo enviada manualmente pela equipe no bucket privado contato-avatares (<contact_id>/<arquivo>).';

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('contato-avatares', 'contato-avatares', false, 2097152, array['image/jpeg', 'image/png', 'image/webp'])
on conflict (id) do nothing;

drop policy if exists contato_avatares_select on storage.objects;
create policy contato_avatares_select on storage.objects for select to authenticated
  using (bucket_id = 'contato-avatares' and private.is_staff());
drop policy if exists contato_avatares_insert on storage.objects;
create policy contato_avatares_insert on storage.objects for insert to authenticated
  with check (bucket_id = 'contato-avatares' and private.is_staff());
drop policy if exists contato_avatares_update on storage.objects;
create policy contato_avatares_update on storage.objects for update to authenticated
  using (bucket_id = 'contato-avatares' and private.is_staff())
  with check (bucket_id = 'contato-avatares' and private.is_staff());
drop policy if exists contato_avatares_delete on storage.objects;
create policy contato_avatares_delete on storage.objects for delete to authenticated
  using (bucket_id = 'contato-avatares' and private.is_staff());

-- 2) Busca dentro da conversa: texto da mensagem, legenda/nome do arquivo e transcrição do áudio.
--    Sem acento e sem diferenciar maiúsculas. "posicao" = quantas mensagens (da mais nova para trás)
--    a tela precisa carregar para que a ocorrência apareça.
create or replace function public.conversa_buscar(p_conversation uuid, p_termo text, p_limite int default 200)
returns table (id uuid, wa_message_id text, created_at timestamptz, posicao bigint, origem text, trecho text)
language sql
stable
security invoker
set search_path = ''
as $$
  with termo as (
    select lower(extensions.unaccent(btrim(coalesce(p_termo, '')))) as t
  ),
  todas as (
    select m.id, m.wa_message_id, m.created_at, m.body, m.deleted_at, m.type,
           m.meta ->> 'transcricao' as transcricao,
           m.meta ->> 'filename' as arquivo,
           row_number() over (order by m.created_at desc, m.id desc) as posicao
    from public.messages m
    where m.conversation_id = p_conversation
  )
  select a.id, a.wa_message_id, a.created_at, a.posicao,
         case
           when lower(extensions.unaccent(coalesce(a.body, ''))) like '%' || (select t from termo) || '%' then 'mensagem'
           when lower(extensions.unaccent(coalesce(a.transcricao, ''))) like '%' || (select t from termo) || '%' then 'transcricao'
           else 'arquivo'
         end as origem,
         left(coalesce(
           case when lower(extensions.unaccent(coalesce(a.body, ''))) like '%' || (select t from termo) || '%' then a.body end,
           case when lower(extensions.unaccent(coalesce(a.transcricao, ''))) like '%' || (select t from termo) || '%' then a.transcricao end,
           a.arquivo
         ), 300) as trecho
  from todas a
  where length((select t from termo)) >= 2
    and a.deleted_at is null
    and a.type <> 'reaction'
    and (
      lower(extensions.unaccent(coalesce(a.body, ''))) like '%' || (select t from termo) || '%'
      or lower(extensions.unaccent(coalesce(a.transcricao, ''))) like '%' || (select t from termo) || '%'
      or lower(extensions.unaccent(coalesce(a.arquivo, ''))) like '%' || (select t from termo) || '%'
    )
  order by a.created_at asc, a.id asc
  limit greatest(1, least(coalesce(p_limite, 200), 500));
$$;

comment on function public.conversa_buscar(uuid, text, int) is
  'Lote 11: busca na conversa (texto, transcrição de áudio e nome do arquivo), sem acento. SECURITY INVOKER: o RLS de messages vale.';

revoke all on function public.conversa_buscar(uuid, text, int) from public, anon;
grant execute on function public.conversa_buscar(uuid, text, int) to authenticated, service_role;

-- 3) Respostas rápidas iniciais (Lote 11). O balcão é sempre "ponto de retirada", nunca loja.
insert into public.quick_replies (shortcut, title, body) values
  ('retirada', 'Endereço do ponto de retirada',
   E'Nosso ponto de retirada fica na Rua Rio de Janeiro, 462, 22º andar, Sala 2217, Edifício Helena Passig, Praça Sete, Centro, Belo Horizonte.\n\nÉ um ponto de retirada com horário combinado: me fala o melhor dia e horário que eu deixo o seu pedido separado.'),
  ('garantia-arte', 'Garantia de aprovação da arte',
   E'Pode ficar tranquilo: a produção só começa depois que você aprovar a arte final.\n\nAntes de imprimir eu te mando a arte para conferir textos, cores e tamanho, e só seguimos com o seu OK.'),
  ('logo', 'Envio de logo ou arquivo',
   E'Pode mandar a sua logo ou a arte por aqui mesmo no WhatsApp, como arquivo ou foto.\n\nSe tiver em PDF ou PNG, melhor ainda: chega com mais qualidade. Se for foto, tira de frente e num lugar bem iluminado.'),
  ('pix', 'Pix direto sem taxa',
   E'Se preferir, dá para pagar por Pix direto, sem taxa:\n\nChave: pagamento@suagraficabh.com.br\nSua Gráfica BH · CNPJ 58.481.181/0001-03\n\nAssim que pagar, me manda o comprovante por aqui que eu já confirmo o seu pedido.')
on conflict (shortcut) do nothing;
