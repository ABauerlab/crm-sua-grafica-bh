-- Trava de valor confirmado: valor_br formata como a Laura escreve.
do $$ begin
  assert private.valor_br(144.99) = 'R$ 144,99', 'formato 144,99';
  assert private.valor_br(1181.42) = 'R$ 1.181,42', 'formato milhar';
end $$;
