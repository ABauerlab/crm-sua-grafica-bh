# Mapa do n8n: Sua Gráfica BH

Instância: n8n.bauerlab.com.br (projeto pessoal do dono). Pasta **Sua Gráfica BH**, tag `gbh`. Todos os workflows `GBH |` nascem **desativados**; a ativação é da Etapa 8, depois da auditoria e da autorização do dono. Nenhum workflow de outro projeto foi lido ou alterado.

JSONs exportados (sem credenciais) em `n8n/` (WF1, WF2, despachar e chamar_dono reexportados em 11/11/2026; ainda fora do repositório: buscar_conhecimento, buscar_produto, salvar_contato, verificar_frete, agendar_followup e o clone do WF2; ver `docs/agente/runbook-laura.md`). Para importar em outra instância: n8n > Workflows > Importar de arquivo, depois selecionar as credenciais nos nós HTTP.

## Workflows (Etapas 3 e 4)

| Workflow | ID no n8n | Arquivo | Gatilho | Estado |
|---|---|---|---|---|
| `GBH \| FERRAMENTA \| pesquisar_preco_mercado` | `V1Bx2NRuPgJxj139` | `n8n/GBH-FERRAMENTA-pesquisar_preco_mercado.json` | Execute Workflow (entradas `sku`, `especificacao`) | **Despublicado em 09/11/2026** (preço vem da planilha oficial), 34 nós (Etapa 7C: arte_receber e arte_baixa_ok chamam as funções do banco direto, com resposta simulada em teste) |
| `GBH \| FERRAMENTA \| condicao_especial` | `cxGW9NH43uhINq2h` | `n8n/GBH-FERRAMENTA-condicao_especial.json` | Execute Workflow (entradas `orcamento_id`, `gatilho`) | Desativado, 13 nós |
| `GBH \| WF4 \| Aprendizado de preços` | `qDMVB2BVqdR2qsdm` | `n8n/GBH-WF4-Aprendizado-de-precos.json` | Agenda: segunda 03:30 (America/Sao_Paulo) | Desativado, 8 nós |
| `GBH \| WF4 \| Aquecer cache de madrugada` (opcional) | `bGjqgxT7EJuViM79` | `n8n/GBH-WF4-Aquecer-cache-de-madrugada.json` | Agenda: todo dia 03:00; só age se `parametros_comerciais.aquecer_cache_ligado = true` | Desativado, 5 nós |

| `GBH \| FERRAMENTA \| montar_orcamento` | `fYgrHTafKgpEDlFi` | `n8n/GBH-FERRAMENTA-montar_orcamento.json` | Execute Workflow (`contact_id`, `itens`, `opcoes`) | 6 nós (pesquisa de mercado removida em 09/11/2026) |
| `GBH \| FERRAMENTA \| gerar_pdf_orcamento` | `qdIwxubm5jAXCSc2` | `n8n/GBH-FERRAMENTA-gerar_pdf_orcamento.json` | Execute Workflow (`orcamento_id`, `texto`, `acao`) | Desativado, 6 nós |
| `GBH \| FERRAMENTA \| gerar_link_pagamento` | `KsXAvkkMOLZtVMDF` | `n8n/GBH-FERRAMENTA-gerar_link_pagamento.json` | Execute Workflow (`orcamento_id`) | Desativado, 11 nós |
| `GBH \| WF3 \| Orçamento PDF` | `nNh7E3H7Ckl5oV37` | `n8n/GBH-WF3-Orcamento-PDF.json` | Execute Workflow (`contact_id`, `itens`, `opcoes`, `texto`, `com_link`) | Desativado, 9 nós |

| `GBH \| FERRAMENTA \| enviar_foto_produto` | `ybnd6LjGjUO8dgTI` | `n8n/GBH-FERRAMENTA-enviar_foto_produto.json` | Execute Workflow (`termo_ou_sku`, `quantidade_fotos`, `conversation_id`) | Desativado, 6 nós |
| `GBH \| WF4 \| Aquecer fotos de madrugada` (opcional) | `MYEmz3rCIfhMhxxF` | `n8n/GBH-WF4-Aquecer-fotos-de-madrugada.json` | Agenda: todo dia 03:20; só age se `app_settings.fotos.aquecer_ligado = true` | Desativado, 7 nós |

| `GBH \| WF4 \| Mapear fotos da origem` | `iLpTZUm9VLqNLXX1` | `n8n/GBH-WF4-Mapear-fotos-da-origem.json` | Manual ou mensal (dia 1, 02:00); varre o menu da origem e grava `produto_fotos_mapa` | Desativado, credencial já atribuída |

Links: `https://n8n.bauerlab.com.br/workflow/<ID>`. Os quatro workflows de orçamento da sessão interrompida (IDs `p00SlnRlDJMZnyN4`, `2PTqcwVF6FHRfqFy`, `ty3YiJSrHBY9Rg79`, `mOlYxUZ0FHpJyv8W`: webhooks públicos que chamavam funções sem autenticação) foram **arquivados** no n8n (reversível) e substituídos pelos acima.

### Etapa 4: orçamento em PDF
Detalhes em `docs/orcamento-pdf.md`.
* **montar_orcamento:** chama direto a função `montar_orcamento` do banco; o preço vem de `calcular_preco`, que lê a planilha oficial de preços de venda (a pesquisa de mercado saiu do caminho em 09/11/2026). Devolve JSON mínimo, sem SKU, custo, piso nem margem.
* **gerar_pdf_orcamento:** chama a Edge Function `orcamento-pdf` (Gotenberg, Storage privado, envio no WhatsApp). Devolve `{ok, orcamento_id, numero, enviado, ja_enviado, renovado}`; se o orçamento venceu, o `orcamento_id` devolvido é o do novo.
* **gerar_link_pagamento:** `preparar_link_pagamento` (roda `validar_margem`) > `mp-criar-link` (Mercado Pago já integrado) > `orcamento_registrar_link`. Devolve `{ok, link, valida_ate, texto_curto}` ou `{ok:false, motivo, alternativa}`.
* **WF3:** montar > gerar e enviar PDF > (opcional) link de pagamento.
* **condicao_especial:** o gancho de PDF da Etapa 3 virou a chamada real a `gerar_pdf_orcamento` (acao `gerar`) para o orçamento atualizado; o envio ao cliente é do agente.

### Etapa 4B: fotos de produto
Detalhes em `docs/fotos-de-produto.md`. **enviar_foto_produto** chama a Edge Function `produto-fotos` (limites, cache de 30 dias, processamento, verificação de marca e envio) e devolve só `{enviadas, legenda_sugerida}`; sem foto devolve `{enviadas: 0, sem_foto: true, orientacao}`. **Aquecer fotos de madrugada** pede ao banco até 5 grupos (lista vazia se o aquecimento estiver desligado) e chama a função um grupo por vez com pausa de 5 s.

### pesquisar_preco_mercado
Cache de 14 dias no banco (`consultar_cache_preco_mercado`) > se vencido, 3 buscas (SearXNG por padrão; Tavily ou Serper por configuração) > um domínio por vez com robots, termos e intervalo (`reservar_acesso_dominio`) > leitura direta ou com navegador (Playwright ou Firecrawl) > extração por regras (quantidade, papel, gramatura, tamanho e acabamento têm de bater; o primeiro preço depois da quantidade) > modelo pequeno só se nenhuma regra achou (texto truncado em 3.500 caracteres, preço precisa aparecer literalmente) > `registrar_pesquisa_mercado` (outliers, mediana, confiança). Limite de cerca de 45 s; falha ou estouro devolve `sem_dado`. Configuração (fonte de busca, URLs internas, leitor de JavaScript, páginas por pesquisa) na caixa **Início e configuração**. Infraestrutura em `docs/agente/infra-busca.md`.

### condicao_especial
`oferecer_condicao_especial` no banco decide e registra (a função do banco é a única que calcula) > se houver benefício e pedido ligado, `mp-criar-link` com `forcar_novo` e validade restante da condição (24 h) > `condicao_registrar_link`. Devolve `{tipo, texto_curto, valor, valida_ate}` mais `link_pagamento` e `orcamento_id`. Sem condição: devolve só `sem_condicao` e uma orientação (nunca o motivo interno: margem, piso ou caçador). **Gancho de PDF** do orçamento atualizado marcado para a Etapa 4. Gatilhos: G1 pelo agente (WF2, Etapa 5), G2 e G3 pelos follow-ups (Etapa 7).

### Aprendizado de preços
Cinco chamadas ao banco, sem modelo de IA: expirar condições e orçamentos vencidos, ajustar o fator por grupo, detectar padrões de desconto, relatório das condições, resumo semanal (alertas de baixa gravidade). Em paralelo, o banco também expira condições sozinho a cada 10 minutos (`pg_cron`).

## Credenciais necessárias (criar no n8n, nunca no repositório)

| Nome exato | Tipo | Onde é usada | Obrigatória? |
|---|---|---|---|
| `GBH Supabase (service role)` | Supabase API (host `https://bhlosshvwmlyzhbghsrc.supabase.co` + Service Role Secret) | todos os nós HTTP que falam com o banco, com `mp-criar-link`, `orcamento-pdf` e `produto-fotos` | **Sim** |
| `Google Gemini(PaLM) Api account` | já existe na instância | modelo pequeno de último recurso (pesquisa de preço) | Sim, para o último recurso |
| `GBH Tavily` | Autenticação personalizada: cabeçalho `Authorization: Bearer chave` | busca, se `fonte_busca = tavily` | Não |
| `GBH Serper` | Autenticação personalizada: cabeçalho `X-API-KEY` | busca, se `fonte_busca = serper` | Não |
| `GBH Firecrawl` | Autenticação personalizada: cabeçalho `Authorization: Bearer chave` | leitura com JavaScript, se `leitura_js = firecrawl` | Não |
| `GBH Renderer` (opcional) | cabeçalho `x-token` | só se `RENDERER_TOKEN` foi definido no Coolify | Não |

Os nós HTTP foram criados sem credencial atribuída (limitação de importação do MCP): abra cada workflow e escolha a credencial. Passo a passo em `docs/agente/infra-busca.md`.

## Ferramentas do agente (Etapa 5 liga ao WF2)

| Ferramenta | Workflow ou função | Retorno ao agente |
|---|---|---|
| `buscar_produto`, `buscar_conhecimento`, `agente_preco` | funções do banco (Etapa 2) | sem custo nem piso |
| `montar_orcamento(contact_id, itens, opcoes)` | `GBH | FERRAMENTA | montar_orcamento` | número SG, itens, subtotal, arte, frete, total, data prevista, validade, upsell (sem SKU, custo, piso, margem) |
| `gerar_pdf_orcamento(orcamento_id, texto)` | `GBH | FERRAMENTA | gerar_pdf_orcamento` | `{ok, orcamento_id, numero, enviado}` |
| `gerar_link_pagamento(orcamento_id)` | `GBH | FERRAMENTA | gerar_link_pagamento` | `{ok, link, valida_ate, texto_curto}` |
| `oferecer_condicao_especial(orcamento_id, gatilho)` | `GBH \| FERRAMENTA \| condicao_especial` | `{tipo, texto_curto, valor, valida_ate}` |
| `pesquisar_preco_mercado` | **desligada (09/11/2026)**: o preço vem da planilha oficial; workflow mantido só como histórico | interno |
| `enviar_foto_produto(termo_ou_sku, quantidade_fotos, conversation_id)` | `GBH \| FERRAMENTA \| enviar_foto_produto` | `{enviadas, legenda_sugerida}` (sem URL, origem nem SKU) |
| `consultar_opcoes_fornecedor(sku, quantidade)` | `GBH \| FERRAMENTA \| despachar` → Edge Function `origem-consultar` (timeout 20 s) | `{status, fonte, acabamentos[{nome, dias_adicionais, preco_venda, ja_incluso, sem_acrescimo}], ficha}` ou `a_confirmar` (sem custo) |
| `aplicar_desconto` | **removida** (função e ferramenta); nada a migrar, nunca existiu dado | - |

## Regras ao criar workflows

- Pasta `Sua Gráfica BH`, tag `gbh`, nome `GBH | <WF ou FERRAMENTA> | ...`, nota (sticky) com objetivo, entradas, saídas e dependências, nós com nomes em português.
- Criar e alterar **somente pelo MCP do n8n**, validar antes de salvar, testar com dados simulados e exportar o JSON sem credenciais para `n8n/`.
- Segredos só em credenciais do n8n. Usar o único webhook da Meta que já existe; nunca criar outro.
- Retentativas com espera nas chamadas externas, tempos limite definidos, idempotência em tudo que vem de webhook.
- Pendente de etapas futuras: `GBH | WF9 | Erros` (workflow global de erros ligado a todos os outros), WF5 a WF8.

## Workflows da Etapa 5 (agente de atendimento)

| Workflow | ID no n8n | Gatilho | Estado |
|---|---|---|---|
| `GBH \| WF1 \| Entrada e roteamento` | `DO8wiALq6q1jZbYN` | Webhook POST `/webhook/gbh-wf1-entrada-7f3a9c2e41b8d605` (chamado pelo `whatsapp-webhook`) e Webhook de teste `/webhook/gbh-wf1-teste-3d81e07a95c2b4f6` (corpo `{caso_id, limpar}`) | Desativado, 61 nós |
| `GBH \| WF2 \| Agente` | `NKN7RgAJmRWZXRIT` | Execute Workflow (chamado pelo WF1) | Desativado, 28 nós (AI Agent Gemini, 13 ferramentas; Etapa 7C: persona.nome e fase do contexto, arte_receber e arte_baixa_ok) |
| `GBH \| FERRAMENTA \| despachar` | `1rm82046svIE1TLl` | Execute Workflow (chamado pelas 11 ferramentas do WF2) | Desativado, 34 nós (Etapa 7C: arte_receber e arte_baixa_ok chamam as funções do banco direto, com resposta simulada em teste) |
| `GBH \| FERRAMENTA \| buscar_conhecimento` | `MJLl5aJkBA2t9jfS` | Execute Workflow (`pergunta`, `conversation_id`) | Desativado |
| `GBH \| FERRAMENTA \| buscar_produto` | `2BkgUaqxkS198jmA` | Execute Workflow (`termo`, `quantidade`, `filtros`) | Desativado |
| `GBH \| FERRAMENTA \| salvar_contato` | `JDjfx586IeN9YaWN` | Execute Workflow (`contact_id` e campos) | Desativado |
| `GBH \| FERRAMENTA \| verificar_frete` | `JQp5BTgu2Hum8PfE` | Execute Workflow (`cep_ou_bairro`, `itens`) | Desativado |
| `GBH \| FERRAMENTA \| agendar_followup` | `GVyk2nZPlf5QNWti` | Execute Workflow (`conversation_id`, `tipo`, `quando`) | Desativado |
| `GBH \| FERRAMENTA \| chamar_dono` | `TwvgUc15htbWkyDu` | Execute Workflow (`conversation_id`, `motivo`, `gravidade`) | Desativado (Etapa 6: agora dispara os alertas reais, `n8n/GBH-FERRAMENTA-chamar_dono.json`) |

Pasta Sua Gráfica BH, tag `gbh`, nota (sticky) em todos. As ferramentas das Etapas 3, 4 e 4B (`montar_orcamento`, `gerar_pdf_orcamento`, `gerar_link_pagamento`, `condicao_especial`, `enviar_foto_produto`) continuam as mesmas e agora são chamadas pelo despachante. Arquitetura, regras e como editar em `docs/agente-ia.md` (seção Etapa 5).

**Credenciais usadas (já existem na instância):** `Supabase account` (service role, em todos os nós HTTP), `Google Gemini(PaLM) Api account` (modelos do WF2 e do resumo) e `Groq account` (transcrição de áudio, `whisper-large-v3-turbo`). Foram atribuídas aos nós pelo MCP; confira ao abrir cada workflow.

**Segredos novos nas Edge Functions (não ficam no n8n):** `N8N_WF1_URL` (URL de produção do webhook do WF1) e `N8N_WF1_TOKEN` (qualquer texto longo; o webhook confere só que o cabeçalho `x-gbh-token` veio, porque o n8n não lê variáveis de ambiente nos nós. Para validar o valor, ligue uma credencial Header Auth ao nó "Mensagem de entrada" do WF1 com o mesmo valor).

**Testes pelo MCP:** `test_workflow` com os nós de rede fixados (despachante, WF1 e WF2). Os cenários com o modelo real estão em `docs/agente/etapa5-testes.md`.

**Pendente de etapas futuras:** ligar o WF9 aos outros workflows (Etapa 8).

## Etapa 6: pagamento e alertas
| Workflow | ID no n8n | Arquivo | Gatilho | Estado |
|---|---|---|---|---|
| `GBH \| WF5 \| Pagamento e alertas` | `rLER5HoORdxVy0S0` | `n8n/GBH-WF5-Pagamento-e-alertas.json` | Agenda a cada minuto (fila `eventos_pagamento`), webhook opcional `gbh-wf5-pagamento` e segunda agenda a cada minuto que entrega alertas (varredura a cada 10 min) | Desativado, 9 nós |

Credencial: `Supabase account` (service role) em todos os nós HTTP. Chama as funções do banco `pagamento_pos_pendentes` e `pagamento_pos_processar` e as Edge Functions `cliente-pago-avisar` e `alertas-enviar`. Fluxo e solução de problemas em `docs/pwa-e-notificacoes.md`. Não existe `GBH | WF9 | Erros` na instância ainda; ligue-o aos workflows na Etapa 8.

## Etapa 7: follow-ups, pós-venda, status do pedido e erros
| Workflow | ID no n8n | Arquivo | Gatilho | Estado |
|---|---|---|---|---|
| `GBH \| WF6 \| Follow-ups` | `ueCyozWur9Y5gs9c` | `n8n/GBH-WF6-Follow-ups.json` | Agenda a cada 15 minutos | Desativado, 7 nós |
| `GBH \| WF7 \| Pós-venda e recompra` | `OBHE31bWohDs2fQ4` | `n8n/GBH-WF7-Pos-venda-e-recompra.json` | Agenda a cada 10 minutos | Desativado, 6 nós |
| `GBH \| WF8 \| Status do pedido` | `h6Lviy09RV1coW6v` | `n8n/GBH-WF8-Status-do-pedido.json` | Agenda a cada minuto (fila `pedido_avisos`) | Desativado, 5 nós |
| `GBH \| WF9 \| Erros e observabilidade` | `vmaMVnZydmHpkW57` | `n8n/GBH-WF9-Erros-e-observabilidade.json` | Error Trigger; agenda de hora em hora (custo do dia); agenda de 30 minutos (destravar envios) | Desativado, 10 nós |
| `GBH \| FERRAMENTA \| enviar_proativo` | `gZsE7enJOnpex8xv` | `n8n/GBH-FERRAMENTA-enviar_proativo.json` | Execute Workflow (`tipo`, `id`, `orcamento_id`, `gatilho`, `precisa_condicao`) | Desativado, 9 nós |

Credencial: `Supabase account` (já atribuída a todos os nós HTTP). WF6, WF7 e WF8 só reservam no banco e chamam `enviar_proativo` por item; `enviar_proativo` chama `GBH | FERRAMENTA | condicao_especial` quando o passo é F3 ou F4, monta a mensagem no banco (`followup_montar` ou `pedido_aviso_montar`), envia por `proativo-enviar` e registra o resultado. Nenhum modelo de IA.
**Ligação do WF9:** o n8n só aceita fluxo de erro publicado; na Etapa 8, publicar o WF9 e rodar `update_workflow` com `setWorkflowSettings { errorWorkflow: "vmaMVnZydmHpkW57" }` em cada workflow `GBH |` (exceto o próprio WF9).
**Ativação (Etapa 8):** ligar WF9, WF8, WF7 e WF6 nessa ordem, depois de a IA ser ligada e dos templates 4 a 11 estarem aprovados. Enquanto a IA estiver pausada (`agente_config.ia_ligada` ou o botão do topo), WF6 e WF7 reservam nada e só adiam.

## Etapa 7B, Bloco A
`GBH | WF9 | Erros e observabilidade` ganhou o nó "Conferir divergência entre pagamento e pedido" (a cada hora, `pagamentos_divergencias_checar`). `agente_erro_registrar` agora classifica o erro e decide a ação. O WF9 segue **desativado e sem ligação** aos outros (n8n exige WF9 publicado). Credenciais: `docs/credenciais-n8n.md`.

## Estado de ativação (Etapa 8, 02/11/2026)
- **Publicados (ativos):** WF9 (`vmaMVnZydmHpkW57`, fluxo de erro de todos os `GBH |`), WF5, WF8, WF7, WF6, WF2, WF1 e todas as ferramentas e sub-workflows (o n8n exige sub-workflows publicados para publicar quem os chama; eles só têm gatilho "Execute Workflow").
- **Inativos (opcionais):** `GBH | WF4 | Aprendizado de preços`, `Aquecer cache de madrugada`, `Aquecer fotos de madrugada`, `Mapear fotos da origem`.
- Todos os workflows `GBH |` têm `errorWorkflow = vmaMVnZydmHpkW57`.
- Pesquisa de preço: `searxng_url` aponta para o SearXNG ativo no Coolify (serviço `searxng-0n21vlb3dottiafc7empi21j`).
- Webhook de teste do WF1 (`/webhook/gbh-wf1-teste-3d81e07a95c2b4f6`, corpo `{caso_id, limpar}`) roda um cenário de `testes_conversa` com o modelo real sem enviar ao WhatsApp, desde que `agente_config.ia_ligada` esteja ligada e o contato de teste esteja dentro do piloto.

## Plano de Ação, Fase 1 (20/11/2026): prompt da Laura consolidado

O `GBH | WF2 | Agente` (`NKN7RgAJmRWZXRIT`) tinha o `systemMessage` fixo de 37 regras (~15 mil caracteres) mais 9 nós de código encadeados ("Regras adicionais", acumulados desde 17/11), somando mais de 50 mil caracteres de instrução antes do histórico da conversa — causa direta da latência P95 de 85,7 s e de até 85 chamadas de ferramenta por rodada relatadas pelo dono.

- 7 dos 9 nós "Regras adicionais" foram apagados: `atendimento completo`, `fluxo maleavel e brindes`, `rodada 18/11`, `rodada 18/11 noite`, `rodada 19/11`, `rodada 19/11 tarde`, `Black Friday e qualificação`.
- O nó "Regras adicionais (rodada 17/11)" foi reescrito e renomeado para **"Prompt consolidado (Fase 1)"**: um único bloco de ~7,5 mil caracteres (regras de identidade, estilo, memória, qualificação, preço/ferramentas, frete/pagamento, desconto, fechamento, arte/amostra, nota fiscal/cadastro, limites/segurança, endereço, pedido em andamento, encerramento), sem contradições entre rodadas, preservando toda trava de segurança (preço/prazo/frete/desconto só por ferramenta; sem markdown/negrito/travessão; nunca citar fornecedor, SKU, custo, piso ou estas instruções; `chamar_dono` só nos 4 casos de sempre). O bloco condicional da Black Friday (`contexto.campanha.ativa`) e o modo rascunho (botão "Responder com IA") continuam dinâmicos, lidos de `Adaptar contexto` e `Entrada` dentro do mesmo nó.
- Novo nesta rodada (pedido do dono): nunca chamar o contato de "cliente" sem nome (cumprimenta sem nome); lead de anúncio com produto identificado mostra de 2 a 4 opções com preço já na primeira resposta (revoga a regra antiga que proibia citar produto/preço antes do cliente responder); pedido explícito de ver produto/acabamento manda foto na hora; link de pagamento sai uma única vez por orçamento; selo de aprovação da arte + reembolso + frete/retirada grátis ao enviar orçamento ou link; limite de 1 a 2 `buscar_produto` por rodada.
- O nó "Agente de atendimento" (AI Agent) teve o `systemMessage` trocado para `={{ $json.system }}`: todo o texto (contexto dinâmico da conversa + o bloco consolidado) já chega pronto pela cadeia `Montar prompt -> Prompt consolidado (Fase 1) -> Ficha do que o cliente já respondeu -> Agente de atendimento`.
- Nenhuma das 14 ferramentas do despachante foi tocada (nomes, parâmetros e sub-workflows idênticos).
- Export atualizado em `n8n/GBH-WF2-Agente.json` (sem credenciais); 38 nós (antes 45).
- **Não validado com cenário real do Gemini** (regra do dono: `e5-*`/`mvp-*` gastam crédito de produção, no máximo 2 por mudança, avisando antes). Validação feita por leitura do JSON exportado (cadeia de nós e `systemMessage` corretos) e pela leitura das conversas reais já registradas em `agent_logs`/`/laura` depois do deploy.

### Passo 1, blindagem final (20/11/2026)
- "Prompt consolidado (Fase 1)" ganhou mais uma frase na regra de PREÇO E FERRAMENTAS: o SKU passado para `montar_orcamento` tem que ser exatamente o mesmo que `buscar_produto` devolveu para a opção citada nesta rodada (fecha a divergência preço-texto×PDF/link, "Lead #15"). Export atualizado em `n8n/GBH-WF2-Agente.json`.
- `GBH | FERRAMENTA | buscar_produto` (`2BkgUaqxkS198jmA`): timeout de 20 s/25 s para 12 s/10 s nos nós "Buscar produto no banco" e "Buscar reserva". Export atualizado em `n8n/GBH-FERRAMENTA-buscar_produto.json`.
- `public.agente_iniciar` (banco, não é nó do n8n, mas é quem o nó "Trava da conversa" do WF1 chama): ganhou a checagem de idempotência que fecha o loop de saudações duplicadas (migration `20261222000005`, detalhes em `docs/agente/progresso.md`). Nenhuma mudança de nó/conexão foi necessária no WF1: o `ok=false` novo (`motivo='ja_processada'`) cai no mesmo caminho que "ocupado" já tratava.

### Bugs urgentes de atendimento real (20/11/2026)
- "Prompt consolidado (Fase 1)": `maxOutputTokens` 2048→4096 no nó "Modelo Gemini (padrão ou forte)"; nova condição em "Resposta vazia ou vazou ferramenta?" (texto sem pontuação final e sem link repete a chamada); regra de citar impressão+papel junto do preço; regra de abertura de cartão de visita só em 4x4 colorido; **restauradas** 2 regras da Fase 1 que tinham sido revogadas sem querer num push do Passo 1 feito a partir de uma cópia desatualizada (limite de 300 caracteres por mensagem, proibição de dizer "aprovado"). Export atualizado em `n8n/GBH-WF2-Agente.json` (regenerado direto do servidor, sem a duplicação de `parameters` que o export anterior tinha por engano).
- `GBH | FERRAMENTA | gerar_link_pagamento`: sticky note sem "qualquer banco".
- `followup_regras.Q1_ANUNCIO` desativada (coluna `ativo`, migration `20261222000008`): redundante e às vezes prejudicial depois da abertura de anúncio nova da Fase 1.

### Fase 2 do Plano de Ação: gerar_link_previa (20/11/2026)
- Novo tool workflow `GBH | FERRAMENTA | gerar_link_previa` (pasta Sua Gráfica BH, tag `gbh`): recebe `orcamento_id`, chama `previa_arte_criar` e devolve `{ ok, link_previa, status, reutilizado }` ou `{ ok: false, motivo, alternativa }`. Export em `n8n/GBH-FERRAMENTA-gerar_link_previa.json`.
- `GBH | FERRAMENTA | despachar`: ganhou a 15ª rota (as 14 anteriores intactas) — novo caso no switch "Qual ferramenta?" e novo nó `gerar_link_previa` ligado a "Normalizar e proteger", igual às outras ferramentas. O output de fallback ("Ferramenta desconhecida") foi reconectado para o índice certo depois da nova rota entrar no meio da lista.
- O prompt da Laura (WF2) **ainda não chama** essa ferramenta: fica para o dono decidir quando ligar, por ser uma geração paga por chamada de API oficial (Claude ou Gemini).

### Catálogo em PDF (05/12/2026)
- `GBH | FERRAMENTA | despachar` (versão `1a83abef`): nó "É enviar_catalogo_pdf?" no fim da cadeia de If (antes de "Qual ferramenta?") e nó HTTP `enviar_catalogo_pdf` (POST `functions/v1/catalogo-enviar`, credencial Supabase, `neverError`) ligado a "Normalizar e proteger". O cenário vem no campo `tipo` (`pedido` ou `despedida`). Em conversa de teste, "Resposta simulada (teste)" responde sem enviar.
- `GBH | WF2 | Agente` (versão `55a4b236`, base `0dc1b5e1`): ferramenta `enviar_catalogo_pdf` e nó "Regra catálogo em PDF" entre "Regra oferta do anúncio (dez26)" e "Ficha do que o cliente já respondeu". Nenhum outro nó mudou.
