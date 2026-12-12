-- Lote 7 (12/12/2026): as opções 1, 2, 3 e 4 saíam sem foto (casos Henrique, ímã flexível, e Davi Reis, caixas).
-- Causa: produto-opcoes só olhava produto_fotos com o SKU exato; a foto real de cada linha já estava em loja_fichas
-- (foto_path, por página da origem), mas nunca era usada, e a foto do grupo (aproximada) é descartada desde o Lote 2.
-- Esta função devolve candidatas em degraus seguros, nunca foto de grupo genérico (POSTAIS, CAIXAS E EMBALAGENS...):
--   nivel 1 (própria): produto_fotos do SKU (aprovada, não aproximada) e, depois, loja_fichas da página do SKU;
--   nivel 2 (mesma linha): outro tamanho/acabamento do MESMO produto (mesma chave sem o último segmento, depois sem os
--            dois últimos, sempre com 3+ segmentos), em produto_fotos (por SKU) ou loja_fichas; vai como "ilustrativa";
--   sem nada disso: devolve [] e o chamador cai em sem_foto.
-- Marca: produto_fotos só entra se aprovada. loja_fichas entra com marca_ok = true, ou com marca_ok nulo SÓ enquanto a
-- verificação automática estiver desligada por decisão do dono (app_settings.loja_fichas.verificar_marca = false: as
-- fotos da origem não têm logo e são as mesmas já publicadas na vitrine). Com a verificação ligada, nulo não passa.
-- Aditiva e idempotente (create or replace). Não devolve URL, caminho da origem nem SKU de outro produto.

create or replace function public.foto_opcao_candidatas(p_sku text, p_limite integer default 4)
returns jsonb
language plpgsql stable security definer set search_path = ''
as $$
declare
  v_sku text := upper(btrim(coalesce(p_sku, '')));
  v_chave text;
  v_seg text[];
  v_len int;
  v_verifica boolean;
  v_res jsonb := '[]'::jsonb;
  v_k int;
  v_pref text;
  v_lim int := greatest(1, least(coalesce(p_limite, 4), 8));
begin
  if not private.dono_ou_servidor() then raise exception 'Sem permissão.' using errcode = '42501'; end if;
  if v_sku = '' then return v_res; end if;

  select coalesce((select (value ->> 'verificar_marca') <> 'false' from public.app_settings where key = 'loja_fichas'), true) into v_verifica;
  select private.loja_chave(m.caminho) into v_chave from public.produto_fotos_mapa m where m.sku = v_sku limit 1;

  -- nível 1a: foto própria do SKU em produto_fotos
  v_res := v_res || coalesce((
    select jsonb_agg(jsonb_build_object('nivel', 1, 'bucket', 'produto-fotos', 'arquivo', x.arquivo_storage, 'bytes', coalesce(x.bytes, 0), 'aproximada', false) order by x.baixa_qualidade, x.ordem, x.criado_em)
      from public.produto_fotos x
     where x.sku = v_sku and x.status = 'aprovada' and x.arquivo_storage is not null and not x.aproximada), '[]'::jsonb);

  if v_chave is not null and v_chave <> '' then
    -- nível 1b: foto da página do próprio SKU em loja_fichas
    v_res := v_res || coalesce((
      select jsonb_agg(jsonb_build_object('nivel', 1, 'bucket', 'loja-produtos', 'arquivo', l.foto_path, 'bytes', 0, 'aproximada', false))
        from public.loja_fichas l
       where l.chave = v_chave and l.status = 'ok' and l.foto_path is not null
         and (l.marca_ok is true or (l.marca_ok is null and not v_verifica))), '[]'::jsonb);

    -- nível 2: mesma linha exata de produto (outro tamanho/acabamento), do mais próximo ao menos
    v_seg := string_to_array(v_chave, '/');
    v_len := coalesce(array_length(v_seg, 1), 0);
    for v_k in 1..2 loop
      -- segmentos 1..3 são '', 'servico', 'detalhe'; exige 3 ou mais segmentos do produto depois deles
      exit when v_len - v_k - 3 < 3;
      v_pref := array_to_string(v_seg[1:v_len - v_k], '/');
      v_res := v_res || coalesce((
        select jsonb_agg(j order by o)
          from (
            select jsonb_build_object('nivel', 2, 'bucket', 'produto-fotos', 'arquivo', f.arquivo_storage, 'bytes', coalesce(f.bytes, 0), 'aproximada', true) as j, 0 as o
              from public.produto_fotos f
              join public.produto_fotos_mapa m2 on m2.sku = f.sku
             where f.sku <> v_sku and f.status = 'aprovada' and f.arquivo_storage is not null and not f.aproximada
               and left(private.loja_chave(m2.caminho), length(v_pref) + 1) = v_pref || '/'
            union all
            select jsonb_build_object('nivel', 2, 'bucket', 'loja-produtos', 'arquivo', l.foto_path, 'bytes', 0, 'aproximada', true), 1
              from public.loja_fichas l
             where l.chave <> v_chave and l.status = 'ok' and l.foto_path is not null
               and left(l.chave, length(v_pref) + 1) = v_pref || '/'
               and (l.marca_ok is true or (l.marca_ok is null and not v_verifica))
          ) q), '[]'::jsonb);
    end loop;
  end if;

  -- sem repetir arquivo e respeitando o limite
  return coalesce((select jsonb_agg(e order by ord) from (
    select e, min(ord) ord from (select e, row_number() over () ord from jsonb_array_elements(v_res) e) a
     group by e order by min(ord) limit v_lim) z), '[]'::jsonb);
end;
$$;
revoke execute on function public.foto_opcao_candidatas(text, integer) from public, anon;
grant execute on function public.foto_opcao_candidatas(text, integer) to authenticated, service_role;
