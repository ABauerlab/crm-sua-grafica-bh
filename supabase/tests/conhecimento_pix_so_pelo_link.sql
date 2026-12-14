-- Base de conhecimento: nenhum trecho ativo instrui enviar chave Pix manual; Pix só pelo link /pagar (rollback, roda em produção sem rastro).
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;
do $$
declare r record; v_n int := 0;
begin
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where ativo
      and (conteudo || ' ' || coalesce(resposta_pronta, '') || ' ' || coalesce(fatos, '') || ' ' || coalesce(proximo_passo, '')) ~* 'pagamento@'),
    'nenhum trecho ativo cita a chave manual');
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where ativo and (resposta_pronta ~* 'link do Pix' or proximo_passo ~* 'link do Pix')),
    'nenhum trecho chama o link de "link do Pix"');
  -- toda resposta pronta ativa passa na trava de saída da Laura (sem chave manual)
  for r in select slug, resposta_pronta from public.conhecimento where ativo and coalesce(resposta_pronta, '') <> '' loop
    if 'pagamento:pix_chave_manual' = any(private.saida_travas_pagamento(null, r.resposta_pronta)) then
      perform pg_temp.chk(false, 'resposta pronta bloqueada pela trava: ' || r.slug);
    end if;
    v_n := v_n + 1;
  end loop;
  perform pg_temp.chk(v_n > 0, 'respostas prontas conferidas na trava (' || v_n || ')');
  perform pg_temp.chk((select count(*) = 1 from public.conhecimento where slug = 'pix-so-pelo-link' and ativo
      and fatos ~ '58\.481\.181 João Victor Bauer Rocha Gomes' and fatos ~ '58\.481\.181/0001-03' and fatos ~ 'chamar_dono'), 'trecho pix-so-pelo-link com razão social e chamar_dono');
  perform pg_temp.chk((select conteudo ~ 'razão social' and fatos ~ 'chamar_dono' from public.conhecimento where slug = 'pagamento-100-antecipado'), 'pagamento-100-antecipado com razão social e chamar_dono');
  perform pg_temp.chk((select fatos ~ 'EXCLUSIVAMENTE pelo link' from public.conhecimento where slug = 'pagamento_pix'), 'pagamento_pix só pelo link');
  perform pg_temp.chk((select fatos ~ 'chamar_dono' from public.conhecimento where slug = 'tom-vendedor'), 'tom-vendedor com exceção do chamar_dono');
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where ativo and (titulo || conteudo || coalesce(fatos, '') || coalesce(resposta_pronta, '')) ~* '—'), 'sem travessão nos trechos ativos');
end $$;
select case when count(*) filter (where not ok) = 0 then 'OK: ' || count(*) || ' testes passaram' else 'FALHOU: ' || string_agg(nome, ' | ') filter (where not ok) end as resultado from _t;
rollback;
