# Plano estratégico Sua Gráfica BH: diagnóstico e lotes (rodada 1, só leitura)

## Contexto
O dono pediu uma auditoria completa (banco, n8n, Edge Functions, VPS/Coolify, CRM e checkout) e um plano em lotes seguros para levar a operação a nível de alta demanda: precisão comercial da Laura, checkout que converte, Kanban e Pedidos para volume, financeiro correto (estorno e Pix direto), mídias e áudios visíveis e redesign visual por último. Nesta rodada nada foi alterado: só SELECT, leitura de workflows e execuções, leitura do Coolify e do código.

**Decisões do dono nesta rodada:**
- **Fechamento HÍBRIDO** (substitui a regra "arte primeiro" de 01/12). Quando o cliente confirma produto, quantidade e opção, o PDF e o link saem na hora para ancorar o preço. A arte vem depois e é publicada no MESMO checkout (mesmo token, sem link novo). Arte s/ Pagamento só acontece se o cliente pedir para ver a arte antes de pagar.
- **SKU visível no PDF do cliente** ("Ref./SKU", igual à loja). Atualizar a regra no CLAUDE.md e nos testes.
- **Pix por chave** cai na mesma conta Mercado Pago, com taxa 0%: baixa em 1 clique e conciliação sugerida pelo `mp-extrato`.

**Travas que valem em todos os lotes:**
- Nada é alterado no Meta Ads.
- O preço vem só de `calcular_preco` e da planilha, com piso de R$ 65 de lucro bruto (exceção: edição manual do dono, que fica registrada).
- Uma branch e um PR por lote, com `npm run gate` verde.
- Migrations aditivas e idempotentes.
- Depois de `update_workflow`, sempre `publish_workflow` e conferir `activeVersionId`.
- Cenários e5/mvp/e12/e17 (Gemini) nunca rodam em lote: no máximo 2 por mudança, com aviso antes.
- O nome do fornecedor não aparece em nenhum lugar.
- `progresso.md` e `mapa-crm.md` são atualizados a cada lote.

---

## Diagnóstico (evidências)

### Funil, 30 dias (sem teste e sem excluídos)
Aguardando pagamento: 30 (R$ 9.180). Cotando: 6 (R$ 1.303). Novo: 15 (R$ 2.460, sendo **7 cards de R$ 0**). Produção, pronto e entregue: 31. Perdido: 9 (inclui um orçamento outlier de R$ 69 mil que distorce os totais).

Checkout de 22/11 a 02/12: **43 pedidos abriram, 15 salvaram os dados, 14 geraram Pix, 3 tentaram cartão (2 aprovados), 16 pagos.** O gargalo está antes do pagamento: o formulário de dados (nome, e-mail, CPF/CNPJ) bloqueia o pagamento, e a tela ainda tem upsell, frete, quantidade, cupom e sugestões competindo pela atenção.

### Causas-raiz encontradas
| # | Problema | Causa comprovada |
|---|---|---|
| 1 | **Cards fantasmas de R$ 0** (#441, #447, #508, #510, #513, #514, #515) | O botão manual "Criar pedido" (`useCreateOrder`, `src/hooks/orders.ts:253`, chamado por `ContactPanel.tsx:96` e pelo `Kanban.tsx`) cria um pedido sem itens e sem ligação com o orçamento. Quando o link é gerado, `private.orcamento_para_pedido` não encontra pedido ligado e cria um segundo (Leo: #515 às 15:17:38, #516 às 15:17:59). |
| 2 | **Jonathan #512 vendido abaixo do piso** | O dono fixou R$ 130. No checkout, o cliente trocou a quantidade e `checkout_trocar_quantidade` recalculou com `calcular_preco(sku,1)`, apagou o preço manual e vendeu C25441 a 125,99 com piso de 136,82. `private.checkout_quantidades` mostra o preço da vitrine, não o do pedido. **Furo de margem ativo hoje.** |
| 3 | **Duas cobranças no mesmo dia** (Ficou Nao, Gabe, Rodrigo, 02/12) | O follow-up da Laura (`PAG_CHK`/`PAG_24H`, 08h) e o "Reativar" manual (11h34) se somaram. `reativacao_reservar` em modo conversa (`p_order` nulo, padrão desde 01/12) só confere `reativacoes_hoje`. A trava `proativas_hoje` só roda quando há pedido. |
| 4 | **Rodrigo recebeu "SG-0478"** | `ReativarPagamentosPendentes.tsx:80` usa `orcamentoNumero(p.number)`, que pega o número do PEDIDO. O certo é o número do orçamento (687). O mesmo erro aparece no texto de alertas. |
| 5 | **Gabe com 2 orçamentos e 2 links ativos** (693/694, #486/#487) | A trava de saída bloqueou o texto (`repeticao:frase`). A nova tentativa refez todas as ferramentas, escolheu outro SKU (147,99) e mandou um 2º PDF e um 2º link. A nova tentativa não reaproveita o que já foi enviado na rodada. |
| 6 | **Carlos: 5 min de silêncio e respostas que morrem** | Rodada 1: 180 s com **18 `buscar_produto`**, resposta descartada por `mensagem_nova` e execução marcada "concluida" sem motivo. Rodada 2: 12 buscas, 120 mil tokens, cotou CV4X41000C (98×60, "MAX", R$ 147,99) no lugar do SV1200 (91×51, R$ 131,99, preço do anúncio decidido em 30/11). Depois disso, 4 rodadas chamaram `abrir_arte_sem_pagamento` sem orçamento ligado a pedido (`sem_orcamento_combinado`), a IA **não pausou**, se apresentou 3 vezes e as respostas morreram por `mensagem_nova`, por `repeticao:frase` e pela entrada do dono. WF2 em 48 h: 81 execuções, 0 erros, **mediana 34 s, p95 cerca de 130 s, máximo 294 s**. |
| 7 | **Preço do anúncio de 1.000 cartões oscila** | No mesmo pedido foram cotados SV1200 131,99 (11 vezes), CV441000 136,99, GVLF1 144,99, CV4X41000C 147,99 e CFV02 150,99/154,90. O anúncio não tem SKU fixo (`anuncios_produtos`), e a Laura escolhe a cada busca. |
| 8 | **Leo: frete 25,76 → 28,43** | O primeiro `verificar_frete` rodou sem itens (estimativa de pacote genérico) e a Laura citou o valor como se fosse final. O segundo rodou com SKU na SuperFrete e foi gravado em `frete_cotacoes`. |
| 9 | **Crachá × credencial (Filipe) e lote de cordão** | O prompt só diz "crachá é PVC". Nenhuma trava avisa quando o pedido migra de produto, e o lote mínimo do cordão não é validado no banco. |
| 10 | **"Não temos corte especial"** | O WF2 não tem regra nem ferramenta de consulta ao fornecedor. A regra geral é "ofereça a opção mais próxima". O serviço `origem-logada` no Coolify (Chromium logado + API `/consultar`, que já devolve `acabamentos[]`) e a Edge Function `origem-consultar` existem, mas a função **não repassa os acabamentos** e não está ligada ao WF2. O workflow solto de consulta sem login faz GET (o Cloudflare barra) e está solto. |
| 11 | **Igor #491 estornado continua sujo** | `paid_at` e `liquido_recebido` (149,50) ficaram preenchidos. Taxa de 1,49 não revertida. Custo de R$ 75,99 ao fornecedor segue "pendente" em `financeiro_custos`. Purchase de 150,99 enviado à Meta sem compensação. Os painéis principais já o ignoram (filtram `aprovado`). Não existe ação de estorno no CRM. |
| 12 | **Mídias invisíveis** | `media_path` está nulo em 100% das mensagens. As mensagens da Laura e do sistema (72 de 74 PDFs, 88 de 89 imagens) não têm `media_id`, então `MediaView.tsx:13` não renderiza nada. Mídias do cliente e do dono dependem do `media_id` da Meta, que expira (cerca de 30 dias). |
| 13 | **Áudio sem transcrição** | 82 de 133 áudios recebidos não foram transcritos, 76 deles em modo humano: a transcrição só acontece dentro da rodada da Laura (WF1). |
| 14 | **WF2 com rascunho não publicado** | Versão ativa `29bbeccf`, rascunho `0b54d271` de 01/12 15:44. O prompt mantém o bloco FECHAMENTO antigo, que contradiz a regra de arte e só é resolvido por precedência. |
| 15 | **Segurança** | 45 funções SECURITY DEFINER executáveis por `anon` (inclusive `agente_saida_base`, `agente_tool_inicio`, `e2e_exportar`, `gravar_scraping_*`). View `v_funil_vendas_ia` SECURITY DEFINER. 29 tabelas com RLS e sem política (negam tudo, aceitável, mas precisam ser revisadas). Proteção de senha vazada desligada. **No Coolify, `ORIGEM_SESSAO_TOKEN` e a URL de origem estão em texto puro no compose.** O noVNC é público (com senha). O serviço não tem healthcheck. |
| 16 | **Desempenho e outros** | 57 chaves estrangeiras sem índice (`followup_fila`, `orcamentos.order_id`, `meta_eventos`) e 2 índices duplicados. Kanban carrega 2.000 pedidos e 2.000 linhas financeiras no cliente, sem busca por nº do fornecedor, SG ou SKU. `/financeiro` quebra com "reading 'itens'" (4 vezes em 48 h). CI não publica Edge Functions. |
| 17 | **Front, pelo código** | Não existe busca dentro da conversa, gaveta de perfil completa, galeria de mídias, velocidade no player de áudio, botão de respostas rápidas (só `/`), modo escuro, separação entre funil comercial e produção nem ordenação no Kanban. Já existem: responder com citação, reações, arrastar e colar, ticks e contador de janela no chat. |

**Limites honestos desta rodada:**
- (a) A inspeção visual com Playwright não foi feita em produção, porque exige a sessão do dono e abrir um `/pagar` real grava evento de funil. O diagnóstico de telas veio do código. Cada lote de front começa com capturas a 390 px e desktop via `scripts/screenshots.cjs` (Supabase simulado).
- (b) O Brandkit **não foi encontrado**: o Google Drive conectado é de outra conta e não tem a pasta "02 - SUA GRAFICA BH". É preciso conectar a conta certa ou compartilhar a pasta antes do Lote 12.
- (c) As conversas de Paula, Guilherme, Rafael Bispo e Wesley ainda não foram lidas a fundo. O estudo das manobras do dono é a primeira tarefa (só leitura) do Lote 3.

---

## Lotes (ordem de prioridade: primeiro o que perde dinheiro hoje)

### Lote 1: Blindagem de dinheiro (checkout, pedido manual, R$ 0, estorno)
- **Checkout com preço manual:** `checkout_carregar` devolve `preco_travado` quando há `price_override_reason`, um preço diferente de `calcular_preco` ou `precos_manuais_log` no pedido. Com a trava, o checkout esconde Quantidades, Sugestões e BuscaProdutos, e `checkout_trocar_quantidade`, `adicionar` e `remover` recusam no banco (`preco_combinado`). Em todos os casos a troca de quantidade passa a respeitar o piso (`validar_margem`) e não sobrescreve preço manual.
- **Pedido manual ligado ao orçamento:**
  - `orcamento_para_pedido` reaproveita o pedido aberto do mesmo contato/conversa sem itens (em vez de criar outro).
  - O botão "Criar pedido" passa a exigir pelo menos 1 item (SKU do catálogo, preço de `calcular_preco` **com a quantidade real**, custo, prazo e margem ao vivo no rascunho).
- **Proibir R$ 0 no Kanban:** gatilho `orders_sem_valor` bloqueia mover para etapas além de `novo` sem itens. A visão do Kanban esconde "novo" sem itens com mais de 30 min. `pedido_excluir` lógico nos 7 fantasmas atuais (com motivo "fantasma R$ 0", auditado).
- **Estorno completo:** RPC `pedido_marcar_estornado(order, motivo)` (só dono). Faz:
  - `payment_status = estornado`, `estornado_em`, stage `cancelado`/`perdido`, sem tirar o `paid_at` do histórico, mas com flag para os painéis;
  - estorno da taxa em `financeiro_lancamentos`;
  - `financeiro_custos` do pedido como `cancelado` (ou "a recuperar" se já pago ao fornecedor);
  - evento em `order_events`;
  - follow-ups cancelados;
  - evento `Refund`/ajuste no `meta_eventos` (se a CAPI aceitar; senão apenas registro).
  - Botão "Marcar como estornado" no drawer (aba Pagamento). Correção retroativa do Igor #491 pela própria RPC.
- **Arquivos:** nova migration `supabase/migrations/2026120300000X_lote1_*.sql`, `ecommerce/components/pagar/CheckoutCliente.tsx`, `Quantidades.tsx`, `supabase/functions/checkout-dados`, `src/hooks/orders.ts`, `src/features/orders/OrderDrawer.tsx`, `ContactPanel.tsx`, `Kanban.tsx`, correção do `/financeiro` (`itens` indefinido).
- **Testes:**
  - `supabase/tests/lote1_dinheiro.sql` com rollback, reproduzindo Jonathan (troca bloqueada), Leo (sem 2º pedido), fantasma (bloqueio) e Igor (estorno zera custo e taxa).
  - Contratos em `scripts/test-contratos.ts`.
  - `npm run gate`.

### Lote 2: Anti-spam, números e segurança do banco
- `reativacao_reservar`: a trava `proativas_hoje` vale também sem pedido (modo conversa), e um envio manual cancela os follow-ups pendentes do dia daquele contato. Cada contato recebe no máximo 1 proativa por dia, com opt-out imediato.
- Correção do `orcamentoNumero` em `ReativarPagamentosPendentes.tsx`, `ReativarHoje.tsx` e nos textos de alerta: usar `orcamentos.numero`.
- Gabe: cancelar o orçamento 693 (mantendo o que o cliente viu por último) e unificar o #486 no #487 via `pedido_excluir`/`cancelar` com auditoria.
- Segurança:
  - `revoke execute ... from anon` nas 45 funções listadas pelo advisor (conferir antes cada uma usada pela loja: `loja_*` e `checkout_*` continuam);
  - `security_invoker` na view;
  - `search_path` fixo;
  - índices das chaves estrangeiras quentes (`followup_fila`, `orcamentos.order_id`, `meta_eventos`) e remoção dos 2 duplicados.
- Coolify (com aprovação explícita no momento): mover `ORIGEM_SESSAO_TOKEN` e a URL de origem para variáveis secretas e acrescentar um healthcheck `/saude`.
- **Testes:** SQL com rollback dos 3 casos de colisão, advisors antes e depois, smoke da loja (busca, produto, checkout) com o papel `anon`.

### Lote 3: Laura, fechamento híbrido, precisão e velocidade (WF2, despachar e banco)
0. **Leitura** das conversas da semana com intervenção do dono (Carlos, Filipe, Ciro, Leo, Paula, Guilherme, Rafael Bispo, Wesley). Gera `docs/agente/manobras-do-dono.md` com cada manobra virando regra, ficha ou função.
1. **Fechamento híbrido (banco + prompt):**
   - `orcamento_arte_primeiro` passa a liberar PDF e link quando o `cerebro` marca produto, quantidade e opção confirmados.
   - Nova trava: arte só depois de PDF e link emitidos, salvo se o cliente pediu para ver antes.
   - `arte_previa_publicar` já reaproveita o token.
   - No WF2, remover o bloco FECHAMENTO antigo e a "Regra arte primeiro" e escrever uma regra única: confirmou → `montar_orcamento` → `gerar_pdf_orcamento` (que já manda o link) → pedir material para a arte. Vale também para "vou mostrar aqui" (Ciro).
2. **Pausa de verdade:** `agente_bloqueio` devolve `modo_humano` quando a conversa tem pedido em `arte_sem_pagamento` ou `needs_human`. `abrir_arte_sem_pagamento` sem orçamento passa a chamar `montar_orcamento` no despachante (em vez de falhar em silêncio) e nunca é chamado 2 vezes.
3. **Rodada que morre não fica muda:**
   - Execução descartada ou bloqueada grava `status = descartada`/`bloqueada` com motivo.
   - A nova tentativa depois de `repeticao:frase` só reescreve o TEXTO, reaproveitando os resultados de ferramenta da rodada (caso Gabe). Reaproveitar orçamento e link dos últimos 15 min já existe e vira obrigatório dentro da rodada.
   - Debounce: checar `mensagem_nova` antes de cada passo de ferramenta, abortando cedo (corta os 180 s do Carlos).
   - O vigia de silêncio (150 s) passa a reprocessar a última mensagem em vez de só alertar.
4. **Menos buscas:** no máximo 3 `buscar_produto` por item na rodada, cortado no despachante com `limite_buscas` (o prompt já pede, mas não existe trava real). Saudação única por conversa: o `cerebro` marca `apresentou`, e a trava de saída remove a reapresentação.
5. **Produto do anúncio fixo:**
   - `anuncios_produtos` mapeia o anúncio de cartões para SV1200 (91×51, 131,99, decisão de 30/11).
   - `buscar_produto` com anúncio devolve esse SKU em 1º lugar como `padrao_anuncio`.
   - Formatos fora do padrão (98×60 MAX) só se o cliente pedir, e com o rótulo do tamanho.
   - Crachá × credencial: `buscar_produto` marca `troca_de_produto` quando o termo muda de família em relação ao anúncio, e a Laura diz isso explicitamente.
   - `montar_orcamento` valida o lote mínimo de cordão (quantidade múltipla e mínima do catálogo) e devolve `quantidade_ajustada` com aviso.
6. **Frete coerente:**
   - `verificar_frete` sem itens devolve só "a partir de", sem valor fechado.
   - O valor citado ao cliente precisa sair de `frete_cotacoes` com o SKU.
   - `montar_orcamento` grava `frete_cotacao_id` e usa exatamente aquele valor.
   - O checkout mostra o mesmo valor (já lê do orçamento).
- **Arquivos:** migration `lote3_*`, n8n WF2 `NKN7RgAJmRWZXRIT`, `GBH | FERRAMENTA | despachar`, `gerar_pdf_orcamento`, `verificar_frete` (reexportar em `n8n/`), `docs/agente-ia.md`, CLAUDE.md (seção Fechamento padrão).
- **Testes:**
  - SQL com rollback reproduzindo Carlos (pausa, abrir_arte sem orçamento), Ciro (confirmação libera PDF e link), Leo (frete único), Gabe (retry sem 2º orçamento), Filipe (troca de produto e lote de cordão).
  - `npm test`.
  - No máximo 2 cenários Gemini isolados, com aviso prévio.
  - Depois, acompanhar `/laura` (P50/P95) por 48 h. Meta: p95 abaixo de 60 s e 0 rodadas válidas mudas.

### Lote 4: Consulta ao vivo no fornecedor (VPS/Coolify)
- **Feito em 03/12/2026** (ver `docs/agente/progresso.md`). Incluiu também as manobras do Lote 3 (verniz localizado, milheiro mais vantajoso, modelos a partir de 100 unidades).
- `origem-consultar` passa a devolver `acabamentos[]` com nome, dias e **preço de venda calculado no banco** (`acabamentos_extras`: 3x o custo terminando em ,90, com trava de lucro). Nunca devolve custo.
- Leitura primeiro do cache em `origem_consultas` (até 6 h) para responder em menos de 1 s.
- Nova ferramenta `consultar_opcoes_fornecedor` no despachante e no WF2, com timeout de 20 s.
- Regra: "nunca negar acabamento, corte ou medida sem consultar". Se der timeout, responder "vou confirmar com a produção" e mandar alerta ao dono.
- Desligar e arquivar o workflow solto de consulta sem login ao fornecedor.
- Alerta de sessão caída (já registrada por `origem_sessao_registrar`) passa a ir ao dono pelo `alertas`.
- **Testes:** chamada real a 3 SKUs (cartão com corte especial, banner, crachá) e simulação de queda da sessão.

### Lote 5: Mídias e áudio 100% visíveis
- **Persistir toda mídia:**
  - `whatsapp-send`, `orcamento-pdf`, `produto-fotos`/`produto-opcoes` e `agente-enviar` gravam `media_id` + `media_path` (bucket privado `chat-midias`).
  - `whatsapp-webhook` copia a mídia recebida para o bucket em segundo plano, para que ela não expire.
  - Backfill dos PDFs de orçamento, que já estão no bucket `orcamentos`.
- `MediaView`: URL assinada por `media_path`, com fallback para `media_id`. Botões abrir/baixar. Lightbox com zoom e visualização de PDF.
- **Transcrição de todo áudio**, com a IA ligada ou não: worker `audio-transcrever` (Edge Function ou subfluxo n8n já usado no WF1), disparado pelo webhook. Grava a transcrição em `messages.meta.transcricao` sem mudar o `body` usado pelas travas.
- Player com velocidade 1x, 1.5x e 2x e transcrição embaixo.
- **Testes:** contratos, backfill conferido por SQL (`media_path` preenchido) e capturas da Inbox.

### Lote 6: Recuperação de vendas com cadência de 3 toques
- `followup_regras`:
  - **Aguardando pagamento:** T1 entre 1 e 2 h (janela aberta, até 40 palavras, produto exato, "travou na arte, no prazo ou no pagamento?"), T2 em 24 h (Pix/2x ou arte), T3 em 48 h (última chamada). Depois, encerra.
  - **Cotando/novos:** T1 diagnóstico com opção de entrada. Após o ciclo, o lead vai para `perdido` com motivo `sem_resposta_ciclo`.
- Tudo passa por `proativas_hoje` (Lote 2), opt-out e `marketing_pausado` (só templates UTILITY).
- `orders.recuperacao_toque` e `motivo_trava` (classificado pelo banco a partir da última resposta: prazo, preço, arte, frete), com badge no card e filtro "Tickets grandes travados".
- **Testes:** `supabase/tests/followup_etapa7.sql` estendido com a cadência nova e regressão anti-spam.

### Lote 7: Pix direto por chave
- Botão "Enviar chave Pix" na Inbox e no card: mensagem pronta com SG (do orçamento), valor do banco, chave, titular e pedido de comprovante. Registra o evento `pix_chave_enviada`.
- "Confirmar Pix recebido": `confirmar_pagamento_manual` com método `pix_direto` e taxa 0. O caminho único `private.confirmar_pagamento` já move a etapa, avisa o cliente (`cliente-pago-avisar`), cancela os follow-ups e dispara o Purchase (gatilho existente). Conferir cada efeito.
- Conciliação: `mp-extrato` sugere o pedido quando aparece um Pix recebido com valor exato e um único pedido candidato. Só sugere, a baixa continua sendo do dono. A unicidade por `mp_payment_id` evita contar duas vezes.
- **Testes:** SQL com rollback (baixa, follow-ups cancelados, `meta_eventos` criado, financeiro sem duplicidade).

### Lote 8: Central de Pedidos e PDF com SKU
- `orcamento_documento` e `orcamento-html.ts` mostram "Ref./SKU" por linha. Ajustar `scripts/test-orcamento.ts` (SKU permitido; custo, margem e fornecedor continuam proibidos) e a regra no CLAUDE.md.
- `/pedidos`:
  - editor de itens com busca no catálogo (preço por quantidade real, custo, peso, prazo, margem e lucro ao vivo);
  - desconto, frete e observações de produção;
  - botões: regenerar/baixar PDF, copiar/reenviar link (com a trava anti-duplicado), subir arte sem duplicar link, baixar PDF original, estornar;
  - visão **"Pronto para rodar no fornecedor"**: pago + arte aprovada, com SKU, quantidade, acabamento, prazo e download do PDF aprovado.
- Pedido manual + arte em uma ação: cria ou seleciona o pedido, anexa o PDF (`arte_previa_publicar`) e manda UMA mensagem com o link que já contém a arte.
- Badge de janela de 24 h no card do pedido.

### Lote 9: Kanban para alta demanda
- Alternância Comercial (novo → cotando → arte s/ pag. → aguardando) / Produção (pago/prova → produção → pronto → entregue) / Todos, salva por usuário.
- Card com valor, SKU principal, origem (anúncio ou direto), SLA de tempo parado em cor, status da arte e botão de chat. Cabeçalho da coluna com contagem e soma em R$.
- Ordenação por valor, mais recente ou mais tempo parado.
- Busca por nome, telefone, SG, SKU e **nº do pedido no fornecedor** (`supplier_order_no` no `ORDER_SELECT`).
- Carga server-side por funil e período, em vez de 2.000 linhas.

### Lote 10: Checkout `/pagar` com foco em conversão no celular
- Ordem linear:
  1. Topo enxuto: logo, selo de ambiente seguro e resumo (produto, quantidade, data prevista, total).
  2. Prévia da arte com "Aprovar e ir para o pagamento".
  3. Dados.
  4. Pagamento.
- Upsell, cupom e sugestões ficam recolhidos depois do pagamento ou somem com o preço travado.
- Dados:
  - preencher com nome e WhatsApp da conversa;
  - campo único "Nome completo";
  - esconder o endereço na retirada;
  - `inputMode` numérico em CEP, CPF e cartão;
  - **liberar o Pix sem e-mail e sem CPF**, coletando-os depois do pagamento para a NF (é a maior alavanca contra os 64% de abandono; precisa de aval no PR);
  - nunca limpar campos depois de erro.
- Pix pré-selecionado (já é o padrão) com QR grande e copiar em 1 toque. Cartão em até 2x só ao clicar, mantendo o `security.js`. CTA com valor ("Gerar Pix agora: R$ 144,99"). Bloco de confiança colado ao botão.
- **Medição:** comparar `checkout_eventos` (abriu → dados → Pix) nos 7 dias antes e depois.

### Lote 11: Inbox com experiência de WhatsApp Web
- Gaveta de perfil ao clicar no cabeçalho:
  - avatar com iniciais;
  - dados editáveis (nome, telefone com copiar/wa.me, empresa, documento, endereço);
  - origem do anúncio, opt-in e janela de 24 h;
  - galeria de Mídias e Documentos em abas;
  - pedidos e orçamentos com acesso ao card;
  - notas internas.
- Busca dentro da conversa.
- Botão ⚡ Respostas rápidas ao lado do anexo, com seed de 4 respostas (endereço do balcão, horário e retirada grátis, aprovação de arte, chave Pix) e CRUD já existente em Configurações.

### Lote 12 (último): Design system e modo escuro
- Tokens CSS/Tailwind (escuro `#0B0D12`/`#13161F`, borda 1px; claro `#F5F6F8`, raio 14–16 px), ciano da marca como primária e cores semânticas só em badges. Alternância de tema no rodapé da sidebar, salva por usuário.
- Aplicado a `/painel` (KPIs `tabular-nums`, barra Anúncio×Direto, área com tooltip, Ctrl+K), `/conversas`, `/pedidos` (stepper e "Próximo passo") e `/kanban`, depois ao checkout e ao PDF.
- **Depende do Brandkit** (conectar a conta certa do Drive). Nenhuma regra de negócio muda.
- **Concluído em 03/12/2026** (Brandkit enviado pelo dono na conversa; o Drive conectado não tem a pasta). Detalhes em `docs/agente/progresso.md`. Com ele, os 12 lotes do Plano Dezembro estão concluídos.

### Transversal (entra no Lote 2): deploy de Edge Functions pelo CI
- Job em `.github/workflows/gate.yml` no push à `main`: detecta `supabase/functions/<nome>/**` alterado e roda `supabase functions deploy <nome>` (o `config.toml` já fixa `verify_jwt`).
- Precisa dos segredos `SUPABASE_ACCESS_TOKEN` e `SUPABASE_PROJECT_REF` no GitHub, cadastrados pelo dono. Mudança em `_shared/` publica todas as funções que o importam.

---

## Verificação (todo lote)
1. `npm run gate` verde (typecheck, `npm test` com contratos, build) e `npm run build:ecommerce` quando o lote tocar a loja.
2. Testes SQL do lote em produção, sempre em transação com `rollback`, reproduzindo os casos reais citados.
3. Advisors de segurança e desempenho depois de cada migration.
4. n8n: `publish_workflow` + `activeVersionId == versionId` + reexportar em `n8n/`.
5. Front: capturas a 390 px e desktop (`scripts/screenshots.cjs`) anexadas ao PR.
6. Depois do merge: acompanhar 24 a 48 h em `/laura`, `agent_logs`, `erros_operacao`, `front_erros` e `checkout_eventos`. Atualizar `progresso.md` e `mapa-crm.md` e parar até a aprovação do próximo lote.

## Respostas do dono (02/12, plano aprovado)
1. A conta do Drive é a certa: no Lote 12, buscar por "SUA_GRAFICA_BH_BRANDKIT" ou "BRANDKIT" (inclusive compartilhados e subpastas).
2. Coolify autorizado (Lote 2): mover `ORIGEM_SESSAO_TOKEN` e a URL para variáveis secretas e incluir o healthcheck `/saude`.
3. Pix sem e-mail e CPF antes: APROVADO (Lote 10). Se o Mercado Pago exigir `payer.email`, usar um e-mail técnico na geração e coletar os dados reais logo depois do pagamento.
4. CI (Lote 2): preparar o job e passar ao dono o passo a passo dos segredos do GitHub.
- **Fluxo fixo de cada lote:** PR → `npm run gate` verde no CI → merge na main → atualizar `progresso.md` e `mapa-crm.md` → parar e avisar.
- **Primeiro passo da execução:** salvar este plano em `docs/agente/plano-dezembro.md`. Depois, executar o LOTE 1 e parar no merge.

## Pendências do dono (antigas)
- Conectar no Google Drive a conta que tem o Brandkit.
- Cadastrar `SUPABASE_ACCESS_TOKEN` no GitHub para o deploy automático.
- Aprovar explicitamente a mudança das variáveis no Coolify (Lote 2).
- Confirmar no PR do Lote 10 se o Pix pode ser liberado antes de e-mail e CPF.
