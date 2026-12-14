-- A função "conhecimento" só indexa trechos com resposta_pronta; o trecho de acabamentos de cordões e credenciais não tinha e por isso
-- nunca ganhou vetor. Aditiva e idempotente (só preenche quando está vazio). Sem valor nem prazo de memória.
-- O gatilho conhecimento_antes volta "revisar" para true quando o texto muda num trecho já revisado; por isso a revisão é marcada e desmarcada.
set lock_timeout = '5s';

update public.conhecimento set
  resposta_pronta = 'No cordão dá pra escolher o fecho: mosquetão duplo giratório ou argola com clips jacaré duplo. Na credencial o furo pode ser redondo de 4 ou 5 mm, ou oval pro clips jacaré. Pra quando você precisa disso pronto?',
  revisar = true, embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'acabamentos-cordoes-credenciais' and coalesce(resposta_pronta, '') = '';

update public.conhecimento set revisar = false, embedding = null, embedding_em = null, atualizado_em = now()
where slug = 'acabamentos-cordoes-credenciais' and revisar and coalesce(resposta_pronta, '') <> '';
