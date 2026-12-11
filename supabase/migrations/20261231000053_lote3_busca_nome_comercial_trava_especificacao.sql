-- Lote 3 / item C (11/12/2026, caso 31992829980): a Laura não achava o Photobook Capa Dura 20x25 (PB251..PB254)
-- porque o catálogo descreve só o papel ("COUCHE FOSCO - DIGITAL - 210g", 410 x 255 aberto) e o nome comercial
-- ("Fotolivros Ou Photobooks Capa Dura ... 12 Páginas", 20x25 cm) só existia na vitrine. Ela então inventou medidas
-- (20x20, 15x21) e ofereceu "posso confirmar com a produção".
-- Aditiva e idempotente.
--  1. catalogo.nome_comercial e catalogo.tamanho_comercial (vindos da vitrine) entram na busca e na descrição curta.
--  2. buscar_produto aceita a medida final (20x25) além da medida do arquivo e separa as variantes por nome (páginas).
--  3. Trava de saída: medida ou número de páginas que não veio de ferramenta, do cliente ou da equipe nesta conversa
--     (especificacao:nao_verificada) e oferta passiva de "posso confirmar/ver a possibilidade com a produção"
--     (promessa:oferta_consulta).

set lock_timeout = '10s';

-- ---------------------------------------------------------------------------------------------------------
-- 1. Nome comercial e medida final no catálogo
-- ---------------------------------------------------------------------------------------------------------
alter table public.catalogo add column if not exists nome_comercial text;
alter table public.catalogo add column if not exists tamanho_comercial text;
comment on column public.catalogo.nome_comercial is 'Lote 3: nome da vitrine quando traz informação que a descrição não tem (ex.: Photobook Capa Dura 12 Páginas). Entra na busca.';
comment on column public.catalogo.tamanho_comercial is 'Lote 3: medida final em mm quando difere da medida do arquivo (ex.: photobook 200 x 250 com arquivo 410 x 255).';

-- '20x25cm' -> '200 x 250'; '45x51mm' -> '45 x 51'; '425 x 102 mm (42,5 x 10,2 cm)' -> '425 x 102'
create or replace function private.l3_tamanho_mm(p text)
returns text language sql immutable set search_path to '' as $$
  select case
    when m1 is not null then round(replace(m1[1], ',', '.')::numeric)::int || ' x ' || round(replace(m1[2], ',', '.')::numeric)::int
    when m2 is not null then round(replace(m2[1], ',', '.')::numeric * 10)::int || ' x ' || round(replace(m2[2], ',', '.')::numeric * 10)::int
  end
  from (select regexp_match(lower(coalesce(p, '')), '([0-9]+(?:[.,][0-9]+)?) ?x ?([0-9]+(?:[.,][0-9]+)?) ?mm') m1,
               regexp_match(lower(coalesce(p, '')), '([0-9]+(?:[.,][0-9]+)?) ?x ?([0-9]+(?:[.,][0-9]+)?) ?cm') m2) z
$$;

-- O gatilho passa a indexar o nome e a medida final. Só nome/medida mudando não mexe em atualizado_em
-- (a vitrine e outros sincronismos usam essa data).
create or replace function private.catalogo_antes()
returns trigger language plpgsql set search_path to '' as $function$
declare
  pr public.parametros_comerciais%rowtype;
  v_extra numeric;
begin
  select * into pr from public.parametros_comerciais where id = 1;
  new.sku := nullif(btrim(new.sku), '');
  if new.sku is null then
    new.status_venda := 'sem_sku';
    new.vendavel := false;
  elsif new.status_venda = 'sem_sku' and tg_op = 'UPDATE' then
    -- ganhou SKU: sai de sem_sku
    new.status_venda := 'vender';
    new.vendavel := true;
  end if;
  if new.status_venda in ('sem_sku', 'nao_vender') then new.vendavel := false; end if;
  new.grupo_produto := coalesce(nullif(btrim(new.grupo_produto), ''), new.categoria);
  new.especificacao_normalizada := private.norm_busca(concat_ws(' ', new.categoria, new.descricao, new.cores, new.tamanho_mm,
    case when new.gramatura_g is not null then new.gramatura_g || 'g' end, new.quantidade, new.nome_comercial, new.tamanho_comercial));
  new.maior_lado_mm := private.maior_lado_mm(new.tamanho_mm);
  new.cabe_na_bike := case when coalesce(new.peso_g, 0) > 0 and new.maior_lado_mm is not null
    then new.peso_g <= pr.peso_max_bike_g and new.maior_lado_mm <= pr.lado_max_bike_mm end;
  if tg_op = 'INSERT' or new.custo is distinct from old.custo or new.piso is null then
    new.preco_base_custo := case when new.custo > 0 then private.arredonda_90(new.custo * private.multiplicador_faixa(new.custo)) else 0 end;
    if new.custo > 0 then
      v_extra := private.custos_operacionais(null);
      new.piso := ceil(greatest(new.custo * pr.multiplicador_piso, private.receita_para_lucro(new.custo, v_extra, pr.lucro_liquido_minimo, null)) * 100) / 100;
      new.piso_duro := private.receita_para_lucro(new.custo, v_extra, 0, null);
    else
      new.piso := null; new.piso_duro := null;
    end if;
  end if;
  new.atualizado_em := now();
  if tg_op = 'UPDATE' and (to_jsonb(new) - array['nome_comercial', 'tamanho_comercial', 'especificacao_normalizada', 'atualizado_em'])
                        = (to_jsonb(old) - array['nome_comercial', 'tamanho_comercial', 'especificacao_normalizada', 'atualizado_em']) then
    new.atualizado_em := old.atualizado_em;
  end if;
  return new;
end;
$function$;

create or replace function private.l3_catalogo_nome_sincronizar(p_limite integer default 100000)
returns integer language plpgsql security definer set search_path to '' as $$
declare n integer;
begin
  with f as (
    select c.id, c.tamanho_mm,
           case when exists (select 1 from regexp_split_to_table(private.norm_busca(lf.titulo_card), ' ') t
                              where t <> '' and position(' ' || t || ' ' in ' ' || private.norm_busca(concat_ws(' ', c.categoria, c.descricao, c.cores, c.tamanho_mm,
                                      case when c.gramatura_g is not null then c.gramatura_g || 'g' end, c.quantidade)) || ' ') = 0)
                then left(btrim(lf.titulo_card), 160) end nome,
           private.l3_tamanho_mm(lf.tamanho) tm
      from public.catalogo c join private.loja_familias lf on lf.sku = c.sku
  ), g as (
    select id, nome,
           case when tm is not null and tm is distinct from tamanho_mm
                 and tm is distinct from (split_part(tamanho_mm, ' x ', 2) || ' x ' || split_part(tamanho_mm, ' x ', 1)) then tm end tam
      from f
  )
  update public.catalogo c set nome_comercial = g.nome, tamanho_comercial = g.tam
    from g
   where c.id = g.id and c.id in (select g2.id from g g2 join public.catalogo c2 on c2.id = g2.id
                                   where c2.nome_comercial is distinct from g2.nome or c2.tamanho_comercial is distinct from g2.tam
                                   order by g2.id limit p_limite);
  get diagnostics n = row_count;
  return n;
end $$;
revoke all on function private.l3_catalogo_nome_sincronizar(integer) from public, anon, authenticated;

-- primeira carga em lotes (cerca de 2,5 ms por linha por causa do índice de busca); o restante sai pelo agendamento
select private.l3_catalogo_nome_sincronizar(2000);

do $$ begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') and not exists (select 1 from cron.job where jobname = 'catalogo-nome-comercial') then
    perform cron.schedule('catalogo-nome-comercial', '41 4 * * *', 'select private.l3_catalogo_nome_sincronizar(100000)');
  end if;
end $$;

-- Sinônimos de photobook (o cliente fala "livro de fotos", "álbum", "livro de assinaturas")
insert into public.sinonimos (grupo, termo, origem)
select 'fotolivro', t, 'manual'
  from unnest(array['photobook', 'fotolivro', 'foto livro', 'livro de foto', 'album de foto', 'livro de assinatura']) t
 where not exists (select 1 from public.sinonimos s where s.grupo = 'fotolivro' and s.termo = t);

-- ---------------------------------------------------------------------------------------------------------
-- 2. buscar_produto: medida final, variantes por nome e descrição curta com o nome comercial
-- ---------------------------------------------------------------------------------------------------------
do $$
declare
  d text := pg_get_functiondef('private.buscar_produto_base(text,integer,jsonb)'::regprocedure);
  o text;
begin
  if position('/* l3_nome_comercial */' in d) > 0 then return; end if;
  o := d;
  -- a medida final (tamanho_comercial) vale como a medida do arquivo nos filtros de tamanho
  d := replace(d, 'c.tamanho_mm ilike ''%'' || ', 'concat_ws('' | '', c.tamanho_mm, c.tamanho_comercial) ilike ''%'' || ');
  if d = o then raise exception 'buscar_produto_base: filtro de tamanho não encontrado'; end if;
  -- variantes que só diferem no nome (ex.: 12, 24, 36 e 48 páginas) não se fundem
  o := d;
  d := replace(d, 'select distinct on (c.categoria, c.descricao, c.cores, c.tamanho_mm) c.id, b.score,',
                  'select distinct on (c.categoria, c.descricao, c.cores, c.tamanho_mm, c.nome_comercial) c.id, b.score, /* l3_nome_comercial */');
  d := replace(d, 'order by c.categoria, c.descricao, c.cores, c.tamanho_mm,
            case when v_qtd is null',
                  'order by c.categoria, c.descricao, c.cores, c.tamanho_mm, c.nome_comercial,
            case when v_qtd is null');
  if d = o or position('c.tamanho_mm, c.nome_comercial,' in d) = 0 then raise exception 'buscar_produto_base: distinct on não encontrado'; end if;
  -- a opção leva o nome comercial e a medida final para a Laura saber o que está oferecendo
  o := d;
  d := replace(d, 'c.prazo_dias_uteis, c.vendavel, f.score, c.preco_base_custo,',
                  'c.prazo_dias_uteis, c.vendavel, f.score, c.preco_base_custo, c.nome_comercial, c.tamanho_comercial,');
  d := replace(d, '''descricao_curta'', concat_ws('' '', initcap(lower(r.categoria)), r.descricao, r.cores, case when private.categoria_3d(r.categoria) then r.tamanho_final else r.tamanho_mm end),',
                  '''descricao_curta'', concat_ws('' '', initcap(lower(r.categoria)), r.nome_comercial, r.descricao, r.cores, case when private.categoria_3d(r.categoria) then r.tamanho_final else r.tamanho_mm end, case when r.tamanho_comercial is not null then ''(tamanho final '' || replace(r.tamanho_comercial, '' x '', ''x'') || '' mm)'' end),');
  if d = o or position('r.nome_comercial, r.descricao' in d) = 0 or position('c.nome_comercial, c.tamanho_comercial,' in d) = 0 then
    raise exception 'buscar_produto_base: descrição curta não encontrada';
  end if;
  execute d;
end $$;

-- ---------------------------------------------------------------------------------------------------------
-- 3. Trava de saída: especificação não verificada e oferta passiva de consulta
-- ---------------------------------------------------------------------------------------------------------
-- medidas citadas em mm ('200x250'); "4x4"/"4x0" de cor e "2x 82,49" de parcela não contam
create or replace function private.l3_medidas(p text)
returns text[] language sql immutable set search_path to '' as $$
  select coalesce(array_agg(distinct v), '{}') from (
    select case
      when m[4] ~ 'mm' then round(replace(m[1], ',', '.')::numeric)::int || 'x' || round(replace(m[3], ',', '.')::numeric)::int
      else round(replace(m[1], ',', '.')::numeric * 10)::int || 'x' || round(replace(m[3], ',', '.')::numeric * 10)::int end v
    from regexp_matches(regexp_replace(lower(coalesce(p, '')), '\s*(cm|mm|cent[ií]metros?)?\s*(de\s+)?(altura|largura|comprimento|alt|larg)?\s*(×|x|\*|por)\s*', ' x ', 'g'),
                        '(?<![0-9.,])([0-9]{1,3}([.,][0-9])?) x ([0-9]{1,3}(?:[.,][0-9])?)(?![.,]?[0-9]) ?(cm|mm|cent[ií]metros?)?', 'g') m
    where (m[4] is not null or greatest(replace(m[1], ',', '.')::numeric, replace(m[3], ',', '.')::numeric) <= 120)
      and not (m[4] is null and m[1] ~ '^[0-4]$' and m[3] ~ '^[0-4]$')
  ) z
$$;

-- medidas do jeito que o catálogo guarda ('410 x 255', '20x25cm' já convertido)
create or replace function private.l3_medidas_catalogo(p text)
returns text[] language sql immutable set search_path to '' as $$
  select coalesce(array_agg(distinct m[1] || 'x' || m[2]), '{}') from regexp_matches(coalesce(p, ''), '([0-9]+) ?x ?([0-9]+)', 'g') m
$$;

create or replace function private.l3_paginas(p text)
returns text[] language sql immutable set search_path to '' as $$
  select coalesce(array_agg(distinct (m[1]::int)::text), '{}')
    from regexp_matches(lower(coalesce(p, '')), '(?<![0-9])([0-9]{1,3}) ?(p[aá]ginas|p[aá]gs?\.?(?![a-z]))', 'g') m
$$;

create or replace function private.l3_medida_bate(a text, lista text[])
returns boolean language sql immutable set search_path to '' as $$
  select exists (select 1 from unnest(lista) l where l ~ '^[0-9]+x[0-9]+$' and (
    (abs(split_part(a, 'x', 1)::int - split_part(l, 'x', 1)::int) <= 3 and abs(split_part(a, 'x', 2)::int - split_part(l, 'x', 2)::int) <= 3)
    or (abs(split_part(a, 'x', 1)::int - split_part(l, 'x', 2)::int) <= 3 and abs(split_part(a, 'x', 2)::int - split_part(l, 'x', 1)::int) <= 3)))
$$;

-- devolve as medidas/páginas do texto que não vieram de ferramenta (SKUs vistos, orçamentos, opções do fornecedor),
-- do cliente (texto, áudio transcrito, nome do arquivo) nem da equipe. Conversa com imagem ou PDF do cliente nas
-- últimas 72 h fica de fora (a Laura leu o arquivo e a medida pode ter vindo dele).
create or replace function private.l3_trava_especificacao(p_conv uuid, p_texto text, p_ref timestamptz default now())
returns text[] language plpgsql stable security definer set search_path to '' as $$
declare
  v_med text[] := private.l3_medidas(p_texto); v_pag text[] := private.l3_paginas(p_texto);
  v_hum text; v_cat text; v_forn text; v_orc text; v_perm text[]; v_pperm text[]; v_fora text[] := '{}';
begin
  if cardinality(v_med) = 0 and cardinality(v_pag) = 0 then return '{}'; end if;
  if exists (select 1 from public.messages mm where mm.conversation_id = p_conv and mm.direction = 'in' and mm.type in ('image', 'document')
              and mm.created_at < p_ref and mm.created_at > p_ref - interval '72 hours') then
    return '{}';
  end if;
  select string_agg(concat_ws(' ', mm.body, mm.meta ->> 'transcricao', mm.meta ->> 'filename'), ' ') into v_hum
    from public.messages mm where mm.conversation_id = p_conv and mm.created_at < p_ref and mm.created_at > p_ref - interval '7 days'
     and (mm.direction = 'in' or mm.sent_by is not null) and mm.deleted_at is null;
  with s as (
    select unnest(e.skus_vistos) sku from public.agente_execucoes e
     where e.conversation_id = p_conv and e.iniciado_em > p_ref - interval '72 hours' and e.iniciado_em <= p_ref
    union select i.sku from public.orcamento_itens i join public.orcamentos q on q.id = i.orcamento_id
     where q.conversation_id = p_conv and q.criado_em > p_ref - interval '72 hours'
    union select oc.sku from public.orcamento_cenarios oc join public.orcamentos q on q.id = oc.orcamento_id
     where q.conversation_id = p_conv and q.criado_em > p_ref - interval '72 hours'
  )
  select string_agg(concat_ws(' ', c.tamanho_mm, c.tamanho_final, c.tamanho_comercial, c.nome_comercial, lf.titulo_card, lf.tamanho, c.descricao), ' | '),
         (select string_agg(o.detalhe::text, ' ') from public.origem_consultas o where o.sku in (select sku from s))
    into v_cat, v_forn
    from public.catalogo c left join private.loja_familias lf on lf.sku = c.sku where c.sku in (select sku from s);
  select string_agg(concat_ws(' ', i.descricao, i.sku), ' ') into v_orc
    from public.orcamento_itens i join public.orcamentos q on q.id = i.orcamento_id
   where q.conversation_id = p_conv and q.criado_em > p_ref - interval '72 hours';
  v_perm := private.l3_medidas(v_hum) || private.l3_medidas_catalogo(v_cat) || private.l3_medidas(v_cat) || private.l3_medidas(v_forn)
         || private.l3_medidas_catalogo(v_forn) || private.l3_medidas(v_orc)
         || array['210x297', '148x210', '105x148', '297x420', '91x51', '90x50'];  -- A4, A5, A6, A3 e cartão de visita padrão
  v_pperm := private.l3_paginas(v_hum) || private.l3_paginas(v_cat) || private.l3_paginas(v_forn) || private.l3_paginas(v_orc);
  select coalesce(array_agg(x), '{}') into v_fora from (
    select 'medida ' || m x from unnest(v_med) m where not private.l3_medida_bate(m, v_perm)
    union all select pg || ' páginas' from unnest(v_pag) pg where not (pg = any (v_pperm))) z;
  return v_fora;
end $$;
revoke all on function private.l3_trava_especificacao(uuid, text, timestamptz) from public, anon, authenticated;

create or replace function private.l3_regex_oferta_consulta()
returns text language sql immutable set search_path to '' as $$
  select '((eu\s+)?(posso|podemos|consigo|conseguimos|poderia|poder[ií]amos)|quer\s+que\s+eu|prefere\s+que\s+eu|se\s+quiser,?\s+eu)\s+(ver|verificar|confirmar|checar|consultar|conferir|perguntar|levantar|analisar|avaliar)\s+(isso\s+|aqui\s+|certinho\s+|direitinho\s+)?((com|junto\s+(a|ao|à)|na|no)\s+(a\s+|o\s+)?(nossa\s+|nosso\s+)?(produ[cç][aã]o|equipe|time|respons[aá]vel|dono|gr[aá]fica|f[aá]brica|setor|pessoal|gerente))'
      || '|(posso|podemos|consigo|quer\s+que\s+eu|prefere\s+que\s+eu|se\s+quiser\s+eu)\s+(ver|verificar|checar|consultar|avaliar)\s+(a\s+)?(possibilidade|viabilidade)'
      || '|(vejo|verifico|confirmo|consulto)\s+(a\s+)?(possibilidade|viabilidade)'
      || '|(veja|verifique)\s+a\s+possibilidade'
$$;

do $$ begin
  if to_regprocedure('private.agente_saida_segura_pre_l3(uuid,text)') is null then
    alter function public.agente_saida_segura(uuid, text) rename to agente_saida_segura_pre_l3;
    alter function public.agente_saida_segura_pre_l3(uuid, text) set schema private;
  end if;
end $$;

create or replace function public.agente_saida_segura(p_execucao uuid, p_texto text)
returns jsonb language plpgsql security definer set search_path to '' as $$
declare
  r jsonb := private.agente_saida_segura_pre_l3(p_execucao, p_texto);
  ex record; v_base text; v_novos text[] := '{}'; v_orient text[] := '{}'; v_fora text[];
begin
  select e.id, e.conversation_id into ex from public.agente_execucoes e where e.id = p_execucao;
  if ex.conversation_id is null or r is null then return r; end if;
  v_base := case when coalesce((r ->> 'ok')::boolean, true) then p_texto
                 when coalesce((r ->> 'soft_only')::boolean, false) then coalesce(r ->> 'texto_saneado', p_texto)
                 else p_texto end;
  if v_base ~* private.l3_regex_oferta_consulta() then
    v_novos := array_append(v_novos, 'promessa:oferta_consulta');
    v_orient := array_append(v_orient, 'Não ofereça "posso confirmar com a produção" nem "ver a possibilidade". Procure de novo com buscar_produto pela medida, páginas ou acabamento que o cliente pediu (o catálogo tem nomes comerciais como photobook, capa dura, páginas) e ofereça a opção real ou a mais próxima com preço e prazo da ferramenta. Só chame chamar_dono se o cliente recusar as opções reais e insistir no sob medida.');
  end if;
  v_fora := private.l3_trava_especificacao(ex.conversation_id, v_base);
  if cardinality(v_fora) > 0 then
    v_novos := array_append(v_novos, 'especificacao:nao_verificada');
    v_orient := array_append(v_orient, 'Você citou ' || array_to_string(v_fora, ', ') || ' sem que uma ferramenta, o cliente ou a equipe tenha dito isso nesta conversa. Chame buscar_produto e ofereça só medidas, páginas e acabamentos que vierem nas opções (ou pergunte ao cliente a medida que ele precisa, sem sugerir números).');
  end if;
  if cardinality(v_novos) > 0 then
    insert into public.agent_logs (conversation_id, actor, action, detail, result, workflow)
    values (ex.conversation_id, 'ia', 'saida_trava_l3', jsonb_build_object('execucao_id', p_execucao, 'motivos', to_jsonb(v_novos), 'fora', to_jsonb(v_fora)), 'bloqueado', 'public.agente_saida_segura');
    r := r || jsonb_build_object('ok', false, 'soft_only', false, 'texto_saneado', null,
      'motivos', coalesce(r -> 'motivos', '[]'::jsonb) || to_jsonb(v_novos),
      'orientacao', concat_ws(' ', r ->> 'orientacao', array_to_string(v_orient, ' ')),
      'texto_seguro', private.l2_frase_neutra(p_execucao::text));
  end if;
  return r;
end $$;
revoke all on function public.agente_saida_segura(uuid, text) from public, anon, authenticated;
grant execute on function public.agente_saida_segura(uuid, text) to service_role;
revoke all on function private.agente_saida_segura_pre_l3(uuid, text) from public, anon, authenticated;
