# Prospecção de eventos e expositores (MG inteira), 13/12/2026

Módulo `/prospeccao` do CRM: o radar semanal acha feiras e congressos de Minas Gerais, o dono aprova os que interessam, o extrator lista os expositores e enriquece só dado comercial público, e a **Fila de Ligações** (mobile-first) organiza quem ligar. Quem pedir WhatsApp na ligação vira contato com opt-in e abre direto na Inbox.

## Regras que não mudam
- **Nenhum envio automático.** Nem a Laura nem os workflows PROSP-1/PROSP-2 mandam mensagem a expositor da fila. O único envio nasce do clique do operador: "Pediu WhatsApp" (opt-in dado na ligação; só cria contato e conversa em modo humano, sem enviar) ou, desde 13/12/2026 (ajuste do dono), "Prospectar no WhatsApp (1 clique)", que manda o template `prospeccao_evento_b2b` (ver abaixo).
- **LGPD B2B:** só dado comercial divulgado pela própria empresa (empresa, segmento, cidade, telefone comercial, site, Instagram comercial, e-mail comercial). Sem CPF nem dado pessoal sensível.
- **Custo controlado:** extração e enriquecimento só rodam em evento aprovado pelo operador (limite de 40 expositores por execução).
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
- **GBH | PROSP-1 | Radar Eventos MG** (`n8n/GBH-PROSP-1-Radar-Eventos-MG.json`): domingo 20h (America/Sao_Paulo) ou botão "Rodar radar agora". Fontes: Expominas BH, Minascentro, Center Convention Uberlândia, Expominas Juiz de Fora, Eventbrite MG e buscas por cidade polo (BH, Montes Claros, Divinópolis, Poços de Caldas, Pouso Alegre, Ipatinga, Governador Valadares, Sete Lagoas). Uma fonte que falha não derruba as outras. Uma chamada direta ao Gemini Flash-Lite (`gemini-3.5-flash-lite`, JSON) filtra B2B com estande, em MG, com início entre 25 e 90 dias. Grava por `prospeccao_evento_salvar`. Na execução agendada com evento novo, cria o alerta `prospeccao_eventos` (baixa gravidade, agrupado) para o dono.
- **GBH | PROSP-2 | Extrator & Enriquecedor** (`n8n/GBH-PROSP-2-Extrator-Expositores.json`): lê a página de expositores (ou descobre a partir do site oficial; aceita PDF público), extrai até 40 empresas, enriquece com site, telefone comercial, Instagram e segmento a partir de busca pública (DuckDuckGo HTML) e das páginas de contato, com guarda de nome para não pegar telefone de outra empresa, e grava por `prospeccao_expositores_importar_lote`. Sem lista acessível, o evento volta para `aprovado` com a mensagem pedindo "Adicionar expositores". Erro global também devolve o evento para `aprovado`.
- Ambos: `executionTimeout` 300 s, retry máximo 2, sem agente com ferramentas, sem credencial no export, sem nó de WhatsApp (contrato em `scripts/test-contratos.ts`).

## Como operar
1. Aba **Eventos**: "Rodar radar agora" ou espere o domingo. Em "Aguardando curadoria", **Aprovar e buscar expositores** ou **Ignorar**. Evento sem lista pública: **Adicionar expositores** (um ou lista colada `nome; telefone; site; instagram`).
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
