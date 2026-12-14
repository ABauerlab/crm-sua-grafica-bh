-- Limpeza do trecho de acabamentos de cordões e credenciais (rollback; roda em produção sem deixar rastro).
-- Roda DEPOIS da migration. O nome do fornecedor nunca é escrito: a própria migration aborta se sobrar menção.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;
do $$
declare r public.conhecimento%rowtype;
begin
  select * into r from public.conhecimento where slug = 'acabamentos-cordoes-credenciais';
  perform pg_temp.chk(r.id is not null and r.ativo, 'trecho com slug limpo e ativo');
  perform pg_temp.chk(r.titulo = 'Acabamentos de cordões e credenciais', 'título limpo');
  perform pg_temp.chk(r.categoria = 'guia' and not r.revisar and r.revisado_em is not null, 'categoria padrão e revisado');
  perform pg_temp.chk((r.conteudo || coalesce(r.fatos, '')) !~* 'R\$|\+ ?[0-9]+ dia', 'sem valor nem prazo de memória');
  perform pg_temp.chk((r.conteudo || coalesce(r.fatos, '')) ~* 'ferramenta de produto' and r.fatos ~* 'catálogo', 'valor e prazo só pela ferramenta, só o que existe no catálogo');
  perform pg_temp.chk((r.titulo || r.conteudo || coalesce(r.fatos, '') || coalesce(r.proximo_passo, '')) !~ '—', 'sem travessão');
  perform pg_temp.chk(coalesce(r.resposta_pronta, '') <> '' and r.resposta_pronta !~* 'R\$' and r.resposta_pronta ~ '\?$', 'resposta pronta (a função conhecimento só indexa com ela), sem valor e com pergunta de avanço');
  perform pg_temp.chk(not ('pagamento:pix_chave_manual' = any(private.saida_travas_pagamento(null, r.resposta_pronta))), 'resposta pronta passa na trava de saída');
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where slug is null), 'nenhum registro sem slug');
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where categoria = 'PRODUTOS'), 'categoria padronizada');
end $$;
select case when count(*) filter (where not ok) = 0 then 'OK: ' || count(*) || ' testes passaram' else 'FALHOU: ' || string_agg(nome, ' | ') filter (where not ok) end as resultado from _t;
rollback;
