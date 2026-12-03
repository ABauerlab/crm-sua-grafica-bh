-- Lote 5 (dezembro): transcrição em meta sem mudar o body, e backfill dos PDFs de orçamento. Roda e desfaz (rollback).
begin;
do $$
declare
  v_msg uuid;
  v_body text;
  r record;
  v_sem_arquivo int;
begin
  select id, body into v_msg, v_body from public.messages where type = 'audio' and direction = 'in' order by created_at desc limit 1;
  if v_msg is null then raise notice 'sem áudio para testar'; return; end if;

  -- 1) transcrição nova: grava em meta e NÃO muda o body
  perform public.mensagem_gravar_transcricao(v_msg, '  teste de transcrição  ', 'teste', null);
  select body, meta into r from public.messages where id = v_msg;
  if r.body is distinct from v_body then raise exception 'body mudou'; end if;
  if r.meta ->> 'transcricao' <> 'teste de transcrição' then raise exception 'transcricao não gravada: %', r.meta ->> 'transcricao'; end if;

  -- 2) falha depois de transcrito: não apaga o texto
  perform public.mensagem_gravar_transcricao(v_msg, null, null, 'provedor_falhou');
  select meta into r from public.messages where id = v_msg;
  if r.meta ->> 'transcricao' <> 'teste de transcrição' then raise exception 'falha apagou a transcrição'; end if;

  -- 3) mensagem que não é áudio: nada muda
  if (public.mensagem_gravar_transcricao((select id from public.messages where type = 'text' limit 1), 'x', 'teste', null) ->> 'ok')::boolean then
    raise exception 'gravou transcrição em mensagem de texto';
  end if;

  -- 4) backfill: todo media_path de orçamento aponta para arquivo existente
  select count(*) into v_sem_arquivo from public.messages m
   where m.media_path like 'orcamentos/%'
     and not exists (select 1 from storage.objects so where so.bucket_id = 'orcamentos' and 'orcamentos/' || so.name = m.media_path);
  if v_sem_arquivo > 0 then raise exception '% mensagens apontam para PDF inexistente', v_sem_arquivo; end if;

  -- 5) bucket privado e função fechada para o front
  if (select public from storage.buckets where id = 'chat-midias') then raise exception 'chat-midias não pode ser público'; end if;
  if has_function_privilege('authenticated', 'public.mensagem_gravar_transcricao(uuid, text, text, text)', 'execute') then raise exception 'authenticated não pode gravar transcrição'; end if;
  raise notice 'OK: lote5_midias_dez';
end $$;
rollback;
