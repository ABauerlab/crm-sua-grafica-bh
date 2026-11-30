-- Lote B1 (30/11/2026): alivia o disk IO do plano Nano reduzindo a frequência dos crons.
-- Idempotente: só altera jobs que existem.
do $$
declare r record;
begin
  for r in select * from (values
    ('agente-vigia-rodadas','*/3 * * * *'),
    ('conhecimento-reindexar','7 * * * *'),
    ('previa-arte-processar','*/30 * * * *'),
    ('meta-ads-sync-15min','0 * * * *'),
    ('financeiro-sincronizar','*/30 * * * *'),
    ('bling-nf-conferir','*/30 * * * *'),
    ('loja-fichas','0 */6 * * *'),
    ('marketplace-lote','15 */6 * * *')
  ) as t(nome, agenda)
  loop
    if exists (select 1 from cron.job where jobname = r.nome) then
      perform cron.alter_job((select jobid from cron.job where jobname = r.nome), schedule := r.agenda);
    end if;
  end loop;
end $$;
-- O histórico do cron é limpo pelo job limpar-cron-logs (diário).
