-- Lote 6 (03/12/2026): o classificador do motivo da trava casava pedaços de palavra ("aceito" -> cep, "aprovar" e
-- "comprovante" -> prova, "logo mais" -> logo, "Carol" -> caro). Agora usa palavra inteira nesses termos. Idempotente.
create or replace function private.rec_classificar_trava(p text)
returns text language sql immutable set search_path = '' as $$
  with t as (select lower(extensions.unaccent(coalesce(p, ''))) as s)
  select case
    when s ~ '(golpe|\mconfi(o|ar|avel|anca)\M|e seguro|seguranca|loja fisica|onde (fica|voces ficam|e a loja)|endereco de voces|\mcnpj\M|reclame ?aqui|medo de|nunca comprei|nao conheco|pagar antes|pagamento antecipado|adiantad|garantia|e se nao (chegar|entregar|ficar)|existe mesmo|e de verdade|posso (ir|passar) ai|presencial)' then 'desconfianca'
    when s ~ '(\mcar[oa]s?\M|carissim|salgad|\mpreco|\mvalor|desconto|\mbarat|nao cabe|fora do (meu )?orcamento|puxado|abaixa|faz por|mais em conta|concorr|outra grafica|parcel)' then 'preco'
    when s ~ '(\mprazo|demora|urgen|\ma tempo\M|quando (fica|chega|sai|entrega)|fica pronto|pra (hoje|amanha|segunda|terca|quarta|quinta|sexta|sabado)|ate (amanha|segunda|terca|quarta|quinta|sexta|sabado|dia [0-9])|nao da tempo|quantos dias|dias uteis)' then 'prazo'
    when s ~ '(\mfrete|taxa de entrega|entrega(m|r)? (em|no|na|pra|para|ate|aqui)|\mretir|\mbuscar\M|correios|sedex|\menvio\M|\menviam\M|\mcep\M|motoboy|\muber\M)' then 'frete'
    when s ~ '(\marte\M|logomarca|logotipo|(minha|meu|a|o) logo\M|\mdesign|layout|\mcriar\M|\mcriacao|desenh|arquivo|editavel|vetor|corel|canva|\mmodelo|mockup|\mprevia\M|\mprova\M)' then 'arte'
  end from t;
$$;
revoke all on function private.rec_classificar_trava(text) from public, anon, authenticated;
