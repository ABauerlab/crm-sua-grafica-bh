-- Base de conhecimento: trecho antigo de acabamentos de cordões e credenciais (04/11, sem slug, sem vetor, com o nome do fornecedor no título).
-- Reescrito com as regras reais da Sua Gráfica BH: sem valor nem prazo de memória (só a ferramenta de produto e de orçamento informa),
-- só o que existir no catálogo. Aditiva e idempotente. Depois de aplicar, a função "conhecimento" refaz o vetor.
-- O termo do fornecedor é lido do próprio título antigo (nunca escrito aqui); se sobrar qualquer menção em qualquer coluna, a migration aborta.
set lock_timeout = '5s';

do $$
declare v_termo text; v_sobrou int;
begin
  select split_part(regexp_replace(titulo, '^.*Credenciais\s+', ''), ' ', 1) into v_termo
    from public.conhecimento where slug is null and titulo ilike 'Acabamentos de Cord%' limit 1;

  update public.conhecimento set
    titulo = 'Acabamentos de cordões e credenciais',
    slug = 'acabamentos-cordoes-credenciais',
    categoria = 'guia',
    tags = array['cordao', 'credencial', 'cracha', 'acabamento', 'mosquetao', 'jacare', 'trava de seguranca', 'furo'],
    conteudo = 'Cordão personalizado: o fecho pode ser mosquetão duplo giratório ou argola com clips jacaré duplo, e a trava de segurança antipânico é um opcional. Credencial em couchê ou PVC: furo circular simples de 4 mm ou 5 mm (para mosquetão ou cordão) ou furo oval horizontal (para clips jacaré). Fecho, furo e opcionais podem mudar o valor e o prazo do pedido: confirme sempre pela ferramenta de produto e de orçamento e ofereça só o que a busca trouxer. Pergunte a data do evento antes de fechar, para o prazo do acabamento caber.',
    quando_usar = 'Cliente pede cordão, crachá ou credencial e pergunta sobre fecho, mosquetão, clips jacaré, trava de segurança ou furo.',
    fatos = 'Fecho do cordão: mosquetão duplo giratório ou argola com clips jacaré duplo. Opcional: trava de segurança antipânico. Credencial: furo circular de 4 mm ou 5 mm, ou furo oval horizontal (ideal para clips jacaré). Nunca informar valor ou prazo de acabamento de memória: só o que a ferramenta de produto e de orçamento devolver, e só o que existir no catálogo. Perguntar a data do evento.',
    proximo_passo = 'Confirmar modelo, fecho e quantidade pela ferramenta de produto e perguntar para quando precisa.',
    fonte = 'Revisão 14/12/2026', revisar = false, revisado_em = now(),
    embedding = null, embedding_em = null, atualizado_em = now()
  where slug is null and titulo ilike 'Acabamentos de Cord%';

  if v_termo is not null and length(v_termo) >= 3 then
    select count(*) into v_sobrou from public.conhecimento c
     where (c.titulo || ' ' || c.conteudo || ' ' || coalesce(c.quando_usar, '') || ' ' || coalesce(c.resposta_pronta, '') || ' ' || coalesce(c.fatos, '') || ' ' || coalesce(c.proximo_passo, '')
            || ' ' || coalesce(c.fonte, '') || ' ' || coalesce(array_to_string(c.tags, ' '), '') || ' ' || coalesce(c.embedding_texto, '') || ' ' || coalesce(c.categoria, '') || ' ' || coalesce(c.slug, ''))
           ilike '%' || v_termo || '%';
    if v_sobrou > 0 then raise exception 'Ainda há % registro(s) da base de conhecimento com o nome do fornecedor', v_sobrou; end if;
  end if;
end $$;
