-- Auditoria dos 6 atendimentos da Laura (16/12/2026): sinônimos, travas de saída, frete do pedido da conversa e vigia de silêncio.
-- Roda em produção dentro de uma transação que termina em ROLLBACK (não deixa rastro). Roda DEPOIS da migration 075.
begin;
create temp table _t (n int, ok boolean, nome text);
create or replace function pg_temp.chk(p_ok boolean, p_nome text) returns void language plpgsql as $$
begin insert into _t values ((select count(*) + 1 from _t), coalesce(p_ok, false), p_nome); end $$;

do $$
declare
  v_ana uuid := '93a50ef2-2754-42b0-a2cd-d162d49d7614';   -- Ana (73526656): "ok" para a figurinha com perguntas abertas
  v_davi uuid := 'fb63b425-c539-4364-9571-39cf5debda33';  -- Davi Reis: foto prometida sem envio
  v_ped record; r jsonb; m jsonb;
  function_def text;
begin
  -- 1) Sinônimos: o que o cliente chama de raspadinha, raspe e ganhe ou tinta raspável é o Cartão Premiado
  for r in select to_jsonb(t) from unnest(array['raspadinha', 'raspadinhas', 'cartao raspadinha', 'raspe e ganhe', 'tinta raspavel', 'cupom raspavel', 'cartao de raspar']) t loop
    m := public.buscar_produto(trim(both '"' from r::text), null, '{}'::jsonb);
    perform pg_temp.chk(jsonb_array_length(coalesce(m -> 'opcoes', '[]'::jsonb)) > 0
                        and (m -> 'opcoes' -> 0 ->> 'titulo_produto') ilike '%premiado%',
                        'busca "' || trim(both '"' from r::text) || '" acha o Cartão Premiado em primeiro');
  end loop;
  m := public.buscar_produto('baralhos terapeuticos', null, '{}'::jsonb);
  perform pg_temp.chk((m -> 'opcoes' -> 0 ->> 'titulo_produto') ilike '%baralho%', 'baralhos terapêuticos acha Baralho em primeiro');
  perform pg_temp.chk(jsonb_array_length(coalesce(public.buscar_produto('cartao de visita', 500, '{}'::jsonb) -> 'opcoes', '[]'::jsonb)) > 0, 'cartão de visita continua achando (sem regressão)');
  perform pg_temp.chk((public.buscar_produto('cartao de visita', 500, '{}'::jsonb) -> 'opcoes' -> 0 ->> 'titulo_produto') not ilike '%premiado%', 'cartão de visita não vira Cartão Premiado');

  -- 2) Foto prometida sem envio (Davi): nenhuma imagem nos últimos 15 minutos
  r := private.laura_auditoria_motivos(v_davi, 'Acabei de te enviar as opções com fotos dos modelos de caixas de linha que temos por aqui!', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'foto:prometida_sem_envio', 'promessa de foto sem imagem é barrada');
  r := private.laura_auditoria_motivos(v_davi, 'Nossa equipe já está separando os exemplos certinhos desses modelos de caixa pra te mandar por aqui em instantes.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'foto:prometida_sem_envio', 'promessa futura de foto sem ação é barrada');
  r := private.laura_auditoria_motivos(v_davi, 'Já pedi pra equipe e vou te mandar a foto desse modelo ainda hoje.', '{"chamar_dono":1}'::jsonb, now());
  perform pg_temp.chk(not (r -> 'motivos' ? 'foto:prometida_sem_envio'), 'promessa futura de foto com chamar_dono passa');
  r := private.laura_auditoria_motivos(v_davi, 'Olha como fica: o orçamento SG-0942 (foto produtos case de photobook papel) segue válido. Posso te mandar uma foto?', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' = '[]'::jsonb, 'texto com a palavra foto e pergunta de oferta não é promessa');
  r := private.laura_auditoria_motivos(v_davi, 'Acabei de enviar o PDF do orçamento aqui em cima e o link pra fechar.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'documento:prometido_sem_envio', 'PDF prometido sem documento enviado é barrado');
  r := private.laura_auditoria_motivos(v_davi, 'Oi, Davi! Tudo bem? Me conta qual caixa combina mais com o seu kit.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' = '[]'::jsonb, 'resposta normal passa');

  -- 3) Resposta seca e espera sem ação (Ana, Marcella, Rosemary)
  r := private.laura_auditoria_motivos(v_ana, 'ok', '{}'::jsonb, '2026-12-16 14:33:49+00');
  perform pg_temp.chk(r -> 'motivos' ? 'espera:resposta_seca', '"ok" para quem perguntou preço é barrado');
  r := private.laura_auditoria_motivos(v_ana, 'ok', '{}'::jsonb, '2026-12-16 15:30:00+00');
  perform pg_temp.chk(not (r -> 'motivos' ? 'espera:resposta_seca'), '"ok" sem pergunta pendente passa');
  r := private.laura_auditoria_motivos(v_ana, 'Um minutinho que já te respondo direitinho.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'espera:protelatoria_sem_acao', '"um minutinho que já te respondo" sem ação é barrado');
  r := private.laura_auditoria_motivos(v_ana, 'Por nada! Já te dou um retorno por aqui.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'espera:protelatoria_sem_acao', '"já te dou um retorno" sem ação é barrado');
  r := private.laura_auditoria_motivos(v_ana, 'Já te dou um retorno por aqui, a equipe já foi avisada do tamanho 8x12.', '{"chamar_dono":1}'::jsonb, now());
  perform pg_temp.chk(not (r -> 'motivos' ? 'espera:protelatoria_sem_acao'), 'promessa de retorno com chamar_dono passa');
  r := private.laura_auditoria_motivos(v_ana, 'Me conta o que precisa produzir e a quantidade, que já te passo as opções.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' = '[]'::jsonb, 'convite "já te passo as opções" não é espera');

  -- 4) Mandar comprar fora (Clayton, Igor, Henrique)
  r := private.laura_auditoria_motivos(v_ana, 'Uma ótima saída é pegar os cordões lisos avulsos em papelaria, que saem bem baratinhos!', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'compra:fora_da_empresa', 'cordão na papelaria é barrado');
  r := private.laura_auditoria_motivos(v_ana, 'Pela internet é fácil achar no Mercado Livre como trava anel.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'compra:fora_da_empresa', 'Mercado Livre é barrado');
  r := private.laura_auditoria_motivos(v_ana, 'Os pacotes de folha em branco nós não vendemos por aqui, porque somos gráfica e não somos papelaria de insumos.', '{}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' = '[]'::jsonb, 'dizer que não somos papelaria passa');

  -- 5) "Não trabalhamos" sem busca alternativa
  r := private.laura_auditoria_motivos(v_ana, 'Esse item nós não trabalhamos, infelizmente.', '{"buscar_produto":1}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' ? 'catalogo:nega_sem_busca_alternativa', 'negativa com uma só busca é barrada');
  r := private.laura_auditoria_motivos(v_ana, 'Esse item nós não trabalhamos, infelizmente.', '{"buscar_produto":2}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' = '[]'::jsonb, 'negativa depois de busca alternativa passa');
  r := private.laura_auditoria_motivos(v_ana, 'Esse item nós não trabalhamos, mas já avisei a equipe pra confirmar uma cotação personalizada.', '{"buscar_produto":1,"chamar_dono":1}'::jsonb, now());
  perform pg_temp.chk(r -> 'motivos' = '[]'::jsonb, 'negativa com chamar_dono passa');

  -- 6) A camada nova só acrescenta: o wrapper chama a anterior e as travas do Pix seguem
  select pg_get_functiondef('public.agente_saida_segura(uuid,text)'::regprocedure) into function_def;
  perform pg_temp.chk(function_def like '%agente_saida_segura_pre_aud6%' and function_def like '%laura_auditoria_motivos%', 'agente_saida_segura chama a camada anterior e a nova');
  perform pg_temp.chk(to_regprocedure('private.agente_saida_segura_pre_aud6(uuid,text)') is not null, 'camada anterior preservada');
  perform pg_temp.chk('pagamento:pix_chave_manual' = any (private.saida_travas_pagamento(null, 'Faz o Pix na chave pagamento@suagraficabh.com.br')), 'trava do Pix manual intacta');
  perform pg_temp.chk(not has_function_privilege('anon', 'private.laura_auditoria_motivos(uuid,text,jsonb,timestamptz)', 'execute'), 'anon não executa a trava');

  -- 7) Frete olha o pedido da conversa (Marcella): pedido pago e ainda não entregue cumpre o mínimo
  select o.conversation_id, ord.id into v_ped
    from public.orders ord join public.orcamentos o on o.order_id = ord.id
   where ord.payment_status = 'aprovado' and ord.excluido_em is null and ord.cancelado_em is null and ord.stage <> 'entregue' and o.conversation_id is not null
   order by ord.created_at desc limit 1;
  if v_ped.conversation_id is not null then
    r := public.verificar_frete_conversa(v_ped.conversation_id, 'Centro', '[]'::jsonb, null, false);
    perform pg_temp.chk((r -> 'pedido_da_conversa' ->> 'pago')::boolean and (r ->> 'pedido_minimo_atingido')::boolean, 'pedido pago: o pedido mínimo não barra o frete grátis');
    perform pg_temp.chk((r ->> 'regiao_central')::boolean, 'Centro é região central');
  else
    perform pg_temp.chk(true, 'sem pedido pago em andamento para exercitar (ok)');
  end if;
  r := public.verificar_frete_conversa(v_davi, 'Centro', '[]'::jsonb, null, false);
  perform pg_temp.chk(r ? 'ok' and (r ->> 'regiao_central')::boolean, 'conversa sem pedido cai no verificar_frete normal');
  r := public.verificar_frete_conversa(null, 'Lourdes', '[]'::jsonb, 200, false);
  perform pg_temp.chk((r ->> 'frete_gratis') is not null and (r ->> 'regiao_central')::boolean, 'sem conversa funciona como antes');
  perform pg_temp.chk(not has_function_privilege('anon', 'public.verificar_frete_conversa(uuid,text,jsonb,numeric,boolean)', 'execute'), 'anon não executa verificar_frete_conversa');

  -- 8) Vigia: a frase neutra não conta como resposta
  select pg_get_functiondef('private.agente_silencio_vigiar()'::regprocedure) into function_def;
  perform pg_temp.chk(function_def like '%auditoria_16_12%' and function_def like '%Um minutinho que já te respondo direitinho.%', 'vigia ignora a frase neutra');
end $$;
select case when count(*) filter (where not ok) = 0 then 'OK: ' || count(*) || ' testes passaram' else 'FALHOU: ' || string_agg(nome, ' | ') filter (where not ok) end as resultado from _t;
rollback;
