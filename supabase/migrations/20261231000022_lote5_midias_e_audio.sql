-- Lote 5 (03/12/2026): mídias e áudio 100% visíveis no CRM.
-- * Bucket privado chat-midias: cópia de toda mídia recebida (o webhook copia em segundo plano, antes de a Meta expirar)
--   e dos anexos enviados pelo CRM. messages.media_path passa a guardar "<bucket>/<caminho>" (chat-midias, orcamentos
--   ou produto-fotos). O front nunca lê bucket direto: pede URL assinada a whatsapp-media (só staff).
-- * public.mensagem_gravar_transcricao: grava a transcrição do áudio em messages.meta.transcricao (só service role).
--   NUNCA muda o body: o body do áudio é o que as travas do agente leem ("[áudio] ..." gravado pelo WF1).
-- * public.agente_gravar_transcricao (WF1) passa a copiar o texto também para meta.transcricao, sem mudar o que já fazia.
-- * Backfill: PDFs de orçamento já enviados ganham media_path = 'orcamentos/<pdf_path>'.
-- Aditiva e idempotente.

-- 1) Bucket privado (sem política para anon/authenticated: só as Edge Functions com service role leem e gravam)
insert into storage.buckets (id, name, public, file_size_limit)
values ('chat-midias', 'chat-midias', false, 52428800)
on conflict (id) do update set public = false, file_size_limit = excluded.file_size_limit;

-- 2) Transcrição em meta (sem tocar no body)
create or replace function public.mensagem_gravar_transcricao(p_message uuid, p_texto text, p_modelo text default null, p_erro text default null)
returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_texto text := nullif(left(btrim(coalesce(p_texto, '')), 4000), '');
  v_ok boolean;
begin
  if v_texto is not null then
    update public.messages
       set meta = (coalesce(meta, '{}'::jsonb) - 'transcricao_erro')
                  || jsonb_build_object('transcricao', v_texto, 'transcricao_modelo', p_modelo, 'transcricao_em', now())
     where id = p_message and type = 'audio';
  else
    -- falha ou silêncio: só registra o motivo, sem apagar uma transcrição que já exista
    update public.messages
       set meta = coalesce(meta, '{}'::jsonb) || jsonb_build_object('transcricao_erro', coalesce(p_erro, 'sem_fala'), 'transcricao_em', now())
     where id = p_message and type = 'audio' and coalesce(meta ->> 'transcricao', '') = '';
  end if;
  v_ok := found;
  return jsonb_build_object('ok', v_ok);
end;
$$;
revoke all on function public.mensagem_gravar_transcricao(uuid, text, text, text) from public, anon, authenticated;
grant execute on function public.mensagem_gravar_transcricao(uuid, text, text, text) to service_role;

-- 3) WF1: mesmo comportamento no body + cópia em meta.transcricao (a tela mostra embaixo do player)
create or replace function public.agente_gravar_transcricao(p_message uuid, p_texto text) returns jsonb
language plpgsql security definer set search_path = ''
as $$
declare
  v_texto text := nullif(left(trim(coalesce(p_texto, '')), 1500), '');
  v_ok boolean;
begin
  update public.messages set body = '[áudio] ' || coalesce(v_texto, '')
  where id = p_message and type = 'audio' and (body is null or body = '' or body like '[áudio%não transcrito%' or body = '[áudio recebido]');
  v_ok := found;
  if v_texto is not null then
    update public.messages
       set meta = (coalesce(meta, '{}'::jsonb) - 'transcricao_erro')
                  || jsonb_build_object('transcricao', v_texto, 'transcricao_modelo', 'whisper-large-v3-turbo', 'transcricao_em', now())
     where id = p_message and type = 'audio' and coalesce(meta ->> 'transcricao', '') = '';
  end if;
  return jsonb_build_object('ok', v_ok);
end;
$$;
revoke all on function public.agente_gravar_transcricao(uuid, text) from public, anon, authenticated;
grant execute on function public.agente_gravar_transcricao(uuid, text) to service_role;

-- Áudios que o WF1 já transcreveu ("[áudio] texto") ganham a transcrição em meta
update public.messages
   set meta = coalesce(meta, '{}'::jsonb)
              || jsonb_build_object('transcricao', btrim(substr(body, length('[áudio] ') + 1)), 'transcricao_modelo', 'whisper-large-v3-turbo', 'transcricao_em', created_at)
 where type = 'audio' and direction = 'in'
   and body like '[áudio] %'
   and btrim(substr(body, length('[áudio] ') + 1)) <> ''
   and btrim(substr(body, length('[áudio] ') + 1)) not like '[%'
   and coalesce(meta ->> 'transcricao', '') = '';

-- 4) Backfill: PDF do orçamento enviado ("[Orçamento SG-0732 em PDF] ...") -> orcamentos/<pdf_path>, só se o arquivo existe
update public.messages m
   set media_path = 'orcamentos/' || o.pdf_path,
       meta = coalesce(m.meta, '{}'::jsonb) || jsonb_build_object('mime_type', 'application/pdf', 'filename', 'Orcamento-SG-' || lpad(o.numero::text, 4, '0') || '.pdf', 'orcamento_id', o.id)
  from public.orcamentos o
 where m.type = 'document' and m.direction = 'out' and m.media_path is null
   and m.body ~ '^\[Orçamento SG-[0-9]+ em PDF\]'
   and o.numero = (substring(m.body from '^\[Orçamento SG-([0-9]+) em PDF\]'))::bigint
   and o.conversation_id = m.conversation_id
   and o.pdf_path is not null
   and exists (select 1 from storage.objects so where so.bucket_id = 'orcamentos' and so.name = o.pdf_path);

-- 5) Índice para achar áudio sem transcrição (fila do audio-transcrever)
create index if not exists messages_audio_sem_transcricao_idx
  on public.messages (created_at desc)
  where type = 'audio' and direction = 'in';
