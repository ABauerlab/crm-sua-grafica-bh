# CRM Sua Gráfica BH

CRM de atendimento via WhatsApp (API oficial WhatsApp Cloud / Meta) para a Sua Gráfica BH. Interface 100% em português do Brasil.

## Regras do agente de IA (ler antes de qualquer tarefa)
Antes de qualquer tarefa, leia `docs/agente/00-contexto.md`, `docs/agente/progresso.md` e `docs/agente/mapa-crm.md`. Mais detalhes em `AGENTS.md`.

Antes de qualquer tarefa, leia `docs/agente/00-contexto.md`, `docs/agente/progresso.md` e `docs/agente/mapa-crm.md`.

### Regras fixas
- O preço que vale é o da **planilha oficial de preços de venda**, aplicado por `calcular_preco` com as travas de lucro (custo x 1,5, lucro bruto mínimo de R$ 65 por pedido e nunca prejuízo). A pesquisa de mercado foi desligada em 09/11/2026 (decisão do dono).
- Nunca vender abaixo do piso nem com prejuízo.
- O modelo de IA nunca calcula preço, prazo, frete nem desconto.
- Segredos nunca ficam no repositório, no front nem em logs.
- A tabela e o custo do fornecedor nunca vão ao repositório nem ficam visíveis ao cliente.
- O SKU da planilha de venda é PÚBLICO na loja desde 10/11/2026 (decisão do dono: aparece como "Ref. / SKU" nos cards e no produto; é o único dado interno liberado; desde 03/12/2026, Lote 8, também aparece como "Ref./SKU" em cada linha do PDF do orçamento). Custo, piso, margem e a tabela do fornecedor continuam fechados. A Laura segue sem citar SKU até o dono decidir o contrário.
- O endereço da fábrica do fornecedor nunca é citado. O endereço do balcão de retirada (Rua Rio de Janeiro, 462, sala 2217, Edifício Helena Passig, Praça Sete) é PÚBLICO desde 09/11/2026 (decisão do dono): aparece no site e pode ser informado ao cliente, sempre como ponto de retirada agendada de materiais prontos (não é loja). A Laura não cita SKU até o dono decidir (o SKU da planilha de venda é público só na loja).
- Workflows do n8n sempre são criados pelo MCP do n8n, na pasta `Sua Gráfica BH`, com nome `GBH | ...`, e ficam DESATIVADOS até a Etapa 8.

### Fluxo de trabalho
- Uma branch e um PR por etapa. Nunca faça commit direto na `main`, porque cada merge publica o CRM em produção.
- **Autorização do dono (09/11/2026):** com typecheck, testes e build verdes, o agente pode mesclar o próprio PR sem pedir de novo.
- Migrations devem ser aditivas e idempotentes.
- Rode os testes antes do PR.
- Ao terminar, atualize `docs/agente/progresso.md` e `docs/agente/mapa-crm.md`.
- Depois pare sem avançar para a próxima etapa.

### Passagem de bastão
Se a sessão acabar no meio de uma etapa, registre em `docs/agente/progresso.md`, na seção `Em andamento`, o que foi feito, o que falta, a branch e os arquivos tocados, e faça commit na branch.

## Arquitetura

- **Front** (`src/`): Vite + React + TypeScript + Tailwind v3 + componentes estilo shadcn/ui (`src/components/ui`) + React Router + TanStack Query.
- **Backend**: Supabase (Auth, Postgres, Realtime, Edge Functions Deno). Projeto ref `bhlosshvwmlyzhbghsrc`.
- O front só fala com o Supabase (chave publicável + JWT do atendente, protegido por RLS). **Toda chamada à API do WhatsApp acontece apenas nas Edge Functions.**

```
src/
  auth/        AuthProvider (sessão + profile)
  components/  Layout, componentes ui/ (button, input, select, switch...)
  features/inbox/  ConversationList, ChatPanel, ContactPanel, TemplatePicker
  hooks/queries.ts queries + useRealtimeSync (postgres_changes -> invalida cache)
  lib/         supabase.ts, api.ts (invoke de functions), format.ts, types.ts
  pages/       Login, ResetPassword, Dashboard (Painel), Kanban, Inbox, Contacts, Templates, Settings, Team, Legal (/privacidade, /termos, /exclusao-de-dados)
supabase/
  migrations/  SQL versionado (ordem pelo prefixo de data)
  functions/   whatsapp-webhook, whatsapp-send, whatsapp-sync-templates, admin-create-agent, _shared/
scripts/test-webhook.ts   testes de assinatura/parsing (Node)
scripts/test-rules.ts     testes de regras de preço, transições do kanban e bloqueio de login (Node)
scripts/screenshots.cjs   gera docs/telas com o Supabase simulado (Playwright)
n8n/                      workflows GBH exportados do MCP do n8n, sem credenciais (ver docs/n8n-mapa.md)
infra/                    SearXNG e leitor Playwright para a pesquisa de preço (ver docs/agente/infra-busca.md)
```

### Banco
`profiles`, `contacts`, `conversations` (uma por contato, `unique(contact_id)`), `messages`, `templates_cache`. RLS ativo em todas; acesso só para quem existe em `profiles` (`private.is_staff()` / `private.is_admin()`, schema `private` para não expor via RPC). `messages` e `templates_cache` são somente leitura para o front; a escrita é feita pelas Edge Functions (service role). Mensagens recebidas entram por `public.ingest_inbound_message` (atômica, idempotente por `wa_message_id`, executável só por `service_role`). Realtime habilitado em `messages` e `conversations`.

Consentimento de promoções: `contacts.marketing_consent` (`none` | `opted_in` | `opted_out`) com `marketing_consent_at` e `marketing_consent_source`. O webhook marca `opted_out` quando o cliente responde PARAR (ver `isOptOutMessage` em `_shared/parse.ts`) e `whatsapp-send` recusa templates de categoria MARKETING para quem não está `opted_in` (templates de utilidade seguem livres). Ao receber PARAR, o webhook também envia uma confirmação (`_shared/optout.ts`). `marketing_suppressions` guarda o telefone de quem pediu para parar e foi excluído (admin exclui pelo painel do contato). `templates_cache.has_opt_out_button` indica template de marketing com botão de resposta rápida "Parar promoções".

Pedidos: `orders` (etapa, pagamento, arte, entrega), `order_items`, `order_events` (histórico), `order_files` (bucket privado `order-files`) e a view `order_financials` (total, custo, impostos, taxa e lucro líquido calculados no banco). Triggers bloqueiam mover para Pago sem pagamento confirmado e para Produção sem arte aprovada. `app_settings` guarda os parâmetros de preço (`pricing`), limites por etapa (`kanban`) e o e-mail do dono (`owner`), que `private.is_staff()` exige. Origem do anúncio: `contacts.first_referral` e `conversations.last_referral`, gravados pelo webhook.

Parte 2: `conversations` ganhou `needs_human`, `summary`, `collected_data`, `labels`, `ad_window_until` (72 h para anúncio) e usa `ai_handled` como chave IA/humano; `conversation_notes` (notas internas), `quick_replies`, `tasks`, `catalogo` (antiga `products`; `products` e `products_priced` seguem como visões de compatibilidade) com SKU, status de venda, piso e flags por linha, `kits`/`kit_items`, `ad_entities`/`ad_daily`/`ad_manual_spend` + função `ad_performance(from, to)` (cruza gasto da Meta com `origin_ad_id` dos pedidos e `first_referral` dos contatos), `agent_logs`, view `contact_stats`. Integração do agente de IA em `docs/agente-ia.md`.

Kanban (Lote 9, 03/12/2026): a tela carrega pelo servidor com `kanban_pedidos` (cards por etapa, canal, busca, período e ordem; Entregue, Recompra e Perdido 20 por vez com "Carregar mais") e `kanban_resumo` (contagem e soma por etapa), ambas SECURITY INVOKER. Visão Comercial / Produção / Todos e ordenação salvas por usuário. Detalhes em `docs/agente/mapa-crm.md`.

Entrega e artes (Lote Extra 2, 04/12/2026): o frete continua sendo item do pedido e `orders.delivery_method/service/fee/address` são sincronizados no banco (`private.pedido_entrega_sincronizar`). Pedido com envio vai para a etapa **Pronto p/ Envio** (`pronto_envio`) e nunca recebe aviso de retirada na Praça Sete. O pedido pode ter várias artes (`order_art_previews.grupo`), aprovadas uma a uma no mesmo `/pagar/<token>`. O pedido manual rápido sem SKU (`pedido_manual_rapido`) só pode ser criado por atendente logado; só o dono vincula SKU e edita custo/venda (`pedido_item_valores_log`).

Tema e celular (Lote 12, 03/12/2026): tokens semânticos claro/escuro em `src/index.css` (`darkMode: 'class'`), tema Claro/Escuro/Sistema em `src/lib/theme.ts` (chave `sgbh.tema`, aplicado no `<head>` sem flash), barra inferior no celular, `Sheet`/`Modal` em 100dvh e tabelas em cartões (`.tabela-cards`). Use sempre os tokens (`bg-card`, `text-muted-foreground`, `brand-*`), nunca cores fora da paleta do Brandkit. `/pagar` fica sempre claro. Detalhes em `docs/agente/mapa-crm.md`.

Mercado Pago: `pagamentos` (links e tentativas), `eventos_pagamento` (contrato com o agente), `pagamentos_alertas`, `orders.teste`. Um só caminho para marcar pago (`private.confirmar_pagamento`, usado pelo webhook e por `confirmar_pagamento_manual`). Detalhes em `docs/pagamento-mercadopago.md`.

Telemetria e fila (10/11/2026): `webhook_eventos` é a fila de entrada da Meta (evento bruto, `processado_em`, reprocessamento dos pendentes; só service role). `v_funil_vendas_ia` é a view diária da Laura (conversas, mensagens, pedidos pagos, faturamento, conversão, P50/P95 em ms das rodadas de até 10 min, ocupadas e erros). `private.agente_silencio_vigiar` (cron a cada minuto) alerta o dono de lead parado há mais de 150 s. Tela em `/laura` (Performance da Laura / IA).

Mídias (Lote 5, 03/12/2026): bucket privado `chat-midias`; `messages.media_path` guarda `<bucket>/<caminho>` (`chat-midias`, `orcamentos` ou `produto-fotos`) e a tela pede URL assinada a `whatsapp-media`. A transcrição de áudio fica em `messages.meta.transcricao` (o `body` não muda). Detalhes em `docs/agente/progresso.md`.

Extras além do pedido original: `conversations.last_message_preview` (prévia na lista) e a função `admin-create-agent` (admin cria atendentes, já que o cadastro público é desativado).

### Edge Functions
| Função | JWT | O que faz |
|---|---|---|
| `whatsapp-webhook` | não (assinatura HMAC) | GET: verificação da Meta. POST: valida `X-Hub-Signature-256`, grava o evento em `webhook_eventos` e responde 200; o processamento roda em segundo plano e reprocessa pendentes |
| `whatsapp-send` | sim + existir em `profiles` | texto (janela 24h) ou template |
| `whatsapp-sync-templates` | sim + `profiles` | sincroniza `templates_cache` com a Meta |
| `admin-create-agent` | sim + role admin | cria usuário Auth + profile |
| `whatsapp-media` | sim + `profiles` | entrega a mídia da mensagem: `?modo=url` devolve URL assinada do bucket (`media_path`), copiando da Meta na hora quando só há `media_id`; sem modo, devolve os bytes (o token fica no servidor) |
| `mp-criar-link` | não (confere dono ou service role) | cria ou devolve o link do Checkout Pro do pedido (valor vem do banco) |
| `mp-webhook` | não (assinatura `x-signature`) | valida o aviso, consulta o pagamento no Mercado Pago e confirma o pedido pelo banco |
| `mp-conferir` | não (dono, service role ou `x-cron-secret`) | consulta o Mercado Pago pelos pagamentos do pedido e grava pelo mesmo caminho do webhook (botão "Conferir agora" e agendamento de 10 min) |
| `conhecimento` | não (dono, service role ou `x-cron-secret`) | gera vetores `gte-small` do banco de conhecimento, reindexa e busca trechos para o agente |
| `orcamento-pdf` | não (dono, service role) | gera o PDF do orçamento no Gotenberg, guarda no bucket privado `orcamentos`, envia como documento no WhatsApp (idempotente; vencido gera novo; trava de lucro antes de enviar) |
| `produto-fotos` | não (dono, service role) | busca, processa (JPEG até 150 KB, teto 300 KB), confere marca e envia fotos de produto no WhatsApp; cache de 30 dias por grupo; resposta ao agente sem origem |
| `agente-enviar` | não (só service role) | envio de texto do agente (n8n): confere IA ligada, modo IA, pedido não pago e janela de 24 h antes de enviar |
| `alertas-enviar` | não (service role para `processar`; dono logado para `teste` e `chave_publica`) | entrega os alertas ao dono: popup (Web Push, VAPID) e WhatsApp (texto livre na janela de 24 h, senão template); tentativas, resumo e aviso pelo outro canal |
| `cliente-pago-avisar` | não (só service role) | WF5: UMA mensagem ao cliente depois do pagamento confirmado (livre na janela, senão `pedido_pago_confirmacao`), reserva atômica e 3 tentativas |
| `produto-opcoes` | não (dono ou service role) | uma mensagem por opção com foto e ficha traduzida (legenda montada no servidor), chamada por `enviar_foto_produto` com `opcoes: produto; quantidade` |
| `loja-fichas` | não (dono, service role ou `x-cron-secret`) | E-commerce Fase 2: lê a ficha técnica pública de cada produto na origem interna (uma página a cada 2 s), traduz para linguagem de balcão, guarda a foto no bucket público `loja-produtos` e aplica na vitrine. Fila em `loja_fichas`, agendamento `loja-fichas` a cada minuto enquanto houver pendente |
| `loja-checkout` | não (público, limite no banco) | E-commerce Fase 4: valida o carrinho do site, monta orçamento e pedido pelo banco (`loja_checkout_preparar`, mesma trava de lucro) e devolve o link do Mercado Pago (`mp-criar-link` chamado por dentro). Contratos em `docs/api-v1.md` |
| `bling-webhook` | não (assinatura HMAC `X-Bling-Signature-256`) | Fase 6: grava os avisos do Bling em `bling_eventos`; processamento desligado (`app_settings.bling.webhook_processar`). Estudo fiscal e ativação em `docs/bling-fiscal.md` |
| `meta-conversions-api` | não (dono, service role ou `x-cron-secret`) | Fase 7: envia a fila `meta_eventos` para a Conversions API (deduplicada com o Pixel pelo `event_id`); sem `META_PIXEL_ID` e `META_CAPI_TOKEN` não consome a fila. Purchase nasce no banco quando o pedido é pago (gatilho que nunca bloqueia o pagamento) |
| `blog-pautas` | não (dono, service role ou `x-cron-secret`) | Fase 8: lê feeds do setor (NewsAPI opcional, `NEWSAPI_KEY`), filtra o assunto, pede ao Gemini um texto próprio, confere (crédito à fonte, sem cópia, sem preço, links só internos) e publica até 3 posts por dia em `blog_posts`. Detalhes em `docs/blog.md` |
| `loja-frete` | não (público) | Fase 9: CEP -> bairro (ViaCEP, cache `cep_bairros`), frete grátis só nos 7 bairros centrais e cotação de envio no SuperFrete (`SUPERFRETE_TOKEN`; sem ele nada é inventado) |
| `loja-arquivo` | não (público; confere o pedido do site e a assinatura do PDF) | Recebe o PDF da arte no checkout (só PDF, até 50 MB), guarda em `order-files` e registra em `order_files` |
| `mp-extrato` | não (dono, service role ou `x-cron-secret`) | Financeiro ao vivo: lê os pagamentos do Mercado Pago (bruto, taxa real, líquido, estornos) e o saldo a cada 5 min, grava em `mp_movimentos` e `mp_saldo_historico` |
| `checkout-dados` | não (público, o token do pedido é o comprovante) | Checkout próprio `/pagar/<token>`: carrega o resumo público, salva dados no contato, troca a arte, adiciona ou remove sugestões e informa o status |
| `checkout-mp-processar` | não (público, valor e referência vêm do banco) | Cobra Pix (sem exigir e-mail/CPF antes, Lote 10) ou cartão (até 2x sem juros) por `/v1/payments` e grava pelo mesmo caminho do webhook; falhas viram alerta ao dono. Ver `docs/checkout-proprio.md` |
| `audio-transcrever` | não (atendente logado, service role ou `x-cron-secret`) | Lote 5: transcreve áudio recebido (um por `message_id` ou os pendentes) e grava em `messages.meta.transcricao`, sem mudar o `body`; o webhook já transcreve todo áudio sozinho |
| `catalogo-enviar` | não (service role; `?modo=publicar` só aceita o PDF com o SHA-256 aprovado) | Catálogo oficial em PDF (05/12/2026): envio da Laura (ferramenta `enviar_catalogo_pdf`, travas em `catalogo_envio_reservar`) e publicação no bucket público `catalogo`. O botão Catálogo da Inbox usa `whatsapp-send` com `catalogo: true` |
| `meta-ads-sync` | sim + `profiles` | puxa campanhas, anúncios e gasto diário da conta de anúncios (segredos `META_ADS_TOKEN` e `META_AD_ACCOUNT_ID`) |
| `previa-arte` | não (público, o token é o comprovante) | Página `/previa/<token>`: carrega o status, recebe o briefing e os uploads, pede nova geração ou ajuste, fecha para `/pagar/<token>` |
| `previa-arte-upload` | não (público, o token é o comprovante) | Recebe o logo/referência do cliente (JPEG/PNG, até 8 MB) no bucket privado `previas-uploads` |
| `previa-arte-processar` | não (dono, service role ou `x-cron-secret`) | Worker da fila de prévia de arte: gera a arte com API oficial (`PREVIA_ARTE_API_KEY`), sobrepõe à foto do produto com marca d'água e renderiza no Gotenberg; agendamento a cada minuto enquanto houver pendente |
| `prospeccao-disparar` | sim + `profiles` | Prospecção de eventos: `rodar_radar` aciona o PROSP-1, `extrair_expositores` aciona o PROSP-2 e `prospectar_whatsapp` envia o template de 1 clique pelas travas do banco; falha devolve o evento a `aprovado` com `ultimo_erro`. Segredos `N8N_PROSPECCAO_RADAR_WEBHOOK_URL`, `N8N_PROSPECCAO_EXTRATOR_WEBHOOK_URL`, `N8N_PROSPECCAO_TOKEN` |
| `prospeccao-auto` | não (só cron do banco, `x-cron-secret`) | Disparo automático da prospecção: a cada 5 min o cron chama `prospeccao_auto_proximo` (liga/desliga, template APPROVED, seg a sex 09:00 a 17:30 de Brasília, teto diário, intervalo de 25 min, só celular válido, BH/RMBH antes do interior, evento a 15 a 60 dias) e envia 1 expositor pelo `_shared/prospeccao-envio.ts` (mesmo ponto de envio do botão). Meta 131026 marca `invalido` e devolve a vaga; erro de qualidade ou 3 "Não tenho interesse" no dia abrem o disjuntor (`disparo_automatico=false` + alerta ao dono) |

### Preço sob demanda e condição especial (Etapa 3)
`calcular_preco` é a única autoridade do preço. **Desde 09/11/2026 o preço vem da planilha oficial de preços de venda** (`catalogo.preco_venda`, carregada por `importar_precos_planilha` + `aplicar_planilha_precos_lote`, na tela Catálogo > Produtos > "Importar planilha de preços" ou por `scripts/importar-planilha-precos.ts`), com as travas `piso` (custo x 1,5 e lucro bruto mínimo `parametros_comerciais.lucro_bruto_minimo`, R$ 65) e `piso_duro` (lucro líquido zero). SKU sem preço de planilha usa a fórmula antiga (`private.calcular_preco_mercado`) com o aviso `sem_preco_de_planilha`; `parametros_comerciais.fonte_preco = 'mercado'` volta tudo à fórmula antiga. A pesquisa de mercado (`GBH | FERRAMENTA | pesquisar_preco_mercado`, `precos_mercado`, `fontes_pesquisa`) está desligada e fica só como histórico. Desconto só existe como condição especial (`oferecer_condicao_especial`, degraus 1 a 3, validade de 24 h, nunca abaixo do piso); `aplicar_desconto` foi removida. Edição manual de preço no pedido: abaixo do `piso_duro` bloqueia, entre o piso duro e o piso exige confirmação do dono (`precos_manuais_log`). Detalhes em `docs/agente-ia.md`, `docs/agente/etapa3-validacao.md` e `docs/n8n-mapa.md`. Testes SQL: `supabase/tests/preco_etapa3.sql`.

### Orçamento em PDF (Etapa 4)
`montar_orcamento` (banco) monta o orçamento só a partir de SKUs e quantidades, com `calcular_preco`, `calcular_prazo`, `verificar_frete` e `validar_margem`; `orcamento-pdf` gera o PDF (modelo em `supabase/functions/_shared/orcamento-html.ts`, sem custo, margem, piso, fornecedor nem endereço de retirada; com o Ref./SKU público em cada linha desde o Lote 8, e a data final já somando os dias úteis do acabamento) e `preparar_link_pagamento` valida a margem antes do link do Mercado Pago. Detalhes em `docs/orcamento-pdf.md`. Exemplos em `docs/exemplos-orcamento/` (catálogo fictício; a exceção do `.gitignore` vale só para essa pasta). Testes SQL: `supabase/tests/orcamento_etapa4.sql`.

### Orçamento comparativo (05/12/2026)
`orcamentos.modo = 'comparativo'` + `orcamento_cenarios` (opções x tiragens com SKU real, preço da planilha, prazo e piso conferidos por `private.orcamento_cenario_calcular`). Fica sempre em rascunho com total 0; link de pagamento bloqueado ("Escolha uma opção do comparativo...") até `orcamento_comparativo_escolher`, que vira orçamento padrão e segue o Fechamento Híbrido. PDF comparativo em `_shared/orcamento-html.ts`; tela Pedido > Orçamentos (`ComparativoEditor.tsx`). WF2 tem o fallback comercial (1 busca ampliada, até 2 alternativas reais antes de chamar o dono). Teste: `supabase/tests/orcamento_comparativo.sql`.

### Fotos de produto (Etapa 4B)
`produto_fotos` (por grupo, não por SKU), `produto_fotos_grupos` (cache de 30 dias) e `produto_fotos_envios` (limites: 3 por pedido, 1 pedido por minuto por conversa, 10 imagens por contato por dia); bucket privado `produto-fotos` com nomes de hash; tela Catálogo > Fotos. A origem das imagens é INTERNA e fica só em `app_settings.fotos.origem_base` (nunca no repositório, nos docs, nos logs, nas legendas nem na resposta ao agente). Detalhes em `docs/fotos-de-produto.md`. Testes: `npm run test:fotos` e `supabase/tests/fotos_etapa4b.sql`.

### Agente de atendimento (Etapa 5)
`whatsapp-webhook` (único receptor da Meta) avisa o WF1 do n8n com o id da mensagem; o WF1 decide (`agente_entrada`), junta mensagens (debounce de 8 s), trata mídia, monta o contexto e chama o WF2 (AI Agent Gemini com 11 ferramentas via `GBH | FERRAMENTA | despachar`); a resposta passa pela trava de saída (`agente_saida_segura`) e sai por `agente-enviar`. O modelo nunca calcula preço, prazo, frete nem desconto; custo, piso, margem, fornecedor, SKU, bicicleta e endereço de retirada são barrados na ferramenta e na saída. Rodadas em `agente_execucoes` e `agent_logs` (tokens e custo são estimativas). Cenários de teste `e5-*` em `testes_conversa`. Detalhes em `docs/agente-ia.md` e `docs/agente/etapa5-testes.md`. Testes: `supabase/tests/agente_etapa5.sql` e `npm run test:agente`. `npm run test:agente` cobre só o gancho do webhook; os cenários e5-* e mvp-* rodam pelo webhook de teste do WF1. Estado de 11/11/2026, riscos e como reexportar workflows em `docs/agente/runbook-laura.md`; WF1, WF2, despachar e chamar_dono têm cópia em `n8n/`.

### Alertas, PWA e pagamento (Etapa 6)
O CRM é um PWA instalável (manifest, `sw.js`, ícones). `alertas` é a única fila de avisos ao dono: `alerta_criar` aplica a regra de 30 minutos, gravidade (alta sai na hora, baixa vira resumo de 2 h), preferências por tipo e silêncio (`app_settings.notificacoes`); `alertas-enviar` entrega por popup e WhatsApp. O WF5 do n8n processa `pagamento_confirmado` (modo humano, follow-ups cancelados, mensagem única ao cliente, alerta ao dono). Chaves VAPID em segredos ou em `app_segredos`, nunca no repositório. Detalhes em `docs/pwa-e-notificacoes.md`. Testes: `npm run test:alertas` e `supabase/tests/alertas_etapa6.sql`.

### E-commerce (suagraficabh.com.br)
Pasta isolada `ecommerce/` (Next.js 15, App Router, Tailwind v3), com `package.json` e build próprios: `npm run build:ecommerce` / `npm run dev:ecommerce` na raiz. Na Hostinger: app Node.js com Base Directory `ecommerce/`, `npm run build`, `npm start` e Output Directory `.next` (obrigatório). Lê só a vitrine pública `ecommerce_products` com a chave publicável (sem SKU, custo, margem nem piso; o público vê o `ref`). A vitrine é recriada a partir do catálogo por `ecommerce_sincronizar` (e a cada carga da planilha). Roteiro das fases em `docs/ecommerce.md`. API pública `/api/v1` (busca, cotação, cálculo e checkout) em `docs/api-v1.md`: funções `loja_buscar`, `loja_cotar`, `loja_calcular` (anon, sem dado interno) e `loja_checkout_preparar` (só service role, via `loja-checkout`). Páginas da Fase 5 usam `loja_categorias`, `loja_produto` e `loja_slugs`.

### Fase 11 (10/11/2026): vitrine em modelos, CRM e cérebro da Laura
Loja: `loja_modelos` (agrupa por papel/acabamento, com SKU público e foto real), menu lateral por departamento (`ecommerce/lib/departamentos.ts`), hero rotativo, "Compre junto" e `og-image.jpg` (`scripts/gerar-og-image.cjs`). `acabamentos_extras` (custo fechado, venda = 3x o custo terminando em ,90) e `loja_acabamentos` existem, mas ainda sem uso no carrinho. CRM: etapa `pronto` no Kanban com aviso ao cliente, botão de reabrir a janela de 24 h (template `aviso_operacional_pedido`), gaveta inferior no celular e pedido manual com dados completos do cliente. Laura: `conversations.brain` recalculado no banco a cada mensagem (`private.cerebro_recalcular`, chamado por `agente_entrada`) e entregue em `agente_contexto`; prompt do WF2 com tom variado, lista de itens e frete dos 7 bairros. Extração logada do fornecedor: `scripts/scrape-authenticated-fornecedor.ts` (URL e marca só por variável de ambiente). Detalhes em `docs/ecommerce.md`.

### Fase 17 (11/11/2026): um SKU = um produto na loja
Decisão do dono: cada SKU é um produto (página, foto, descrição e URL `/produto/<sku_slug>` próprios); não se agrupa mais por modelo ou família e **nada fica oculto** (variantes sem descrição própria ganham "Opção A/B..."). Funções `loja_sku_lista`, `loja_sku_produto`, `loja_sku_do_produto`, `loja_sku_slugs`, `loja_facetas_sku`; `buscar_produto` devolve `link_produto` para a Laura. Detalhes em `docs/ecommerce.md` (Fase 17).

### Prospecção de eventos e expositores (13/12/2026)
Rota `/prospeccao` (Fila de ligações, Eventos, Resultado). `prospeccao_eventos`, `prospeccao_expositores`, `prospeccao_ligacoes` (RLS só equipe, sem anon) e RPCs `prospeccao_*`. Workflows n8n `GBH | PROSP-1 | Radar Eventos MG` (todo dia 6h, pesquisa na web por categoria e região de MG, aprova sozinho até o teto diário `app_settings.prospeccao.max_extracoes_dia` e aciona o PROSP-2) e `GBH | PROSP-2 | Extrator & Enriquecedor` (lê a página ou pesquisa na web quem expõe; até 3 tentativas por evento), com exports em `n8n/`. **Regra fixa: nenhum envio automático de WhatsApp a expositor; os workflows PROSP-1/PROSP-2 nunca enviam.** Os únicos envios nascem do botão do operador e do disparo automático controlado (função `prospeccao-auto`, migration 067: padrão ligado, 10 por dia ajustável de 1 a 20, seg a sex 09:00 a 17:30, 1 expositor a cada 25 min, só celular válido, disjuntor em erro de qualidade da Meta ou 3 opt-outs no dia; aprovação automática de eventos cai para 2 por dia e pula o dia com 40 ou mais celulares na fila) e só com o template APPROVED "Prospectar no WhatsApp (1 clique)" (template `prospeccao_evento_b2b`, só APPROVED), com as travas do banco: um disparo por telefone para sempre, nada para opt-out ou conversa recente, máximo de 20 por dia, conversa com a Laura ligada. O botão "Não tenho interesse" grava opt-out no webhook. "Pediu WhatsApp" (ligação) segue só vinculando contato e abrindo a Inbox. Só dado comercial público (LGPD B2B). Detalhes em `docs/agente/prospeccao-eventos.md`.

### Catálogo do fornecedor e SKU (Etapa 2)
A tabela de preços do fornecedor é **privada**: PDF e derivados nunca entram no repositório (original no bucket privado `catalogo-fornecedor`). Só o dono lê `catalogo` e custo; o agente e o front de atendimento usam `buscar_produto`, `agente_preco` e `buscar_conhecimento`, que não devolvem custo. SKU é obrigatório em orçamento e pedido novos; é o código público da loja e do PDF do orçamento ("Ref./SKU", Lote 8), mas a Laura não o cita na conversa. `preco_base_custo` é só referência; o preço válido vem de `calcular_preco` (planilha oficial). Detalhes em `docs/catalogo-e-sku.md` e `docs/conhecimento.md`. Testes SQL locais: `supabase/tests/rodar-local.sh`.

### Catálogo oficial em PDF (05/12/2026)
`public/catalogo/Catalogo_Sua_Grafica_BH.pdf` (28 páginas, vitrine com 144 produtos e foto real, sem preço, gerado por `scripts/catalogo/gerar-catalogo-pdf.cjs` a partir de `scripts/catalogo/vitrine.json`; trocar o arquivo exige migration com o SHA-256 novo e publicar por `catalogo-enviar?modo=publicar`), público em https://bhlosshvwmlyzhbghsrc.supabase.co/storage/v1/object/public/catalogo/Catalogo_Sua_Grafica_BH.pdf. Enviado pelo botão Catálogo da Inbox ou pela Laura (`enviar_catalogo_pdf`: cliente pediu o catálogo/perguntou o que a gráfica faz, ou despedida amigável quando desiste por prazo, valor ou momento). Travas no banco (`catalogo_envio_reservar`): janela aberta, sem opt-out, sem cliente irritado, sem negociação ativa, 1 envio da Laura por conversa. Detalhes em `docs/agente/progresso.md`. Teste: `supabase/tests/catalogo_pdf.sql`.

### Cobertura de orçamento concorrente (19/11/2026)
`public.cobrir_orcamento` (só service role, chamada pelo `despachar`) cobre orçamento de gráfica concorrente de BH e região com CNPJ válido e endereço, sem chamar o dono. Exceção decidida pelo dono: o piso da cobertura é custo + lucro bruto mínimo (R$ 65), respeitando o piso duro; o piso de tabela (custo x 1,5) segue valendo para o resto. Preço R$ 4,10 abaixo do concorrente, nunca abaixo desse piso; versão equivalente sem acabamento só com aviso ao cliente. Config em `app_settings.cobertura`, auditoria em `cobertura_log`. Imagem e PDF antes do pagamento são lidos com Gemini no WF1. Devolver a conversa para a IA limpa `needs_human` e reprocessa a última mensagem sem resposta. Lead de anúncio parado 5 min recebe opções e preços (`Q1_ANUNCIO`). Detalhes em `docs/agente/cobertura-orcamento.md`.

### /resetchat (12/11/2026)
`/resetchat` no chat apaga TODO o histórico do número (função `resetar_chat_completo`). Só para números da tabela `numeros_teste` (Configurações > Números de teste; inicial 3132232356), nunca com pedido pago, sempre auditado em `reset_chat_auditoria`.

### Portão de publicação (12/11/2026)
Nada de prompt, workflow, função do banco ou catálogo vai a produção sem `npm run gate` verde (typecheck, `npm test` com `scripts/test-contratos.ts`, build); o CI roda o mesmo em todo PR. Depois de mexer no WF2, nas ferramentas ou em funções do agente, valide com TESTES QUE NÃO USAM O GEMINI: funções do banco por SQL (`buscar_produto`, `montar_orcamento`, `ficha_respostas`, `agente_saida_segura`, follow-ups), `npm test` e a leitura das conversas reais. **Regra do dono (17/11/2026): os cenários `e5-*`, `mvp-*`, `e12-*` e `e17-*` (webhook de teste do WF1) gastam o crédito do Gemini da produção e NUNCA devem ser rodados em lote nem por rotina.** Só rode um cenário isolado quando for indispensável, com no máximo 2 por mudança, e avise o dono antes. Prefira ensinar a Laura por regra, ficha e função do banco e conferir no atendimento real (`/laura`, `agent_logs`). Não fixe o modelo do Gemini sem rodar a suíte inteira: a tentativa com `gemini-2.5-flash` derrubou o agente.

## Convenções
- **Sigilo do fornecedor (regra do dono): nunca escrever o nome do fornecedor em lugar nenhum** (código, textos de tela, mensagens e templates do WhatsApp, documentação, comentários, testes, exemplos, commits e PRs). Usar sempre "fornecedor". O front é público e o repositório não pode ser público. `npm test` falha se o nome aparecer no repositório.
- UI, mensagens de erro e commits em português do Brasil; código (identificadores) em inglês.
- Nada de segredos no front, no repositório ou em logs. Logs de função não incluem conteúdo de mensagens.
- Erros das functions voltam como `{ "error": "mensagem clara" }`; o front lê via `invokeFunction` (`src/lib/api.ts`).
- Alterações de banco = nova migration em `supabase/migrations/` (nunca editar uma já aplicada). Depois rodar os advisors de segurança.
- Commits pequenos, uma mudança por commit.

## Segredos necessários (somente nomes)
Edge Functions (painel Supabase › Edge Functions › Secrets): `WHATSAPP_TOKEN`, `WHATSAPP_PHONE_NUMBER_ID`, `WHATSAPP_WABA_ID`, `META_APP_SECRET`, `WHATSAPP_VERIFY_TOKEN`; para campanhas: `META_ADS_TOKEN` (token com permissão `ads_read`) e `META_AD_ACCOUNT_ID` (1783199576217713, conta CA SUA GRÁFICA BH).
Orçamento em PDF: `GOTENBERG_URL`, `GOTENBERG_USER`, `GOTENBERG_PASSWORD`.
Agente (Etapa 5): `N8N_WF1_URL` e `N8N_WF1_TOKEN` (o `whatsapp-webhook` avisa o WF1 do n8n; sem eles o agente fica fora do caminho).
Transcrição de áudio (Lote 5): `GROQ_API_KEY` (opcional; sem ela usa `GEMINI_API_KEY`) e `AUDIO_TRANSCRICAO_MODELO` (opcional, modelo do Gemini).
Fotos de produto e blog: `GEMINI_API_KEY` (verificação de marca nas imagens e texto dos posts do blog; sem ela nada é aprovado sozinho e nenhum post é escrito). Blog (opcional): `NEWSAPI_KEY`.
Alertas (Etapa 6, opcionais): `VAPID_PUBLIC_KEY`, `VAPID_PRIVATE_KEY`, `VAPID_SUBJECT` (sem eles a função gera e guarda o par em `app_segredos`).
Meta Pixel e Conversions API (Fase 7): `META_PIXEL_ID`, `META_CAPI_TOKEN` (segredos das Edge Functions) e `NEXT_PUBLIC_META_PIXEL_ID` (variável da loja na Hostinger).
Envio nacional (Fase 9): `SUPERFRETE_TOKEN` (opcionais `SUPERFRETE_USER_AGENT`, `SUPERFRETE_CEP_ORIGEM`).
Bling (Fase 6, preparado; nada é enviado ainda): `BLING_CLIENT_ID`, `BLING_CLIENT_SECRET`.
Prévia de arte (Fase 2, 20/11/2026): `PREVIA_ARTE_API_KEY` (API oficial, nunca credencial de assinatura pessoal; sem ela o worker só alerta o dono) e, opcionais, `PREVIA_ARTE_PROVEDOR` (`claude`|`gemini`, padrão `gemini`) e `PREVIA_ARTE_MODELO`. Usa também `GOTENBERG_URL`/`GOTENBERG_USER`/`GOTENBERG_PASSWORD` já cadastrados.
Mercado Pago: `MP_MODO` (`teste`|`producao`), `MP_ACCESS_TOKEN_TESTE`, `MP_WEBHOOK_SECRET_TESTE`, `MP_ACCESS_TOKEN_PRODUCAO`, `MP_WEBHOOK_SECRET_PRODUCAO`.
(`SUPABASE_URL` e `SUPABASE_SERVICE_ROLE_KEY` já são injetados pelo Supabase.)
Front (`.env`, ignorado pelo git): `VITE_SUPABASE_URL`, `VITE_SUPABASE_ANON_KEY` (chave publicável; nunca a service role).

## Rodar local
```bash
npm install
cp .env.example .env     # preencha VITE_SUPABASE_URL e VITE_SUPABASE_ANON_KEY
npm run dev              # http://localhost:5173
npm run typecheck && npm run build
npm test                 # webhook (HMAC + parsing), regras (preço, kanban, login) e Mercado Pago
```

## Deploy das funções
Com a CLI do Supabase (`supabase login` e `supabase link --project-ref bhlosshvwmlyzhbghsrc`):
```bash
supabase functions deploy whatsapp-webhook --no-verify-jwt
supabase functions deploy whatsapp-send
supabase functions deploy whatsapp-sync-templates
supabase functions deploy admin-create-agent
supabase functions deploy whatsapp-media
supabase functions deploy meta-ads-sync
supabase functions deploy conhecimento --no-verify-jwt
supabase functions deploy mp-webhook --no-verify-jwt
supabase functions deploy mp-criar-link --no-verify-jwt
supabase functions deploy mp-conferir --no-verify-jwt
supabase functions deploy orcamento-pdf --no-verify-jwt
supabase functions deploy produto-fotos --no-verify-jwt
supabase functions deploy produto-opcoes --no-verify-jwt
supabase functions deploy agente-enviar --no-verify-jwt
supabase functions deploy alertas-enviar --no-verify-jwt
supabase functions deploy cliente-pago-avisar --no-verify-jwt
supabase functions deploy loja-fichas --no-verify-jwt
supabase functions deploy loja-checkout --no-verify-jwt
supabase functions deploy bling-webhook --no-verify-jwt
supabase functions deploy meta-conversions-api --no-verify-jwt
supabase functions deploy blog-pautas --no-verify-jwt
supabase functions deploy mp-extrato --no-verify-jwt
supabase functions deploy checkout-dados --no-verify-jwt
supabase functions deploy checkout-mp-processar --no-verify-jwt
supabase functions deploy loja-frete --no-verify-jwt
supabase functions deploy previa-arte --no-verify-jwt
supabase functions deploy previa-arte-upload --no-verify-jwt
supabase functions deploy previa-arte-processar --no-verify-jwt
supabase functions deploy audio-transcrever --no-verify-jwt
supabase functions deploy catalogo-enviar --no-verify-jwt
supabase db push        # migrations
```
(`supabase/config.toml` já fixa `verify_jwt` de cada função.) O deploy também pode ser feito pelo conector do Supabase.
**Desde o Lote 2 (02/12/2026)** o CI publica sozinho, no push à `main`, as funções cuja pasta (ou `_shared` importado) mudou: job `deploy-funcoes` em `.github/workflows/gate.yml`, decidido por `scripts/funcoes-alteradas.ts`. Precisa dos segredos `SUPABASE_ACCESS_TOKEN` e `SUPABASE_PROJECT_REF` no GitHub; sem eles o job só avisa.

## Limites conhecidos (Fase 1)
Só texto e templates. Mídia recebida aparece como "[imagem recebida]" etc., com `media_id` salvo. Templates com variáveis só no corpo (`{{n}}`); cabeçalho/botões dinâmicos não são suportados.

## Decisões do dono (Etapa 7B, resumo; completo em `docs/agente/decisoes-e-melhorias.md`)
- Pix sempre primeiro (qualquer banco). 2x sem juros só se o cliente perguntar ou hesitar; acima de 2x só por decisão do dono, com juros avisados antes.
- Taxa embutida no preço: o piso usa a pior taxa possível (cartão em 2x) enquanto o método é desconhecido; depois do pagamento vale a taxa REAL do Mercado Pago.
- Pedido manual exige método de pagamento escolhido; dinheiro e transferência sem taxa.
- Prazo oficial nunca muda e conta da aprovação da arte. Atrasado = em produção e fora do prazo útil. Urgência só ordena a fila.
- Pedido pago nunca é apagado (cancelar ou arquivar); exclusão lógica com motivo e auditoria.
- Avaliação no Google sem qualquer benefício em troca. Marketing só para quem consentiu.
- BauerLab (site, marca, anúncios): apresentar uma vez e passar o contato de João Victor.
- Tom humano de vendedor, sem travessão, emoji com moderação; reclamação chama o dono.
- Laura humana: nunca "assistente virtual", "robô" ou "IA" na conversa. Linguagem natural de BH (vc, pra, tá, show, combinado, obg).
- Custo unitário editável no pedido (catálogo e manual). O banco continua conferindo o piso e a confirmação do responsável entre os pisos fica em `precos_manuais_log`.
- Pedidos pagos até 10h30 em dias úteis começam a ser produzidos no mesmo dia (`private.inicio_contagem`).
- **Fechamento padrão (decisão do dono, 02/12/2026, Lote 3): FECHAMENTO HÍBRIDO.**
  - A Laura diz o valor em texto (`montar_orcamento`) e pergunta se pode fechar.
  - Quando o cliente confirma (inclusive "vou mostrar aqui"), `gerar_pdf_orcamento` manda o PDF e o link `/pagar/<token>` juntos.
  - Na mesma resposta a Laura pede o material da arte uma vez e chama `abrir_arte_sem_pagamento`. A equipe monta a arte, que aparece no MESMO link (marca d'água nos pixels, só proteção). O cliente aprova e paga ali, antes ou depois de ver a arte.
  - A Arte s/ Pagamento sem PDF e link só é usada se o cliente pedir para VER a arte antes de pagar.
  - Travas no banco:
    - `orcamento_arte_primeiro` (motivos `cliente_confirmou`, `aguardando_confirmacao`, `quer_ver_arte_antes`);
    - `arte_sem_pagamento_abrir` (liga o orçamento recente; `enviar_orcamento_primeiro`, `ja_pedido`, `ja_na_fila`);
    - `orcamento_envio_permitido` e `orcamento_link_permitido` (segundo PDF ou link só se o cliente pediu ou mudou o pedido);
    - `agente_tool_inicio` (`ja_enviado_na_rodada`, `limite_buscas` com 3 por item, `mensagem_nova`).
  - Com pedido em `arte_sem_pagamento` ou `needs_human`, a Laura pausa (`agente_bloqueio`).
  - A rodada descartada é reprocessada (`private.agente_rodada_reprocessar`, vigia de 150 s), e o WF2 zera a rodada por `agente_rodada_reiniciar`.
  - Cliente que encerrou ou "vai voltar" (`private.cliente_encerrado`) não é cobrado nem reativado.
  - Manobras do dono: `docs/agente/manobras-do-dono.md`. Detalhes: `docs/agente/progresso.md`.


- **Cortesia de Fim de Ano (01/12 a 31/12/2026):** criação de arte grátis em pedidos fechados em dezembro; a arte volta a ser cobrada em 01/01/2027. A campanha vigente vem de `loja_campanha()` (`app_settings.black_friday`, cron `black-friday-encerrar` restaura o valor depois da data) e o checkout mostra o texto que o banco devolve; o WF2 escolhe o texto pela data de Brasília. Desde o Lote Final (04/12/2026) a primeira resposta é curta e humana: a Laura cita "arte grátis em dezembro" em meia frase e só fala de envio para todo o Brasil, entrega grátis no centro e Praça Sete quando o cliente pergunta, no fechamento ou no follow-up (trava `saida_abertura_limpar`). Resumo diário único às 08h30 (cron `resumo-diario`, com a Conversions API) e card "Últimas 24 h" no Painel. A campanha Black Friday (19/11 a 30/11) já terminou. Detalhes em `docs/agente/decisoes-e-melhorias.md`.

## Diretrizes comerciais do SDR Closer (atualização 07/11/2026)

- **Postura de fechamento:** atendimento consultivo orientado à conversão. Não encerrar orçamento passivamente; conduzir para aprovação formal e próximo passo.
- **Pix prioritário:** apresentar Pix como primeira opção. Desde 17/11/2026 (decisão do dono), cartão em até 2x sem juros e frete grátis (retirada na Praça Sete e entrega nos 7 bairros centrais) são argumentos de venda citados SEMPRE, sem esperar o cliente perguntar. Nunca expor taxas internas; acima de 2x só por decisão do dono.
- **Cobertura de orçamento:** diante de proposta concorrente mais barata ou pedido explícito para cobrir preço, solicitar comprovação e acionar `oferecer_condicao_especial` com gatilho `G2`. A condição final continua subordinada às travas comerciais do banco; nunca prometer preço ou desconto sem retorno da ferramenta.
- **Intimidade progressiva:** iniciar tratando o cliente por “você”; após a segunda ou terceira mensagem, usar naturalmente “vc”, “pra”, “tá” e “tb”, sem exagero. Emojis com moderação.
- **Cadastro progressivo:** usar os campos já cadastrados e faltantes informados pelo CRM. Nunca perguntar novamente dados existentes. Salvar dados novos assim que forem fornecidos, incluindo empresa, segmento, e-mail, documento, endereço, notas, solicitação de NF-e e consentimento de promoções.
- **Nota fiscal (decisão do dono, 17/11/2026; mensagem simplificada em 20/11/2026):** a emissão é padrão em todo pedido; a Laura não pergunta antes do pagamento. O checkout próprio (`/pagar/<token>`, via `checkout-dados`) já coleta nome/razão social, CPF/CNPJ, endereço com CEP e e-mail; a mensagem de confirmação de pagamento (`cliente-pago-avisar`) não pede mais esses dados nem cita a retirada na Praça Sete. Pelo chat, a Laura só pergunta, depois de pago, o que ainda estiver faltando após o checkout, salvando com `salvar_contato` e `nota_fiscal = "true"`. O gatilho `private.fiscal_copiar_para_pedido` copia para `orders.dados_fiscais`.
- **Separação de pedidos:** cada novo produto deve ser orçado como pedido independente. Não reutilizar quantidades, tamanhos ou valores de produtos anteriores.
- **Autonomia com limites:** resolver dúvidas cobertas por `buscar_produto` e `buscar_conhecimento`. Acionar atendimento humano antes do pagamento quando o cliente pedir explicitamente uma pessoa; manter as demais travas de segurança, preço, aprovação e pagamento já documentadas.
- **Toda resposta deve terminar com uma pergunta objetiva de avanço**, sem repetir perguntas já respondidas.


### Semântica dos gatilhos de condição especial (confirmada em 07/11/2026)

A função `public.calcular_condicao_especial(p_orcamento, p_gatilho)` consulta `public.politica_desconto`; a decisão e o valor pertencem ao banco, nunca ao modelo.

- `G1`: Degrau 1, vantagem operacional (por exemplo, frete ou criação de arte grátis), conforme as regras vigentes e sem pedido mínimo quando a política assim permitir. Usar para objeção comum.
- `G2`: Degrau 2, desconto financeiro percentual ou nominal calculado sobre a margem disponível acima do piso. Usar quando o cliente apresentar orçamento concorrente ou solicitar cobertura de preço. As travas de margem e o piso continuam soberanos.
- `G3`: permanece reservado ao gatilho e às condições que estiverem efetivamente configurados em `public.politica_desconto`; não atribuir significado novo no n8n nem no prompt sem conferir a política ativa.

O n8n apenas encaminha o gatilho recebido. Nunca calcula nem promete a condição antes do retorno do banco.
