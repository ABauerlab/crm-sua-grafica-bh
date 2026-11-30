-- Lote 3: índice trigram na busca da vitrine por SKU (private.loja_atributos.busca), igual ao que já existia em ecommerce_products.
create index if not exists loja_atributos_busca_trgm on private.loja_atributos using gin (busca gin_trgm_ops);
analyze private.loja_atributos;
