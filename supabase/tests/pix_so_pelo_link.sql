-- Pix só pelo link /pagar (14/12/2026): a Laura nunca envia chave Pix manual (e-mail, CNPJ, CPF, telefone, aleatória ou código solto).
-- Roda em produção sem deixar rastro (begin/rollback). Nenhum cenário usa o Gemini nem a Meta.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare c uuid; cv uuid; r jsonb; v text[]; v_fp int; v_tp int; v_total int; t text;
begin
  perform set_config('request.jwt.claims', '{"role":"service_role"}', true);
  insert into public.contacts (wa_id, name, is_teste) values ('55000099941', 'Teste Pix Link', true) returning id into c;
  insert into public.conversations (contact_id, ai_handled) values (c, true) returning id into cv;

  -- contexto: sem chave, com a regra do link e do chamar_dono
  r := public.agente_contexto(cv);
  perform pg_temp.chk(not ((r -> 'pagamento_oficial') ? 'chave_pix'), 'contexto: sem chave_pix');
  perform pg_temp.chk(r #>> '{pagamento_oficial,pix_via}' = 'link_pagar', 'contexto: Pix via link /pagar');
  perform pg_temp.chk((r -> 'pagamento_oficial' ->> 'regras') ~* 'chamar_dono' and (r -> 'pagamento_oficial' ->> 'regras') !~* 'pagamento@', 'contexto: regra de dificuldade chama o dono e não cita a chave');

  -- trava: tudo que parece chave manual é bloqueado
  foreach t in array array[
    'O Pix é na chave e-mail pagamento@suagraficabh.com.br, titular Sua Gráfica BH.',
    'pode mandar pra pagamento@suagraficabh.com.br',
    'Manda o Pix pra chave contato@gmail.com que eu confirmo',
    'Pode fazer o Pix na nossa chave CNPJ: 58.481.181/0001-03',
    'Chave Pix: 58481181000103',
    'Nossa chave pix é o telefone (31) 97561-8243',
    'Faz o Pix na chave aleatória que eu te passo',
    'Chave Pix é o CNPJ da empresa',
    'Se não abrir o link, paga na chave pagamento@suagraficabh.com.br',
    'Segue o código: 00020126580014br.gov.bcb.pix0136abc'
  ] loop
    v := private.saida_travas_pagamento(cv, t);
    perform pg_temp.chk('pagamento:pix_chave_manual' = any(v), 'bloqueia: ' || left(t, 60));
  end loop;

  -- trava: frases normais passam
  foreach t in array array[
    'Pode pagar no Pix ou no cartão em até 2x sem juros pelo link, tá?',
    'O Pix sai pelo link de pagamento, é só copiar o código e colar no app do banco.',
    'Não precisa de chave Pix, o código vem direto no link.',
    'No app do banco vai aparecer 58.481.181 João Victor Bauer Rocha Gomes, CNPJ 58.481.181/0001-03, que é a Sua Gráfica BH.',
    'O CNPJ da Sua Gráfica BH é 58.481.181/0001-03.',
    'Seu orçamento ficou R$ 1.234,56 no Pix, pronto em 3 dias úteis.',
    'Chaveiro personalizado 100 unidades fica R$ 350,00 no Pix.',
    'Qualquer coisa me chama no (31) 97561-8243.'
  ] loop
    v := private.saida_travas_pagamento(cv, t);
    perform pg_temp.chk(not ('pagamento:pix_chave_manual' = any(v)), 'passa: ' || left(t, 60));
  end loop;

  -- as travas antigas seguem valendo
  v := private.saida_travas_pagamento(cv, 'Você pode pagar na entrega, sem problema.');
  perform pg_temp.chk('pagamento:na_entrega' = any(v), 'trava antiga: pagar na entrega bloqueado');

  -- mensagens reais já enviadas (IA e atendentes): nenhum falso positivo (bloqueio sem "chave" nem o e-mail oficial no texto)
  select count(*) filter (where 'pagamento:pix_chave_manual' = any(private.saida_travas_pagamento(m2.conversation_id, m2.body))
                            and m2.body !~* '\mchave\M' and m2.body !~* 'pagamento@' and m2.body !~ '000201'),
         count(*) filter (where 'pagamento:pix_chave_manual' = any(private.saida_travas_pagamento(m2.conversation_id, m2.body))),
         count(*)
    into v_fp, v_tp, v_total
    from public.messages m2 where m2.direction = 'out' and m2.type = 'text' and coalesce(m2.body, '') <> '';
  perform pg_temp.chk(v_fp = 0, 'mensagens reais sem falso positivo (' || v_fp || ' falsos em ' || v_total || ' analisadas; ' || v_tp || ' com chave manual de verdade)');
  -- conhecimento oficial sem a chave
  perform pg_temp.chk(not exists (select 1 from public.conhecimento where ativo and (conteudo ~* 'pagamento@' or coalesce(fatos, '') ~* 'pagamento@' or coalesce(resposta_pronta, '') ~* 'pagamento@')), 'conhecimento: nenhum trecho ativo com a chave');
end $$;

select case when count(*) filter (where not ok) = 0
  then 'OK: ' || count(*) || ' testes passaram'
  else 'FALHOU: ' || string_agg(nome, ' | ') filter (where not ok)
  end as resultado
from _t;
rollback;
