# Manobras do dono (Lote 3 de dezembro, 02/12/2026)

Leitura das conversas da semana em que o dono entrou no atendimento (Carlos, Ciro, Leo, Gabe, Filipe, Paula, Guilherme, Rafael Bispo e Wesley). Cada manobra virou regra, ficha ou função, para a Laura fazer sozinha o que o dono fez à mão. O que ainda depende de outro lote está marcado.

## Resumo das manobras

| Cliente | O que aconteceu | Manobra do dono | Onde virou regra |
|---|---|---|---|
| Carlos | A Laura cotou o cartão 9,8 x 6 cm (formato maior) para um lead do anúncio de cartões. Houve rodadas de 128 s e 180 s, com 12 e 18 buscas, que terminaram sem resposta. Depois a Laura chamou `abrir_arte_sem_pagamento` 4 vezes e recebeu `sem_orcamento_combinado` | Corrigiu para o padrão 9,1 x 5,1 cm do anúncio e ancorou o formato maior só como opção. Mandou PDF e link na hora com "assim que me enviar os dados certos pra arte já te mando a arte pra conferir e pagar" | `anuncios_produtos` mapeia o anúncio para SV1200 e `buscar_produto` devolve `padrao_anuncio` (`lote3_padrao_anuncio`). O fechamento híbrido está em `orcamento_arte_primeiro`, com `fechamento_hibrido`. `arte_sem_pagamento_abrir` liga o orçamento recente e devolve `ja_pedido`/`ja_na_fila`. Há trava de 3 buscas por item (`lote3_limite_buscas`) e `mensagem_nova` aborta cedo (`lote3_mensagem_nova`). A rodada muda é reprocessada (`lote3_reprocessar`, vigia de 150 s) |
| Ciro | A Laura aceitou de forma passiva o "vou informar / vou mostrar aqui" | Ofereceu a criação da arte sem custo, pediu os dados para "colocar na frente", passou o Pix e montou a arte no gabarito | `private.cliente_confirmou_pedido` trata "vou mostrar / passar pra" como confirmação: o PDF e o link saem e a arte vem no mesmo link |
| Leo | Um frete estimado sem itens foi citado como valor final | Criou a arte e reenviou o mesmo checkout | Sem itens, `verificar_frete` devolve só `frete_a_partir_de_valor` com `estimativa`. A cotação grava `skus`, e `montar_orcamento` grava `frete_cotacao_id` e usa aquele valor (`lote3_frete_cotacao`) |
| Gabe | Dois PDFs e dois links (orçamentos 693 e 694) por causa da nova tentativa do WF2 | Unificou à mão | A nova tentativa só acontece por preço ou promessa. `agente_tool_inicio` barra orçamento, PDF ou link repetidos na mesma rodada (`lote3_ja_enviado_na_rodada`) e o WF2 zera a rodada por `agente_rodada_reiniciar` |
| Filipe | Confusão entre crachá e credencial, e 20 credenciais com 12 cordões | Perguntou "É crachá ou credencial?". Explicou o prazo do cordão e o lote: "não vendemos lote de 20, acima de 12 é 36". Sugeriu mosquetão e perguntou fosco ou brilho | `buscar_produto` marca `troca_de_produto` quando a família muda em relação ao anúncio. `montar_orcamento` arredonda o cordão para o lote, devolve `aviso_lote` e `quantidade_ajustada` e avisa quando o número de cordões é diferente do de crachás (`lote3_lote_cordao`) |
| Paula | A Laura disse que "monta a prévia assim que o pagamento for confirmado" | Perguntou fosco ou brilho, calculou a entrega por Uber Moto quando o material ficou pronto e atualizou a arte no mesmo link | O prompt proíbe "arte só depois do pagamento" (regra 6 do FECHAMENTO HÍBRIDO). A arte aparece no mesmo link `/pagar/<token>` |
| Guilherme | Três links deixaram o cliente confuso ("Qual dos 2 link é o correto?") | Ofereceu verniz localizado premium e recriou a arte | `orcamento_link_permitido` + `ja_enviado_na_rodada`: um link por orçamento. Verniz localizado como upsell fica para o Lote 4 (depende de `acabamentos_extras` no carrinho) |
| Rafael Bispo | Logo em baixa resolução, várias versões da arte | Ofereceu modelos a partir de 100 unidades, melhorou o logo e aprovou várias versões | A arte é refeita no mesmo link (fila da arte). Oferecer modelos por quantidade fica para o Lote 4 |
| Wesley | Panfletos | Ofereceu opções e mostrou que o milheiro sai mais barato. Aprimorou a arte de graça, entregou na portaria e pediu avaliação no Google depois da entrega | A avaliação no Google já está no WF7 (sem benefício em troca). "Milheiro mais barato" (ancoragem por quantidade) fica para o Lote 4 |

## Regras novas que a Laura segue (WF2, nó "Regra fechamento híbrido")

1. Com produto, tamanho, quantidade e opção definidos: chamar `montar_orcamento` uma vez, dizer o valor em texto e perguntar se pode fechar.
2. Quando o cliente confirma, chamar `gerar_pdf_orcamento` uma vez. O PDF e o link saem juntos.
3. Na mesma resposta, pedir o material da arte uma única vez e chamar `abrir_arte_sem_pagamento`. A arte aparece no mesmo link e o cliente pode pagar já ou depois de ver a arte.
4. Exceção: se o cliente quer ver a arte antes de pagar, não sai PDF nem link. A Laura diz o valor em texto, pede o material e chama `abrir_arte_sem_pagamento`.
5. Saudação única, primeira opção igual ao anúncio, aviso de troca de produto, aviso de lote, no máximo 3 buscas por item, frete "a partir de" sem itens e "ok" quando chega mensagem nova.

## Pausa de verdade

`agente_bloqueio` (marca `lote3_pausa_real`) devolve modo humano quando a conversa tem pedido em `arte_sem_pagamento` (a equipe está montando a arte) ou está em `needs_human`.

## Feito no Lote 4 (03/12/2026)

- Upsell de acabamento (verniz localizado) e "milheiro mais vantajoso" como ancoragem por quantidade: regra no WF2, nó "Regra opções do fornecedor e manobras (Lote 4)", sempre com valores das ferramentas.
- Modelos a partir de 100 unidades quando o cliente trava na tiragem (`buscar_produto` com quantidade 100).
- Consulta ao vivo de acabamentos e opções no fornecedor (`consultar_opcoes_fornecedor`, preço de venda do banco). Sem resposta, a Laura diz que vai confirmar com a produção e o dono é avisado.

## Lote Extra 1 (03/12/2026): cultura "proibido perder venda"

| Situação | Manobra | Onde virou regra |
|---|---|---|
| Quantidade abaixo do mínimo (cordão, credencial, folder...) | Nunca recusar: "Fazemos sim as X unidades!", cobrar o valor do lote mínimo e comentar de leve que dá pra levar o lote cheio como reserva | `buscar_produto` (`abaixo_do_minimo`, `orientacao_quantidade`); cordão pelo lote real do fornecedor (`montar_orcamento`, regra do Filipe); outros produtos com `unidades` no orçamento (`abaixo_do_pacote`, PDF mostra as unidades do cliente) |
| Pequena tiragem cara | Antes do lote, oferecer a alternativa técnica (credencial micro, folder de pequena tiragem, tag de mala, cartão de agradecimento, totem de papelão) | `pivos_tecnicos` → `buscar_produto.pivos` |
| Tiragem vizinha bem mais barata por unidade | Mostrar a tiragem seguinte quando sai 25% mais barata por unidade | `buscar_produto.tiragem_vizinha` |
| Cliente pede várias peças | Sugerir kit pronto com preço do banco | `kits_comerciais` (trava de R$ 65 recalculada) → `kits_sugeridos` |
| Produto não encontrado | Nunca dizer "não fazemos": oferecer o mais próximo ou confirmar com a produção | `orientacao_sem_produto` |
| Sem margem para condição especial | Valorizar o que já está incluso, sem prometer desconto; acima de R$ 500 o dono é avisado | `oferecer_condicao_especial.orientacao_sem_margem` |
| Cliente chama o João Victor | A Laura nunca oferece o João em assunto de gráfica. Só quando o cliente chama "João"/"João Victor": responde uma frase curta, o dono recebe alerta alto e a IA pausa depois da resposta. BauerLab (site, tráfego, automação, marca) continua: apresentar uma vez e passar o contato | `private.cliente_chamou_joao`, alerta `cliente_chamou_joao`, `orientacao_joao`, gatilho `lx1_joao_pausar`, regra 7 do nó "Regras Lote Extra 1" no WF2 |
