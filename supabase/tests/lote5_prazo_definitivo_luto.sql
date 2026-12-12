-- Lote 5: prazo definitivo (sem encaixe), chamar o dono por encaixe recusado e luto sem catálogo comercial.
-- Rodar como um bloco; termina com exceção (nada é gravado).
do $$
declare v_conv uuid; v_fila uuid; r jsonb; n int; v_msgs text[];
begin
  -- 1) a frase do caso Helinho (11/12) e as variações reais dos últimos 14 dias são barradas
  v_msgs := array[
    'Como hoje já encerrou o horário de corte e temos o final de semana, o prazo mais rápido pelo sistema fica pronto na quinta-feira (17/12). Já deixei avisado ao responsável para verificar se existiria alguma possibilidade de encaixe, mas essa data de quinta-feira atenderia você?',
    'Pelo prazo padrão de produção, o material fica pronto na segunda-feira (14/12). Já avisei o responsável aqui pra ver com a fábrica se conseguimos encaixar e antecipar pro dia 12/12.',
    'Entendo demais a sua correria, Filipe! A gente consegue colocar uma prioridade no seu pedido junto à produção pra tentar liberar o quanto antes.',
    'Pra hoje nós não conseguimos, o mais rápido fica pronto na segunda-feira (14/12), e já avisei o responsável pra ver se dá pra encaixar.',
    'Assim que a produção der um retorno sobre a possibilidade de encaixe, te aviso por aqui na mesma hora.'];
  for i in 1..array_length(v_msgs, 1) loop
    if not private.l5_promete_encaixe(v_msgs[i]) then raise exception 'trava nao pegou a frase %: %', i, v_msgs[i]; end if;
  end loop;

  -- 2) frases legítimas do mesmo período NÃO são barradas (zero falsos positivos)
  v_msgs := array[
    'Acabei de te enviar as fotos do nosso crachá em PVC 0,75mm! Ele tem cantos arredondados e furo ovoide para encaixar o cordão.',
    'No metro quadrado em vinil holográfico (R$ 206,38 o m²), conseguimos encaixar com o recorte no formato que você quiser.',
    'É só deixar uma margem de segurança de 3 mm pras bordas e lembrar que o encaixe do retrovisor fica na parte superior.',
    'Pra segunda-feira não conseguimos atender no prazo padrão de produção. O prazo mais rápido pelo sistema fica pronto na quinta-feira (17/12). Essa data atende você?',
    'Pronto, Maria! O prazo de produção é de 3 dias úteis e fica pronto na quarta-feira (16/12). Posso gerar o link de pagamento?'];
  for i in 1..array_length(v_msgs, 1) loop
    if private.l5_promete_encaixe(v_msgs[i]) then raise exception 'falso positivo na frase %: %', i, v_msgs[i]; end if;
  end loop;

  -- 3) varredura nos últimos 14 dias: só as promessas reais (todas mencionam responsável/produção/prioridade/antecipar)
  select count(*) into n from public.messages m
   where m.direction = 'out' and m.sent_by is null and m.type = 'text' and m.created_at > now() - interval '14 days'
     and private.l5_promete_encaixe(m.body)
     and m.body !~* '(respons[aá]vel|produ[cç][aã]o|prioridade|antecip|adiant|fila)';
  if n <> 0 then raise exception 'varredura 14 dias: % falso(s) positivo(s)', n; end if;

  -- 4) chamar o dono para encaixar/antecipar prazo é recusado; reclamação continua passando
  select id into v_conv from public.conversations order by created_at desc limit 1;
  r := public.agente_chamar_dono(v_conv, 'Cliente precisa pra segunda. Veja se dá pra encaixar.', 'alta', 'agente_chamado');
  if r ->> 'motivo' is distinct from 'prazo_definitivo' or (r ->> 'ok')::boolean then raise exception 'chamado por encaixe nao foi recusado: %', r; end if;
  -- (a assinatura de 3 argumentos já era ambígua com a de 4 e não é chamada: o despachante usa a de 4)
  if private.l5_motivo_encaixe('Cliente reclama que o pedido atrasou e quer antecipar a entrega', 'agente_chamado') then raise exception 'reclamacao foi bloqueada'; end if;
  if private.l5_motivo_encaixe('Cliente quer antecipar', 'reclamacao') then raise exception 'tipo critico foi bloqueado'; end if;

  -- 5) o alerta de prazo urgente deixou de pedir encaixe
  if pg_get_functiondef('private.prazo_urgente_alertar(uuid,text)'::regprocedure) ilike '%dá pra encaixar%' then raise exception 'alerta ainda pede encaixe'; end if;

  -- 6) luto: a conversa real do caso Helinho é de luto e o catálogo de despedida é pulado
  select c.id into v_conv from public.conversations c join public.contacts ct on ct.id = c.contact_id where ct.wa_id like '%3193649031';
  if v_conv is not null then
    if not private.l5_conversa_luto(v_conv) then raise exception 'conversa de missa de setimo dia nao foi reconhecida como luto'; end if;
    select m.id into v_fila from public.messages m where m.conversation_id = v_conv and m.direction = 'in' order by m.created_at desc limit 1;
    insert into public.catalogo_despedida_fila (conversation_id, message_id, status) values (v_conv, v_fila, 'pendente')
      on conflict (conversation_id) do update set status = 'pendente', motivo = null, processado_em = null returning id into v_fila;
    r := public.catalogo_despedida_reservar(v_fila);
    if r ->> 'motivo' is distinct from 'luto' then raise exception 'despedida nao pulou por luto: %', r; end if;
    if (select status from public.catalogo_despedida_fila where id = v_fila) <> 'pulado' then raise exception 'fila nao ficou pulada'; end if;
    r := public.catalogo_envio_reservar(v_conv, 'laura', 'despedida');
    if r ->> 'motivo' is distinct from 'luto' then raise exception 'ferramenta da Laura nao respeitou luto: %', r; end if;
    -- o botão manual da Inbox (atendente) continua livre
    r := public.catalogo_envio_reservar(v_conv, 'inbox');
    if r ->> 'motivo' = 'luto' then raise exception 'inbox nao deveria ser barrada por luto'; end if;
  end if;
  -- conversa comum nunca é luto
  select count(*) into n from public.conversations c where private.l5_conversa_luto(c.id);
  if n > 3 then raise exception 'luto demais (%): regex larga', n; end if;

  raise exception 'LOTE5 OK todos os checks (prazo definitivo e luto)';
end $$;
