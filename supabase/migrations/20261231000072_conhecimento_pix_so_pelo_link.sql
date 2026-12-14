-- Base de conhecimento da Laura: todo Pix sai pelo link /pagar (Pix Copia e Cola oficial do Mercado Pago, confirmação automática,
-- sem chave Pix solta e sem comprovante), com a razão social do favorecido e o chamar_dono quando o cliente não consegue abrir ou pagar.
-- Aditiva e idempotente (só reescreve trechos que ainda não têm o texto novo). Os vetores são refeitos pela função "conhecimento".
set lock_timeout = '5s';

update public.conhecimento set
  resposta_pronta = 'Fechado então: [item], total [valor], pronto dia [data]. Te mando o link de pagamento agora?',
  fatos = 'Confirmar item, valor e data. Enviar o link de pagamento (/pagar) só depois do pode fechar. O Pix é gerado nesse link; nunca enviar chave Pix.',
  proximo_passo = 'Enviar o link de pagamento.',
  embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'fechar' and ativo and resposta_pronta ~* 'link do Pix';

update public.conhecimento set
  resposta_pronta = 'Oi [nome]! Seu orçamento vale até {{validade}}. Se aprovar a arte até 10h30, fica pronto dia [data]. Quer que eu envie o link de pagamento?',
  proximo_passo = 'Reenviar o link de pagamento se pedir. Nunca enviar chave Pix.',
  embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'fu_f2' and ativo and resposta_pronta ~* 'link do Pix';

update public.conhecimento set
  resposta_pronta = 'Te mando o link de pagamento agora mesmo! Nele você gera o Pix Copia e Cola oficial, a aprovação cai na hora e seu pedido já vai direto pra fila de produção 😊 Posso gerar pra vc?',
  fatos = 'Sempre priorizar o Pix em todas as ofertas e fechamentos (liberação imediata de produção e menor taxa operacional). Todo Pix é feito EXCLUSIVAMENTE pelo link /pagar: o cliente gera ali o Pix Copia e Cola oficial do Mercado Pago, com confirmação automática, sem chave Pix solta e sem precisar mandar comprovante. Nunca enviar chave Pix, e-mail, CNPJ ou telefone como chave. No app do banco aparece 58.481.181 João Victor Bauer Rocha Gomes (CNPJ 58.481.181/0001-03, Sua Gráfica BH). Se o cliente não conseguir abrir ou pagar pelo link, chame chamar_dono (gravidade alta). Nunca citar taxas internas ao cliente. Só mencionar cartão se o cliente perguntar.',
  proximo_passo = 'Enviar o link de pagamento priorizando o Pix.',
  embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'pagamento_pix' and ativo and fatos !~* 'EXCLUSIVAMENTE';

update public.conhecimento set
  conteudo = 'A Sua Gráfica BH trabalha só com pagamento 100% antecipado, antes da produção: Pix ou cartão em até 2x sem juros, sempre pelo link de pagamento (/pagar). O Pix é feito exclusivamente nesse link, com Pix Copia e Cola oficial do Mercado Pago e confirmação automática, sem chave Pix solta e sem precisar mandar comprovante. No app do banco aparece a razão social 58.481.181 João Victor Bauer Rocha Gomes (CNPJ 58.481.181/0001-03, Sua Gráfica BH). Se o cliente não conseguir abrir ou pagar pelo link, acionar o atendimento humano com chamar_dono. Não existe sinal, entrada, metade na retirada, pagamento na entrega, fiado nem boleto a prazo. Essa regra é fixa e não depende do responsável.',
  fatos = 'Pix só pelo link /pagar (Pix Copia e Cola do Mercado Pago, confirmação automática, sem comprovante). Cartão em até 2x sem juros. Sem sinal, sem pagamento na entrega ou retirada. Nunca enviar chave Pix, e-mail, CNPJ ou telefone como chave. Razão social no banco: 58.481.181 João Victor Bauer Rocha Gomes, CNPJ 58.481.181/0001-03. Dificuldade para abrir ou pagar pelo link: chamar_dono (gravidade alta).',
  proximo_passo = 'Oferecer o link de pagamento (Pix primeiro) e perguntar se pode fechar. Se não conseguir abrir ou pagar, chamar_dono.',
  embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'pagamento-100-antecipado' and ativo and conteudo !~* 'razão social';

update public.conhecimento set
  fatos = replace(fatos, '5) Resolver tudo sozinho até o pagamento, sem chamar o dono antes do pagamento.', '5) Resolver tudo sozinho até o pagamento, sem chamar o dono antes do pagamento, exceto se o cliente não conseguir abrir ou pagar pelo link de pagamento (aí chame chamar_dono, gravidade alta). Nunca enviar chave Pix.'),
  embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'tom-vendedor' and ativo and fatos !~* 'chamar_dono';

insert into public.conhecimento (titulo, conteudo, categoria, tags, fonte, ativo, revisar, slug, quando_usar, resposta_pronta, fatos, proximo_passo)
select 'Pix: só pelo link, sem chave solta, e o que fazer se não abrir',
       'Todo Pix da Sua Gráfica BH é feito exclusivamente pelo link de pagamento (/pagar): o cliente abre o link, toca em Gerar Pix e copia o código (Pix Copia e Cola oficial do Mercado Pago). A confirmação é automática, sem comprovante. Não passamos chave Pix pelo WhatsApp (chave solta faz alguns bancos mostrarem alerta de golpe). No app do banco aparece a razão social 58.481.181 João Victor Bauer Rocha Gomes, CNPJ 58.481.181/0001-03, que é a Sua Gráfica BH. Se o cliente não conseguir abrir ou pagar pelo link, acionar o atendimento humano (chamar_dono, gravidade alta).',
       'pagamento', array['pix', 'chave', 'link', 'comprovante', 'golpe', 'pagar', 'titular'], 'Decisão do dono 14/12/2026', true, false,
       'pix-so-pelo-link',
       'Cliente pede a chave Pix, o CNPJ ou o e-mail para pagar, diz que não consegue abrir ou pagar pelo link, desconfia do Pix, pergunta o nome que aparece no banco, pergunta se precisa mandar comprovante ou o banco mostrou alerta de golpe.',
       'O Pix aqui sai pelo link de pagamento: é só abrir, tocar em Gerar Pix e copiar o código no app do banco. Quando for confirmar, vai aparecer 58.481.181 João Victor Bauer Rocha Gomes, CNPJ 58.481.181/0001-03, que é a Sua Gráfica BH. A confirmação é automática, não precisa mandar comprovante. Se não conseguir abrir, já chamo alguém da equipe pra te ajudar.',
       'Pix só pelo link /pagar. Nunca enviar chave Pix, e-mail, CNPJ ou telefone como chave, nem como alternativa. Sem comprovante: a confirmação é automática. Razão social no banco: 58.481.181 João Victor Bauer Rocha Gomes, CNPJ 58.481.181/0001-03. Dificuldade para abrir ou pagar: chamar_dono (gravidade alta) e avisar que a equipe já vai ajudar.',
       'Reenviar o link de pagamento do pedido; se o cliente não conseguir, chamar_dono.'
where not exists (select 1 from public.conhecimento where slug = 'pix-so-pelo-link');
