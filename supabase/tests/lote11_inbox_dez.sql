-- Lote 11 (dezembro): Inbox estilo WhatsApp Web. Rodar em transação; termina em rollback (nada fica gravado).
begin;
do $$
declare
  v_contact uuid;
  v_conv uuid;
  v_n int;
  v_r record;
  v_staff uuid;
begin
  insert into public.contacts (wa_id, name) values ('5531900011011', 'Teste Lote 11') returning id into v_contact;
  insert into public.conversations (contact_id) values (v_contact) returning id into v_conv;
  insert into public.messages (conversation_id, direction, type, body, created_at, meta) values
    (v_conv, 'in', 'text', 'Oi, quero cartão de visita', now() - interval '50 min', null),
    (v_conv, 'out', 'text', 'Claro! Quantos cartões?', now() - interval '40 min', null),
    (v_conv, 'in', 'audio', '[áudio]', now() - interval '30 min', '{"transcricao": "preciso de mil CARTOES com verniz"}'),
    (v_conv, 'in', 'document', null, now() - interval '20 min', '{"filename": "logo-cartao.pdf"}'),
    (v_conv, 'in', 'text', 'Cartão apagado', now() - interval '15 min', null),
    (v_conv, 'in', 'reaction', 'cartão', now() - interval '10 min', null),
    (v_conv, 'out', 'text', 'Fechado então', now() - interval '5 min', null);
  update public.messages set deleted_at = now() where conversation_id = v_conv and body = 'Cartão apagado';

  -- 1) sem acento e sem diferenciar maiúsculas; acha texto, transcrição e nome do arquivo; ignora apagada e reação
  select count(*) into v_n from public.conversa_buscar(v_conv, 'CART');
  if v_n <> 4 then raise exception 'T1 esperava 4 ocorrências, veio %', v_n; end if;
  -- 2) ordem cronológica e origem
  select * into v_r from public.conversa_buscar(v_conv, 'cartao') limit 1;
  if v_r.origem <> 'mensagem' or v_r.trecho not like 'Oi, quero%' then raise exception 'T2 primeira ocorrência errada: % %', v_r.origem, v_r.trecho; end if;
  select * into v_r from public.conversa_buscar(v_conv, 'verniz');
  if v_r.origem <> 'transcricao' then raise exception 'T2 transcrição não marcada: %', v_r.origem; end if;
  select * into v_r from public.conversa_buscar(v_conv, 'logo-cartao');
  if v_r.origem <> 'arquivo' then raise exception 'T2 arquivo não marcado: %', v_r.origem; end if;
  -- 3) posicao = quantas mensagens carregar (da mais nova para trás), contando todas
  select * into v_r from public.conversa_buscar(v_conv, 'quero');
  if v_r.posicao <> 7 then raise exception 'T3 posicao esperada 7, veio %', v_r.posicao; end if;
  -- 4) termo curto ou vazio não busca
  select count(*) into v_n from public.conversa_buscar(v_conv, 'c');
  if v_n <> 0 then raise exception 'T4 termo de 1 letra não deveria buscar'; end if;
  select count(*) into v_n from public.conversa_buscar(v_conv, '   ');
  if v_n <> 0 then raise exception 'T4 termo vazio não deveria buscar'; end if;
  -- 5) curinga do LIKE não vaza tudo: só casa literalmente o que foi digitado
  select count(*) into v_n from public.conversa_buscar(v_conv, 'zz');
  if v_n <> 0 then raise exception 'T5 sem ocorrência deveria voltar 0'; end if;
  -- 6) seed das 4 respostas rápidas, com o texto certo e sem "loja"
  select count(*) into v_n from public.quick_replies where shortcut in ('retirada', 'garantia-arte', 'logo', 'pix');
  if v_n <> 4 then raise exception 'T6 seed incompleto: %', v_n; end if;
  if not exists (select 1 from public.quick_replies where shortcut = 'retirada' and body like '%Rua Rio de Janeiro, 462, 22º andar, Sala 2217, Edifício Helena Passig, Praça Sete%' and body ~* 'ponto de retirada' and body !~* '\mloja\M') then raise exception 'T6 retirada errada'; end if;
  if not exists (select 1 from public.quick_replies where shortcut = 'pix' and body like '%pagamento@suagraficabh.com.br%' and body like '%58.481.181/0001-03%' and body ~* 'comprovante') then raise exception 'T6 pix errado'; end if;
  if not exists (select 1 from public.quick_replies where shortcut = 'garantia-arte' and body ~* 'só começa depois que você aprovar') then raise exception 'T6 garantia errada'; end if;
  -- 7) quem não é staff (authenticated sem profile) não vê nada; anon sem execute
  perform set_config('request.jwt.claims', json_build_object('sub', gen_random_uuid()::text, 'role', 'authenticated')::text, true);
  set local role authenticated;
  select count(*) into v_n from public.conversa_buscar(v_conv, 'cartao');
  reset role;
  if v_n <> 0 then raise exception 'T7 não staff viu % mensagens', v_n; end if;
  if has_function_privilege('anon', 'public.conversa_buscar(uuid, text, integer)', 'execute') then raise exception 'T7 anon com execute'; end if;
  if (select prosecdef from pg_proc where oid = 'public.conversa_buscar(uuid, text, integer)'::regprocedure) then raise exception 'T7 deveria ser SECURITY INVOKER'; end if;
  -- 8) staff vê e o bucket de foto do contato é privado com política só de staff
  select p.id into v_staff from public.profiles p join auth.users u on u.id = p.id
   where lower(u.email) = lower((select value ->> 'email' from public.app_settings where key = 'owner')) limit 1;
  perform set_config('request.jwt.claims', json_build_object('sub', v_staff::text, 'role', 'authenticated',
    'email', (select value ->> 'email' from public.app_settings where key = 'owner'))::text, true);
  set local role authenticated;
  select count(*) into v_n from public.conversa_buscar(v_conv, 'cart');
  reset role;
  if v_n <> 4 then raise exception 'T8 staff deveria ver 4, viu %', v_n; end if;
  if (select public from storage.buckets where id = 'contato-avatares') then raise exception 'T8 bucket de avatar público'; end if;
  if (select count(*) from pg_policies where schemaname = 'storage' and tablename = 'objects' and policyname like 'contato_avatares_%' and qual not like '%is_staff%' and coalesce(with_check, '') not like '%is_staff%') > 0 then raise exception 'T8 política sem is_staff'; end if;
  -- 9) contacts.avatar_path gravável
  update public.contacts set avatar_path = v_contact || '/foto.jpg' where id = v_contact;
  raise notice 'Lote 11: 9/9 OK';
end $$;
rollback;
