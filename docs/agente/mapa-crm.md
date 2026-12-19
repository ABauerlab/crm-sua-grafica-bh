# Mapa do CRM (Etapas 1 a 5)

Fotografia do CRM como ele estava em 28/10/2026, antes das migrations da Etapa 1, e o que muda. Atualizar a cada etapa.

## 1. O que existe

**Front** (`src/`): Vite, React 19, TypeScript, Tailwind v3, componentes estilo shadcn/ui, React Router, TanStack Query. Rotas: `/painel`, `/kanban`, `/inbox/:id`, `/contatos`, `/catalogo`, `/campanhas`, `/pagamentos`, `/tarefas`, `/templates`, `/configuracoes` (abas Empresa, Preços, Kanban, Respostas rápidas, Etiquetas, Prazos e feriados, Metas, WhatsApp e templates, Agente de IA, Dados), `/atendentes`. O front só fala com o Supabase (chave publicável + JWT do dono, RLS). Nada de WhatsApp no front.

**Supabase** (projeto `bhlosshvwmlyzhbghsrc`):

| Área | Tabelas e views |
|---|---|
| Atendimento | `profiles`, `contacts`, `conversations` (uma por contato), `messages`, `conversation_notes`, `quick_replies`, `templates_cache`, `marketing_suppressions` |
| Pedidos | `orders`, `order_items`, `order_events`, `order_files` (bucket privado `order-files`), view `order_financials`, `tasks` |
| Catálogo | `products` (20.381 linhas, uma por opção de quantidade), `kits`, `kit_items`, view `products_priced`, `product_categories` |
| Pagamento (Mercado Pago, em produção) | `pagamentos`, `eventos_pagamento`, `pagamentos_alertas`, funções `private.confirmar_pagamento`, `mp_registrar_pagamento`, `confirmar_pagamento_manual`, `validar_antes_de_cobrar` |
| Campanhas | `ad_entities`, `ad_daily`, `ad_manual_spend`, função `ad_performance`, view `contact_stats` |
| Prazo | `holidays` (feriados 2026/2027 + recesso de fim de ano 24/12 e 31/12/2026, migration 084), `is_business_day`, `add_business_days`; prospecção e convite de avaliação também respeitam dias fechados |
| Configuração | `app_settings` (`pricing`, `kanban`, `owner`, `agent`, `company`, `labels`, `campaign_goals`, `repurchase`, `deadline`), `agent_logs` |

**Orçamento em PDF:** `orcamentos.itens_exibicao` e `orcamentos.alternativas` (exibição consolidada e quadro de alternativas, migration `20261106000001`).

**Mensagens:** `messages.type` aceita text, image, document, audio, video, sticker, location, contacts, reaction, template e other; colunas `reply_to_wa_id`, `meta`, `forwarded`, `sent_by`, `deleted_at` (apagada só no CRM). `whatsapp-send` ganhou `action` (delete, restore, react), `reply_to` e anexos de vários tipos.

**Edge Functions**: `whatsapp-webhook`, `whatsapp-send`, `whatsapp-sync-templates`, `whatsapp-media`, `admin-create-agent`, `meta-ads-sync`, `mp-webhook`, `mp-criar-link`, `mp-conferir`, `orcamento-pdf`, `conhecimento`, `produto-fotos` (Etapa 4B). O webhook da Meta é único e continua sendo o `whatsapp-webhook`.

**n8n** (n8n.bauerlab.com.br): 13 workflows de outros projetos do dono (Iracema, Teggly, Fluxo Dos Mercados, SUALOJALAB). Nenhum `GBH |`, nenhuma pasta, nenhuma tag. Credenciais existentes: Google Drive, Postgres, Gemini, Groq, 2 Header Auth. Não falta nada para a Etapa 1; faltam credenciais do Supabase (service role) e do WhatsApp para a Etapa 5. Nenhum workflow de outro projeto foi lido ou alterado.

**Como o preço é calculado hoje (antes da Etapa 1)**:
- Importação do catálogo (`src/lib/spreadsheet.ts`): `suggested_price = custo x multiplicador único` (padrão 2,5), gravado em `products.suggested_price` (hoje todos os 20.381 itens estão com 0).
- `products_priced`: piso = custo x 1,5; desconto máximo = 10%; lucro estimado com taxa fixa 1,5%.
- Kanban e pedido: `order_financials` calcula total, imposto (6%), taxa (`orders.payment_fee_pct`, padrão 1,5%) e lucro líquido; `src/lib/pricing.ts` só gera alertas na tela (abaixo do piso, desconto acima de 10%, lucro abaixo de R$ 60). Os alertas não bloqueavam nada.
- Nada disso olhava mercado, método de pagamento, entrega, WhatsApp ou IA.

## 2. O que será reaproveitado

`conversations` (`needs_human`, `summary`, `collected_data`, `labels`, `ad_window_until`, `ai_handled`), `contacts` (`first_referral`, `marketing_consent`, `segment`), `holidays`, `agent_logs`, `products` (código = SKU do fornecedor, uma linha por quantidade), `orders`/`order_items`, todo o Mercado Pago (`pagamentos`, `eventos_pagamento`, `pagamentos_alertas`, `mp-*`), `templates_cache` e a sincronização de templates, `app_settings`.

## 3. O que foi estendido ou criado (migrations 11 a 14)

Novo: `parametros_comerciais`, `politica_desconto`, `zonas_frete_gratis`, `agente_config`, `anuncios_produtos`, `orcamentos`, `orcamento_itens`, `condicoes_especiais`, `precos_mercado`, `precos_praticados`, `conhecimento` (pgvector, 768 dimensões), `followup_regras`, `followup_fila`, `alertas`, `testes_conversa`; funções `calcular_preco`, `calcular_prazo`, `verificar_frete`, `validar_margem`, `calcular_condicao_especial`. Detalhes em `docs/agente-ia.md`.

**Mapa de nomes** (a spec da etapa usa um nome, o CRM já tinha outro; ficou o que já existia):

| Pedido na etapa | No CRM |
|---|---|
| `feriados` | tabela `holidays` + visão `feriados` |
| `agente_logs` | tabela `agent_logs` (ganhou tokens, custo, ferramenta, modelo) + visão `agente_logs` |
| `conversas.precisa_humano` | `conversations.needs_human` |
| `conversas.resumo` | `conversations.summary` |
| `conversas.dados_coletados` | `conversations.collected_data` |
| `conversas.modo_atendimento` | coluna nova `modo_atendimento` (`ia`/`humano`), sincronizada com `ai_handled` por trigger |
| `contatos.optout` | coluna gerada `optout` (= `marketing_consent = 'opted_out'`) |
| `contatos.origem_anuncio` | coluna gerada `origem_anuncio` (= `first_referral->>'source_id'`) |
| `contatos.segmento` | `contacts.segment` |
| `contatos.status_lead`, `bairro`, `cep` | colunas novas |
| `pedidos.subestatus_pedido` | coluna nova em `orders` |
| SKU | `products.code` (único por opção de quantidade). `order_items.code` e `orcamento_itens.sku` carregam o SKU. A Etapa 2 decide se entra um SKU próprio, que passaria a ter precedência |

## 4. Conflitos com as regras do projeto e como foram resolvidos

| Conflito | Resolução (sem perder dados) |
|---|---|
| Preço sugerido no upload do catálogo (custo x 2,5) | Continua gravado, mas não vale para orçamento. O único preço válido é `calcular_preco`. A tela do catálogo deve rotular a coluna como "base de custo, sem pesquisa" (Etapa 3). Dados intactos |
| Preço de kit (`kits.price`) | Mesmo tratamento: a Etapa 3 recalcula pelos SKUs do kit com a mesma fórmula |
| Preço no cartão do kanban (`order_financials`, taxa 1,5%) | A taxa padrão de `orders.payment_fee_pct` passou de 1,5% para 4,98% (cartão de crédito, a mais alta) e `app_settings.pricing.payment_fee_pct` também. Pedidos antigos não foram reescritos (não havia pedidos). A taxa real por método entra na confirmação do pagamento na Etapa 6 (hoje `mp_registrar_pagamento` não toca na taxa) |
| Sem trava de lucro | Triggers: `order_items` recusa preço abaixo do piso duro; `orders` recusa desconto que leva a prejuízo; `orcamento_itens` e `orcamentos` recusam piso duro e envio com prejuízo. Pagamento confirmado nunca é bloqueado (as travas olham preço e desconto, não status) |
| Catálogo sem SKU próprio | `products.code` já é único por opção. `orcamento_itens.sku` é obrigatório e precisa existir no catálogo. Para `order_items` a exigência fica atrás de `parametros_comerciais.exigir_sku_pedidos` (desligada) porque a tela de pedido ainda aceita item digitado à mão; ligar na Etapa 2 junto com a mudança da tela |
| Prazo de entrega sem corte das 12h e sem arte | `orders_set_due_date` passou a usar `private.prazo_data` (corte das 12h, dia de logística, marco = pagamento e arte aprovada). Antes da arte aprovada vale a estimativa pelo pagamento. `app_settings.deadline` (tela Prazos) é copiado para `parametros_comerciais.dias_logistica` por trigger |
| `app_settings.agent` (liga/desliga e horário) x `agente_config` | `agente_config` é a configuração do agente; o botão do topo do CRM continua em `app_settings.agent` até a Etapa 5 ligar os dois. `ia_ligada` nasce falso |
| `anon` com privilégios amplos nas tabelas | A RLS já bloqueava. Os privilégios do `anon` foram revogados em todas as tabelas e visões do schema `public` (e nos padrões de tabelas futuras). Edge Functions usam service role; o front usa JWT do dono |
| Custo legível | `products.cost`, `order_items.unit_cost` etc. só aparecem para o dono (RLS). As funções novas são `SECURITY INVOKER` e não devolvem custo. `piso`, `piso_duro` e lucro saem de `calcular_preco` e `validar_margem` para uso interno: a ferramenta do agente no n8n precisa filtrar esses campos |

## 5. Pendências que dependem do dono

Ver "O que revisar" em `docs/agente/progresso.md`.

## 6. Etapa 2: catálogo, SKU e conhecimento (28/10/2026)

**Funcionalidade que já existia (Passo 0):** Catálogo e Kits > Catálogo do fornecedor > "Importar planilha". Parser em `src/lib/spreadsheet.ts` (Excel, CSV e HTML `.xls`; PDF recusado). Tabela `products` (20.381 linhas, 140 categorias; `code` único = SKU, `weight` em gramas, `size` texto em mm, `lead_days` bruto, `suggested_price` = custo x multiplicador único, hoje 0). `upsert` por `code` em lotes de 500, último vence, linha sem código descartada.

**O que mudou** (detalhes e as 11 lacunas em `docs/catalogo-e-sku.md`):

| Antes | Agora |
|---|---|
| `products` | `catalogo` (mesmos ids). `products` e `products_priced` seguem como visões de compatibilidade |
| `code`, `description`, `category`, `cost`, `colors`, `weight`, `qty`, `size`, `lead_days`, `grammage`, `suggested_price` | `sku`, `descricao`, `categoria`, `custo`, `cores`, `peso_g`, `quantidade`, `tamanho_mm`, `prazo_dias_uteis`, `gramatura_g`, `preco_base_custo` (referência, sem pesquisa) |
| (nada) | `grupo_produto`, `especificacao_normalizada`, `status_venda`, `vendavel`, `cabe_na_bike`, `maior_lado_mm`, `piso`, `piso_duro`, `chave_natural`, `origem_importacao_id`, `atualizado_em` |
| `order_items.code` livre | `order_items.code` é o SKU: chave estrangeira para `catalogo.sku` (`NOT VALID`) e obrigatório para registros novos |
| `kit_items` por `product_id` | também `sku` (visão `kit_itens`) |
| `conhecimento` (vazia, vetor 768) | formato do vendedor (`resposta_pronta`, `fatos`, `proximo_passo`...), vetor 384 (`gte-small`), 90 trechos, `conhecimento_lacunas`, `conhecimento_consultas`, `faq_cache` |

**Novo:** tabelas `catalogo_historico`, `catalogo_importacoes`, `catalogo_import_linhas`, `sinonimos`, `qualificacao_perguntas`, `itens_fora_catalogo`; bucket privado `catalogo-fornecedor`; funções `catalogo_importacao_iniciar/lote/previa/aplicar`, `catalogo_atualizar_competitividade`, `catalogo_recalcular`, `catalogo_definir_sku`, `catalogo_precos`, `buscar_produto`, `agente_preco`, `registrar_item_sem_sku`, `kit_preco`, `pedido_para_fabrica`, `sinonimos_carregar_categorias`, `buscar_conhecimento`, `conhecimento_resolver`, `conhecimento_taxa`; Edge Function `conhecimento`; agendamento `conhecimento-reindexar` (5 em 5 minutos).

**Funções da Etapa 1 alteradas:** `calcular_preco` (recusa item não vendável; ignora coleta de mercado invalidada), `verificar_frete` ("0 x 0" é dimensão desconhecida), `private.orcamento_itens_validar` (item precisa ser vendável), `private.orders_before_update` (Produção exige SKU em todos os itens; Pago sem SKU alerta).

**Telas:** Catálogo (SKU com copiar, base de custo, preço de venda, status, bike, filtro de status, Recalcular pisos, aba Sem código), importação em duas fases, Kits (lista de SKUs, preço de `kit_preco`), Pedido (SKU em destaque, preço de `calcular_preco`, aba Pedido para a fábrica), cartão do kanban (SKUs), Configurações > Conhecimento.

**Preço no CRM (decisão padrão aplicada):** a coluna do catálogo é "Base de custo (ref.)", visível só ao dono. Orçamento (pedido), kit e catálogo leem `calcular_preco`. Nenhum orçamento, PDF ou link usa `preco_base_custo`.

## 7. Etapa 3: estado parcial (não aplicada)

Na branch `feat/agente-etapa3-preco`, a migration `20261029000006_etapa3_preco_inteligente.sql` cria a infraestrutura para pesquisa sob demanda: `consultas_preco_mercado`, fonte normalizada e expiração em `precos_mercado`, `fatores_competitivos`, `ajustes_fator_preco`, atualização de `calcular_preco`, sincronização de `precos_praticados`, `aprender_precos_semana()` e a visão interna `saude_precos`.

O front ganhou as abas **Catálogo > Saúde de preços** e **Configurações > Política de desconto**. Nada disso está em produção nem foi validado contra o Supabase. Os workflows n8n, SearXNG, PDF/link renovado, expiração, alertas, relatórios e testes finais continuam pendentes.

## 7. Etapa 3: autoridade do preço (Passo 0, 28/10/2026)

Cada ponto do CRM que exibe ou grava preço, e o que fazer com ele. Regra: **o único preço que chega ao cliente (orçamento, PDF, link de pagamento, mensagem) é o de `calcular_preco`**; o que não vem dela é interno e rotulado.

| Ponto do CRM | O que mostra ou grava | Decisão |
|---|---|---|
| Catálogo > coluna "Base de custo (ref.)" (`preco_base_custo`) | custo x multiplicador, sem pesquisa | **Rotulada** "base de custo, sem pesquisa". Só o dono vê; nunca usada em orçamento, PDF ou link |
| Catálogo > coluna "Preço de venda" e "Piso" | `catalogo_precos` > `calcular_preco` | **Lê `calcular_preco`** (Etapa 2). Só o dono vê o piso |
| Catálogo > Saúde de preços (nova) | cobertura de mercado, margem, conversão, fator por grupo, fontes de cada preço, não competitivos, condições, resumo semanal | Interna (RLS só dono). Nenhum custo ou piso sai dela para o cliente |
| Kits (`kits.price`) | preço do kit | **Lê `kit_preco`** (calcular_preco por SKU, nunca abaixo do piso do conjunto). Valor digitado não existe mais |
| Pedido > Itens > adicionar item pela busca | preço sugerido | **Lê `calcular_preco`** (regra e confiança aparecem na origem do item) |
| Pedido > Itens > editar preço à mão | `order_items.unit_price` | **Novo:** mostra o lucro líquido e a faixa; abaixo do piso duro **bloqueia** (nem o dono aprova); entre o piso duro e o piso **só com confirmação do dono e motivo**, gravados em `precos_manuais_log` e no pedido (`price_override_reason`); gatilho de banco impede reduzir abaixo do piso por qualquer outro caminho do CRM |
| Pedido > desconto, imposto e taxa (percentuais) | `orders.discount_pct` etc. | Trava existente da Etapa 1 (desconto que leva a prejuízo é recusado). Desconto comercial ao cliente só nasce de `oferecer_condicao_especial` |
| Cartão do kanban, painel, contatos, inbox | valor total do pedido (`order_financials`) | Só exibição do que já foi vendido; não gera preço |
| Orçamento (`orcamentos`, `orcamento_itens`) | preço por item, regra, confiança, margem | Grava o que `calcular_preco` devolveu, mais (colunas novas) fonte do mercado, `nao_competitivo`, piso, piso duro e lucro. Triggers recusam piso duro |
| Configurações > Preços (`app_settings.pricing`) | alertas de piso e desconto máximo da tela do pedido | Continua só como **alerta visual** do CRM (a regra de verdade está em `parametros_comerciais` e nas funções) |
| Configurações > Política de desconto | `politica_desconto` | **Novo:** edita degraus, percentuais, teto em reais, fração da gordura, validade, intervalo e grupos sem desconto; mostra a simulação do pior caso e recusa configuração com prejuízo |
| `aplicar_desconto` (função e ferramenta antiga) | - | **Removida** (não havia dados para migrar). Substituída por `oferecer_condicao_especial` |

**Tabelas e funções novas (migrations 20 e 21):** `fatores_competitivos`, `ajustes_fator_preco`, `consultas_preco_mercado`, `fontes_pesquisa`, `precos_manuais_log`; colunas novas em `parametros_comerciais`, `precos_mercado`, `precos_praticados`, `condicoes_especiais`, `orcamento_itens`; view `saude_precos`; funções `consultar_cache_preco_mercado`, `registrar_pesquisa_mercado`, `reservar_acesso_dominio`, `aprender_precos_semana`, `oferecer_condicao_especial`, `condicao_registrar_link`, `expirar_condicoes_e_orcamentos`, `detectar_padroes_desconto`, `relatorio_condicoes_semana`, `resumo_semanal_precos`, `simular_politica_desconto`, `salvar_politica_desconto`, `definir_grupos_sem_desconto`, `definir_preco_item_pedido`, `skus_para_aquecer`; `calcular_preco`, `agente_preco`, `calcular_condicao_especial` e `validar_margem` substituídas (mesmos nomes e retornos compatíveis). Agendamento `condicoes-expirar` (10 em 10 minutos).

**n8n:** 4 workflows `GBH |` desativados (ver `docs/n8n-mapa.md`).

## 8. Etapa 4: orçamento em PDF (29/10/2026)

**Passo 0:** `orcamentos` e `orcamento_itens` já existiam (Etapa 1, com as travas de lucro); não havia PDF de orçamento. Estendi as tabelas, sem recriar nem renomear nada.

| Ponto | Antes | Agora |
|---|---|---|
| Montagem do orçamento | linhas soltas gravadas por funções da Etapa 3 (condição especial) | `montar_orcamento(contato, SKUs, opções)`: `calcular_preco`, `calcular_prazo`, `verificar_frete`, `validar_margem`, arte, upsell por regra; JSON mínimo ao agente |
| PDF | não havia | Edge Function `orcamento-pdf` (Gotenberg), bucket privado `orcamentos`, `orcamento_documento` (só dados públicos) |
| Link de pagamento | `mp-criar-link` por pedido | mesma função; antes, `preparar_link_pagamento` (`validar_margem`, vencido, SKU, valor do pedido = valor do orçamento) |
| Taxa do método | prevista (`metodo_previsto`, cartão se desconhecido) | prevista no preço; **real** gravada no pedido ao pagar (`taxa_pagamento_real_pct`, `lucro_liquido_real`) |
| Pedido do orçamento | criado à mão pelo dono | criado por `orcamento_para_pedido` na hora do link (arte vira item "Criação de arte", desconto vira `discount_pct`) |
| Tela | sem orçamentos | Pedido > aba Orçamentos; status do orçamento no cartão do kanban |

**Colunas novas:** `orcamentos` (`frete_modo`, `upsell_tipo`, `upsell_texto`, `data_prevista`, `custo_total`, `avisos`, `pdf_hash`, `pdf_gerado_em`, `pdf_enviado_em`, `link_pagamento_expira_em`), `orcamento_itens.especificacao`, `parametros_comerciais.validade_orcamento_horas`, `orders.taxa_pagamento_real_pct` e `orders.lucro_liquido_real`.

**Funções novas:** `montar_orcamento`, `orcamento_documento`, `orcamento_renovar`, `preparar_link_pagamento`, `orcamento_registrar_link`, `private.orcamento_para_pedido`, `private.upsell_regra`, `private.especificacao_publica`, `private.orcamento_numero`. Substituídas (mesmos nomes e retornos): `validar_antes_de_cobrar`, `private.confirmar_pagamento`.

**n8n:** `GBH | FERRAMENTA | montar_orcamento`, `gerar_pdf_orcamento`, `gerar_link_pagamento`, `GBH | WF3 | Orçamento PDF` (desativados). Ver `docs/n8n-mapa.md`.

## 9. Etapa 4B: fotos de produto

Antes: o CRM não guardava nenhuma imagem de produto. Agora: tabelas `produto_fotos`, `produto_fotos_grupos`, `produto_fotos_envios`; bucket privado `produto-fotos`; funções `foto_resolver_grupo`, `foto_estado_grupo`, `foto_limites`, `foto_registrar`, `foto_decidir`, `foto_fechar_busca`, `foto_registrar_envio`, `foto_aprovadas`, `fotos_painel`, `fotos_grupos_para_aquecer` (todas em `public`, com checagem interna de dono ou servidor); `app_settings.fotos` (origem, cache, aquecimento, verificação de marca, limites); Edge Function `produto-fotos`; tela Catálogo > Fotos; trecho de conhecimento `foto-produto`; 2 workflows no n8n. Ver `docs/fotos-de-produto.md`.

## 10. Etapa 5: agente de atendimento

**Passo 0 (como o CRM gravava a entrada):** `whatsapp-webhook` (único receptor da Meta) valida a assinatura e chama `ingest_inbound_message` (atômica e idempotente por `wa_message_id`, devolve o id da mensagem ou `null` se duplicada). Conversa nova nasce com `ai_handled = false` (modo humano); `contacts.first_referral` e `conversations.last_referral` guardam o anúncio; `optout` é coluna gerada de `marketing_consent`. Nenhum webhook novo na Meta: o receptor passou a avisar o n8n.

| Ponto | Antes | Agora |
|---|---|---|
| Acionar o agente | nada | `whatsapp-webhook` chama o webhook do WF1 (segredos `N8N_WF1_URL` e `N8N_WF1_TOKEN`), só com o id da mensagem, depois do tratamento de PARAR; sem segredo não faz nada |
| Enviar como agente | `whatsapp-send` exigia JWT de atendente | nova `agente-enviar` (só service role; confere IA, modo humano, pedido pago e janela) |
| Baixar mídia no n8n | `whatsapp-media` só para atendente | também aceita a service role |
| IA ligada | botão do topo (`app_settings.agent.enabled`) e `agente_config.ia_ligada` separados | o agente só responde com **os dois** ligados |
| Conversa nova | modo humano | a IA assume o primeiro contato (sem troca de atendente e sem resposta enviada) |
| Resposta a follow-up | n/d | volta para a IA (salvo dono no comando ou pagamento em andamento) e cancela lembretes pendentes |

**Novo:** tabela `agente_execucoes`; colunas em `agente_config`; 23 funções `agente_*` (lista em `docs/agente-ia.md`); 21 cenários `e5-*` em `testes_conversa`; função `agente-enviar`; 9 workflows no n8n (`docs/n8n-mapa.md`). Migration `20261101000001_etapa5_agente.sql` (cópia em `docs/agente/aplicar-etapa5.sql`). Testes: `supabase/tests/agente_etapa5.sql` (96) e `npm run test:agente`.



## Etapa 6: alertas ao dono, PWA e pós-pagamento
- **PWA:** `public/manifest.webmanifest`, `public/sw.js` (cache do casco, `push`, `notificationclick`), `public/offline.html`, ícones em `public/icons/` (gerados de `public/favicon.svg` por `scripts/gerar-icones-pwa.cjs`, incluindo 180x180 do iOS e maskable). Meta tags do iOS em `index.html`. O login continua em `localStorage` ("Continuar conectado").
- **CRM:** Configurações > Notificações (`src/features/notifications/NotificationsTab.tsx`, `src/lib/push.ts`, `src/hooks/alertas.ts`). Layout: selo de pendências, abertura do pedido ou da conversa ao tocar, aviso marcado como lido ao abrir.
- **Banco** (migration `20261101000004`): `push_subscriptions`, `pagamento_pos`, `app_segredos`; `alertas` ganhou chave, dados, status e tentativas por canal e `lido_em`; `app_settings.notificacoes`. Funções (só service role): `alerta_criar`, `alertas_proximos`, `alerta_resultado`, `alertas_resumo_montar`, `alertas_varredura`, `alerta_destino_dono`, `pagamento_pos_pendentes`, `pagamento_pos_processar`, `pagamento_pos_reservar_msg`, `pagamento_pos_msg_resultado`. `agente_chamar_dono` passa por `alerta_criar`; `agente_bloqueio` ignora o número do dono. Gatilhos: `pagamentos_alertas` (estorno e outros) e `messages` (nova mensagem em modo humano).
- **Edge Functions:** `alertas-enviar` (processar: service role; teste e chave_publica: dono logado) e `cliente-pago-avisar` (service role). Ambas com `verify_jwt = false` e conferência própria.
- **n8n:** `GBH | WF5 | Pagamento e alertas` e `chamar_dono` atualizado.

## Etapa 7: follow-ups, status do pedido, painel de pedidos e observabilidade
**Passo 0:** já existiam `followup_regras` e `followup_fila` (Etapa 1), `agendar_followup` do agente (Etapa 5), `orders.subestatus_pedido` (coluna sem uso), `orders` e `order_events`, o kanban e o botão Pausar IA. Nada foi duplicado: as tabelas foram estendidas e as duas visões (Kanban e Pedidos) leem `useOrders`.

| Ponto | Antes | Agora |
|---|---|---|
| Envio de follow-up | fila sem consumidor | `followup_agendar`, `followup_reservar`, `followup_montar`, `followup_resultado`; WF6 e WF7; Edge Function `proativo-enviar` |
| Subestatus | coluna `subestatus_pedido` sem uso | `em_producao`, `pronto_retirada`, `saiu_entrega` (constraint); botões no cartão e no detalhe; `pedido_avisos` (um aviso por pedido e tipo) |
| Entregue | só mover o cartão | `pedido_marcar_entregue` e gatilho `orders_entregue_agenda` (satisfação e recompra) |
| Lista de pedidos | só kanban | `/pedidos` (abas, filtros, lote, CSV, lista para o fornecedor) |
| Enviado à fábrica | não existia | `orders.enviado_fabrica_em`, `fornecedor_lista_pendente`, `fornecedor_marcar_enviado` |
| Erros e custo | sem fluxo de erro | `agente_erro_registrar`, `observabilidade_checar`, WF9; `app_settings.observabilidade` e `app_settings.followup`; `app_settings.retirada` |
| Painel do agente | sem métricas | `painel_agente(de, ate)`; Painel > Agente |

**Telas novas:** Pedidos (`src/pages/Orders.tsx`), `src/features/orders/StatusPedido.tsx`, `src/features/agent/FollowupsTab.tsx`, `src/features/agent/AgentPanel.tsx`, hooks em `src/hooks/etapa7.ts`. **Tempo real:** `pedido_avisos` e `followup_fila` no `useRealtimeSync`.
**Parâmetro alterado:** `parametros_comerciais.validade_orcamento_horas` 48 para 168.

## Etapa 7B, Bloco A
**Novo:** colunas em `orders` (`parcelas`, `taxa_fonte`, `taxa_pagamento_real_valor`, `liquido_recebido`, `urgente*`, `excluido_*`, `arquivado_em`, `cancelado_*`, `reembolso_pendente`), em `contacts` (`urgente*`) e em `parametros_comerciais` (`parcelas_sem_juros_max`, `parcela_adicional_pct`); tabelas `pedidos_auditoria` e `erros_operacao`; funções `pagamento_taxa_real`, `orcamento_lucro_por_metodo`, `pedido_excluir`, `pedido_cancelar_ou_arquivar`, `pedido_esta_atrasado`, `pedidos_atrasados`, `registrar_urgencia`, `pagamentos_divergencias_checar`, `private.erro_tipo`. **Alteradas:** `private.taxa_pagamento(metodo, parcelas)`, `calcular_preco` (ignora método), `confirmar_pagamento_manual(order, metodo, parcelas)`, `agente_erro_registrar` (tipos e ações). Telas: Novo pedido e Confirmar pagamento exigem método; Pedido > Zona de risco; selo URGENTE; atrasado só em produção; Orçamentos mostra taxa e lucro por método.

## Etapa 7B, Bloco B
**Novo:** `conversations/tasks/alertas.setor`, `orcamentos.motivo_perda`, tabelas `estrategia_recuperacao`, `oportunidades_bauerlab`, `orcamento_opcoes`, `cupons_recompra`, view `opcoes_conversao`, `app_settings.bauerlab` e `.cupom_recompra`; funções `agente_encaminhar_setor`, `agente_promessas_indevidas`, `agente_bauerlab`, `orcamento_registrar_perda`, `recuperacao_proximo_passo`, `pedido_pendencias`, `montar_opcoes`, `orcamento_opcao_escolher`, `cupom_recompra_emitir/aplicar/simular`, `private.mensagem_incompleta`. **Alteradas:** `agente_debounce(msg, esperar)`, `agente_salvar_contato`, `agente_saida_segura`. Conhecimento: 10 trechos (fonte `Etapa 7B`).

## Etapa 7B, Blocos C e D
**Novo:** `catalogo_formulas`, `produtos_complementares`, `melhorias_sugeridas`, `experimentos`, `experimento_grupos`, `indicacoes`, `contacts.codigo_indicacao`, view `atribuicao_pedidos`; funções `painel_comercial`, `rentabilidade_cliente`, `complementar_sugerir`, `estudo_diario_coletar`, `melhoria_decidir`, `experimento_variante/resultado`, `indicacao_codigo/registrar`, `private.custo_por_dimensao`.

## Etapa 7C: conhecimento v2, personas e fila da arte
**Novo:** `conhecimento.usos/ultimo_uso_em/substituido_por`, `conhecimento_sugestoes`, `cupons_recompra.beneficio`, `orders.arte_fila_em/arte_qualidade/arte_baixa_ok_em/arte_resumo/arte_ultimo_alerta_em/arte_aprovada_registro`, `order_files.qualidade`, `app_settings` (`personas`, `politica`, `parcelamento`, `arte`, `cupom_recompra.teto_reais`). Funções: `agente_persona`, `arte_receber`, `arte_baixa_ok`, `arte_aprovar`, `arte_fila`, `arte_varredura`, `agente_encaminhar_arte`, `politica_texto`, `conhecimento_criar_de_lacuna`, `conhecimento_sugestao_decidir`, `conhecimento_reverter_importacao_7c`. Embrulhadas (corpo original em `*_base`): `agente_contexto`, `agente_entrada`, `pagamento_pos_reservar_msg`, `pagamento_pos_processar`. Substituídas: `agente_bloqueio`, `agente_saida_segura`, `conhecimento_resolver`, `buscar_conhecimento`, `cupom_recompra_aplicar`, `private.conhecimento_score_texto`. Telas: Fila da arte (`/arte`), Configurações > Personas e política, Conhecimento (usos, lacunas, sugestões).

## Etapa 8 (auditoria)
`agente_config.piloto_ativo`, `piloto_wa_ids`, `piloto_percentual` (modo piloto usado por `agente_bloqueio`, retorna `fora_do_piloto`). `private.order_items_validar` usa o custo do catálogo no caminho do CRM. Gatilhos de pedido e orçamento que chamam `taxa_pagamento` agora são `SECURITY DEFINER`. Relatório: `docs/auditoria-agente.md`.

### Etapa 8 (complemento)
`produto-opcoes` (Edge Function, sem JWT, dono ou service role): manda abertura + uma mensagem por opção, com foto e ficha traduzida; chamada pela ferramenta `enviar_foto_produto` com `opcoes: <produto>; <quantidade>`. `buscar_produto` devolve `em_palavras` e `quantidades_disponiveis`. `private.traduzir_especificacao`, `private.categoria_bate`, `private.wa_variantes`. `orcamento_marcar_enviado` cria o card em "cotando". `preparar_link_pagamento` exige PDF formal enviado. `agente_bloqueio` aceita piloto por número e por percentual, e contatos com tag `teste`.


## Etapa 8B: teste ponta a ponta do atendimento
- **Código:** `tests/e2e/` (cenários, personas, verificações, juiz, executor, retratos). `npm run e2e` (completo, `--critico`, `--categoria`, `--cenario`) e `npm run test:e2e` (autoteste offline, dentro do `npm test`). Protocolos sem chave de serviço: `PROTOCOLO-RETRATOS.md` e `PROTOCOLO-JUIZ.md`.
- **Banco (aditivo):** `contacts.is_teste`; `e2e_mensagens`; `agente_teste_preparar` aceita `continuar_conversation` e o preparo `optout`; `e2e_criar_caso`, `e2e_snapshot`, `e2e_aguardar`, `e2e_apagar_casos`, `e2e_limpar` (só apaga `is_teste`), todas só para `service_role`. `agente_debounce` com espera extra máxima de 5 s.
- **Docs:** `docs/agente/e2e-relatorio.md`, `e2e-liberacao-gradual.md`, `e2e-roteiro-manual.md`, `e2e-prompt-wf2-ciclo1.md`.

## MVP final (03/11/2026)
- `app_settings.orcamento_agente` (`valor_alerta` 10000, `unidades_max` 50000, `pacotes_max_linha` 100) comanda os limites de `montar_orcamento`; a chave `valor_max_agente` (trava de R$ 5.000) foi removida.
- `parametros_comerciais.markup_minimo_bloco` (R$ 1,80): piso por bloco no preço sem mercado (`calcular_preco`).
- Alerta `orcamento_valor_alto` (categoria própria em `private.alerta_categoria`, só WhatsApp, respeita o silêncio noturno).
- `orcamentos.itens_exibicao` passa a ser preenchido por `montar_orcamento` quando o mesmo produto vem em sub-lotes.
- n8n `pesquisar_preco_mercado`: só SearXNG e Playwright.

## E-commerce Fases 1 e 3 (09/11/2026)- **Preço:** `calcular_preco` lê `catalogo.preco_venda` (planilha oficial). Fórmula antiga em `private.calcular_preco_mercado`, usada só para SKU sem preço ou com `parametros_comerciais.fonte_preco = 'mercado'`. Novos parâmetros: `fonte_preco`, `lucro_bruto_minimo`.
- **Carga:** `planilha_precos_import` (staging privada), `importar_precos_planilha`, `aplicar_planilha_precos_lote`, `aplicar_planilha_precos`, `planilha_precos_relatorio`, `private.sku_planilha`, `private.pode_importar_precos` (dono, service role ou token de 2 h em `app_segredos`).
- **Vitrine:** `ecommerce_products` (leitura pública, sem a coluna `sku`), `ecommerce_sincronizar`, `private.ecommerce_sincronizar_interno`, `private.ecommerce_sincronizar_skus`, tradutores `private.cores_rotulo`, `private.formato_rotulo`, `private.titulo_vitrine`, `private.slugify`.
- **Front do CRM:** `src/features/catalog/PlanilhaPrecosImport.tsx`, `src/lib/planilha-precos.ts`.
- **Loja:** `ecommerce/` (Next.js). Ver `docs/ecommerce.md`.
- **n8n:** `montar_orcamento` sem pesquisa de mercado; `pesquisar_preco_mercado` despublicado.

## E-commerce Fase 2 (09/11/2026)
- `loja_fichas` (fila por produto, privada), `loja_fichas_pegar`, `loja_ficha_gravar` (só service role), `loja_fichas_resumo`, `private.loja_chave`, gatilho `ecommerce_titulo_da_ficha` em `ecommerce_products`, bucket público `loja-produtos`, agendamento `loja-fichas`, configuração `app_settings.loja_fichas`.
- Edge Function `loja-fichas` com `_shared/ficha-origem.ts` e `_shared/marca.ts`.

## E-commerce Fase 4 (09/11/2026)
- Funções públicas (anon): `loja_buscar`, `loja_cotar`, `loja_calcular`. Só service role: `loja_checkout_preparar`. Privadas: `loja_sku`, `loja_arte`, `loja_prazo`, `loja_frete_publico`, `loja_cep_grande_bh`, `loja_palavras_busca`, `loja_tamanho_papel`.
- `ecommerce_products.busca` (gatilho `ecommerce_busca_texto`, índice trigrama). `parametros_comerciais.arte_conferencia_valor`.
- Edge Function `loja-checkout`; validação em `_shared/loja-validar.ts`. Pedidos do site: `orders.origin_label = 'site'`.

## E-commerce Fase 5 (09/11/2026)
- Funções públicas: `loja_categorias`, `loja_produto`, `loja_slugs`. Páginas e componentes em `ecommerce/app` e `ecommerce/components` (Configurador, ModalWhatsApp, CarrinhoIcone, CobrimosBanner, ProdutoCard). Carrinho em `ecommerce/lib/carrinho.ts`.

## E-commerce Fase 6 (09/11/2026)
- `catalogo`: `ncm`, `ncm_revisar`, `unidade`, `origem_mercadoria`. `fiscal_ncm_regras` + `fiscal_aplicar_ncm`.
- `contacts`: `tipo_pessoa`, `ie_indicador`, `inscricao_estadual`, `logradouro`, `numero`, `complemento`, `municipio`, `uf`, `codigo_ibge`, `bling_contact_id`.
- `orders`: `canal` (gatilho `orders_canal_site`), `marketplace_pedido_id`, `bling_pedido_id`, `bling_enviado_em`, `bling_erro`.
- `bling_pedido_payload`, `bling_eventos`, view `catalogo_marketplace` (`private.preco_marketplace`), `app_settings.bling` e `app_settings.marketplaces`. Edge Function `bling-webhook`. Script `scripts/enrich-marketplace-ads.ts`.

## E-commerce Fase 7 (09/11/2026)
- `meta_eventos` (fila), `meta_evento_registrar` (anon), `meta_eventos_lote` e `meta_eventos_resultado` (service role), `private.sha256`, gatilho `meta_purchase_do_pedido` em `orders`, `app_settings.meta_capi`, agendamento `meta-conversions`. Edge Function `meta-conversions-api`. Loja: `lib/meta.ts`, `components/MetaPixel.tsx`, `Consentimento.tsx`, `ViewContent.tsx`, rota `/api/v1/eventos`. CAPI Etapa 1 (23/11/2026): colunas `ctwa_clid`, `messaging_channel`, `motivo_sem_ctwa`; `private.meta_fone` e `private.meta_ctwa`; Purchase de chat em `business_messaging` (ver progresso.md). CAPI Etapa 2: `private.meta_eh_teste`, `private.meta_user_data`, gatilhos `meta_lead_do_contato` (contacts) e `meta_checkout_do_pagamento` (pagamentos), coluna `motivo`. CAPI Etapa 3: `public.meta_relatorio`, `meta_relatorios`, `private.meta_relatorio_enviar`, `private.meta_reprocessar` (crons `meta-relatorio-diario` e `meta-reprocessar`). Etapa 4: `contacts.origem_*`, `private.origem_contexto`, `private.origem_normalizar`, gatilhos `messages_origem_pergunta` e `messages_origem_resposta`, `agente_contexto_base_v0` e `agente_salvar_contato_v0` (originais embrulhadas), `public.meta_relatorio_origem`, `src/lib/origem.ts`. Follow-up de anúncio: regra `F2_AD3H`, `private.fu_teste_ad`, `private.fu_agendar_ad3h`, `private.followup_montar_ad3h`, `private.followup_montar_utilidade`, `app_settings.followup_teste_ad`, `public.meta_relatorio_funil_ad`.

## E-commerce Fase 8 (09/11/2026)
- `blog_fontes`, `blog_pautas`, `blog_posts` (RLS dono), `loja_blog_lista`, `loja_blog_post`, `loja_blog_slugs` (anon, só publicados), `app_settings.blog`, agendamento `blog-pautas`. Edge Function `blog-pautas` (+ `_shared/blog.ts`). CRM: `src/features/catalog/BlogTab.tsx` (Catálogo > Blog do site). Loja: `lib/blog.ts`, `lib/ajuda.ts`, `components/PostCorpo.tsx`, `components/AjudaCentral.tsx`, páginas `/blog`, `/blog/[slug]`, `/ajuda`. Detalhes em `docs/blog.md`.

## E-commerce Fase 9 (09/11/2026)
- Tabelas: `cep_bairros` (cache CEP -> bairro, só service role), `carrinhos_abandonados` (RLS equipe) e a view `v_carrinhos_recuperar`. Funções: `verificar_frete` (CEP em cache vale pelo bairro e cidade BH; sem cache, faixa antiga), `loja_frete_base` (service role), `loja_carrinho_salvar` (anon), `loja_carrinho_fechar` (service role), `loja_pedido_status` (anon, por UUID). `orders.delivery_method` aceita `correios`.
- Edge Functions: `loja-frete` (nova), `loja-checkout` (Pix direto, envio, `acao: "pagar"`); módulos `_shared/loja-frete.ts` e `_shared/mp-pix.ts` (testados em `npm run test:loja`).
- Loja: `/checkout` (`CheckoutCliente.tsx`), carrinho enxuto, rotas `/api/v1/frete`, `/carrinho`, `/checkout/pay`, `/pedido/status`. Site na Hostinger: ver `docs/ecommerce.md` (Output Directory `.next`).

## E-commerce Fase 10 (10/11/2026)
- Segurança: `calcular_acabamento_seguro` só para `service_role` (migration `20261123000001`); `ecommerce/package.json` com `overrides.postcss`. Sem tabela, função ou rota nova.


## Fase 11 (10/11/2026)
- `conversations.brain` (jsonb) = cérebro da Laura: itens, orçamento, assunto atual e recentes, dúvidas pendentes. Escrito por `private.cerebro_recalcular` (chamado em `agente_entrada`), lido em `agente_contexto` (`cerebro`). `agente_cerebro_atualizar(uuid)` força o recálculo.
- `orders.stage` ganhou `pronto` (entre `producao` e `entregue`); `ORDER_STAGES` e limite de 48 h no Kanban.
- Novos: `loja_modelos`, `loja_acabamentos`, `acabamentos_extras`; `loja_buscar` e `loja_produto` devolvem `sku`; `loja_produto` devolve `irmaos`.
- CRM: `AvisoCliente` (Kanban), `ReabrirJanela` (ChatPanel), gaveta inferior em `Inbox`, `salvarCliente` em `hooks/orders.ts`.

## Fase 12 (10/11/2026)
- Tabelas (só servidor): `loja_verticais`, `loja_taxonomia`, `loja_subcategorias`, `loja_facetas_def`, `loja_sinonimos`; `private.loja_atributos` (tabela, atualizada por `private.loja_atributos_atualizar`, cron `loja-atributos` a cada 15 min) e `private.loja_atributos_v` (view de origem).
- Funções públicas: `loja_arvore`, `loja_facetas`, `loja_modelos_f`, `loja_interpretar_busca`. Rotas da loja: `/api/v1/taxonomia`, `/api/v1/facetas`, `/api/v1/modelos`. Componentes: `Filtros.tsx`, `MenuLateral.tsx` (por verticais), `Header.tsx` (mega menu). `lib/departamentos.ts` foi removido.

## Fase 13 (10/11/2026)
- Banco: `loja_desagrupar` (+ gatilho `zz_loja_desagrupar` em `ecommerce_products`), `private.loja_familias` (+ view `_v`), `private.loja_facetas_cache`; funções `loja_familia`, `loja_facetas_home`; `loja_modelos_f`, `loja_facetas` e `loja_arvore` reescritas. Crons `loja-atributos` e `loja-facetas-home`.
- Edge Function `loja-arquivo` (PDF da arte no checkout; grava em `order-files` e `order_files`, art_status `enviada`). Loja: `/opcao/[familia]`, `BarraLateral`, `ListaModelos`; `lib/departamentos.ts` e a paginação saíram.


## E-commerce/CRM Fase 16 (11/11/2026)
- `orders.origin_label = 'ecommerce'` e `orders.canal = 'ecommerce'` identificam pedidos do checkout. `site` permanece como valor legado e também é classificado como E-commerce. `loja-checkout`, `loja_checkout_preparar`, `loja_pedido_status` e `validar_antes_de_cobrar` mantêm compatibilidade.
- Kanban `/kanban`: filtro rápido por Todos os Pedidos, WhatsApp (Laura) e E-commerce / Site; os pedidos seguem as mesmas colunas `ORDER_STAGES`.
- Catálogo: `loja_modelos_f` lista um card por `produto_slug`; `variacoes` conta SKUs/tiragens. `loja_facetas`, `loja_arvore` e cache da home contam o mesmo agrupamento. `loja_produto` complementa a ficha com `material_catalogo`, `gramatura_g`, `codigo_cores` e `acabamentos_catalogo`.
- Loja: `ModeloCard` abre diretamente a página da variação; `/opcao/[familia]` permanece para compatibilidade. `CategoriasPage` adiciona atalhos às cinco categorias principais.

## Fase 17: loja por SKU (11/11/2026)
- `ecommerce_products` ganhou `sku_slug` e `variante`; funções `loja_sku_*`; `buscar_produto` devolve `link_produto`. Loja: `ecommerce/components/ModeloCard.tsx` (card por SKU), `ecommerce/app/produto/[slug]/page.tsx` (página do SKU), `ecommerce/lib/vitrine.ts` (`skuProduto`, `skuSlugs`). CRM: `src/features/catalog/ProductsTab.tsx` (lista com altura mínima).


## Fase 3 (15/11/2026): busca de produto rápida e recuperação
- Banco: `private.categoria_norm` (cache) e `private.categoria_bate` reescrita; `buscar_produto` sem `link_produto` e rápida (migration `20261201000003`). `holidays` ganhou o escopo `minas_gerais` e 2028 (`20261201000004`).
- n8n: `GBH | FERRAMENTA | buscar_produto` com busca de reserva e `em_palavras` (cópia em `n8n/GBH-FERRAMENTA-buscar_produto.json`); `despachar` com motivo real da falha; WF2 com regras 25 a 28.
- Edge Function `cliente-pago-avisar` v12 com a nova mensagem pós-pagamento.
- CRM: Configurações > Agente de IA mostra o estado real; Prazos e feriados mostra o escopo.

### Envio de pedidos pagos ao Bling (15/11/2026)
- Edge Function `bling-integracao` (ações `status`, `url_autorizacao`, `trocar_codigo`, `descobrir_loja`, `ativar`, `enviar`, `processar`; cron `bling-enviar` a cada 2 min, só envia com `app_settings.bling.ativo = true`). Lógica pura em `_shared/bling-envio.ts`; testes em `npm run test:bling`.
- Bloqueios reais: `pedido_nao_pago`, `pedido_nao_encontrado`, `ncm_de_item`. As demais lacunas fiscais viram aviso e o pedido segue.
- `orders.bling_pedido_id` e `contacts.bling_contact_id` são bigint; `bling_resultado` converte o texto antes de gravar.
- Itens manuais (sem SKU, fora da arte) viram produto `SG<número>-<n>` no Bling com NCM sugerido por palavra-chave (`ncmSugerido`): conferir antes de emitir a nota.
- Contato: usa o documento quando existe; senão o nome provisório "Cliente WhatsApp <final do telefone>" e o código `SG-xxxx`; se o Bling disser que o código já existe, o contato é reaproveitado pela pesquisa do código.
- Envio idempotente: antes de criar, consulta `GET /pedidos/vendas?numerosLojas[]=<número>` e só reaproveita se o `numeroLoja` for exatamente igual.
- Celular: sem o 55, 10 ou 11 dígitos (`celularBling`).


## Rodada de 17/11/2026
- Banco: `agente_pode_enviar_rodada`, `private.resumo_composto`, `alternativa_lote_maior` e `orientacao_quantidade` em `buscar_produto`, regras de follow-up `Q1` e `Q2` (`referencia = conversa_parada`), `mp_movimentos`, `mp_saldo_historico`, `financeiro_mp`, `mp_movimentos_vincular`, cron `mp-extrato-sync` (5 min).
- Funções: `mp-extrato` (dono, service role ou `x-cron-secret`). Telas: Financeiro com extrato do Mercado Pago.
- n8n: WF1 usa `agente_pode_enviar_rodada` e espera a rodada em andamento; WF2 tem o nó `Regras adicionais (rodada 17/11)`.
- **Atenção (17/11/2026):** `public.agente_chamar_dono(uuid,text,text,text)` só liga `conversations.needs_human` e usa gravidade alta para reclamação, cancelamento, estorno/reembolso, defeito, pedido de pessoa ou pagamento não identificado. Falha do agente e trava de saída são avisos baixos e não travam. Migration `20261217000013_atencao_so_em_reclamacao.sql`.

## Diário do tráfego pago (18/11/2026)
`docs/agente/diario-trafego-pago.md` guarda a avaliação diária das conversas reais do anúncio (números, gargalos, melhorias e backlog). Em 18/11 a primeira rodada de correções entrou: `private.followup_orcamentos_abertos` (cron 10 min), `private.fiscal_extrair` (gatilho em `messages`), `private.condicao_fora_padrao_trg`, `private.saida_travas_extra`, `private.saida_repeticao`, aprovação por pagamento em `preparar_link_pagamento`, `agente_config` 6/16 e regras O a W no WF2. Migrations `20261218000001` e `20261218000002`.

## Estudos do dono (18/11/2026)
33 trechos de conhecimento (papéis, acabamentos, arquivo, upsell, kits por segmento, fichas, objeções e urgência honesta) e regras X a AB do WF2. Só banco de conhecimento e prompt; nenhuma função de preço, prazo, frete ou pagamento mudou. Ver `docs/agente/estudos-do-dono-18-11.md`.

## Botão Responder com IA (18/11/2026)
`ia_rascunhos` (leitura só para a equipe), `agente_execucoes.rascunho`, `ia_rascunho_preparar` e `ia_rascunho_salvar`, função `ia-rascunho` (JWT da equipe), gatilho de rascunho no WF1 e regra do modo rascunho no WF2. Ver `docs/agente/ia-responder-botao.md`.


## Kits agregados e link automático (18/11/2026)
`kits_agregados` + `kits_agregados_componentes` (crachá + cordão), `orcamentos.kit_agregado_id/kit_abatimento`, `private.kit_agregado_aplicar`, `public.montar_orcamento` (wrapper de `montar_orcamento_pre_kit`). `orcamento-pdf` envia o link de pagamento em mensagem separada depois do PDF (`link_enviado`). `preparar_link_pagamento` não exige mais aprovação do cliente. UI: `src/features/catalog/KitsAgregados.tsx` (aba Kits do Catálogo). Detalhes em `docs/agente/progresso.md`.


## Checkout próprio (18/11/2026)
`orders.checkout_token`, `checkout_eventos`, `order_items.checkout_extra`; Edge Functions `checkout-dados` e `checkout-mp-processar`; `mp-criar-link` devolve `https://suagraficabh.com.br/pagar/<token>` (kill switch `CHECKOUT_PROPRIO=false`). Página em `ecommerce/app/pagar/[token]` e `ecommerce/components/pagar/`. Ver `docs/checkout-proprio.md`.

## Destravar IA, cobertura de orçamento e lembrete de anúncio (19/11/2026)
Banco: `private.agente_reprocessar_conversa` + gatilhos `conversations_devolvida_limpar` e `conversations_devolvida_reprocessar` (voltar para a IA reprocessa); `public.cobrir_orcamento`, `private.cobertura_processar`, `private.cnpj_valido`, `private.texto_norm`, `cobertura_log`, `app_settings.cobertura`; regra `Q1_ANUNCIO` (`followup_regras.referencia = 'anuncio_parado'`), `private.fu_agendar_anuncio`, `private.fu_texto_anuncio`, `private.desc_publica`; `followup_agendar` e `followup_montar` viraram invólucros de `private.followup_agendar_base` e `private.followup_montar_base`; `public.agente_anexo_pre_pagamento`. n8n: ferramenta `cobrir_orcamento` (WF2 e `despachar`), leitura de anexo com Gemini no WF1 (nós "Anexo: ..."), frase de espera única no WF2, prompt rodada 19/11. Ver `docs/agente/cobertura-orcamento.md`.

Recusa de preço (19/11/2026): regra `Q2_RECUSA` (`followup_regras.referencia = 'recusa_preco'`), `private.fu_resposta_fria`, `private.fu_ultima_cotacao`, `private.fu_texto_tiragens_menores`, `private.fu_agendar_recusa`; `followup_montar` anterior em `private.followup_montar_pre_recusa`. Teste `supabase/tests/recusa_preco_tiragens.sql`.

- Checkout `/pagar`: `ecommerce/components/pagar/{Quantidades,Cupom,FreteCep,BuscaProdutos}.tsx`; banco `20261220000001_checkout_cupom_frete_quantidades.sql`; ações `cupom`, `cupom_remover`, `frete_cotar`, `frete_definir` em `checkout-dados`.
## Plano de Ação, Fase 1 (20/11/2026)
- `calcular_preco` ganhou os parâmetros `piso_sem_lucro_minimo` e `preco_minimo_reais` (piso de R$ 65 validado por pedido composto, não por item); `private.montar_orcamento_base` e `private.confirmar_pagamento` (fecha `pagamentos_alertas` abertos) atualizadas. Migration `20261222000002` e `20261222000003`.
- `private.fu_nome` devolve `null` (não mais `'cliente'`); `followup_montar_base`, `fu_texto_q`, `fu_texto_anuncio`, `fu_texto_tiragens_menores` tratam a saudação sem nome; PAG_6H corrigido ("fechamento do seu pedido"). Migration `20261222000003`.
- `carrinhos_abandonados` ganhou automação: `private.carrinho_abandonado_varrer` (cron `carrinho-abandonado-varrer`, 15 em 15 min), regra `CARRINHO_ABANDONADO` em `followup_regras` (reaproveita `followup_fila`/WF6). Migration `20261222000004`.
- `meta-conversions-api` alerta o dono (gravidade alta, dedupe por dia) quando faltam `META_PIXEL_ID`/`META_CAPI_TOKEN`, em vez do retorno silencioso antigo.
- `GBH | WF2 | Agente`: 9 nós "Regras adicionais" + `systemMessage` de 37 regras (>50 mil caracteres) viraram 1 nó ("Prompt consolidado (Fase 1)", ~7,5 mil caracteres); `Agente de atendimento.systemMessage` agora é só `{{ $json.system }}`. 38 nós (antes 45). Detalhes em `docs/n8n-mapa.md`.
- Fora do escopo desta rodada (ver `docs/agente/progresso.md`): loop de 6 saudações do WF1, timeout de `buscar_produto`, `agente_falhou` silencioso, divergência preço-texto×PDF ("Lead #15"), ampliação da leitura de imagem/PDF do cliente.

## Passo 1, blindagem final (20/11/2026)
- `public.agente_iniciar` ganhou idempotência: reconfere o status da própria execução dentro da trava da conversa e devolve `ok=false, motivo='ja_processada'` em vez de reiniciar uma rodada que um retry do n8n (timeout de rede, não falha real) já tinha começado. Fecha o loop de saudações duplicadas do WF1. Migration `20261222000005`.
- `GBH | FERRAMENTA | buscar_produto`: timeout de 20 s/25 s para 12 s/10 s nos dois nós que chamam `buscar_produto` (busca principal e busca de reserva).
- `GBH | WF2 | Agente` (prompt consolidado): regra de PREÇO E FERRAMENTAS reforçada — o SKU passado para `montar_orcamento` tem que ser exatamente o mesmo que `buscar_produto` devolveu para a opção citada nesta rodada (fecha a divergência preço-texto×PDF/link, "Lead #15"); `orcamento-pdf` e `preparar_link_pagamento` já tinham as travas certas (orçamento encerrado/vencido recusado, valor do pedido conferido contra o orçamento antes do link).
- Meta CAPI confirmada operando com as Secrets já cadastradas pelo dono (fila sem pendentes travados).

## Bugs urgentes de atendimento real (20/11/2026)
- `GBH | WF2 | Agente`: `maxOutputTokens` 2048→4096 (mensagem cortada no meio); nova condição de repetição automática quando o texto não termina em pontuação final; prompt ganhou a regra de citar impressão+papel/acabamento junto de todo preço, a regra de abertura de cartão de visita só em 4x4 colorido, e teve 2 correções da Fase 1 restauradas (300 caracteres por mensagem, proibição de dizer "aprovado"/anunciar o link) depois de uma regressão do Passo 1.
- `private.fu_assunto`: bordas de palavra em todos os padrões (corrige "stamping" virando "bottons" pela substring "pin") e só olha mensagens do cliente (`direction = 'in'`), nunca as da própria Laura.
- `private.saida_travas_extra`: nova trava para "cliente" usado como vocativo quando o contato não tem nome válido.
- "Pix de qualquer banco" removido de `fu_texto_anuncio`, `fu_texto_tiragens_menores`, `followup_montar_base`, `cobertura_processar`, da tabela `conhecimento`, de `orcamento-pdf`, do prompt do WF2, da sticky note do `gerar_link_pagamento`, do site e do banner de checkout. `followup_regras.Q1_ANUNCIO` desativada (redundante com a abertura de anúncio da Fase 1). Migration `20261222000008`.

## Fase 2 do Plano de Ação: prévia de arte (20/11/2026)
- Tabela `previas_arte` (fila: pendente/processando/pronta/erro/aguardando_limite), funções `previa_arte_criar/status/enviar_briefing/regenerar/ajustar/fechar/proxima/concluir`, buckets `previas-uploads` e `previas-arte`. Migrations `20261222000006` e `20261222000007`.
- Edge Functions `previa-arte`, `previa-arte-upload`, `previa-arte-processar` (worker: API oficial configurável, Gotenberg para o PNG com marca d'água).
- Página `/previa/<token>` no e-commerce; ferramenta `gerar_link_previa` (15ª do despachante, as 14 anteriores intactas). WF2 (regra ARTE E AMOSTRA) chama para lead qualificado que pede prévia/trava por medo de pagar antes da arte (21/11/2026). `PREVIA_ARTE_API_KEY`/`PREVIA_ARTE_PROVEDOR=gemini` cadastrados; modelo padrão `gemini-3.8-flash` (o antigo `gemini-2.0-flash` estava 404). Geração real testada ponta a ponta. Detalhes em `docs/ecommerce.md`.

## Item 7 do Plano de Ação: confirmação de pagamento sem dado fiscal (20/11/2026)
- `montarConfirmacaoCliente`/`templateConfirmacaoCliente` (`_shared/alertas.ts` e a cópia em `cliente-pago-avisar/index.ts`): mensagem fixa "Oi, {nome}! Aqui é o João Victor da Sua Gráfica BH! Seu pagamento foi confirmado! Seu pedido {numero} já entrou na fila. Previsão de ficar pronto: {data_prevista}.", sem pedido de CPF/CNPJ/e-mail/CEP nem o trecho da Praça Sete (o checkout próprio `/pagar/<token>` já coleta esses dados). `pagamento_pos_reservar_msg` devolve `nome` por `private.fu_nome` (nulo sem nome válido → saudação "Oi!"/"você", nunca "cliente"). Migration `20261222000009`.
- `GBH | WF2 | Agente`: regra "NOTA FISCAL E CADASTRO" reescrita — a Laura só pergunta pelo chat o que faltar depois do checkout, não pede tudo de novo por reflexo.

## 4 frentes (21/11/2026): frete, prévia de arte, condição 24h e recompra
- `loja-frete`: dentro da Grande BH fora dos 7 bairros centrais grátis, expõe "Entrega por aplicativo" com o valor de referência de `verificar_frete` (antes não oferecia nenhuma opção; venda real perdida). `OpcaoEnvio.servico` ganhou `'uber'`.
- Prévia de arte: `previa_arte_regenerar` aceita `status='erro'` (botão "Tentar de novo" estava travado); worker disparado no envio do formulário (cron cai para 5 min, só reforço); `/previa` sem chrome da loja; formulário com um campo de texto único; `previa_arte_limpar_expiradas` (48h, só não pagos). Migration `20261222000010`.
- Prévia de arte (22/11/2026): geração virou image-to-image — o worker manda a foto real do produto pro Gemini (`responseModalities: ['IMAGE']`) e recebe o mockup já com a arte do cliente aplicada nele (não mais HTML/arte solta ao lado da foto). `_shared/previa-arte.ts`: `montarPromptMockup`/`extrairImagemGemini` substituem `montarPromptArte`/`extrairHtml`; marca d'água continua só por código. Modelo padrão `gemini-2.5-flash-image` (`gemini-3.8-flash-image` deu 404).
- `private.followup_montar_base`: `PAG_24H` sem condição vigente aciona `oferecer_condicao_especial` (G1) antes de cobrar frio. `followup_regras` RECOMPRA_* padronizadas em 30 dias (`revisar=false`). Migration `20261222000011`.

## Checkout próprio: entrega e layout (22/11/2026)
- Migration `20261222000012`: `order_items_validar` não aplica o piso à linha de frete do checkout; `checkout_definir_frete` aceita entrega por aplicativo (linha a R$ 0,00, valor combinado na hora); `checkout_carregar` devolve `frete.aplicativo`; `checkout_sincronizar_orcamento` ignora a linha do aplicativo.
- `loja-frete`: opção `uber` com `a_combinar: true` (sem valor fixo). Front: `components/pagar/Linha.tsx` recolhe entrega, quantidade e sugestões; pagamento fica logo depois de dados e arte.

### Checkout: unidades do cliente (23/11/2026)
- `public.checkout_carregar` devolve `unidades` por item de produto (`private.checkout_unidades_item`: `orcamento_itens.unidades_cliente` ou pacotes x lote do catalogo). O front usa em `unidadesDoItem` (`ecommerce/lib/pagar.ts`). So exibicao, valores intactos. Teste: `supabase/tests/checkout_unidades.sql`.
- `public.pedido_itens_unidades(order)` (equipe): unidades reais por item para o painel do pedido (`useOrderItemUnits`).
- Link de pagamento: trava `quantidade_do_pedido_diferente_do_orcamento` em `preparar_link_pagamento`. Pós-pagamento: `pagamento_pos_reservar_msg` devolve `itens` e a confirmação em texto livre traz o resumo.

## Aviso de novo lead (23/11/2026)
Gatilho `messages_notifica_novo_lead` (`private.trg_novo_lead`) em `messages` cria o alerta `novo_lead` (alta, só popup, um por contato, chave `novo_lead:<conversa>`) na primeira mensagem recebida. Categoria `novo_lead` em `private.alerta_categoria`; preferência em `app_settings.notificacoes.tipos.novo_lead`; texto em `_shared/alertas.ts` (`montarPush`); linha em Configurações > Notificações. Migration `20261223000005`.

## Reativar pagamentos pendentes (24/11/2026, ampliada 2x no mesmo dia)
`public.pagamentos_pendentes_reativar_listar()` (função só leitura, `private.is_staff()`) lista pedidos `cotando` (orçamento `enviado`/`expirado`, sem link ainda), `aguardando_pagamento` (link ativo, `pendente`) e `perdido` (com conversa), não excluídos/cancelados/arquivados e não orçados hoje; devolve `stage`, `title`, `total` (de `order_financials`), `motivo_perda`, `marketing_consent`, `janela_aberta` (24h desde a última mensagem recebida ou `ad_window_until`) e `ultima_reativacao_em` (de `reativacoes_enviadas`). Tabela `reativacoes_enviadas` (RLS só staff) registra toda reativação manual (pedido, conversa, etapa, canal, template, quem enviou); o front usa isso pra um cooldown de 7 dias (não reenvia pro mesmo pedido nesse período). Front: `usePagamentosPendentes`/`useRegistrarReativacao` (`src/hooks/orders.ts`) + `src/features/orders/ReativarPagamentosPendentes.tsx` (botão no header do Kanban, modal com filtro por etapa e seleção por card). Ação por linha: `orcamento_pronto` (UTILITY) pra cotando; `pagamento_pendente` (UTILITY) pra aguardando pagamento; perdido manda mensagem livre se a janela de 24h estiver aberta, senão só quem tem `marketing_consent = opted_in` recebe `retomar_orcamento` (MARKETING). Etapa `novo` fica de fora: lá o orçamento ainda está em rascunho, nunca foi enviado. Migrations `20261224000001`, `20261224000002` e `20261224000003`.

## Olhinho pra ocultar etapa do Kanban (24/11/2026, corrigido no mesmo dia)
Primeira versão ocultava card por card; o dono pediu pra ocultar a ETAPA (coluna) inteira. `useEtapasOcultas` (`src/features/orders/useOrderFilters.ts`), preferência só do navegador (localStorage, chave `sgbh.kanban.etapas-ocultas`), sem tabela nem função nova. Ícone de olho no header de cada coluna (`Column` em `Kanban.tsx`, e `PerdidosColumn.tsx` via a prop `onHide`) oculta a coluna inteira; `Kanban.tsx` filtra `ORDER_STAGES`/Perdidos das colunas, do nav de etapas e do seletor mobile (KPIs do topo continuam somando todos). Botão "Etapas ocultas (N)" no header reexibe todas de uma vez, com o nome de cada uma no título. `CardActions` (`OrderCardView.tsx`) não tem mais nada de ocultar: aquilo era por card e foi removido.

## Trava de saída confere o CNPJ oficial (24/11/2026)
`agente_saida_base_execucao` (chamada por `agente_saida_segura`, migration `20261224000004`) acha qualquer trecho "CNPJ ..." na resposta da Laura e compara os dígitos com o oficial (`58481181000103`, ou seja `58.481.181/0001-03`); diferente ou incompleto gera o motivo `vazamento:cnpj_incorreto` e bloqueia a mensagem inteira (mesmo caminho das outras categorias de vazamento: "Resposta neutra (saída bloqueada)" + aviso ao dono). Motivo: a Laura citou o CNPJ de memória pra um cliente desconfiado e cortou o número pela metade, mesmo ele já estando fixo e correto na regra 9 do prompt do WF2 e em várias fichas de `conhecimento`. Reforço (sem trava nova) na regra 9 do prompt: instrução explícita pra copiar o CNPJ completo, nunca abreviar. Teste: `supabase/tests/trava_saida_cnpj.sql`.

## Planilha revisada (preço de mercado real) e kits agregados novos (24/11/2026)
- **Planilha:** o dono identificou que ~26% do catálogo (5.344 SKUs) tinha `preco_venda = custo + R$ 65` fixo em toda faixa de quantidade (não só na unitária) — não era bug do piso por pedido (já corrigido em 20/11), era a própria planilha sem pesquisa de mercado. Revisão feita numa IA externa (Gemini) do dono com preço de mercado real + R$ 65 só como piso; conferida (2.736 linhas ainda abaixo do piso, corrigidas com `max(custo×1,5, custo+65)`) e importada: 20.381 SKUs, 0 problemas. Backup do preço anterior em `_backup_preco_20261124`.
- **Importação:** `PlanilhaPrecosImport.tsx` tinha `statement timeout` (8s) ao aplicar lotes de 2.000 numa planilha que mexe em quase todo SKU (sincroniza a vitrine por SKU); lote de aplicação caiu pra 300 (PR #194).
- **Kits agregados** (`kits_agregados`/`kits_agregados_componentes`, migration `20261224010000`): o mecanismo que existia só pra crachá+cordão (casa pela descrição do item no orçamento, abate o excedente do lucro mínimo numa única linha, nunca abaixo do piso) passou a casar também por categoria do catálogo (`padrao_categoria`, além de `padrao_descricao`) e ganhou `prioridade` (kit mais específico primeiro). Kits novos: crachá+cordão+porta-crachá (trio), crachá+porta-crachá, credencial+cordão, cartão+panfleto, papelaria corporativa (cartão+pasta+timbrado), boas-vindas corporativo (caderno+caneca+caneta). `private.upsell_regra` sugere o par que falta. Prompt do WF2 tem um ajuste em rascunho (não publicado) citando os kits novos; falta o dono autorizar o teste isolado antes de publicar.

## 4 bugs pontuais das conversas de 24/11 (Jordan/Mauro/Poliana, Waner, Euler, Som DJ)
- **Link automático pós-PDF:** texto fixo em `orcamento-pdf/index.ts` trocado de "pagar o orçamento SG-XXXX... Pix (de qualquer banco)" para "fechar o seu pedido SG-XXXX... Pix ou cartão em até 2x sem juros" (bundle regerado).
- **`foto_candidatas` (enviar_foto_produto):** migration `20261224040000` passa a extrair a cor pedida (4x4/4x1/4x0/1x1/1x0) do termo, igual a `buscar_produto` (migration `20261216000001`), e descarta candidatas de cor identificável diferente; sem cor identificável, nada é filtrado.
- **WF2, fidelidade ao anúncio:** nó "Prompt consolidado (Fase 1)" (ABERTURA DE ANÚNCIO + bloco `q.produto_do_anuncio`) agora exige que o termo de `buscar_produto` inclua o acabamento do título do anúncio (ex.: hotstamping) antes de oferecer alternativa mais em conta. Publicado ao vivo; cópia em `n8n/GBH-WF2-Agente.json` igual.
- **`followup_reservar`, Q1 após despedida:** migration `20261224050000` amplia o regex de recusa/encerramento (abraço, tchau, até mais, volto depois, vou juntar o dinheiro) para pular qualquer Q1/Q2 pendente.
- Detalhe de cada caso em `docs/agente/progresso.md` (5º complemento de 24/11).

## Lote 1 da Auditoria 360 (26/11/2026)
`private.proativas_hoje`, `private.contato_bloqueado_proativo`, `private.msg_recusa_forte` e o gatilho `messages_recusa_cancela_followups` (cancela follow-ups pendentes quando o cliente recusa). `followup_reservar` aplica opt-out total, recusa desde a última proativa e a trava de 1 proativa por dia. Reativação manual: `reativacao_reservar` e `reativacao_cancelar` (só service role, chamadas por `whatsapp-send` com `proativo.order_id`); `pagamentos_pendentes_reativar_listar()` devolve 1 card por contato, sem opt-out, com `idade_horas` e `proativa_hoje`. Trava de saída: `agent_logs.action = 'saida_rascunho_bloqueado'` guarda rascunho e motivos; regex `margem_financeira`; `saida_travas_extra` cobre promessas pós-pagamento. Loop: `agente_tool_inicio(p_execucao, p_ferramenta, p_args)` com `agente_execucoes.buscas`, `agente_tool_fim` marca busca vazia, `agente_finalizar` e `private.agente_vigia_rodadas` (cron `agente-vigia-rodadas`) alertam acima de 90 s e destravam acima de 300 s. Migrations `20261226000001` e `20261226000002`; testes `supabase/tests/lote1_blindagem.sql`.

## Lote 2 da Auditoria 360 (26/11/2026)
- Banco: `sinonimos_canonicos`, `acabamento_tags`, `acabamento_prefixos`, `catalogo_acabamento`, `catalogo_gemeos`, `catalogo_diferencial`; funções `private.buscar_termo_canonico`, `private.acabamento_tags_de`, `private.acabamento_rotulo`, `private.catalogo_acabamento_atualizar` (cron `catalogo-acabamento`, 6 h), `private.buscar_enriquecer_opcao`, `private.buscar_completar_gemeos`, `private.buscar_produto_base` (a busca original) e o embrulho público `public.buscar_produto`.
- n8n: sub-workflow `GBH | FERRAMENTA | buscar_produto` (filtros `acabamento` e `conversation_id`), despachante (envia `conversation_id`), WF2 (prompt com regras de acabamento e gêmeos; `options.maxOutputTokens` 4096).
- Testes: `supabase/tests/lote2_catalogo.sql`, bloco Lote 2 de `scripts/test-contratos.ts`.

## Lote 3 da Auditoria 360 (30/11/2026)
- Banco: `private.loja_cache` (menu da loja), `private.loja_arvore_calcular` / `loja_arvore_cache_atualizar`, índice `loja_atributos_busca_trgm`, `orders.meta_tracking`, `public.pedido_registrar_rastreio`, `private.meta_tracking_user_data`, `private.buscar_sku_exato`, `private.buscar_completar_gemeos(jsonb, text[])`; crons `loja-atributos` e `loja-facetas-home` (madrugada), `mp-extrato-sync` (2x ao dia) e `timeout_milliseconds` nos crons de pg_net.
- Edge Functions: `loja-checkout` (grava o rastreio com consentimento), `cliente-pago-avisar` (template v2 quando aprovado). Loja: `rastreioMeta()` em `ecommerce/lib/meta.ts`.
- Testes: `supabase/tests/lote3_saude.sql`, bloco Lote 3 de `scripts/test-contratos.ts`.


## Lote A (30/11/2026)
- `public.montar_orcamento` (invólucro novo, original em `private.montar_orcamento_pre_lote_a`): alinha o SKU ao valor escolhido pelo cliente, bloqueia item não buscado, reaproveita orçamento idêntico por 15 min (`orcamentos.assinatura_pedido`, `resposta_montar`).
- `public.followup_montar` (invólucro, original em `private.followup_montar_pre_lote_a`): `cliente_encerrou`, `limite_lembretes`, `marketing_pausado`; `private.msg_encerra_conversa` e `msg_so_agradece`; `POS_ENTREGA` usa `pos_venda_satisfacao` (UTILITY).
- `private.agente_reprocessar_conversa` não reprocessa `devolvida_para_ia` com mensagem humana nos últimos 60 min.
- `public.checkout_carregar` devolve `desconto_pct`; `public.loja_campanha()` vira por data (Black Friday até 30/11, Cortesia de Fim de Ano de 01/12 a 31/12).
- n8n: WF2 com a ferramenta `gerar_link_previa` ligada e contexto dinâmico no fim do prompt; `buscar_produto` com `rotulo`.
- Teste de regressão em produção com rollback: `supabase/tests/lote_a.sql`.

## Prompt 1 (30/11/2026): Arte s/ Pagamento e cliente quer ligar
- `orders.stage` ganhou `arte_sem_pagamento` (entre `cotando` e `aguardando_pagamento`) e as colunas `arte_sem_pagamento_pedida_em` e `arte_sem_pagamento_em`; `ORDER_STAGES` e `DEFAULT_KANBAN` (4 h) no front.
- Funções: `public.arte_sem_pagamento_abrir` (ferramenta da Laura), `private.arte_sem_pagamento_mover`, `private.trg_arte_sem_pagamento_briefing` (gatilho em `messages`), `private.msg_quer_ligar` e `private.trg_cliente_quer_ligar`. Alertas `arte_sem_pagamento` e `cliente_quer_ligar` (categorias próprias em `private.alerta_categoria` e `app_settings.notificacoes`).
- n8n: WF2 sem `gerar_link_previa`, com `abrir_arte_sem_pagamento` e o nó "Regras arte s/ pagamento e ligação"; despachante com a rota `arte_sem_pagamento` (HTTP para a função do banco). Cron `previa-arte-processar` pausado.



## Prévia da arte no checkout (Prompt 2, 30/11/2026)
`order_art_previews` (versões v1..vN, imagens com marca d'água no bucket privado `arte-previas`), RPCs `arte_previa_publicar` (equipe) e `checkout_aprovar_arte` (service role via `checkout-dados`, ação `aprovar_arte`), componente `ArtePreviaCheckout` (CRM) e `PreviaArte` (loja `/pagar`). PDF original só em `order-files`. Template `arte_previa_disponivel` (UTILITY).


## Arte antes do pagamento (Prompt 3, 01/12/2026)
Gatilho `messages_arte_alertas` (alertas `cliente_enviou_arte` e `cliente_quer_ver_arte`), detector `private.msg_quer_ver_arte`, `previa_arte_criar` desativada (histórico em `previa_arte_criar_historico`), trava `promessa:link_previa` em `private.saida_travas_extra`. CRM: botão "Subir arte no checkout" (`OrderCardView`, faixa do `OrderDrawer`, `?aba=arte`), mensagem editável em `ArtePreviaCheckout`.

## Painel: filtros de período e visão executiva (01/12/2026)
**Passo 0 (como estava):** `src/pages/Dashboard.tsx` buscava até 2000 `orders` (`useOrders`) e 2000 `contacts` (`useContacts`) inteiros no cliente e agregava tudo em JavaScript com `Date` nativo (fuso do navegador, não America/Sao_Paulo garantido). Período era só 7/30/90 dias fixos, sem URL. Campanhas vinham de `useAdTotals(days: number)` (RPC `ad_performance`, mas com `isoDay` também no fuso do navegador).

| Ponto | Antes | Agora |
|---|---|---|
| Período | 7/30/90 dias fixos, sem persistência | Hoje, Ontem, Este mês (padrão), Mês passado, 7/30/90 dias, mês específico e intervalo personalizado; persistido na URL (`?periodo=...&de=...&ate=...&mes=...`) via `useSearchParams` |
| Fuso | `Date` do navegador | `src/lib/period.ts` calcula os cortes em America/Sao_Paulo (UTC-3 fixo, sem horário de verão desde 2019) e manda o instante UTC exato para o banco; as RPCs também cortam o dia com `at time zone 'America/Sao_Paulo'` |
| KPIs e gráficos | Somados em JS sobre os 2000 pedidos | `painel_resumo`, `painel_serie_diaria` e `painel_origem` (novas RPCs, agregam no banco a partir de `order_financials`, excluindo teste/excluído/arquivado) |
| Comparativo com período anterior | Só Faturamento, Lucro, Ticket e Pagos, sempre vs. os 30 dias anteriores | Todos os KPIs principais comparados com o período anterior de mesmo tamanho, devolvido pela própria `painel_resumo` (não duplica a agregação) |
| Anúncio x Orgânico | Só "De onde vem o faturamento" (ranking) | Novo bloco comparativo (leads, pedidos pagos, faturamento, lucro líquido, conversão) dentro de `painel_resumo` |
| Campanhas (Meta) | `useAdTotals(dias)` | `useAdTotals(period)` com `toSpDateInput` (mesmo corte de fuso); só usado pelo Painel |
| Pedidos parados / pipeline em aberto / consentimento | `useOrders`/`useContacts` em JS | Continuam em `useOrders`/`useContacts` (estado atual, não é KPI do período, volume pequeno) |

**Novo:** `private.painel_bloco` (agregação reaproveitada 2x por `painel_resumo`, atual + anterior), `public.painel_resumo`, `public.painel_serie_diaria`, `public.painel_origem` (todas `SECURITY DEFINER`, exigem `private.is_staff()`, migration `20261201160000_painel_metricas.sql`). Front: `src/lib/period.ts` (presets, fuso, URL), `src/hooks/period.ts` (`usePeriodFilter`), `src/hooks/painel.ts` (as 3 RPCs, `queryKey` arredondada ao minuto para não refazer a consulta a cada re-render), `src/features/dashboard/PeriodoFiltro.tsx`.

**Decisão de produto registrada (ambígua na pauta, decidida aqui):** "Taxa de conversão" do card principal continua `pedidos pagos / pedidos criados no período` (mesma semântica que já existia no Painel); "leads" (novos contatos no período) aparece no bloco Anúncio x Orgânico, não como card isolado na linha principal de KPIs (a linha de KPIs do pedido do dono já lista exatamente 6 cards sem "Leads"). Pipeline em aberto (Cotando, Arte s/ Pagamento, Aguardando Pagamento) é o estado ATUAL do kanban, não filtrado pelo período (um pedido em aberto não tem "data de referência" única para cair dentro ou fora do filtro).

**Testes:** `scripts/test-rules.ts` (fuso, atalhos, mês específico, personalizado, virada de mês, `previousPeriod`, `describePeriod`); `supabase/tests/painel_dashboard.sql` (contagens exatas em janela de janeiro/2026, antes de qualquer pedido real, com `begin;...rollback;`: bordas do período, anúncio x orgânico, exclusão de teste/excluído/arquivado, bucket de dia em America/Sao_Paulo, permissão).

## Reativar de hoje (01/12/2026)
`reativar_hoje_listar()` + `src/features/orders/ReativarHoje.tsx` (botão no header do Kanban). Só conversas com janela aberta e pedido não pago (migration `20261231000007` tirou o filtro de pedido criado hoje); texto livre personalizado. Nunca para perdido, opt-out, quem já pagou ou quem recebeu proativa hoje (`private.contato_ja_pagou`, `reativacao_reservar`). Migration `20261231000006`.

### Atualização (01/12/2026, migration `20261231000008`)
`reativar_hoje_listar()` parte das conversas com janela aberta (com ou sem pedido). `reativacao_reservar` aceita `p_order` nulo; `whatsapp-send` aceita `proativo` sem `order_id`. Exclui perdido, opt-out, quem já pagou, proativa hoje e `numeros_teste`.

### Atualização (01/12/2026, migration `20261231000009`)
`reativar_hoje_listar()` lista conversas com mensagem do cliente desde 00:00 de Brasília; só `private.reativacoes_hoje` bloqueia (follow-up da Laura só avisa, `laura_hoje`). Seleção manual, nada marcado por padrão.
`reativar_hoje_listar()` também devolve `perfil` (linha resumida por pessoa; migrations `20261231000010` e `20261231000011`).
`reativar_hoje_listar()` (migration `20261231000012`): conversa de hoje = qualquer mensagem de hoje (Brasília) com janela aberta; o card mostra o motivo de cada falha.

### Tela única Reativar clientes (01/12/2026, migration `20261231000013`)
`src/features/orders/ReativarClientes.tsx` (botão no Kanban, duas abas) com `PainelJanelaAberta` (`ReativarHoje.tsx`) e `PainelJanelaFechada` (`ReativarPagamentosPendentes.tsx`). Segundo toque com `orcamento_lembrete_pedido`; trava de servidor: máximo 2 reativações por pedido e lembrete só com orçamento válido.
- `front_erros` + `registrar_erro_front`: erros de tela do CRM (ver `src/components/ErrorBoundary.tsx`).

### Lote 1 do plano de dezembro (02/12/2026, migration `20261231000015`)
- Checkout: `private.checkout_preco_travado`; `checkout_carregar.preco_travado`; erro `preco_combinado` em troca de quantidade e produto extra.
- `private.orcamento_para_pedido` reaproveita pedido manual vazio do mesmo contato.
- Gatilho `orders_bloquear_sem_itens`; pedido manual nasce com item (`src/features/orders/PrimeiroItem.tsx`, `useCreateOrder` exige `item`).
- Estorno: `orders.estornado_em`/`estornado_motivo`, `private.pedido_estorno_aplicar`, gatilho `orders_estorno_aplicar`, RPC `pedido_marcar_estornado` (admin), `financeiro_custos.status = 'cancelado'`; botão na aba Pagamento do `OrderDrawer`.
- `ResultadoDoMes` com queryKey `['financeiro','resultado-mes']`.

### Lote 2 do plano de dezembro (02/12/2026, migration `20261231000016`)
- `reativacao_reservar`: `proativas_hoje` vale com ou sem pedido; reserva cancela follow-ups pendentes do dia do contato (`reativacao_manual_no_dia`).
- `private.orcamento_numero_do_pedido`, `private.pedido_ref_dono`, RPC `orcamento_numeros_dos_pedidos` (staff) + hook `useOrcamentoNumeros` (`src/hooks/orders.ts`) nas abas de Reativar clientes.
- `public.origem_script_obter(p_token)` (anon, confere `origem_sessao_token`) substitui `origem_script()` (agora só service role) na partida do serviço do Coolify.
- Anon só executa: `loja_*`, `meta_evento_registrar`, `origem_sessao_registrar`, `origem_script_obter`. `v_funil_vendas_ia` com `security_invoker`.
- CI: job `deploy-funcoes` + `scripts/funcoes-alteradas.ts` (segredos `SUPABASE_ACCESS_TOKEN` e `SUPABASE_PROJECT_REF`).
- Teste: `supabase/tests/lote2_antispam_dez.sql`.

### Lote 3 do plano de dezembro (02/12/2026, migrations `20261231000017` a `20261231000020`)
- Fechamento HÍBRIDO: `orcamento_arte_primeiro` libera o PDF e o link quando o cliente confirma (`private.cliente_confirmou_pedido`, `private.msg_confirma_pedido`). Os motivos são `cliente_confirmou`, `aguardando_confirmacao` e `quer_ver_arte_antes` (`private.cliente_quer_ver_arte_antes`). `cerebro` ganha `apresentou`, `confirmou_pedido` e `quer_ver_arte_antes`.
- `arte_sem_pagamento_abrir` liga o orçamento recente (24 h). Devolve `enviar_orcamento_primeiro` (sem PDF ou link e sem pedido para ver antes), `ja_pedido` ou `ja_na_fila`.
- `agente_bloqueio` coloca a conversa em modo humano quando há pedido em `arte_sem_pagamento` ou `needs_human`.
- `agente_execucoes.status` aceita `descartada`. `private.agente_rodada_reprocessar` reprocessa a última mensagem quando a rodada é descartada ou bloqueada. `agente_silencio_vigiar` reprocessa aos 150 s e alerta aos 15 min. Nova RPC `public.agente_rodada_reiniciar(p_execucao)` (service role), chamada pelo WF2 em "Zerar contadores da rodada".
- `agente_tool_inicio` devolve `mensagem_nova`, `ja_enviado_na_rodada` e `limite_buscas` (3 por família de produto ou 6 no total). O despachar repassa `motivo` e `orientacao`.
- `agente_saida_segura`: saudação única (`reapresentacao`).
- `anuncios_produtos.familia` (o anúncio de cartões aponta para SV1200). `private.produto_familia`. `buscar_produto` (por cima de `private.buscar_produto_pre_lote3`) devolve `padrao_anuncio` e `troca_de_produto`.
- `montar_orcamento` (por cima de `private.montar_orcamento_pre_lote3`) arredonda o cordão para o lote (`aviso_lote`, `quantidade_ajustada`) e usa a cotação com SKU (`frete_cotacoes.skus` e `orcamentos.frete_cotacao_id`).
- n8n: WF2 (nó "Regra fechamento híbrido"), despachar, `gerar_pdf_orcamento` e `verificar_frete` (sem itens devolve `frete_a_partir_de_valor`).
- Teste: `supabase/tests/lote3_laura_dez.sql`. As manobras do dono estão em `docs/agente/manobras-do-dono.md`.

### Lote 4 do plano de dezembro (03/12/2026, migration `20261231000021`)
- `private.origem_acabamento_venda`, `private.origem_acabamento_padrao`, `private.origem_nome_cmp`, `private.origem_acabamentos_precificados` (com `p_em_unidades`), `private.origem_acabamento_linha`.
- `public.origem_opcoes(p_sku, p_quantidade, p_max_horas)` e `public.origem_consulta_falhou_alertar(p_conversation, p_sku, p_motivo)` (só service role).
- `orcamento_itens.acabamento_custo_fornecedor` + gatilho `orcamento_itens_acabamento_custo`; `private.montar_orcamento_base` (marca `lote4_acabamento_origem`) e `private.orcamento_financeiro` somam o acabamento.
- `public.origem_sessao_registrar`: alerta na 3ª falha e `origem_sessao_voltou`; `private.alerta_categoria` com a categoria `origem_fornecedor` (`app_settings.notificacoes.tipos`, `src/hooks/settings.ts`, `NotificationsTab.tsx`).
- Edge Function `origem-consultar` (cache de 6 h, `a_confirmar`, `limite_ms`).
- n8n: despachar (ramo `consultar_opcoes_fornecedor`), WF2 (ferramenta `consultar_opcoes_fornecedor` e nó "Regra opções do fornecedor e manobras (Lote 4)"). Workflow solto antigo de consulta sem login arquivado.
- Teste: `supabase/tests/lote4_opcoes_dez.sql`; contratos no bloco Lote 4 de `scripts/test-contratos.ts`.

### Lote 5 do plano de dezembro (03/12/2026, migration `20261231000022`)
- Bucket privado `chat-midias`; `messages.media_path` = `<bucket>/<caminho>` (buckets aceitos: `chat-midias`, `orcamentos`, `produto-fotos`, conferidos em `separarMediaPath`).
- `supabase/functions/_shared/midia.ts`: `copiarMidiaDaMensagem`, `guardarMidia`, `baixarDaMeta`, `lerMidiaGuardada`, `transcrever` (Groq ou Gemini), `transcreverMensagem`.
- `public.mensagem_gravar_transcricao(p_message, p_texto, p_modelo, p_erro)` (só service role) grava `meta.transcricao`, `meta.transcricao_modelo`, `meta.transcricao_em` ou `meta.transcricao_erro`. Nunca muda `body`. `agente_gravar_transcricao` também preenche `meta.transcricao`.
- Índice `messages_audio_sem_transcricao_idx`.
- Edge Functions: `whatsapp-webhook` (copia e transcreve em segundo plano), `whatsapp-media` (`?modo=url` com URL assinada), `whatsapp-send`, `orcamento-pdf`, `produto-fotos` e `produto-opcoes` (gravam `media_path`), nova `audio-transcrever`.
- Front: `src/features/inbox/MediaView.tsx` (`Lightbox`, `VisualizadorPdf`, `PlayerAudio`, `Transcricao`), `fetchMediaLink` e `transcreverAudio` em `src/lib/api.ts`, `textoVisivel` esconde o "[áudio] ..." repetido e o rótulo do PDF do orçamento.
- CI: `deploy-funcoes` com `--yes`.


### Lote 6 do plano de dezembro (03/12/2026, migrations `20261231000023` a `20261231000025`)
- Regras `REC_PAG_T1..T3` (link pendente: 1 h, 24 h, 48 h) e `REC_COT_T1..T3` (preço dito sem link: 1 h, 24 h, 48 h). Fora da janela só `pagamento_pendente` e `orcamento_lembrete_pedido` (UTILITY aprovados); sem isso, pula. `followup_regras.referencia` aceita `rec_pagamento` e `rec_cotacao`. F1-F4, PAG_20M, PAG_6H, PAG_24H, PAG_CHK e F2_AD3H desligadas (ficam como histórico).
- `orders.recuperacao_toque` (0 a 3), `recuperacao_ultimo_em`, `motivo_trava` (`prazo`, `preco`, `arte`, `frete`, `desconfianca`), `motivo_trava_em`; `followup_fila.ancora_em`; `sem_resposta_ciclo` em `motivo_perda` (pedidos, orçamentos e contatos).
- `private.rec_classificar_trava` (palavra inteira) + gatilho `messages_rec_trava` (resposta do cliente em pedido aberto antes do pagamento).
- `private.fu_agendar_rec` (chamado por `public.followup_agendar`, chave `recuperacao`; âncora recente de até 2 h, `lote6_ancora_recente`), `private.followup_montar_rec` (opt-out, perdido, `proativas_hoje`, `limite_3_toques` em 7 dias contando as regras antigas, `ciclo_encerrado`, sequência `lote6_sequencia`, `t1_fora_de_1a2h`, até 40 palavras no T1), `private.rec_produto`, `private.rec_palavras`.
- `public.followup_montar` encaminha `REC_`; `followup_reservar` seleciona `REC_`, adia 45 min com conversa ativa (`lote6_conversa_ativa`) e não cria Q1/Q2 depois do preço (`lote6_q_depois_do_preco`, também em `followup_agendar_base`). `trg_recusa_cancela_followups` cancela `REC_`.
- Gatilho `followup_fila_rec_toque` (`private.rec_toque_registrar`): conta o toque no pedido e encerra o ciclo no T3.
- `private.rec_limpar_ciclo` (cron `recuperacao-limpar-ciclo`, 7 e 37 de cada hora): 24 h depois do REC_COT_T3 sem resposta, orçamento, pedido novo/cotando e contato vão para perdido com `sem_resposta_ciclo`. Pedido aguardando pagamento não é limpo.
- Front: selos "Travou: …" e "Toque N/3" no card (`OrderCardView`), filtro e visão "Tickets grandes travados" (`travadosGrandes`, `TICKET_GRANDE` = R$ 280, `pedidoTravado` em `src/lib/orders.ts`), rótulo `sem_resposta_ciclo`.
- n8n: nada alterado (WF6 e `enviar_proativo` já chamam `followup_agendar`, `followup_reservar`, `followup_montar` e `followup_resultado`).
- Teste: segundo bloco de `supabase/tests/followup_etapa7.sql`; contratos no bloco Lote 6 de `scripts/test-contratos.ts`.

### Lote 7 do plano de dezembro (03/12/2026, migration `20261231000026`, aplicada como `20261203151841_lote7_pix_direto`)
- `app_settings.pix_direto` (`chave` pagamento@suagraficabh.com.br, `tipo_chave`, `titular`, `documento`, `janela_conciliacao_dias` = 10). Editável, não é segredo.
- `parametros_comerciais.taxas_pagamento.pix_direto` = 0% e 0 fixo; `private.taxa_pagamento` reconhece `pix_direto` (método conhecido, `taxa_fonte = metodo`). `confirmar_pagamento_manual` NÃO aceita `pix_direto` (só o dono confirma Pix direto).
- Tabela `pix_direto_eventos` (`pix_chave_enviada`, `pix_confirmado`, `sugestao_descartada`; quem, quando, valor, referência/comprovante, `mp_payment_id`, `pagamento_id`). Índices únicos parciais: um `pix_confirmado` por pedido e por `mp_payment_id`. RLS: staff só lê; escrita só pelas funções.
- `public.pix_direto_mensagem(order)` (staff): texto pronto (número do orçamento por `private.orcamento_numero_do_pedido`, valor de `order_financials`, chave, titular, pedido de comprovante) e `janela_aberta`/`janela_ate`.
- `public.pix_direto_registrar_envio(order, wa_message_id)` (staff): evento `pix_chave_enviada` + `order_events`.
- `public.pix_direto_confirmar(order, valor, referencia, mp_payment_id)` (só admin, idempotente: 2ª chamada devolve `ja_pago`): método `pix_direto`, `pagamentos` (modo `manual`), caminho único `private.confirmar_pagamento` (etapa Pago, `eventos_pagamento.pagamento_confirmado` para o WF5/`cliente-pago-avisar`, Purchase pelo gatilho `meta_purchase_do_pedido` com `event_id` deduplicado), liga o Pix do extrato (`mp_movimentos.order_id`) e cancela na hora todo follow-up pendente do pedido, dos orçamentos do pedido e do contato (`motivo = pix_direto_confirmado`).
- `public.pix_direto_sugestoes(order?)` (só admin, só leitura): Pix recebido no extrato sem pedido e sem referência SG, nos últimos 10 dias, com valor exato de pedido antes do pagamento criado antes do Pix; `unico` indica um só candidato. `public.pix_direto_sugestao_descartar(mp_payment_id, motivo)` (admin).
- Front: `src/features/orders/PixDireto.tsx` (`EnviarChavePix`, `ConfirmarPix`, `PixDiretoAcoes`, `PixConciliacao`, `usePixSugestoes`, `useConfirmarPix`). Botões na Inbox (barra do compositor, `ChatPanel`) e na aba Pagamento do pedido (`OrderDrawer`); painel "Pix recebidos para conciliar" em `/pagamentos` (com "Atualizar extrato", que chama `mp-extrato`). `metodoLabel('pix_direto')` = "Pix direto (chave)".
- Edge Functions: nenhuma alterada. n8n: nada alterado.
- Teste: `supabase/tests/lote7_pix_direto_dez.sql`; contratos no bloco Lote 7 de `scripts/test-contratos.ts`.

### Lote 8 do plano de dezembro (03/12/2026, migrations `20261231000027` e `20261231000028`, aplicadas em produção)
- `/pedidos` (Hub de Pedidos, `src/pages/Orders.tsx`): visão **"Pronto para rodar"** (aba padrão e card de resumo; regra em `src/lib/pedidos-hub.ts`, `prontoParaRodar`: pago ou pago manual, `art_status = aprovada`, `supplier_order_no` vazio, não cancelado, etapa pago/arte/prova/produção) com campo para gravar o nº do pedido no fornecedor (`NumeroFornecedor`, `useUpdateOrder` em `orders.supplier_order_no`; ao salvar o pedido sai da visão) e botão de baixar o PDF da arte aprovada (`order_files` kind `arte`, status `aprovada` ou a versão mais recente, URL assinada de 5 min do bucket `order-files`). Busca única (`casaBusca`): SG-0000, número, nome, telefone (4+ dígitos), título, produto, SKU e nº do fornecedor. Colunas novas: WhatsApp (badge da janela) e Nº fornecedor; CSV com o nº do fornecedor.
- Badge da janela (`src/features/orders/JanelaBadge.tsx`, `janelaDoPedido`): aberta com tempo restante (24 h ou 72 h de anúncio, por `windowInfo`) ou fechada ("template"); atualiza a cada minuto. Aparece na tabela do Hub e no rodapé do card do Kanban (`OrderCardView`). `ORDER_SELECT` agora traz `conversations.ad_window_until`.
- PDF do orçamento: `orcamento_documento` devolve `sku` em cada item (linhas consolidadas de `itens_exibicao` recebem os SKUs por `private.orcamento_skus_da_linha`, mesma especificação ou, se não houver, mesmo nome, juntos com " + ") e soma `max(orcamento_itens.acabamento_dias_adicionais)` em dias úteis na `data_prevista`. `private.prazo_frase_data(frase, data)` reescreve o "fica pronto na <dia>" da frase de `calcular_prazo` com a data final; `private.montar_orcamento_base` passou a usar a mesma função (fim do "(+ N dia útil do acabamento)"). `orcamento-html.ts` mostra "Ref./SKU" por linha (escapado; sem SKU, sem rótulo). Edge Function `orcamento-pdf` republicada (v40) pelo conector.
- Arte no mesmo link: `arte_previa_publicar` aceita o pedido manual em Novo/Cotando (com item; sem item devolve `sem_itens`), sincroniza o orçamento do pedido (`pedido_sincronizar_orcamento`), passa pela trava de lucro (`orcamento_marcar_enviado`) e move para Aguardando pagamento. O token devolvido é sempre `orders.checkout_token` (o mesmo do PDF/link do orçamento: `mp-criar-link` usa o mesmo token). Front: `ETAPAS_ARTE` e `podeSubirArte` em `ArtePreviaCheckout.tsx` (mostra o link único do pedido e o aviso do pedido manual); botão "Subir arte no checkout" no card e no detalhe usam `podeSubirArte`.
- Conferido em produção: nenhum contato com 2+ pedidos abertos e links enviados nos últimos 30 dias; os 15 orçamentos renovados em 60 dias mantiveram o mesmo pedido.
- Teste: `supabase/tests/lote8_pdf_sku_dez.sql` (2 blocos); `scripts/test-rules.ts` (Hub), `scripts/test-orcamento.ts` (Ref./SKU) e bloco Lote 8 de `scripts/test-contratos.ts`.

### Lote 9 do plano de dezembro (03/12/2026, migrations `20261231000029` e `20261231000030`, aplicadas em produção)
- `public.kanban_pedidos(p_etapas text[], p_canal 'todos'|'whatsapp'|'ecommerce', p_busca, p_desde, p_ordem 'recente'|'valor'|'parado', p_limite (até 2000), p_offset)`: SECURITY INVOKER (RLS), só `authenticated`. Devolve `setof jsonb` no formato de `OrderCard` (colunas de `orders` + `nf_faltantes`, `contact`, `conversation` com `last_inbound_at`/`ad_window_until`, `items` com `code`, `orcamento_status` mais recente e `fin` de `order_financials`). Exclui excluído/arquivado e pedido sem item; ordena urgentes primeiro.
- `public.kanban_resumo(p_busca, p_desde)`: por `stage` e `ecommerce`: `qtd`, `total`, `pagos_qtd`, `pagos_total`, `pagos_lucro` (mesmos filtros). Usado nas abas de origem, no cabeçalho das colunas finais e nos KPIs do topo.
- `private.kanban_casa_busca(orders, texto)` (mesmo critério de `casaBusca`: SG-0000, nº exato até 6 dígitos, título, `supplier_order_no`, nome, telefone com 4+ dígitos, SKU e descrição do item; `%`/`_` escapados) e `private.kanban_ecommerce(orders)` (mesma regra de `pedidoEcommerce`; `search_path` fixo). Executáveis por `authenticated` (chamadas pelas funções invoker; o schema `private` não é exposto).
- Índices parciais (`excluido_em is null and arquivado_em is null`): `orders_kanban_etapa_criado_idx (stage, created_at desc)` e `orders_kanban_etapa_entrada_idx (stage, stage_entered_at)`.
- Front: `src/lib/kanban.ts` (`FUNIS`, `etapasDoFunil`, `ETAPAS_FINAIS` = entregue/recompra/perdido, `ETAPAS_ABERTAS`, `PAGINA_FINAL` = 20, `ordenarPedidos`, `slaNivel`, `origemCurta`, `ARTE_CURTA`, `resumoPorEtapa`, `contagemCanais`, `kpisDoResumo`); `src/hooks/kanban.ts` (`useKanbanPedidos`, `useKanbanResumo`, chaves sob `['orders', ...]` para o realtime invalidar); `usePreferenciaUsuario` (funil e ordem por usuário, `sgbh.kanban.<nome>.<userId>`), `desdeDoPeriodo` e `temFiltroLocal` em `useOrderFilters.ts`; `filterOrders` usa `casaBusca`. `useMoveOrder` atualiza todas as consultas `['orders', ...]`. `Kanban.tsx`: botões de visão, busca e ordenação no topo, colunas finais com "Carregar mais", celular com "Mostrar mais"/"Carregar mais". `OrderCardView`: valor em destaque, SG, SKU principal, origem, arte, SLA em cor e botão Chat. As outras telas (Hub `/pedidos`, Painel, Inbox, Pagamentos, Tarefas) seguem com `useOrders`.
- Teste: `supabase/tests/lote9_kanban_dez.sql`; `scripts/test-rules.ts` (bloco Lote 9) e bloco Lote 9 de `scripts/test-contratos.ts`.

### Lote 10 do plano de dezembro (03/12/2026, migration `20261231000031`, aplicada em produção)
- `public.checkout_salvar_nota(p_token, p_nome, p_email, p_documento)`: SECURITY DEFINER, só `service_role` (via `checkout-dados`, ação `nota`). Campos parciais (grava só o que veio), aceita pedido **já pago** (a `checkout_salvar_dados` antiga segue igual e recusa pago), grava em `contacts` e mescla em `orders.dados_fiscais` do PRÓPRIO pedido do link (`origem: checkout`); evento `nf_dados_salvos` com `pos_pagamento`. Limite de 12 gravações em 10 min (junto com `dados_salvos`).
- `_shared/checkout.ts`: `resolverPagador(tipo, contato, referencia, payerDoBrick)` e `emailTecnico(referencia)` (`pedido.sg0123@suagraficabh.com.br`). Pix nunca exige e-mail nem CPF (cadastro se houver; sem e-mail, o técnico; `identification` só com documento válido). Cartão usa o cadastro e, no que faltar, o e-mail/CPF que o Payment Brick coletou; sem CPF válido em nenhum dos dois, recusa com "Informe o CPF do titular". `pagadorMp` não manda `identification` vazia. `checkout-mp-processar` não tem mais o bloqueio "Faltam seus dados"; `X-meli-session-id` (device_id do `security.js`) e `validar_antes_de_cobrar` intactos. Evento `pix_gerado` ganhou `sem_email`/`sem_documento` (medição do Lote 10 em `checkout_eventos`).
- Loja `/pagar/<token>` (`ecommerce/components/pagar/`): `CheckoutCliente.tsx` reescrito mobile-first (resumo curto no celular com produto, quantidade, previsão e total + "Ver detalhes"; prévia da arte; "Como você quer pagar?" com Pix pré-selecionado e cartão em até 2x logo abaixo; `Confianca.tsx` colado ao botão; seção "Opcional" com `DadosNota.tsx`, arte, entrega, quantidade, cupom e sugestões recolhidos). Preço combinado (`preco_travado`) esconde quantidade, escolha de arte, sugestões e busca. `PagamentoPix`: CTA "Gerar Pix agora: R$ X", QR grande, copiar em 1 toque acima do código. `Confirmado.tsx` pede os dados da NF quando `faltando` não está vazio. Removidos `DadosCliente.tsx` e `BannerCheckout.tsx` (as imagens em `public/banners/checkout-*` ficaram sem uso).
- Teste: `supabase/tests/lote10_checkout_dez.sql`; `scripts/test-checkout.ts` (pagador do Lote 10), bloco Lote 10 de `scripts/test-contratos.ts`; capturas por `scripts/screenshots-pagar.cjs` (`docs/telas/pagar-*.png`, falha com rolagem horizontal).

### Lote 11 do plano de dezembro (03/12/2026, migration `20261231000032`, aplicada em produção)
- `contacts.avatar_path` (text, opcional): foto/logo enviada pela equipe no bucket **privado** `contato-avatares` (2 MB, JPEG/PNG/WEBP, caminho `<contact_id>/<timestamp>.<ext>`). Políticas `contato_avatares_select/insert/update/delete` em `storage.objects` só para `authenticated` com `private.is_staff()`. A tela pede URL assinada (1 h). A Cloud API oficial não expõe a foto de perfil do WhatsApp.
- `public.conversa_buscar(p_conversation, p_termo, p_limite = 200, até 500)`: SECURITY INVOKER (RLS de `messages` vale), só `authenticated`/`service_role`. Busca sem acento (`extensions.unaccent`) e sem maiúsculas em `body`, `meta.transcricao` (áudio, Lote 5) e `meta.filename`; ignora apagada no CRM e reação; termo com menos de 2 letras não busca. Devolve `id`, `wa_message_id`, `created_at`, `posicao` (quantas mensagens carregar, da mais nova para trás, para a ocorrência aparecer), `origem` (`mensagem`|`transcricao`|`arquivo`) e `trecho`, em ordem cronológica.
- `quick_replies` (já existia, RLS de staff): seed idempotente `retirada` (ponto de retirada da Praça Sete, nunca "loja"), `garantia-arte`, `logo` e `pix` (chave `pagamento@suagraficabh.com.br`, CNPJ, comprovante), `on conflict (shortcut) do nothing`.
- Front: `src/lib/inbox.ts` (`iniciais`, `corAvatar`, `abaDaMidia`/`separarGaleria`, `partesDestacadas`, `navegarOcorrencia`, `filtrarRespostas`, `atalhoValido`, `inserirResposta`, `linkWaMe`); `src/hooks/inbox.ts` (`useBuscaConversa`, `useGaleria` sob `['messages', id, 'galeria']`, `useAvatarUrl`, `useTrocarAvatar`, `useOrcamentosDoContato`, `useSalvarResposta`, `useApagarResposta`). `src/features/inbox/`: `AvatarContato.tsx`, `PerfilDrawer.tsx` (Sheet lateral, tela cheia no celular; abas Perfil, Mídias, Documentos, Áudios; Perfil com avatar e foto, telefone com copiar e wa.me, e-mail, CPF/CNPJ, origem, promoções, janela, etiquetas, pedidos e orçamentos com atalho para o card, notas internas e o `ContactPanel` em "Editar cadastro, criar pedido e consentimento"), `RespostasRapidas.tsx` (`PainelRespostas` com busca, criar/editar/excluir e `IconeRaio`), `destaque.tsx` (`DestaqueContext`, `Destacado`, usado no balão e na `Transcricao`). `MediaView.tsx` ganhou `MiniaturaMidia`, `LinhaDocumento` e `LinhaAudio` (mesma `useFonte`, `Lightbox`, `VisualizadorPdf` e `PlayerAudio` do Lote 5; documento e áudio só pedem o arquivo ao abrir). `ChatPanel`: cabeçalho com avatar clicável (abre o perfil), lupa com barra de busca (contador "N de M", anterior/próximo, Enter/Shift+Enter, Esc fecha; carrega mensagens antigas até a ocorrência e marca com anel amarelo), botão ⚡ logo depois do anexo; "/" no campo continua. `Inbox.tsx`: a gaveta inferior antiga saiu (o perfil a substitui); a coluna `ContactPanel` do desktop largo (xl) continua.
- Teste: `supabase/tests/lote11_inbox_dez.sql`; `scripts/test-inbox.ts` (`npm run test:inbox`, dentro do `npm test`); bloco Lote 11 de `scripts/test-contratos.ts` (inclui o que não pode sumir da Inbox: Pix direto, envio otimista, janela 24h/72h, IA/Humano, "/", template e o player/zoom/PDF do Lote 5); capturas `ONLY=inbox11 node scripts/screenshots.cjs` (`docs/telas/inbox-*.png`, acusa rolagem horizontal).

### Lote 12 do plano de dezembro (03/12/2026, sem migration) — Plano Dezembro concluído (12/12)
- Design system: tokens semânticos claro/escuro em `src/index.css` (`:root` e `.dark`), `tailwind.config.js` com `darkMode: 'class'` e tokens `elevated`/`overlay`; raio 14/10/6 px; paleta oficial do Brandkit v1.0 (cores de apoio #FF3B30 e #00C853 só no escuro). Classes `.surface`, `.tabela-cards` (tabela vira cartões abaixo de 768 px com `data-rotulo`), `pb-safe`, `pt-safe`, `h-dvh-full`.
- Tema: `src/lib/theme.ts` (`useTheme`, chave `sgbh.tema`, Claro/Escuro/Sistema) + script no `<head>` de `index.html` (sem flash) + `src/components/ThemeToggle.tsx` (sidebar, menu da conta e menu Mais do celular). Logo horizontal do Brandkit em `src/components/brand/Logo.tsx` (texto segue o tema; `onDark` no menu lateral).
- Celular: barra inferior `BOTTOM_NAV` em `Layout.tsx` (Conversas, Kanban, Pedidos, Financeiro + Mais), `Sheet` em 100dvh com área segura e `Modal` como folha inferior com a fileira final de botões presa ao rodapé (`[data-modal-corpo]`). `/pedidos` e Pagamentos (Pedidos e Cobranças) em cartões no celular.
- `/pagar/<token>` sempre claro (`viewport.colorScheme = 'light'` + `color-scheme: light` da loja).
- Teste: bloco Lote 12 de `scripts/test-contratos.ts`; capturas `node scripts/screenshots-lote12.cjs` (`docs/telas/lote12/<tela>-<desktop|celular>-<claro|escuro>.png`; acusa rolagem horizontal e botão cortado em 390 e 360 px e lista alvos menores que 40 px).

### Lote Extra 1 (03/12/2026, migration `20261231000033`, aplicada em produção)
- Tabelas novas (RLS ligado, sem política: só service role e funções SECURITY DEFINER): `catalogo_uso` (uso, formato popular, tags, cores em palavras por SKU), `termos_categoria` (termo popular → categoria), `pivos_tecnicos` (alternativa técnica para pequena tiragem), `conversa_produtos` (produtos citados por conversa), `kits_comerciais` + `kits_comerciais_itens` e a view `kits_comerciais_status`. `sinonimos_canonicos` ganhou as ordens 70 a 78.
- Funções: `public.buscar_produto` (embrulho lx1 → `private.buscar_produto_pre_lx1`) devolve também `restricao_uso`, `expresso`, `preco_unitario`, `orientacao_quantidade`, `abaixo_do_minimo`/`alternativa_lote_maior`, `tiragem_vizinha`, `pivos`/`opcoes_do_pivo`, `kits_sugeridos`, `orientacao_sem_produto`, `produtos_na_conversa`, `orientacao_consultiva`. `public.montar_orcamento` (embrulho lx1 → `private.montar_orcamento_pre_lx1`) aceita `unidades` por item e devolve `abaixo_do_pacote`/`aviso_pacote` (grava `orcamento_itens.unidades_cliente`). `oferecer_condicao_especial` devolve `orientacao_sem_margem`. `private.kit_comercial_avaliar(kit)`, `private.traduzir_especificacao` (4 argumentos, material rígido), `private.cliente_chamou_joao(text)`; `agente_entrada` e `agente_contexto` embrulhados (`orientacao_joao`); gatilho `lx1_joao_pausar` em `messages`. Alerta novo `cliente_chamou_joao` (categoria própria, preferência em `app_settings.notificacoes.tipos`, tela Notificações).
- n8n: WF2 nó "Regras Lote Extra 1 (proibido perder venda)" (lê `$('Adaptar contexto')`); `buscar_produto` "Resposta mínima ao agente" com os campos novos (sem `link_produto`).
- Backups `private.bkp_lx1_*`. Teste: `supabase/tests/lote_extra1.sql` e bloco Lote Extra 1 de `scripts/test-contratos.ts`.

### Lote Extra 2 (04/12/2026, migration `20261231000034`, aplicada em produção)
- **`orders`:**
  - Colunas novas `delivery_service` (até 60) e `delivery_origem` (`item|orcamento|checkout|manual|padrao`).
  - `delivery_method` com check `retirada|uber|correios|motoboy`.
  - Etapa nova `pronto_envio` no check de `stage`; `app_settings.kanban.stage_limit_hours.pronto_envio = 48`.
- **Entrega:**
  - `private.pedido_endereco_envio(contact)`, `private.frete_servico_da_descricao(text)` e `private.pedido_entrega_sincronizar(order)`.
  - Gatilhos `order_items_entrega_sync`, `orders_entrega_sync_ins/upd`, `orcamentos_entrega_sync` e `orders_a_pronto_rota` (BEFORE: Pronto ↔ Pronto p/ Envio conforme o método).
  - `public.checkout_definir_frete` embrulha `private.checkout_definir_frete_lx2` (só service role) e grava o método (`correios`, `motoboy` para "entrega gratis", `uber`, `retirada`).
  - `public.pedido_definir_entrega(order, metodo, servico, endereco, rastreio)` (staff), com evento `delivery`.
  - Patches `lx2_envio` (`pedido_definir_subestatus`, `pedido_aviso_montar`) e `lx2_pulado` (`pedido_aviso_resultado`); `pronto_envio` em `orders_bloquear_sem_itens` e `alertas_varredura`.
- **Artes:**
  - `order_art_previews` + `grupo`, `rotulo`, `ordem`, `order_item_id`, `removida_em`, índice `(order_id, grupo, version desc)`.
  - `private.arte_previas_ativas(order)` devolve a última versão de cada grupo não removido.
  - `public.arte_previa_publicar_grupo(order, paginas, original, filename, grupo?, rotulo?, item?)`, `arte_previa_remover(order, grupo)` e `arte_previa_rotular(order, grupo, rotulo, ordem?)`, todas para staff.
  - `checkout_carregar` devolve `previas[]` + `previa` + `artes_pendentes`.
  - `checkout_aprovar_arte(token, versao)` devolve `todas_aprovadas`, `faltam` e `artes`.
- **Valores:**
  - Tabela `pedido_item_valores_log`: ações `editar`, `vincular_sku` e `pedido_rapido`; preço e custo antes/depois, quantidade, motivo e usuário. Só o admin lê.
  - Gatilhos `order_items_valores_guarda` (só o admin muda custo e preço pelo CRM) e `order_items_valores_auditar` (grava o log; preço editado preenche `price_override_reason` e trava o `/pagar`).
  - Patch `lx2_valor_zero` em `orders_bloquear_sem_itens`.
  - `public.pedido_manual_rapido(contact, titulo, valor?, custo?)` (só authenticated + staff), `pedido_item_vincular_sku(item, sku, usar_sugerido?, simular?)` (admin) e `pedido_item_editar_valores(item, preco, custo, motivo?, simular?)` (admin).
- **Front:**
  - `src/lib/orders.ts`: `pronto_envio` em `ORDER_STAGES`, `MetodoEntrega`, `pedidoComEnvio` e `etiquetaEntrega`.
  - `src/features/orders/Entrega.tsx` (`EntregaBadge`, `DadosEnvio`, `textoEnvio`), `PedidoRapido.tsx` (`PedidoRapidoCampos`, `rapidoValido`) e `VincularSku.tsx`.
  - `ArtePreviaCheckout.tsx` (lista de artes, `artesAtivas`) e `OrderDrawer` (topo com etiqueta + Dados para Envio, aba Entrega por RPC, Vincular SKU e margem ao vivo).
  - `/pedidos` com a aba "Pronto p/ Envio" e o resumo "Prontos p/ envio"; `useCreateOrder` com o ramo `rapido`.
- **Loja:** `ecommerce/lib/pagar.ts` (`Previa`, `artesDoPedido`) e `components/pagar/PreviaArte.tsx` ("Arte X de Y", aprovação por arte).
- **Edge Function:** `checkout-dados` assina todas as artes.
- **Teste:** `supabase/tests/lote_extra2.sql`, bloco Lote Extra 2 de `scripts/test-contratos.ts` e capturas `scripts/screenshots-lote-extra2.cjs` (`docs/telas/lote-extra2/`).

### Lote Final (04/12/2026, migrations `20261231000035` e `20261231000036`, aplicadas em produção)
- **Funções novas:** `private.nome_humano(text)`, `private.saudacao_corrigir(texto, nome)`, `private.saida_abertura_limpar(conversa, texto)`, `private.brl_milhar(numeric)`, `private.resumo_diario_texto(jsonb, text)`, `private.resumo_diario_enviar()` e `public.painel_ultimas_24h()` (dono ou servidor; leads, links, criados, pagos, conversão, receita, lucro bruto e líquido, `pronto_rodar`, `pronto_retirada(_parados)`, `pronto_envio(_parados)`).
- **Embrulhos (`private.*_pre_lf`):** `agente_contexto` (nome limpo, `campanha.texto`, `abertura`), `pedido_aviso_montar` e `pix_direto_mensagem` (saudação corrigida), `agente_saida_segura` (abertura humanizada, `soft_only`).
- **Alteradas:** `agente_pode_enviar_rodada` (rajada), `private.agente_reprocessar_conversa` (`reprocessar_dispensado`), `private.agente_alertar_lenta` (180 s), `private.agente_silencio_vigiar` (`lead_sem_resposta`, sem falso positivo), `private.fu_nome` (usa `nome_humano`).
- **Cron:** `resumo-diario` às 08h30 de Brasília (inclui a Conversions API); `meta-relatorio-diario` removido; `black-friday-encerrar` mantido.
- **RLS:** `checkout_combinacoes`, `kits_agregados`, `kits_agregados_componentes`, `numeros_teste`, `produto_acabamentos` com `<tabela>_ler` (staff) e `_inserir/_alterar/_apagar` (admin).
- **Edge Functions:** `proativo-enviar` (vocativo "tudo bem" e bloqueio do mesmo texto em 10 min, `_shared/proativo.ts`: `parametrosTemplate`, `corpoTemplate`); `_shared/alertas.ts` (`resumo_diario`), republicado em `alertas-enviar` e nas funções que o importam.
- **Front:** card "Últimas 24 h" no topo do Painel (`Ultimas24h` em `src/pages/Dashboard.tsx`, `usePainelUltimas24h` em `src/hooks/painel.ts`, atualiza a cada 5 min).
- **n8n:** WF2 nó "Regras Prompt 3 (arte, abertura, convite)" com a abertura humana do Lote Final (sobrepõe a abertura antiga de "Montar prompt" e a campanha por extenso de "Prompt consolidado").
- **Teste:** `supabase/tests/lote_final.sql`, bloco Lote Final de `scripts/test-contratos.ts`, `scripts/test-proativo.ts` e `scripts/test-alertas.ts`.

### Campanha de Dezembro (04/12/2026, migration `20261231000037`)
- **Tabelas:** `kits_comerciais` + `preco_promocional`, `promo_inicio`, `promo_fim`, `campanha`, `descricao_cliente`; `anuncios_produtos` + `campanha`, `criativo`, `kit_ids`, `skus_oferta`, `abertura`, `regras` (índice único parcial `campanha, criativo`; check `anuncios_produtos_alvo_check`); `orcamentos.kit_promocional_id`.
- **Funções novas:** `private.kit_promocional_linhas`, `private.kit_promocional_aplicar` (preço do kit com `validar_margem`), `private.anuncio_texto_precos` (marcadores `{kit:slug}` e `{sku:SKU}`), `private.oferta_anuncio`.
- **Embrulhos (`private.*_pre_dez26`):** `montar_orcamento` (kit promocional, chave `kit_promocional` na resposta) e `agente_contexto` (chave `oferta_anuncio`).
- **n8n:** WF2 nó "Regra oferta do anúncio (dez26)".
- **Teste:** `supabase/tests/campanha_dezembro_kits.sql`.

### Auditoria da Laura (04/12/2026, migration `20261231000038`)
- **Config:** `agente_config.historico_mensagens` = 20.
- **Funções novas (schema `private`, sem acesso de anon/authenticated):** `agente_historico_janela` (histórico sempre com as 4 últimas da Laura), `msg_cumprimento`, `agente_memoria(conversa, ate)`, `saida_resaudacao_limpar`, `prazo_urgente_alertar`.
- **Alterada:** `private.msg_recusa_forte` (sem falso positivo em pergunta, "agora não tenho", "depois" no meio da frase).
- **Embrulhos (`private.*_pre_aud`):** `agente_contexto` (histórico novo e chave `memoria`; `abertura.primeira_resposta = false` quando já respondeu) e `agente_saida_segura` (re-saudação removida, motivo `resaudacao_removida`, log `saida_resaudacao_removida`; alerta `prazo_urgente`).
- **Alerta novo:** `prazo_urgente` (alta, chave por conversa e dia; cai na categoria `atencao_agente` das preferências).
- **n8n:** WF2 versão `0dc1b5e1`: "Adaptar contexto" usa `memoria`; nó novo "Regra saudação e conflitos (auditoria)" antes de "Regra oferta do anúncio (dez26)".
- **Teste:** `supabase/tests/auditoria_laura.sql` e bloco da auditoria em `scripts/test-contratos.ts`.

## Catálogo oficial em PDF (05/12/2026)
- **Arquivo:** `public/catalogo/Catalogo_Sua_Grafica_BH.pdf` (gerador `scripts/catalogo/gerar-catalogo-pdf.cjs`), público em https://bhlosshvwmlyzhbghsrc.supabase.co/storage/v1/object/public/catalogo/Catalogo_Sua_Grafica_BH.pdf. `app_settings.catalogo` guarda arquivo, SHA-256, tamanho, páginas, produtos com foto, versão e legenda. Versão 2 (05/12/2026): 28 páginas, 144 produtos com foto real em grade de cards; curadoria em `scripts/catalogo/vitrine.json` (capa em `fotos.json`). Versão 2.1 (mesmo dia, `versao` 3): 3 ajustes de foto e texto (ver progresso.md).
- **Tabela:** `catalogo_envios` (RLS: leitura para a equipe; escrita só pelas funções). Funções `catalogo_envio_reservar` e `catalogo_envio_concluir` (só service role); detectores `private.msg_pede_catalogo_explicito`, `private.msg_pergunta_aberta_produtos`, `private.msg_cliente_irritado`, `private.msg_pede_parar`, `private.msg_desistencia_educada`.
- **Edge:** `catalogo-enviar` (Laura e modo `publicar` com hash), `whatsapp-send` modo `catalogo: true` (Inbox), `_shared/catalogo.ts`; bucket `catalogo` em `BUCKETS_PERMITIDOS`.
- **Tela:** botão Catálogo na barra de ações da conversa (`CatalogoBotao.tsx`).
- **n8n:** ferramenta `enviar_catalogo_pdf` (WF2) -> despachar -> `catalogo-enviar`; regra "Regra catálogo em PDF".
- **Teste:** `supabase/tests/catalogo_pdf.sql` e bloco do catálogo em `scripts/test-contratos.ts`.

## Orçamento comparativo (05/12/2026, migrations `20261231000042` e `20261231000043`)
- **Colunas:** `orcamentos.modo` (`padrao` | `comparativo`), `orcamentos.comparativo_enviado_em`.
- **Tabela:** `orcamento_cenarios` (RLS `orcamento_cenarios_ler` para a equipe; sem escrita direta). Separada de `orcamento_opcoes` (econômica/intermediária/premium da Etapa 7B), que segue intacta.
- **Funções novas:** `private.orcamento_cenario_calcular`, `orcamento_comparativo_salvar`, `orcamento_comparativo_escolher`, `orcamento_cenario_previa` (equipe), `orcamento_comparativo_faixas` (invoker).
- **Embrulhos (`*_pre_comp`):** `orcamento_link_permitido`, `preparar_link_pagamento`, `orcamento_documento`, `orcamento_marcar_enviado`; `orcamento_validar_margem` e `private.orcamentos_validar` com ramo comparativo; `private.cerebro_recalcular` ignora comparativo.
- **Edge:** `orcamento-pdf` e `_shared/orcamento-html.ts` (`orcamentoComparativoHtml`, `AVISO_COMPARATIVO`).
- **Front:** `src/features/orders/ComparativoEditor.tsx`, `OrcamentosTab.tsx` (`CenariosComparativo`), `EnviarPdfDialog.tsx` (`legendaComparativo`), `src/hooks/orcamentos.ts` (`useCenariosComparativos`, `useCenarioPrevia`, `useSalvarComparativo`, `useEscolherCenario`), `src/lib/orcamentos.ts` (`faixaComparativo`, `agruparCenarios`).
- **n8n:** WF2 nó "Regra fallback comercial (fora do catálogo)".
- **Teste:** `supabase/tests/orcamento_comparativo.sql`, `scripts/test-orcamento.ts` (comparativo + regressão do padrão) e bloco do comparativo em `scripts/test-contratos.ts`.

## Retorno combinado (06/12/2026)
Tabela `retornos_agendados`; regra `RETORNO` em `followup_regras` (família cadência do WF6); funções `private.retorno_extrair_data`, `private.retorno_criar`, `private.retorno_auto_trg` (gatilho `messages_retorno_auto`), `private.retorno_sync_fila`, `private.followup_montar_retorno`; RPCs `retorno_agendar`, `retorno_cancelar`, `agente_agendar_retorno`; alerta `retorno_combinado`; template Meta `retorno_combinado` (UTILITY). Front: `src/features/inbox/RetornoBotao.tsx` (barra de ações do `ChatPanel`). Detalhes em `docs/agente/progresso.md`.

- **Trava de valor (08/12/2026):** `orcamento_valor_confirmado` (banco) barra PDF e link quando o total do orçamento não é um dos valores oferecidos antes da escolha do cliente, ou quando o cliente não confirmou o valor citado. Migration `20261231000045`.

## Lote 1 da auditoria (11/12/2026, migrations `20261231000050` e `20261231000051`)
- `public.checkout_link_garantir(order, modo)` (service role): garante link ativo de 48 h pelo mesmo valor; usado por `checkout_carregar_base` e `checkout-mp-processar`. `private.checkout_trava_lucro` e `private.checkout_modo_atual` auxiliam.
- `private.saida_travas_pagamento(conv, texto)`: travas de pagamento/frete da saída da Laura, chamadas por `public.agente_saida_segura` (corpo antigo em `private.agente_saida_segura_pre_l1`). Log `saida_trava_pagamento` em `agent_logs`.
- `agente_contexto.pagamento_oficial` (chave Pix, titular, regras). Conhecimento `pagamento-100-antecipado`.
- Gatilho `orders_orcamento_rascunho_pago` (`private.orcamento_rascunho_pago_sincronizar`); `precos_praticados_sincronizar` ignora item sem SKU.
- Front: `MOTIVOS_PERDA_MANUAIS` em `src/lib/orcamentos.ts`; tela "expirado" do `/pagar` em `ecommerce/components/pagar/Estados.tsx`.

## Lote 2 da auditoria (11/12/2026, migration `20261231000052`)
- Reação e rajada:
  - `private.l2_tipo_processavel` (texto, áudio, imagem, documento) usado por `agente_debounce`, `agente_pode_enviar_rodada` e `private.agente_rodada_reprocessar`;
  - sobrecarga `agente_pode_enviar_rodada(conv, msg, p_texto)` (`rajada_pergunta_pulada`), chamada pelo WF1.
- Saída: `public.agente_saida_segura` agora envolve `private.agente_saida_segura_pre_l2` (que envolve a do Lote 1).
  - Novos motivos: `promessa:a_confirmar`, `prazo:sku_fora_do_pedido`, `preco:soma_avulsa_do_kit`, com `orientacao`.
  - Valores liberados por `private.l2_valores_extra` (kits promocionais e ofertas de anúncio).
  - Frase neutra em `private.l2_frase_neutra`. Log `saida_trava_l2`.
- Contexto: `agente_contexto` (corpo antigo em `private.agente_contexto_pre_l2`) ganhou `orientacao_humana` (`private.l2_orientacao_humana`) e `nota_fiscal`.
  - `collected_data.dono_editou_pedido_em` é gravado pelo gatilho `l2_pedido_editado` (`order_items`, `orcamento_itens`).
- Valor: `private.valor_oferecido_conferir` compara item a item e ignora ofertas superadas por humano ou edição.
- Arte: `arte_sem_pagamento_abrir` (corpo antigo em `private.arte_sem_pagamento_abrir_pre_l2`) devolve `confirmar_pedido_primeiro` sem a concordância do cliente.
- Kit e anúncio:
  - `buscar_produto` (corpo antigo em `private.buscar_produto_pre_l2`) devolve `kit_promocional`;
  - `public.anuncios_orfaos(p_dias)` (equipe);
  - `private.anuncio_orfao_vigiar` com o cron `anuncio-orfao-vigiar` (alerta `anuncio_orfao`).
- Catálogo de despedida: tabela `catalogo_despedida_fila`, gatilho `l2_catalogo_despedida` em `messages`, `catalogo_despedida_pendentes`, `catalogo_despedida_reservar`, cron `catalogo-despedida`, que chama `catalogo-enviar?modo=fila`.
- Follow-up: `private.rec_produto` (corpo antigo em `private.rec_produto_pre_l2`) e `followup_montar_rec` sem "você" solto.
- Edge: `produto-fotos` e `produto-opcoes` só mandam a foto própria do SKU (senão `sem_foto` / texto).
- Lote 7 (12/12/2026): fotos por SKU em degraus via `foto_opcao_candidatas` (1: foto própria em `produto_fotos` ou na ficha `loja_fichas` do SKU; 2: outro tamanho do mesmo produto, ilustrativa; 3: `sem_foto`), `_shared/foto-opcao.ts` e `tituloOpcao` no título da opção. Nunca foto de grupo genérico. Detalhes em `docs/agente/progresso.md`.
- n8n:
  - WF2: nó "Regras Lote 2 (dez26)" entre "Regra fechamento híbrido" e "Regra opções do fornecedor e manobras (Lote 4)"; a repetição usa a `orientacao` da trava;
  - WF1: "Ainda pode responder?" manda `p_texto`.
- Conhecimento: `substituicoes-ageis-prazo`, `nota-fiscal-antes-depois-pagamento`.
- Front: Catálogo > Fotos mostra "SKU sem foto própria".

## 11/12/2026: Lote 3 da auditoria (mapa)
- **Banco:** `catalogo.nome_comercial`/`tamanho_comercial`; `private.l3_trava_especificacao`; `private.pedido_previsao`; `orcamentos.pdf_entradas_hash`; `public.orcamento_pdf_situacao`; `orcamento_documento` e `pagamento_pos_reservar_msg` embrulhados (`*_pre_l3`).
- **Front:** `src/lib/templates-oficiais.ts`, `src/lib/midia-normalizar.ts`, `src/lib/aviso-operacional.ts`, `ecommerce/components/pagar/RecusaCartao.tsx`, `useOrdersEncerrados`, aba Orçamentos (Regerar PDF), Campanhas (anúncios órfãos).
- **Functions:** `_shared/templates.ts`, `_shared/checkout.ts`, `checkout-dados`, `checkout-mp-processar`, `whatsapp-send`, `whatsapp-webhook` (parse), `orcamento-pdf`, `cliente-pago-avisar`.
- **n8n:** WF2 (Regras Lote 3), WF5/WF6/WF8/WF9 com retry.

## 12/12/2026: Lote 4 da auditoria (mapa)
- **Banco:** `followup_regras` `AQUECE_2M`/`BOM_DIA_9H`; `private.fu_agendar_aquece`, `fu_agendar_bomdia`, `followup_reservar_aquece`, `followup_montar_aquece`, `proativas_hoje_total`; `followup_reservar`/`followup_montar` embrulhados (`*_pre_l4`); `public.reativa3_preparar`; `public.reativacao_perder_3d_executar` (cron `reativacao-perder-3d`); `politica_desconto` degrau 4 `REATIVA_3`; `orders.reativa3_em/reativa3_aplicada_em/reativa3_valida_ate`; motivo de perda `sem_resposta_reativacao`.
- **Front:** `src/features/orders/ReativarAguardoTres.tsx` (aba "Pagamentos em aguardo (3%)" em `ReativarClientes.tsx`).
- **n8n / Functions:** sem mudanças.

## 12/12/2026: Lote 5 da auditoria (mapa)
- **Banco (Laura):** `private.l5_promete_encaixe`, `l5_motivo_encaixe`, `l5_conversa_luto`; `agente_saida_segura`, `agente_chamar_dono` (4 e 3 args), `catalogo_despedida_reservar` e `catalogo_envio_reservar` embrulhados (`*_pre_l5`); `prazo_urgente_alertar` informativo.
- **Banco (financeiro):** `financeiro_lancamentos.competencia`, tipo `retirada_socio`, `financeiro_lancamentos_log`, `private.financeiro_agregado`, `public.financeiro_resumo(p_de, p_ate, p_base)` (a de 2 argumentos chama a nova em competência).
- **Front:** `src/pages/Financeiro.tsx`, `src/features/dashboard/ResultadoDoMes.tsx`.
- **n8n:** WF2, nó `Regras Lote 5 (dez26)`.

## Lote 6 (12/12/2026): funil da loja e aba E-commerce
- Tabela `loja_eventos` (RLS, só equipe lê), RPCs `loja_evento_registrar` (anon) e `ecommerce_resumo` (equipe), gatilhos `orders_zz_loja_evento_purchase` e `orders_loja_evento_teste`.
- Tela `/ecommerce` (`src/pages/Ecommerce.tsx`, `src/hooks/ecommerce.ts`); rota da loja `ecommerce/app/api/v1/loja-eventos`; registro em `ecommerce/lib/meta.ts` (`rastrear`).
- `loja-arquivo` aceita `site` e `ecommerce`; `private.contato_bloqueado_proativo` e `public.followup_reservar` pulam conversa de luto.

## Prospecção de eventos (13/12/2026)
Rota `/prospeccao` (menu Prospecção). Tabelas `prospeccao_eventos`, `prospeccao_expositores`, `prospeccao_ligacoes` (RLS equipe); RPCs `prospeccao_*`; Edge Function `prospeccao-disparar`; workflows `GBH | PROSP-1` e `GBH | PROSP-2` (`n8n/`). Zero envio automático de WhatsApp. Detalhes em `docs/agente/prospeccao-eventos.md`.

Prospecção automática (13/12/2026): migration 066 (`extracao_tentativas`, `extracao_ultima_em`, `aprovacao_automatica`, `app_settings.prospeccao`, RPCs `prospeccao_auto_aprovar`, `prospeccao_config_ler/salvar`, `prospeccao_evento_url_salvar`); radar diário às 6h e aprovação com teto diário, painel de automação na aba Eventos.

Prospecção de 1 clique (13/12/2026): tabela `prospeccao_disparos`, RPCs `prospeccao_disparo_*` e `prospeccao_optout_botao`, template `prospeccao_evento_b2b`, ação `prospectar_whatsapp` em `prospeccao-disparar`, botão "Não tenho interesse" no `whatsapp-webhook` e nó de regras no WF2. Travas e detalhes em `docs/agente/prospeccao-eventos.md`.

Disparo automático (13/12/2026, migration 067): função `prospeccao-auto` (cron `prospeccao-disparo-automatico`), `_shared/prospeccao-envio.ts` (envio único), RPCs `prospeccao_auto_proximo`, `prospeccao_expositor_invalido`, `prospeccao_circuito_abrir` e `private.prospeccao_celular_valido/horario_comercial/estoque_celular/circuito_avaliar`; `prospeccao_config_salvar` com 4 parâmetros; painel de automação em `src/pages/Prospeccao.tsx`.

## Busca de acabamento composto e anúncios órfãos (13/12/2026, migration 068)
- `acabamento_tags.regex` consome a palavra inteira; `sinonimos_canonicos` 70 a 75 normalizam hot stamping, verniz localizado, laminação fosca/brilho e soft touch; `private.busca_exoticos(acab)` é a lista de materiais exóticos usada por `buscar_produto_base` (libera o acabamento pedido); `catalogo_acabamento_atualizar` lê também `descricao` e `nome_comercial`.
- `anuncios_orfaos(p_dias)` devolve `titulo` e `nome_meta` (via `private.anuncio_titulo` e `ad_entities`); a tela Campanhas (`AnunciosOrfaos`) exibe o título ao lado do ID e o alerta `anuncio_orfao` também.
- Anúncios de hot stamping (2), retrovisor e crachá antigo mapeados em `anuncios_produtos` (campanha `permanente`); os dois anúncios de cartão genérico seguem sem mapeamento até decisão do dono.


## Pix só pelo link /pagar e antifraude do cartão (14/12/2026)
- Laura nunca envia chave Pix manual: contexto sem `chave_pix` (`pagamento_oficial.pix_via = link_pagar`), trava de saída `pagamento:pix_chave_manual` em `private.saida_travas_pagamento` (migration 070) e regra no nó `Regra saudação e conflitos (auditoria)` do WF2. Dificuldade com o link chama `chamar_dono`.
- `/pagar`: `SITE.razaoSocial` + CNPJ no bloco de confiança e no aviso do favorecido ao gerar o Pix.
- Cartão: `ecommerce/lib/pagar.ts` (`carregarSeguranca`, `lerDeviceId`), `three_d_secure_mode: optional` + `desafio_3ds` em `checkout-mp-processar`, `additional_info.payer.address` em `_shared/checkout.ts`, eventos `cartao_*` com bandeira, emissor, parcelas, 3DS e device. Teste: `supabase/tests/pix_so_pelo_link.sql` e `scripts/test-checkout.ts`.
- Botão "Pix direto" (Inbox e detalhe do pedido): `pix_direto_mensagem` devolve `link` (`/pagar/<token>`) e o texto com a razão social do favorecido; o front (`EnviarLinkPix` em `PixDireto.tsx`) nunca envia chave Pix solta (migration 071, teste `supabase/tests/pix_direto_link.sql`).


## Auditoria dos 6 casos da Laura (16/12/2026)
Migration 075: `private.laura_auditoria_motivos` (camada nova de `agente_saida_segura`, só acrescenta motivos), `public.verificar_frete_conversa` (frete olhando o pedido da conversa) e vigia de silêncio que ignora a frase neutra. `produto-opcoes` devolve `fotos_enviadas`. Detalhes em `docs/agente/progresso.md`.


## Lote B (16/12/2026): reativação com link renovado, 3% visível e falha assíncrona da prospecção
- Todo envio de reativação ou follow-up com link `/pagar` renova o link no banco antes: `public.link_pagar_renovar_para_envio` (front, `src/lib/linkPagar.ts`), `reativa3_preparar` e `followup_montar`. As listas `pagamentos_pendentes_reativar_listar` e `reativar_hoje_listar` montam o link pelo `checkout_token` quando `payment_link` está vazio.
- `/pagar` no celular mostra valor original, desconto (% e R$) e total no card principal (`ecommerce/components/pagar/CheckoutCliente.tsx`).
- Prospecção: `prospeccao_disparos.status` ganhou `falhou` (+ `erro_codigo`, `falhou_em`); `prospeccao_disparo_falha_meta` é chamada pelo `whatsapp-webhook` quando a Meta recusa depois do envio; a vaga do dia só conta `enviado` (ou `reservado` recente).

## Lote C (16/12/2026): fila "Ligar agora" e "Calcular frete" na conversa
- **Fila** (`/ligar-agora`, `src/pages/LigarAgora.tsx`): `public.ligar_agora_listar()` (SECURITY DEFINER, só staff) devolve 1 linha por contato nas categorias `aguardando_pagamento` (1), `parado_arte` (2, padrão Duarte) e `orcamento_quente` (3), com higiene no banco (pago, perdido, opt-out, luto, cliente que encerrou, contato manual nas últimas 4 h, itens já tratados). `public.ligar_agora_registrar(order, categoria, acao, horas, nota)` grava em `ligacao_fila_acoes` (`ligou_retornar` com adiamento de 1 a 168 h, `reativado` 48 h, `descartado` permanente). Migrations `20261231000079`, `080`, `081`; teste `supabase/tests/lote_c_fila_ligar_agora.sql`. A fila não envia mensagem nem toca no WF2.
- **Frete manual** (`src/features/inbox/FreteBotao.tsx`, `src/lib/freteManual.ts`): `public.frete_manual_contexto(conversa)` (CEP, valor, itens e embalagem do orçamento ativo, sem custo) e Edge Function `frete-manual` (JWT + `profiles`; `verificar_frete_conversa` + SuperFrete, sem token vira "a confirmar"). Card para print e "Copiar resumo".

## Lote D (16/12/2026): convite de avaliação no Google 7 dias após a entrega (migration 082)
- **Tabela** `avaliacao_google_convites` (RLS só equipe lê; escrita só service role): um convite por cliente para sempre, chave `telefone_chave` UNIQUE sem o 9º dígito (trigger). Status `reservado`, `enviado`, `falha_recuperavel`, `desistido`.
- **Configuração** `app_settings.avaliacao_google` (`ligado`, `link`, `link_confirmado`, `template`, `dias_apos_entrega` 7, `janela_max_dias` 30, `por_rodada` 5, `limite_dia` 30). Nasce desligada; o link oficial só vale com `link_confirmado = true`. O link nunca fica no código.
- **Funções:** `private.avaliacao_chave`, `private.avaliacao_bloqueio(order, agora, retentativa)`, `private.avaliacao_msg_problema`, e (só service role) `avaliacao_google_proximo`, `avaliacao_google_confirmar`, `avaliacao_google_falhar`.
- **Edge Function** `avaliacao-google` (sem JWT, `x-cron-secret`) + cron `avaliacao-google-disparo` (`*/15 12-20 * * 1-6` UTC, seg a sáb 9h às 18h de Brasília). Template `avaliacao_google_pos_entrega` (UTILITY, só APPROVED). Não toca o n8n nem a regra `POS_ENTREGA`.
- Teste: `supabase/tests/lote_d_avaliacao_google.sql`. Detalhes em `docs/agente/progresso.md`.

## Felicitação de fim de ano 2026 e limpeza do recesso (18/12/2026, migration 085)
- **Tabela** `felicitacao_fim_ano_envios` (RLS só equipe lê; escrita só service role): 1 envio por telefone para sempre (`telefone_chave` UNIQUE, 9º dígito unificado por trigger).
- **Configuração** `app_settings.felicitacao_fim_ano_2026` (`ligado`, `template`, `data`, `hora_inicio`, `hora_fim`, `por_minuto`, `limite_total`, `exigir_optin`). `ligado = false` é o desligamento rápido.
- **Funções:** `private.felicitacao_candidatos`, `private.felicitacao_bloqueio`, `public.felicitacao_proximo/confirmar/falhar` (só service role) e `private.recesso_limpar` (desativa `empresa-recesso-fim-de-ano-2026` a partir de 04/01/2027 e remove os próprios agendamentos).
- **Edge Function** `felicitacao-fim-de-ano` (sem JWT, `x-cron-secret`) + crons `felicitacao-fim-de-ano-2026` (`* 19-20 23 12 *` UTC) e `recesso-fim-de-ano-limpeza` (`10 3 * * *` UTC). Template `felicitacao_fim_de_ano_2026` (MARKETING) na lista oficial.
- Teste: `supabase/tests/felicitacao_fim_de_ano_e_recesso.sql`. Detalhes em `docs/agente/progresso.md`.
- **Ajustes (migration 086):** `private.felicitacao_bloqueio` sem filtro de reclamação/`needs_human` (47 elegíveis em 18/12); `exigir_optin` segue false.

## Conversão do site e excelência do /pagar, PR 1 de 3 (19/12/2026, puro Frontend)
- **Loja pública (`ecommerce/`):** `app/page.tsx` sem `FiltrosBarra`, com 8 atalhos campeões, vitrines "Mais vendidos em BH" e "Destaques da gráfica" curadas com opções coloridas e link direto `sku_slug` (`ProdutoCard.tsx`, `lib/vitrine.ts` ganhou `campanhaLoja()`, `ehPretoEBranco()`, `ehColorido()`). `app/produto/[slug]/page.tsx` com regex SEO `/\s+/g`, `CompreJunto` coerente e aba "Arquivo e arte" alinhada a `loja_campanha()`. `Configurador.tsx`, `CompreJunto.tsx` e `app/carrinho/CarrinhoCliente.tsx` sem bloqueio de `ModalWhatsApp`, preço da arte dinâmico via campanha/cotação, badge "Melhor custo-benefício", retirada Praça Sete + frete grátis 7 bairros no passo 3, CTA "Orçar este item no WhatsApp" e barra sticky mobile controlada por `IntersectionObserver`. `Consentimento.tsx` compacto sem cobrir `WhatsAppButton.tsx` (agora sem `document.title` obsoleto) e `Header.tsx`/`BuscaHeader.tsx` mais enxutos no celular.
- **Checkout `/pagar/[token]` (`ecommerce/components/pagar/`):** `PagamentoPix.tsx` mobile-first (favorecido MEI acima do botão verde "Copiar código Pix", feedback persistente, `textarea` 4 linhas e QR recolhido no celular / ao lado no desktop); `CheckoutCliente.tsx` com `IntersectionObserver` em `#pagamento` e estado `pixGerado` encerrando o botão sticky duplicado, resumo mobile com entrega e 2x sem juros, aviso único de marca d'água em múltiplas artes e `MicroSeloConfianca`; `Linha.tsx` sem `truncate`; `Resumo.tsx` tratando `frete.aplicativo` e `parcelas[1]?.valor`; `Confirmado.tsx` lendo `artesDoPedido(c)` (arte já aprovada vs. prévia pendente inline vs. envio), recibo com entrega, linha do tempo 4 passos, horário comercial e CTA WhatsApp com `min-h-14 py-3`; `DadosNota.tsx` destacando campos faltantes; `PreviaArte.tsx` polida; `RecusaCartao.tsx` com dica de cartão virtual + WhatsApp; `PagamentoCartao.tsx` só com skeleton visual defensivo (lógica de pagamento, 3DS e `device_id` intactos).

## Direção de arte da loja pública e `/pagar` (19/12/2026, puro Frontend)
- **Regra permanente de design (`ecommerce/`):** visual de grande e-commerce gráfico real (foto real do produto como protagonista, tipografia limpa, grid com divisores sutis, cantos `rounded-lg`, zero quadradinhos rosa pastel com ícones decorativos, zero pílulas coloridas excessivas e magenta reservado para CTAs principais, seleções ativas e detalhes estratégicos).
- **Home (`app/page.tsx`):** os 8 atalhos campeões usam fotos reais de SKUs coloridos do catálogo (com fallback na árvore `arvore()`); barra de vantagens transformada em faixa editorial de 4 colunas com divisores de 1px sem ícones decorativos; `CobrimosBanner`, `SelosSeguranca`, `ProdutoCard` e `ModeloCard` sóbrios e com foto protagonista.
- **Varredura em toda `ecommerce/`:** removidos blocos estilo template SaaS/IA em Produto, Carrinho, Checkout, Categorias, Departamentos, Blog, Ajuda e `/pagar` (preservando 100% dos contratos em `scripts/test-contratos.ts`, zero "loja" em `/pagar` e 100% intactos pagamento/3DS/`device_id`).

