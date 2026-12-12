-- Lote 5: o pró-labore de R$ 2.000 (Salário 11/26, pago em 03/12) tem competência de novembro.
-- A 058 já o converteu em retirada_socio pelo gatilho; aqui só acerta a competência, com auditoria. Idempotente.
set lock_timeout = '5s';
select set_config('app.motivo', 'Lote 5: pró-labore deixa de ser despesa operacional; competência novembro (Salário 11/26)', true);
update public.financeiro_lancamentos
   set tipo = 'retirada_socio', categoria = 'Pró-labore', competencia = date '2026-11-01'
 where id = '8a0f0a66-4a35-4ae0-900c-9177d3de91f9' and valor = 2000
   and (tipo, categoria, competencia) is distinct from ('retirada_socio', 'Pró-labore', date '2026-11-01');
