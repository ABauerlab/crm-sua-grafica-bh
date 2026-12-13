-- Prospecção de eventos e expositores de MG (13/12/2026).
-- Radar semanal (n8n PROSP-1) acha feiras e congressos; o dono aprova no CRM; o PROSP-2 extrai os expositores (só dados
-- comerciais públicos, LGPD B2B); a Fila de Ligações é para LIGAR. ZERO WhatsApp frio: o contato só vira conversa quando o
-- operador clica em "Pediu WhatsApp" depois do opt-in dado na ligação. Aditiva e idempotente.
set lock_timeout = '5s';

-- ---------------------------------------------------------------------------------------------------------------------
-- Tabelas
-- ---------------------------------------------------------------------------------------------------------------------
create table if not exists public.prospeccao_eventos (
  id uuid primary key default gen_random_uuid(),
  nome text not null,
  cidade text not null,
  uf text not null default 'MG',
  regiao_mg text not null default 'interior' check (regiao_mg in ('bh_rmbh', 'interior')),
  local text,
  data_inicio date not null,
  data_fim date,
  url_oficial text,
  url_expositores text,
  fonte text not null default 'manual',
  porte_estimado text check (porte_estimado in ('pequeno', 'medio', 'grande')),
  observacoes text,
  ultimo_erro text,
  status text not null default 'novo' check (status in ('novo', 'aprovado', 'extraindo', 'pronto', 'ignorado', 'encerrado')),
  chave_dedup text not null unique,
  aprovado_em timestamptz,
  extraido_em timestamptz,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.prospeccao_expositores (
  id uuid primary key default gen_random_uuid(),
  evento_id uuid not null references public.prospeccao_eventos (id) on delete cascade,
  nome_empresa text not null,
  segmento text,
  cidade text,
  uf text default 'MG',
  telefone_principal text,
  telefone_normalizado text,
  telefone_secundario text,
  site text,
  instagram text,
  email_comercial text,
  gancho_abertura text,
  contact_id uuid references public.contacts (id) on delete set null,
  ja_cliente boolean not null default false,
  status text not null default 'fila' check (status in ('fila', 'retentar', 'whatsapp_aberto', 'sem_interesse', 'invalido')),
  tentativas integer not null default 0,
  ultima_ligacao_em timestamptz,
  proxima_tentativa_em timestamptz,
  chave_dedup_evento text not null unique,
  criado_em timestamptz not null default now(),
  atualizado_em timestamptz not null default now()
);

create table if not exists public.prospeccao_ligacoes (
  id uuid primary key default gen_random_uuid(),
  expositor_id uuid not null references public.prospeccao_expositores (id) on delete cascade,
  resultado text not null check (resultado in ('nao_atendeu', 'pediu_whatsapp', 'ja_fechou', 'sem_interesse', 'numero_invalido', 'reagendado')),
  observacao text,
  ligado_em timestamptz not null default now(),
  operador_id uuid references auth.users (id)
);

create index if not exists prospeccao_eventos_status_data_idx on public.prospeccao_eventos (status, data_inicio);
create index if not exists prospeccao_expositores_fila_idx on public.prospeccao_expositores (status, proxima_tentativa_em, evento_id);
create index if not exists prospeccao_expositores_tel_idx on public.prospeccao_expositores (telefone_normalizado);
create index if not exists prospeccao_ligacoes_exp_idx on public.prospeccao_ligacoes (expositor_id, ligado_em desc);
create index if not exists prospeccao_expositores_contact_idx on public.prospeccao_expositores (contact_id) where contact_id is not null;
create index if not exists prospeccao_ligacoes_operador_idx on public.prospeccao_ligacoes (operador_id) where operador_id is not null;

-- RLS: só equipe LÊ; escrita só pelas funções abaixo (security definer) e pela service role. Nada para anon.
alter table public.prospeccao_eventos enable row level security;
alter table public.prospeccao_expositores enable row level security;
alter table public.prospeccao_ligacoes enable row level security;

drop policy if exists prospeccao_eventos_staff_ler on public.prospeccao_eventos;
create policy prospeccao_eventos_staff_ler on public.prospeccao_eventos for select to authenticated using (private.is_staff());
drop policy if exists prospeccao_expositores_staff_ler on public.prospeccao_expositores;
create policy prospeccao_expositores_staff_ler on public.prospeccao_expositores for select to authenticated using (private.is_staff());
drop policy if exists prospeccao_ligacoes_staff_ler on public.prospeccao_ligacoes;
create policy prospeccao_ligacoes_staff_ler on public.prospeccao_ligacoes for select to authenticated using (private.is_staff());

revoke all on public.prospeccao_eventos, public.prospeccao_expositores, public.prospeccao_ligacoes from public, anon, authenticated;
grant select on public.prospeccao_eventos, public.prospeccao_expositores, public.prospeccao_ligacoes to authenticated;
grant all on public.prospeccao_eventos, public.prospeccao_expositores, public.prospeccao_ligacoes to service_role;

-- ---------------------------------------------------------------------------------------------------------------------
-- Apoio (schema private, fora da API)
-- ---------------------------------------------------------------------------------------------------------------------
-- Equipe logada ou service role (n8n / Edge Function). Nunca anon.
create or replace function private.prospeccao_autorizado()
returns boolean language sql stable set search_path = '' as $$
  select coalesce((select auth.role()) = 'service_role', false) or private.is_staff();
$$;

-- Texto sem acento, minúsculo, só letras e números separados por espaço (chave de nome).
create or replace function private.prospeccao_norm_texto(p_texto text)
returns text language sql immutable set search_path = '' as $$
  select btrim(regexp_replace(
    translate(lower(coalesce(p_texto, '')), 'áàâãäéèêëíìîïóòôõöúùûüçñ', 'aaaaaeeeeiiiiooooouuuucn'),
    '[^a-z0-9]+', ' ', 'g'));
$$;

-- Telefone BR: só dígitos, com DDI 55. Fixo (10) ou celular (11) ganham 55; 12 ou 13 dígitos começando em 55 ficam; o resto vira null.
create or replace function private.prospeccao_norm_telefone(p_tel text)
returns text language plpgsql immutable set search_path = '' as $$
declare d text := regexp_replace(coalesce(p_tel, ''), '[^0-9]', '', 'g');
begin
  if d like '0%' then d := regexp_replace(d, '^0+', ''); end if;
  if length(d) in (10, 11) then d := '55' || d; end if;
  if d ~ '^55[0-9]{10,11}$' then return d; end if;
  return null;
end $$;

-- Variantes com e sem o nono dígito (contatos antigos do WhatsApp podem estar de qualquer jeito).
create or replace function private.prospeccao_variantes_tel(p_norm text)
returns text[] language plpgsql immutable set search_path = '' as $$
begin
  if p_norm is null then return '{}'; end if;
  if length(p_norm) = 13 and substr(p_norm, 5, 1) = '9' then
    return array[p_norm, substr(p_norm, 1, 4) || substr(p_norm, 6)];
  elsif length(p_norm) = 12 then
    return array[p_norm, substr(p_norm, 1, 4) || '9' || substr(p_norm, 5)];
  end if;
  return array[p_norm];
end $$;

-- Belo Horizonte e Região Metropolitana (+ colar usual) = retirada na Praça Sete / entrega local; o resto de MG = envio.
create or replace function private.prospeccao_regiao(p_cidade text)
returns text language sql immutable set search_path = '' as $$
  select case when private.prospeccao_norm_texto(p_cidade) = any (array[
    'belo horizonte','betim','contagem','ibirite','sabara','santa luzia','nova lima','lagoa santa','vespasiano',
    'ribeirao das neves','sarzedo','mario campos','brumadinho','caete','esmeraldas','igarape','juatuba','mateus leme',
    'pedro leopoldo','raposos','rio acima','sao joaquim de bicas','sao jose da lapa','confins','capim branco','baldim',
    'florestal','jaboticatubas','matozinhos','nova uniao','taquaracu de minas','itaguara','itatiaiucu','fortuna de minas',
    'funilandia','prudente de morais','rio manso','bonfim'
  ]) then 'bh_rmbh' else 'interior' end;
$$;

-- Gancho de ligação natural, sem travessão.
create or replace function private.prospeccao_gancho(p_empresa text, p_evento text, p_cidade text, p_data date, p_regiao text)
returns text language sql immutable set search_path = '' as $$
  select 'Oi, aqui é da Sua Gráfica BH. Vi que a ' || p_empresa || ' vai expor na ' || p_evento || ', em ' || p_cidade
    || ', dia ' || to_char(p_data, 'DD/MM') || '. Trabalhamos com cartões, flyers, banners e materiais de estande, '
    || case when p_regiao = 'bh_rmbh'
         then 'e dá pra retirar na Praça Sete ou receber aqui na região. '
         else 'e enviamos rápido pelos Correios pra todo o interior de Minas. ' end
    || 'Posso te mandar o catálogo pelo WhatsApp?';
$$;

-- Cruzamento com contacts + normalização, em todo insert/update do expositor.
create or replace function private.prospeccao_expositor_antes()
returns trigger language plpgsql security definer set search_path = '' as $$
declare v_contact uuid;
begin
  new.telefone_normalizado := private.prospeccao_norm_telefone(new.telefone_principal);
  new.atualizado_em := now();
  if new.telefone_normalizado is not null then
    select c.id into v_contact from public.contacts c
     where c.wa_id = any (private.prospeccao_variantes_tel(new.telefone_normalizado))
     order by c.created_at limit 1;
    if v_contact is not null then
      new.contact_id := v_contact;
      new.ja_cliente := true;
    end if;
  end if;
  return new;
end $$;

drop trigger if exists prospeccao_expositor_antes on public.prospeccao_expositores;
create trigger prospeccao_expositor_antes before insert or update on public.prospeccao_expositores
  for each row execute function private.prospeccao_expositor_antes();

create or replace function private.prospeccao_evento_atualizado()
returns trigger language plpgsql set search_path = '' as $$
begin new.atualizado_em := now(); return new; end $$;
drop trigger if exists prospeccao_evento_atualizado on public.prospeccao_eventos;
create trigger prospeccao_evento_atualizado before update on public.prospeccao_eventos
  for each row execute function private.prospeccao_evento_atualizado();

-- ---------------------------------------------------------------------------------------------------------------------
-- RPCs públicas (todas conferem equipe ou service role; anon não executa)
-- ---------------------------------------------------------------------------------------------------------------------
-- Upsert de evento pela chave (nome + data + cidade). Não sobrescreve decisão humana (status, aprovado_em).
create or replace function public.prospeccao_evento_salvar(p_evento jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  v_nome text := btrim(coalesce(p_evento ->> 'nome', ''));
  v_cidade text := btrim(coalesce(p_evento ->> 'cidade', ''));
  v_ini date; v_fim date;
  v_chave text; v_id uuid; v_novo boolean; v_status text; v_regiao text;
  v_porte text := nullif(p_evento ->> 'porte_estimado', '');
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  begin v_ini := (p_evento ->> 'data_inicio')::date; exception when others then v_ini := null; end;
  begin v_fim := nullif(p_evento ->> 'data_fim', '')::date; exception when others then v_fim := null; end;
  if v_nome = '' or v_cidade = '' or v_ini is null then
    return jsonb_build_object('ok', false, 'erro', 'Informe nome, cidade e data de início do evento.');
  end if;
  if v_porte is not null and v_porte not in ('pequeno', 'medio', 'grande') then v_porte := null; end if;
  v_regiao := private.prospeccao_regiao(v_cidade);
  v_chave := private.prospeccao_norm_texto(v_nome) || '|' || v_ini::text || '|' || private.prospeccao_norm_texto(v_cidade);

  insert into public.prospeccao_eventos as e (nome, cidade, uf, regiao_mg, local, data_inicio, data_fim, url_oficial, url_expositores,
                                              fonte, porte_estimado, observacoes, chave_dedup)
  values (left(v_nome, 200), left(v_cidade, 120), 'MG', v_regiao, left(nullif(btrim(p_evento ->> 'local'), ''), 200), v_ini, v_fim,
          left(nullif(btrim(p_evento ->> 'url_oficial'), ''), 500), left(nullif(btrim(p_evento ->> 'url_expositores'), ''), 500),
          left(coalesce(nullif(btrim(p_evento ->> 'fonte'), ''), 'manual'), 80), v_porte,
          left(nullif(btrim(p_evento ->> 'observacoes'), ''), 1000), v_chave)
  on conflict (chave_dedup) do update set
    local = coalesce(e.local, excluded.local),
    data_fim = coalesce(e.data_fim, excluded.data_fim),
    url_oficial = coalesce(e.url_oficial, excluded.url_oficial),
    url_expositores = coalesce(e.url_expositores, excluded.url_expositores),
    porte_estimado = coalesce(e.porte_estimado, excluded.porte_estimado),
    regiao_mg = excluded.regiao_mg
  returning e.id, (xmax = 0), e.status into v_id, v_novo, v_status;

  return jsonb_build_object('ok', true, 'id', v_id, 'novo', v_novo, 'status', v_status, 'regiao_mg', v_regiao);
end $$;

-- Decisão do operador. Aprovar zera o erro; ignorar não apaga nada.
create or replace function public.prospeccao_evento_decidir(p_evento_id uuid, p_decisao text)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  if p_decisao not in ('aprovar', 'ignorar') then raise exception 'Decisão inválida: use aprovar ou ignorar.'; end if;
  if p_decisao = 'aprovar' then
    update public.prospeccao_eventos
       set status = case when status in ('novo', 'ignorado') then 'aprovado' else status end,
           aprovado_em = coalesce(aprovado_em, now()), ultimo_erro = null
     where id = p_evento_id and status <> 'encerrado' returning status into v_status;
  else
    update public.prospeccao_eventos set status = 'ignorado'
     where id = p_evento_id and status in ('novo', 'aprovado') returning status into v_status;
  end if;
  if v_status is null then raise exception 'Evento não encontrado ou já encerrado.'; end if;
  return jsonb_build_object('ok', true, 'status', v_status);
end $$;

-- Usada pela Edge Function e pelo PROSP-2: marca extraindo (limpa erro) ou volta para aprovado com o erro.
create or replace function public.prospeccao_evento_marcar(p_evento_id uuid, p_status text, p_erro text default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare v_status text;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  if p_status not in ('extraindo', 'aprovado') then raise exception 'Status inválido.'; end if;
  update public.prospeccao_eventos
     set status = p_status, ultimo_erro = case when p_status = 'extraindo' then null else left(p_erro, 500) end
   where id = p_evento_id and status in ('aprovado', 'extraindo', 'pronto') returning status into v_status;
  if v_status is null then raise exception 'Evento não aprovado ou não encontrado.'; end if;
  return jsonb_build_object('ok', true, 'status', v_status);
end $$;

-- Importação em lote (CRM manual ou PROSP-2). Dedup por evento + nome; telefone inválido vira null (nunca inventado).
create or replace function public.prospeccao_expositores_importar_lote(p_evento_id uuid, p_itens jsonb)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  ev public.prospeccao_eventos%rowtype;
  it jsonb; v_nome text; v_chave text; v_gancho text; v_n int := 0; v_novos int := 0; v_xmax boolean;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  if p_itens is null or jsonb_typeof(p_itens) <> 'array' then raise exception 'p_itens deve ser uma lista.'; end if;
  if jsonb_array_length(p_itens) > 200 then raise exception 'Máximo de 200 expositores por lote.'; end if;
  select * into ev from public.prospeccao_eventos where id = p_evento_id;
  if not found then raise exception 'Evento não encontrado.'; end if;

  for it in select * from jsonb_array_elements(p_itens) loop
    v_nome := btrim(coalesce(it ->> 'nome_empresa', it ->> 'nome', ''));
    continue when v_nome = '' or private.prospeccao_norm_texto(v_nome) = '';
    v_chave := p_evento_id::text || '|' || private.prospeccao_norm_texto(v_nome);
    v_gancho := coalesce(nullif(btrim(it ->> 'gancho_abertura'), ''),
                         private.prospeccao_gancho(left(v_nome, 120), ev.nome, ev.cidade, ev.data_inicio, ev.regiao_mg));
    insert into public.prospeccao_expositores as x (evento_id, nome_empresa, segmento, cidade, uf, telefone_principal, telefone_secundario,
                                                   site, instagram, email_comercial, gancho_abertura, chave_dedup_evento)
    values (p_evento_id, left(v_nome, 200), left(nullif(btrim(it ->> 'segmento'), ''), 120), left(nullif(btrim(it ->> 'cidade'), ''), 120),
            coalesce(nullif(upper(left(btrim(it ->> 'uf'), 2)), ''), 'MG'),
            nullif(btrim(it ->> 'telefone_principal'), ''), nullif(btrim(it ->> 'telefone_secundario'), ''),
            left(nullif(btrim(it ->> 'site'), ''), 300), left(nullif(btrim(it ->> 'instagram'), ''), 200),
            left(nullif(btrim(it ->> 'email_comercial'), ''), 200), left(v_gancho, 700), v_chave)
    on conflict (chave_dedup_evento) do update set
      segmento = coalesce(x.segmento, excluded.segmento),
      cidade = coalesce(x.cidade, excluded.cidade),
      telefone_principal = coalesce(x.telefone_principal, excluded.telefone_principal),
      telefone_secundario = coalesce(x.telefone_secundario, excluded.telefone_secundario),
      site = coalesce(x.site, excluded.site),
      instagram = coalesce(x.instagram, excluded.instagram),
      email_comercial = coalesce(x.email_comercial, excluded.email_comercial)
    returning (xmax = 0) into v_xmax;
    v_n := v_n + 1;
    if v_xmax then v_novos := v_novos + 1; end if;
  end loop;

  update public.prospeccao_eventos set status = 'pronto', extraido_em = now(), ultimo_erro = null
   where id = p_evento_id and status in ('novo', 'aprovado', 'extraindo', 'pronto');
  return jsonb_build_object('ok', true, 'recebidos', v_n, 'novos', v_novos);
end $$;

-- Desfecho da ligação. Só "Pediu WhatsApp" toca em contato/conversa, e nunca envia nada.
create or replace function public.prospeccao_registrar_ligacao(
  p_expositor_id uuid, p_resultado text, p_observacao text default null, p_proxima_tentativa_em timestamptz default null)
returns jsonb language plpgsql security definer set search_path = '' as $$
declare
  x public.prospeccao_expositores%rowtype;
  ev public.prospeccao_eventos%rowtype;
  v_tent int; v_status text; v_prox timestamptz;
  v_contact uuid; v_conv uuid; v_aviso text; v_consent text;
  v_dia date := (now() at time zone 'America/Sao_Paulo')::date;
  v_nota text;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  if p_resultado not in ('nao_atendeu', 'pediu_whatsapp', 'ja_fechou', 'sem_interesse', 'numero_invalido', 'reagendado') then
    raise exception 'Resultado inválido.';
  end if;
  select * into x from public.prospeccao_expositores where id = p_expositor_id for update;
  if not found then raise exception 'Expositor não encontrado.'; end if;
  select * into ev from public.prospeccao_eventos where id = x.evento_id;
  v_tent := x.tentativas + 1;
  v_prox := null;

  if p_resultado = 'nao_atendeu' then
    if v_tent < 3 then
      v_status := 'retentar';
      v_prox := (public.add_business_days(v_dia, 2)::text || ' 09:00')::timestamp at time zone 'America/Sao_Paulo';
    else
      v_status := 'sem_interesse';
    end if;
  elsif p_resultado = 'reagendado' then
    v_status := 'retentar';
    v_prox := coalesce(p_proxima_tentativa_em, now() + interval '2 days');
  elsif p_resultado = 'pediu_whatsapp' then
    if x.telefone_normalizado is null then raise exception 'Este expositor não tem telefone válido para abrir o WhatsApp.'; end if;
    v_status := 'whatsapp_aberto';
  elsif p_resultado = 'numero_invalido' then
    v_status := 'invalido';
  else
    v_status := 'sem_interesse';
  end if;

  insert into public.prospeccao_ligacoes (expositor_id, resultado, observacao, operador_id)
  values (p_expositor_id, p_resultado, left(nullif(btrim(p_observacao), ''), 1000), (select auth.uid()));

  if p_resultado = 'pediu_whatsapp' then
    v_contact := x.contact_id;
    if v_contact is null then
      select c.id into v_contact from public.contacts c
       where c.wa_id = any (private.prospeccao_variantes_tel(x.telefone_normalizado)) order by c.created_at limit 1;
    end if;
    v_nota := 'Prospecção: ' || ev.nome || ' (' || ev.cidade || ', ' || to_char(ev.data_inicio, 'DD/MM/YYYY') || '), ligação em '
              || to_char(v_dia, 'DD/MM/YYYY') || ', pediu WhatsApp.';
    if v_contact is null then
      insert into public.contacts (wa_id, name, company, notes, tags, origem_declarada, origem_detalhe, origem_fonte, origem_declarada_em)
      values (x.telefone_normalizado, left(x.nome_empresa, 120), left(x.nome_empresa, 120), v_nota, array['prospeccao'], 'outro',
              left('prospeccao_eventos: ' || ev.nome, 200), 'dono', now())
      returning id into v_contact;
    else
      update public.contacts set
        company = coalesce(company, left(x.nome_empresa, 120)),
        notes = case when coalesce(notes, '') = '' then v_nota else notes || E'\n' || v_nota end,
        tags = case when 'prospeccao' = any (tags) then tags else array_append(tags, 'prospeccao') end,
        origem_detalhe = coalesce(origem_detalhe, left('prospeccao_eventos: ' || ev.nome, 200))
       where id = v_contact;
    end if;
    -- Opt-in dado na ligação (o operador só clica depois de ouvir o "sim"). Quem pediu para parar nunca é reativado.
    select marketing_consent into v_consent from public.contacts where id = v_contact;
    if v_consent = 'opted_out' then
      v_aviso := 'Este contato pediu para não receber promoções. Converse só sobre o pedido dele.';
    elsif v_consent = 'none' then
      update public.contacts set marketing_consent = 'opted_in', marketing_consent_at = now(), marketing_consent_source = 'manual'
       where id = v_contact;
    end if;
    select id into v_conv from public.conversations where contact_id = v_contact;
    if v_conv is null then
      -- conversa vazia, em atendimento humano (a Laura não responde sozinha e nada é enviado)
      insert into public.conversations (contact_id, ai_handled, modo_atendimento) values (v_contact, false, 'humano') returning id into v_conv;
    end if;
  end if;

  update public.prospeccao_expositores set
    status = v_status, tentativas = v_tent, ultima_ligacao_em = now(), proxima_tentativa_em = v_prox,
    contact_id = coalesce(v_contact, contact_id)
   where id = p_expositor_id;

  return jsonb_build_object('ok', true, 'status', v_status, 'tentativas', v_tent, 'proxima_tentativa_em', v_prox,
                            'contact_id', v_contact, 'conversation_id', v_conv, 'aviso', v_aviso);
end $$;

-- Fila de ligações: vencidas (ou sem data), evento ainda por vir, já clientes e eventos mais urgentes primeiro.
create or replace function public.prospeccao_fila_listar(
  p_filtro text default 'pendentes_hoje', p_evento_id uuid default null, p_busca text default null, p_limite integer default 60)
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_busca text := private.prospeccao_norm_texto(p_busca); v_res jsonb;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select coalesce(jsonb_agg(to_jsonb(l) order by l.ja_cliente desc, l.dias_ate_evento, l.tentativas, l.nome_empresa), '[]'::jsonb) into v_res
  from (
    select x.id, x.evento_id, x.nome_empresa, x.segmento, x.cidade, x.telefone_principal, x.telefone_normalizado, x.site, x.instagram,
           x.email_comercial, x.gancho_abertura, x.ja_cliente, x.contact_id, x.status, x.tentativas, x.ultima_ligacao_em,
           x.proxima_tentativa_em, e.nome as evento_nome, e.cidade as evento_cidade, e.regiao_mg, e.data_inicio,
           (e.data_inicio - (now() at time zone 'America/Sao_Paulo')::date) as dias_ate_evento,
           (select count(distinct x2.evento_id) from public.prospeccao_expositores x2
             where x2.id <> x.id and x2.evento_id <> x.evento_id and x2.ultima_ligacao_em is not null
               and ((x.telefone_normalizado is not null and x2.telefone_normalizado = x.telefone_normalizado)
                    or private.prospeccao_norm_texto(x2.nome_empresa) = private.prospeccao_norm_texto(x.nome_empresa))) as outros_eventos_ligados
    from public.prospeccao_expositores x
    join public.prospeccao_eventos e on e.id = x.evento_id
    where x.status in ('fila', 'retentar')
      and (x.proxima_tentativa_em is null or x.proxima_tentativa_em <= now())
      and e.data_inicio >= (now() at time zone 'America/Sao_Paulo')::date
      and e.status not in ('ignorado', 'encerrado')
      and (p_evento_id is null or x.evento_id = p_evento_id)
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'retentativas' or x.status = 'retentar')
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'ja_clientes' or x.ja_cliente)
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'bh_rmbh' or e.regiao_mg = 'bh_rmbh')
      and (coalesce(p_filtro, 'pendentes_hoje') <> 'interior' or e.regiao_mg = 'interior')
      and (coalesce(v_busca, '') = '' or private.prospeccao_norm_texto(x.nome_empresa) like '%' || v_busca || '%'
           or (regexp_replace(coalesce(p_busca, ''), '[^0-9]', '', 'g') <> ''
               and x.telefone_normalizado like '%' || regexp_replace(coalesce(p_busca, ''), '[^0-9]', '', 'g') || '%'))
    order by x.ja_cliente desc, e.data_inicio, x.tentativas, x.nome_empresa
    limit least(greatest(coalesce(p_limite, 60), 1), 200)
  ) l;
  return v_res;
end $$;

-- Eventos com contagens (aba Eventos).
create or replace function public.prospeccao_eventos_listar()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  return coalesce((
    select jsonb_agg(to_jsonb(e) || jsonb_build_object(
      'qtd_expositores', (select count(*) from public.prospeccao_expositores x where x.evento_id = e.id),
      'qtd_fila', (select count(*) from public.prospeccao_expositores x where x.evento_id = e.id and x.status in ('fila', 'retentar')),
      'dias_ate_evento', e.data_inicio - (now() at time zone 'America/Sao_Paulo')::date)
      order by e.data_inicio)
    from public.prospeccao_eventos e where e.status <> 'encerrado'), '[]'::jsonb);
end $$;

-- Resumo do funil (aba Resultado).
create or replace function public.prospeccao_resumo_funil()
returns jsonb language plpgsql stable security definer set search_path = '' as $$
declare v_wa int; v_lig int; v_pagos int; v_semana int;
begin
  if not private.prospeccao_autorizado() then raise exception 'Não autorizado.' using errcode = '42501'; end if;
  select count(*) into v_wa from public.prospeccao_expositores where status = 'whatsapp_aberto';
  select count(distinct expositor_id) into v_lig from public.prospeccao_ligacoes;
  select count(*) into v_semana from public.prospeccao_ligacoes where ligado_em >= now() - interval '7 days';
  select count(distinct o.id) into v_pagos
    from public.prospeccao_ligacoes l
    join public.prospeccao_expositores x on x.id = l.expositor_id
    join public.orders o on o.contact_id = x.contact_id
   where l.resultado = 'pediu_whatsapp' and o.payment_status = 'aprovado' and not coalesce(o.teste, false)
     and o.paid_at is not null and o.paid_at >= l.ligado_em;
  return jsonb_build_object(
    'eventos_novos', (select count(*) from public.prospeccao_eventos where status = 'novo' and data_inicio >= current_date),
    'eventos_aprovados', (select count(*) from public.prospeccao_eventos where status in ('aprovado', 'extraindo', 'pronto')),
    'expositores_fila', (select count(*) from public.prospeccao_expositores x join public.prospeccao_eventos e on e.id = x.evento_id
                          where x.status in ('fila', 'retentar') and e.data_inicio >= current_date and e.status not in ('ignorado', 'encerrado')),
    'ligacoes_semana', v_semana,
    'whatsapp_abertos', v_wa,
    'taxa_conversao_whatsapp', case when v_lig = 0 then 0 else round(v_wa::numeric * 100 / v_lig, 1) end,
    'pedidos_pagos_prospeccao', v_pagos);
end $$;

-- Permissões: nada para anon/public; equipe logada e service role executam (cada função confere de novo).
do $$
declare f text;
begin
  foreach f in array array[
    'public.prospeccao_evento_salvar(jsonb)',
    'public.prospeccao_evento_decidir(uuid,text)',
    'public.prospeccao_evento_marcar(uuid,text,text)',
    'public.prospeccao_expositores_importar_lote(uuid,jsonb)',
    'public.prospeccao_registrar_ligacao(uuid,text,text,timestamptz)',
    'public.prospeccao_fila_listar(text,uuid,text,integer)',
    'public.prospeccao_eventos_listar()',
    'public.prospeccao_resumo_funil()'] loop
    execute format('revoke all on function %s from public, anon', f);
    execute format('grant execute on function %s to authenticated, service_role', f);
  end loop;
end $$;
revoke all on function private.prospeccao_autorizado() from public, anon;
grant execute on function private.prospeccao_autorizado() to authenticated, service_role;
