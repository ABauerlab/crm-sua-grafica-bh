# Prospecção de eventos e expositores (MG inteira), 13/12/2026

Módulo `/prospeccao` do CRM: o radar semanal acha feiras e congressos de Minas Gerais, o dono aprova os que interessam, o extrator lista os expositores e enriquece só dado comercial público, e a **Fila de Ligações** (mobile-first) organiza quem ligar. Quem pedir WhatsApp na ligação vira contato com opt-in e abre direto na Inbox.

## Regras que não mudam
- **Nenhum envio automático.** Nem a Laura nem os workflows PROSP-1/PROSP-2 mandam mensagem a expositor da fila. O único envio nasce do clique do operador: "Pediu WhatsApp" (opt-in dado na ligação; só cria contato e conversa em modo humano, sem enviar) ou, desde 13/12/2026 (ajuste do dono), "Prospectar no WhatsApp (1 clique)", que manda o template `prospeccao_evento_b2b` (ver abaixo).
- **LGPD B2B:** só dado comercial divulgado pela própria empresa (empresa, segmento, cidade, telefone comercial, site, Instagram comercial, e-mail comercial). Sem CPF nem dado pessoal sensível.
- **Custo controlado (decisão do dono, 13/12/2026):** o radar roda todo dia e aprova sozinho os eventos elegíveis, mas só até o teto diário de extrações (`app_settings.prospeccao.max_extracoes_dia`, padrão 4, ajustável na aba Eventos). Cada extração enriquece no máximo 40 empresas. Evento sem lista divulgada tenta de novo até 3 vezes, com 5 dias entre as tentativas.
- **Sem acesso anon:** tabelas com RLS (`private.is_staff()`), RPCs só para equipe logada ou service role, Edge Function com JWT.
- Fornecedor nunca é citado.

## Banco (migration `20261231000064_prospeccao_eventos.sql`)
- Tabelas: `prospeccao_eventos` (status `novo` > `aprovado` > `extraindo` > `pronto`, ou `ignorado`/`encerrado`; chave `chave_dedup` = nome|data|cidade normalizados), `prospeccao_expositores` (status `fila`, `retentar`, `whatsapp_aberto`, `sem_interesse`, `invalido`; `chave_dedup_evento` única), `prospeccao_ligacoes`.
- Gatilho de expositor: normaliza o telefone (só dígitos, DDI 55) e cruza com `contacts` (considera a variante com 9º dígito), preenchendo `contact_id` e `ja_cliente`.
- RPCs (`security definer`, exigem equipe ou service role): `prospeccao_evento_salvar` (upsert sem sobrescrever decisão humana; classifica `bh_rmbh` x `interior`), `prospeccao_evento_decidir` (`aprovar`/`ignorar`), `prospeccao_evento_marcar` (extraindo/aprovado com erro), `prospeccao_expositores_importar_lote` (até 200; gera o gancho de abertura no banco, sem travessão; marca o evento `pronto`), `prospeccao_registrar_ligacao`, `prospeccao_fila_listar`, `prospeccao_eventos_listar`, `prospeccao_resumo_funil`.
- Desfechos: `nao_atendeu` reagenda +2 dias úteis às 09h (até 3 tentativas, na 3ª vira `sem_interesse`); `reagendado` retenta; `pediu_whatsapp` exige telefone, cria ou reutiliza o contato (tags `prospeccao`, origem "prospeccao_eventos: <evento>"), marca `marketing_consent = opted_in` (se o contato já pediu PARAR, não muda e devolve `aviso`) e cria a conversa em modo humano; `ja_fechou`/`sem_interesse` encerram; `numero_invalido` invalida.
- Gancho: BH/RMBH sugere "retirar na Praça Sete ou receber aqui na região"; interior sugere "enviamos rápido pelos Correios".

## Edge Function `prospeccao-disparar` (JWT + equipe)
- `rodar_radar`: chama o webhook do PROSP-1.
- `extrair_expositores`: confere o evento, marca `extraindo` e chama o webhook do PROSP-2 com `{evento_id, nome, cidade, data_inicio, url_oficial, url_expositores}`. Se o segredo faltar ou o n8n falhar, volta o evento para `aprovado` com `ultimo_erro` e devolve mensagem clara (nunca fica travado em "extraindo").
- Segredos (Supabase > Edge Functions > Secrets): `N8N_PROSPECCAO_RADAR_WEBHOOK_URL`, `N8N_PROSPECCAO_EXTRATOR_WEBHOOK_URL`, `N8N_PROSPECCAO_TOKEN` (enviado no cabeçalho `x-prospeccao-token`). O caminho do webhook do n8n é o segredo real (não adivinhável); o cabeçalho é exigido, mas o n8n só confere a presença.

## Workflows do n8n (pasta Sua Gráfica BH, publicados, exports em `n8n/`)
- **GBH | PROSP-1 | Radar Eventos MG** (`n8n/GBH-PROSP-1-Radar-Eventos-MG.json`): todo dia às 6h (America/Sao_Paulo) ou botão "Rodar radar agora" (8 buscas em vez de 4). O DuckDuckGo bloqueia o servidor do n8n com CAPTCHA, por isso a descoberta usa o Gemini com pesquisa do Google: 5 agendas fixas (Expominas BH, Minascentro, Center Convention Uberlândia, Expominas Juiz de Fora, Eventbrite MG) e 4 buscas por dia que rodam a matriz de 12 categorias (feiras, congressos, moda, gastronomia, casamento, agro, construção, tecnologia, saúde, negócios, festivais, esportes) por 7 regiões de MG (BH sempre presente). Aceita todo tipo de evento com público e empresas participantes, com início entre 7 e 150 dias, e descarta online, curso e show de artista sem perfil de feira. Grava por `prospeccao_evento_salvar`, chama `prospeccao_auto_aprovar` (teto diário, prioridade para feira e congresso, depois porte e data) e dispara o PROSP-2 de cada evento aprovado. Com evento novo na execução agendada, cria o alerta `prospeccao_eventos` (baixa gravidade) para o dono.
- **GBH | PROSP-2 | Extrator & Enriquecedor** (`n8n/GBH-PROSP-2-Extrator-Expositores.json`): lê a página de expositores (ou descobre a partir do site oficial; aceita PDF público), extrai até 40 empresas, enriquece com site, telefone comercial, Instagram e segmento a partir de busca pública (DuckDuckGo HTML) e das páginas de contato, com guarda de nome para não pegar telefone de outra empresa, e grava por `prospeccao_expositores_importar_lote`. Sem lista acessível, o evento volta para `aprovado` com a mensagem pedindo "Adicionar expositores". Erro global também devolve o evento para `aprovado`.
- Ambos: `executionTimeout` 300 s, retry máximo 2, sem agente com ferramentas, sem credencial no export, sem nó de WhatsApp (contrato em `scripts/test-contratos.ts`).

## Como operar
1. Aba **Eventos**: nada a fazer, o radar roda todo dia e busca os expositores sozinho (interruptor e limite diário no topo da aba). Em "Novos, aguardando a busca" ainda dá para **Aprovar e buscar expositores** na hora ou **Ignorar**. Evento sem lista pública: **Adicionar expositores** (um ou lista colada `nome; telefone; site; instagram`).
2. Aba **Fila de ligações**: filtros Pendentes hoje, Retentativas, Já clientes, BH/RMBH, Interior. Ligar pelo botão grande, registrar o desfecho em um toque.
3. **Pediu WhatsApp** abre a conversa na Inbox; a partir dali o atendimento é manual (catálogo PDF ou orçamento comparativo).
4. Aba **Resultado**: funil e últimas ligações.

## Para melhorar a taxa de telefones (opcional)
Não há API de busca (Serper, Tavily) no n8n; o enriquecimento usa DuckDuckGo HTML e as páginas dos sites. Uma chave Serper ou Tavily elevaria bem a taxa de telefone comercial encontrado.

## Testes
`supabase/tests/prospeccao_eventos.sql` (rollback em produção), contratos em `scripts/test-contratos.ts`, capturas em `docs/telas/prospeccao/` (`node scripts/screenshots-prospeccao.cjs`, checa 44 px, 16 px e rolagem horizontal no celular).

## Prospecção de 1 clique (13/12/2026, migration 065)
- **Template** `prospeccao_evento_b2b` (MARKETING, pt_BR, id Meta 29453239191008482): corpo com `{{1}}` empresa, `{{2}}` evento, `{{3}}` "cidade, DD/MM"; botões de resposta rápida "Quero ver o catálogo" e "Não tenho interesse". Enviado pela Meta como PENDING; o botão só libera quando `templates_cache.status = APPROVED` (sincronize em Templates). Enquanto isso o card mostra "aguardando aprovação da Meta" e o botão fica desabilitado.
- **Botão** "Prospectar no WhatsApp (1 clique)" no card da Fila: Edge Function `prospeccao-disparar` (ação `prospectar_whatsapp`, equipe logada) > `prospeccao_disparo_reservar` (travas) > Meta > `prospeccao_disparo_confirmar`. Se a Meta recusar, a reserva é cancelada e o telefone segue livre.
- **Travas no banco (nenhuma é pulada):** um disparo por telefone para sempre (`prospeccao_disparos.telefone_normalizado` único, confere a variante com 9º dígito, vale em qualquer evento futuro); nunca para `contacts.optout`, supressão de marketing ou quem clicou "Não tenho interesse"; nunca para telefone com conversa nos últimos 14 dias ou `needs_human`; máximo de 20 disparos por dia (data de Brasília), com trava por advisory lock; evento já passado ou ignorado também bloqueia. A Fila mostra o motivo (`bloqueio_texto`) e desabilita o botão.
- **Depois do envio:** contato criado ou reaproveitado (tags `prospeccao` e `bh_rmbh`/`interior`, origem "prospeccao_eventos: evento", nota com evento, cidade, data e região), conversa com a **Laura LIGADA** (`modo_atendimento = ia`, `ai_handled`), `conversations.collected_data.prospeccao` com o contexto do evento, mensagem do template no chat e expositor `whatsapp_aberto`. O disparo não inventa consentimento (`marketing_consent` segue `none`).
- **"Não tenho interesse":** o `whatsapp-webhook` reconhece o texto do botão e chama `prospeccao_optout_botao`, que só age se o telefone recebeu a prospecção: `marketing_consent = opted_out` (logo `contacts.optout`), expositor `sem_interesse` em todos os eventos, `followup_fila` pendente cancelada, e a Laura não é acionada; a confirmação curta é a mesma do PARAR. Quem não recebeu a prospecção segue o fluxo normal.
- **"Quero ver o catálogo":** chega como mensagem normal; o WF2 (nó `Regras Prospecção e diferenciais (dez26)`) manda o catálogo por `enviar_catalogo_pdf` e conduz a conversa.
- **Diferenciais da Laura (WF2):** frete grátis no Centro de BH, arte como cortesia (só com campanha vigente no contexto, sem mês fixo) e envio para todo o Brasil, cada um no máximo UMA vez por conversa e só quando fizer sentido; o template já cita os três, então a Laura não repete.
- **Funil (aba Resultado):** disparos de 1 clique, disparos hoje (de 20), quantos responderam.
- **Risco a acompanhar:** é marketing para quem não deu opt-in antes. Se a nota de qualidade do número cair, reduza o limite diário (hoje fixo em 20 na migration) e confira o índice de bloqueios em `/laura`.
- Teste: `supabase/tests/prospeccao_disparo.sql` (rollback em produção).

## Automação (13/12/2026)
- **PROSP-2:** sem página de expositores legível (ou sem `url_oficial`), cai no plano B: pesquisa do Google pelo Gemini 3.5 Flash (o Flash-Lite pulava a pesquisa e devolvia lista vazia), até 40 empresas. Depois, uma segunda chamada com pesquisa acha site, telefone comercial e Instagram de quem veio sem site (até 12); sites são lidos direto para telefone e e-mail comerciais. Nunca inventa dado: sem fonte publicada fica vazio.
- **Banco (migration 066):** `prospeccao_eventos.extracao_tentativas`, `extracao_ultima_em`, `aprovacao_automatica`; `app_settings.prospeccao` (`auto_aprovar`, `max_extracoes_dia`, `max_tentativas`, `dias_entre_tentativas`, janela de datas); RPCs `prospeccao_auto_aprovar` (também devolve ao status Aprovado o evento preso em Extraindo há mais de 20 min), `prospeccao_config_ler`, `prospeccao_config_salvar` (limite de 0 a 20) e `prospeccao_evento_url_salvar`. Teste: `supabase/tests/prospeccao_automatica.sql`.
- **Custo estimado:** cerca de 4 buscas do radar por dia + até 4 eventos x 3 chamadas pesquisadas por dia no teto padrão. Desligue no interruptor da aba Eventos ou reduza o limite se quiser gastar menos.
- **Regra mantida:** nenhum WhatsApp automático. O único envio continua sendo o botão de 1 clique do operador.

## Disparo automático controlado (13/12/2026, migration 067)
- Cron `prospeccao-disparo-automatico` (`*/5 12-20 * * 1-5` UTC) chama a função `prospeccao-auto` com `x-cron-secret`. O banco decide (`prospeccao_auto_proximo`): ligado, template `prospeccao_evento_b2b` APPROVED em `templates_cache`, segunda a sexta 09:00 a 17:30 (America/Sao_Paulo), teto do dia (`limite_disparos_dia`, padrão 10, 1 a 20), intervalo mínimo de 25 min, um expositor por rodada.
- Seleção: só celular brasileiro válido (55 + DDD + 9 + 8 dígitos; fixo, 0800, 4003 e 4004 ficam de fora), evento com início entre 15 e 60 dias, BH/RMBH antes do interior. Todas as travas da 065 continuam (um disparo por telefone para sempre, opt-out, conversa ativa em 14 dias).
- Envio único em `_shared/prospeccao-envio.ts` (botão e automático). Meta 131026 (sem WhatsApp): expositor vira `invalido` e a vaga volta ao teto. Erros de qualidade/limite (130429, 131048, 131049, 131056, 368, 130472) ou 3 ou mais "Não tenho interesse" no dia abrem o disjuntor: `disparo_automatico=false`, motivo em `circuito_motivo` e alerta ao dono. Religar pela tela limpa o motivo.
- Custo: aprovação automática de eventos padrão 2 por dia e pula o dia se já houver 40 ou mais expositores com celular válido esperando (`estoque_minimo_pular`).
- Tela: Eventos > painel de automação (interruptor Disparo automático, limite 1 a 20, status do template, motivo do disjuntor). PROSP-1 e PROSP-2 continuam sem nó de WhatsApp.
- Teste com rollback: `supabase/tests/prospeccao_disparo_automatico.sql`.
- Pendência externa: o template segue PENDING na Meta (conferido em 13/12/2026); o automático só começa a enviar depois da aprovação.
