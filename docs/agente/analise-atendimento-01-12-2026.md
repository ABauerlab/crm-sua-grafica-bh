# Análise do atendimento (30/11 e 01/12/2026)

Base: 28 conversas com mensagem do cliente desde 30/11 00h (15 novas, 10 de anúncio e 5 orgânicas), 66 rodadas da Laura, nenhuma com problema de execução.

## Números
- 14 orçamentos, 3 pagos (21%). 5 pedidos pagos no período, R$ 917,63 faturados. 18 das 28 conversas não chegaram a orçamento.
- Custo estimado da IA: US$ 5,95 no período; média de 20,8 mil tokens de entrada por rodada e 2,3 buscas por rodada, com picos de 21 buscas numa única rodada (Alexia 21, Igor 22).
- Trava de saída funcionando: 3 respostas com preço não verificado e 2 perguntas de quantidade repetida foram barradas.
- Alertas ao dono em 2 dias: 18 "nova mensagem em atendimento humano", 15 novo lead, 12 agente lento, 12 erro de workflow (todos no incidente de 30/11 12h48 a 13h11 UTC), 9 agente chamado, 9 resumo, 5 IA devolvida com cautela, 5 pedido pago.

## O que está funcionando
- Abertura com a campanha (Cortesia de Fim de Ano) já na primeira resposta, produto do anúncio reconhecido e preço da ferramenta.
- Orçamento em PDF seguido do link de pagamento no mesmo minuto, e reaproveitamento do orçamento quando o cliente repete o pedido.
- Fechamento: Vera, Marco, Alexia, Danilson e Giovanny pagaram; os pagos tiveram conversa longa e perguntas respondidas com valor da ferramenta.
- Travas de segurança (preço, repetição, promessa) agindo antes de a mensagem sair.

## O que estava dando errado e o que foi feito
1. **Link /previa/ enviado a cliente (Igor).** O WF2 ativo era a versão de 30/11 12h42; as edições do Prompt 1 e do Lote B2 estavam só como rascunho e nunca foram publicadas, então a ferramenta `gerar_link_previa` continuava ligada. Publicado em 01/12 (despachante e WF2), `previa_arte_criar` agora devolve `previa_desativada` e a trava de saída remove qualquer frase com link `/previa/`.
2. **Aviso ao dono não chegou (Igor e Gabe).** O alerta só existia depois do orçamento combinado. Novo gatilho no banco: imagem ou documento antes do pagamento gera `cliente_enviou_arte` e pedido de "ver como fica" gera `cliente_quer_ver_arte`, ambos de alta gravidade, com push e WhatsApp. A Laura dizia "já avisei o suporte" sem ter avisado; agora o aviso é real e a regra do prompt só permite essa frase nesses dois casos.
3. **Convite virando outro produto (Alexia).** Em uma rodada foram 21 buscas com variações do termo e nenhuma devolveu um convite do tamanho pedido; a Laura caiu em folha avulsa e depois em encarte. Nova regra: buscar "convite", mostrar 2 a 3 opções reais, oferecer o tamanho mais próximo e no máximo 3 buscas por item. (O catálogo tem convites a partir de 5 x 5 cm e lotes de 45; nada em meio ofício, por isso o encarte foi a saída.)
4. **Dois orçamentos para o mesmo lead (Gabe, SG-0693 e SG-0694).** O cliente avisou que ia consultar a esposa e a Laura montou um segundo orçamento com outro tamanho, mandando dois links. Nova regra: quem diz que vai conferir não gera orçamento, PDF nem link novos.
5. **Abertura sem o diferencial logístico.** A primeira resposta agora cita também "enviamos para todo o Brasil" e "entrega grátis na região central de BH" (retirada também grátis).

## Pontas que ainda pedem ação do dono
- **Vanderlei** pediu ligação em 30/11 às 16h21 (o alerta chegou), segue sem resposta há mais de 15 h e a conversa está em modo IA.
- **Igor (SG-0698 e rascunho SG-0700)**, **Gabe (SG-0693 e SG-0694)**, **Rodrigo**, **Paula** e **M** têm orçamento aberto sem pagamento. Em Igor e Gabe a arte do cliente foi recebida; suba o PDF no checkout para o cliente aprovar e pagar.
- Orçamentos duplicados (SG-0694 e SG-0700) devem ser perdidos no CRM para não gerar lembrete duplicado.

## Melhorias sugeridas (ordem de impacto)
1. **Teto de buscas por rodada no banco** (ex.: 6): hoje só o prompt pede no máximo 3 por item; 21 buscas custam tempo (a resposta demora mais de 1 minuto) e tokens.
2. **Agrupar os alertas de baixo valor** (nova mensagem em humano, resumo, IA devolvida) em um resumo de 2 h: são 18 + 9 + 5 avisos que escondem os 5 que importam (pedido pago, quer ligar, arte).
3. **Reabrir cliente com conversa parada após o orçamento** com uma mensagem de utilidade que cite o prazo de entrega, em vez do "Ficou alguma dúvida?" genérico, que não gerou resposta nas conversas analisadas.
4. **Conversa em modo IA com última mensagem do cliente sem resposta por mais de 15 min** (caso Vanderlei) deveria alertar o dono; o vigia atual só cobre lead parado por 150 s.
5. **Catálogo de convites**: cadastrar tamanhos maiores (A5/meio ofício) ou um encaminhamento para encarte/livreto quando o cliente trouxer arquivo de várias páginas.
6. **Painel de publicação**: um check no portão que compare `versionId` e `activeVersionId` dos workflows GBH e falhe quando houver rascunho não publicado (esta falha deixou o Prompt 1 e o Lote B2 fora do ar por um dia).
