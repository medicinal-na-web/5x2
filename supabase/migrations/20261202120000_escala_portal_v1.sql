-- Portal da Escala 5x2: acessos, funções escala_* e publicação (etapa 2).
--
-- Perfis:
--   admin     tudo; cadastra acessos; altera parâmetros
--   rh        edita setores (funcionamento e cobertura), colaboradores e escala de todos os setores
--   gestor    edita colaboradores e escala só dos setores dele (escala_acesso.setores); vê só esses setores
--   consulta  só leitura de todos os setores
--
-- Login: Supabase Auth por e-mail (código), igual ao Portal de Compras. O e-mail precisa estar ativo
-- em escala_acesso. As tabelas continuam fechadas (RLS sem política): o portal só usa as funções abaixo.
-- Toda alteração feita pelo portal fica em escala_hist (antes/depois).

-- ---------------------------------------------------------------- acessos e histórico

create table if not exists public.escala_acesso (
  email      text primary key check (email = lower(email)),
  nome       text,
  papel      text not null check (papel in ('admin', 'rh', 'gestor', 'consulta')),
  setores    text[] not null default '{}',     -- só para gestor: códigos de escala_setor
  ativo      boolean not null default true,
  criado_em  timestamptz not null default now(),
  criado_por text,
  check (papel <> 'gestor' or cardinality(setores) > 0)
);
comment on table public.escala_acesso is 'Acesso ao Portal da Escala. Gestor fica ligado a um ou mais setores.';

create table if not exists public.escala_hist (
  id           bigint generated always as identity primary key,
  tabela       text not null,
  chave        text not null,
  antes        jsonb,
  depois       jsonb,
  alterado_por text,
  alterado_em  timestamptz not null default now()
);
comment on table public.escala_hist is 'Append-only: toda alteração feita pelo portal (acessos, setores, colaboradores, escala, parâmetros).';
create index if not exists escala_hist_tabela_idx on public.escala_hist (tabela, alterado_em desc);

alter table public.escala_acesso enable row level security;
alter table public.escala_hist   enable row level security;

-- ---------------------------------------------------------------- quem é o usuário

create or replace function public.escala_meu_acesso()
returns public.escala_acesso language sql stable security definer set search_path = public as $$
  select a.* from public.escala_acesso a
  where a.email = lower(coalesce(auth.jwt() ->> 'email', '')) and a.ativo
$$;

create or replace function public.escala_exige(papeis text[])
returns public.escala_acesso language plpgsql stable security definer set search_path = public as $$
declare a public.escala_acesso;
begin
  a := public.escala_meu_acesso();
  if a.email is null then raise exception 'Sem acesso ao Portal da Escala' using errcode = '42501'; end if;
  if not a.papel = any (papeis) then raise exception 'Seu perfil (%) não permite esta ação', a.papel using errcode = '42501'; end if;
  return a;
end $$;

-- admin e rh mexem em qualquer setor; gestor só nos dele
create or replace function public.escala_exige_setor(p_setor text, papeis text[] default array['admin', 'rh', 'gestor'])
returns public.escala_acesso language plpgsql stable security definer set search_path = public as $$
declare a public.escala_acesso;
begin
  a := public.escala_exige(papeis);
  if a.papel = 'gestor' and not p_setor = any (a.setores) then
    raise exception 'Seu acesso não inclui o setor %', p_setor using errcode = '42501';
  end if;
  return a;
end $$;

create or replace function public.escala_log(p_tabela text, p_chave text, p_antes jsonb, p_depois jsonb, p_por text)
returns void language sql security definer set search_path = public as $$
  insert into public.escala_hist (tabela, chave, antes, depois, alterado_por)
  select p_tabela, p_chave, p_antes, p_depois, p_por where p_antes is distinct from p_depois;
$$;

-- ---------------------------------------------------------------- login (molde dos portais da casa)

create or replace function public.escala_email_autorizado(p_email text)
returns boolean language sql stable security definer set search_path = public as $$
  select exists (select 1 from public.escala_acesso where ativo and email = lower(btrim(p_email)));
$$;

create or replace function public.escala_eu()
returns jsonb language sql stable security definer set search_path = public as $$
  select jsonb_build_object('email', a.email, 'papel', a.papel, 'nome', a.nome, 'setores', to_jsonb(a.setores))
  from public.escala_meu_acesso() a where a.email is not null;
$$;

-- A conta de login é criada pela Edge Function escala-provisionar-login quando um acesso fica ativo.
create or replace function public.escala_trg_provisionar_login()
returns trigger language plpgsql security definer set search_path = public, auth, extensions as $$
begin
  if new.ativo and (tg_op = 'INSERT' or coalesce(old.ativo, false) is distinct from new.ativo)
     and not exists (select 1 from auth.users u where lower(u.email) = new.email) then
    perform net.http_post(
      url     := 'https://mwhlnlqxtudcgbggkqud.supabase.co/functions/v1/escala-provisionar-login',
      body    := jsonb_build_object('email', new.email),
      headers := '{"Content-Type":"application/json"}'::jsonb);
  end if;
  return new;
exception when others then
  raise warning 'provisionar login (portal da escala) falhou para %: %', new.email, sqlerrm;
  return new;
end $$;

drop trigger if exists escala_provisionar_login on public.escala_acesso;
create trigger escala_provisionar_login after insert or update on public.escala_acesso
  for each row execute function public.escala_trg_provisionar_login();

-- ---------------------------------------------------------------- leitura

-- Tudo o que a tela precisa numa chamada. Gestor só recebe os setores dele.
create or replace function public.escala_dados()
returns jsonb language plpgsql stable security definer set search_path = public as $$
declare a public.escala_acesso;
begin
  a := public.escala_exige(array['admin', 'rh', 'gestor', 'consulta']);
  return jsonb_build_object(
    'setores', coalesce((select jsonb_agg(to_jsonb(s) order by s.ordem) from public.escala_setor s
                          where a.papel <> 'gestor' or s.codigo = any (a.setores)), '[]'),
    'subsetores', coalesce((select jsonb_agg(to_jsonb(x) order by x.setor, x.ordem, x.nome) from public.escala_subsetor x
                             where a.papel <> 'gestor' or x.setor = any (a.setores)), '[]'),
    'funcionamento', coalesce((select jsonb_agg(to_jsonb(f) order by f.setor, f.vigencia, f.dia) from public.escala_funcionamento f
                                where a.papel <> 'gestor' or f.setor = any (a.setores)), '[]'),
    'cobertura', coalesce((select jsonb_agg(to_jsonb(c) order by c.setor, c.dia, c.id) from public.escala_cobertura c
                            where a.papel <> 'gestor' or c.setor = any (a.setores)), '[]'),
    'parametros', coalesce((select jsonb_object_agg(p.chave, p.valor) from public.escala_parametro p), '{}'),
    'colaboradores', coalesce((
      select jsonb_agg(to_jsonb(c) || jsonb_build_object('modelo', (
               select jsonb_agg((select jsonb_agg(coalesce(m.minutos, 0) order by d)
                                   from generate_series(1, 7) d
                                   left join public.escala_modelo m on m.colaborador_id = c.id and m.semana = w and m.dia = d)
                                order by w)
               from generate_series(1, 4) w))
             order by c.setor, c.nome)
      from public.escala_colaborador c
      where a.papel <> 'gestor' or c.setor = any (a.setores)), '[]'));
end $$;

create or replace function public.escala_historico(p_limite integer default 100)
returns jsonb language plpgsql stable security definer set search_path = public as $$
begin
  perform public.escala_exige(array['admin', 'rh']);
  return coalesce((select jsonb_agg(to_jsonb(h) order by h.id desc)
                   from (select * from public.escala_hist order by id desc limit least(greatest(p_limite, 1), 500)) h), '[]');
end $$;

-- ---------------------------------------------------------------- escrita: setores

create or replace function public.escala_salvar_funcionamento(p_setor text, p_vigencia text, p_dia smallint, p jsonb)
returns public.escala_funcionamento language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; antes jsonb; r public.escala_funcionamento;
begin
  a := public.escala_exige_setor(p_setor, array['admin', 'rh']);
  select to_jsonb(f) into antes from public.escala_funcionamento f where setor = p_setor and vigencia = p_vigencia and dia = p_dia;
  insert into public.escala_funcionamento as f (setor, vigencia, dia, aberto, abre, fecha, intervalo_ini, intervalo_fim, situacao, observacao, alterado_em, alterado_por)
  values (p_setor, p_vigencia, p_dia, (p ->> 'aberto')::boolean,
          nullif(p ->> 'abre', '')::time, nullif(p ->> 'fecha', '')::time,
          nullif(p ->> 'intervalo_ini', '')::time, nullif(p ->> 'intervalo_fim', '')::time,
          coalesce(nullif(p ->> 'situacao', ''), 'a_confirmar'), nullif(btrim(p ->> 'observacao'), ''), now(), a.email)
  on conflict (setor, vigencia, dia) do update set
    aberto = excluded.aberto, abre = excluded.abre, fecha = excluded.fecha,
    intervalo_ini = excluded.intervalo_ini, intervalo_fim = excluded.intervalo_fim,
    situacao = excluded.situacao, observacao = excluded.observacao, alterado_em = now(), alterado_por = a.email
  returning * into r;
  perform public.escala_log('funcionamento', p_setor || '/' || p_vigencia || '/' || p_dia, antes - 'alterado_em' - 'alterado_por',
                            to_jsonb(r) - 'alterado_em' - 'alterado_por', a.email);
  return r;
end $$;

create or replace function public.escala_salvar_cobertura(p jsonb)
returns public.escala_cobertura language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; antes jsonb; r public.escala_cobertura; v_id bigint := nullif(p ->> 'id', '')::bigint;
begin
  a := public.escala_exige_setor(p ->> 'setor', array['admin', 'rh']);
  if v_id is null then
    insert into public.escala_cobertura (setor, subsetor_id, funcao, dia, minimo, maximo, situacao, observacao)
    values (p ->> 'setor', nullif(p ->> 'subsetor_id', '')::bigint, nullif(btrim(p ->> 'funcao'), ''), (p ->> 'dia')::smallint,
            (p ->> 'minimo')::smallint, nullif(p ->> 'maximo', '')::smallint,
            coalesce(nullif(p ->> 'situacao', ''), 'a_confirmar'), nullif(btrim(p ->> 'observacao'), ''))
    returning * into r;
  else
    select to_jsonb(c) into antes from public.escala_cobertura c where id = v_id;
    if antes is null then raise exception 'Regra de cobertura % não existe', v_id; end if;
    perform public.escala_exige_setor(antes ->> 'setor', array['admin', 'rh']);
    update public.escala_cobertura set setor = p ->> 'setor', subsetor_id = nullif(p ->> 'subsetor_id', '')::bigint,
      funcao = nullif(btrim(p ->> 'funcao'), ''), dia = (p ->> 'dia')::smallint, minimo = (p ->> 'minimo')::smallint,
      maximo = nullif(p ->> 'maximo', '')::smallint, situacao = coalesce(nullif(p ->> 'situacao', ''), 'a_confirmar'),
      observacao = nullif(btrim(p ->> 'observacao'), '')
    where id = v_id returning * into r;
  end if;
  perform public.escala_log('cobertura', r.id::text, antes, to_jsonb(r), a.email);
  return r;
end $$;

create or replace function public.escala_remover_cobertura(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; antes jsonb;
begin
  select to_jsonb(c) into antes from public.escala_cobertura c where id = p_id;
  if antes is null then return; end if;
  a := public.escala_exige_setor(antes ->> 'setor', array['admin', 'rh']);
  delete from public.escala_cobertura where id = p_id;
  perform public.escala_log('cobertura', p_id::text, antes, null, a.email);
end $$;

-- ---------------------------------------------------------------- escrita: colaboradores e escala

create or replace function public.escala_salvar_colaborador(p jsonb)
returns public.escala_colaborador language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; antes jsonb; r public.escala_colaborador; v_id bigint := nullif(p ->> 'id', '')::bigint;
        v_setor text := p ->> 'setor'; v_sub bigint := nullif(p ->> 'subsetor_id', '')::bigint;
begin
  a := public.escala_exige_setor(v_setor);
  if coalesce(btrim(p ->> 'nome'), '') = '' then raise exception 'Informe o nome' using errcode = '22023'; end if;
  if v_sub is not null and not exists (select 1 from public.escala_subsetor where id = v_sub and setor = v_setor) then
    raise exception 'O subsetor escolhido não é do setor %', v_setor using errcode = '22023';
  end if;
  if v_id is null then
    insert into public.escala_colaborador (nome, funcao, setor, subsetor_id, marcacao, ativo, observacao)
    values (upper(btrim(p ->> 'nome')), coalesce(nullif(upper(btrim(p ->> 'funcao')), ''), 'Não informado'), v_setor, v_sub,
            nullif(btrim(p ->> 'marcacao'), ''), coalesce((p ->> 'ativo')::boolean, true), nullif(btrim(p ->> 'observacao'), ''))
    returning * into r;
  else
    select to_jsonb(c) into antes from public.escala_colaborador c where id = v_id;
    if antes is null then raise exception 'Colaborador % não existe', v_id; end if;
    perform public.escala_exige_setor(antes ->> 'setor');      -- gestor não puxa gente de outro setor
    update public.escala_colaborador set nome = upper(btrim(p ->> 'nome')),
      funcao = coalesce(nullif(upper(btrim(p ->> 'funcao')), ''), 'Não informado'), setor = v_setor, subsetor_id = v_sub,
      marcacao = nullif(btrim(p ->> 'marcacao'), ''), ativo = coalesce((p ->> 'ativo')::boolean, true),
      observacao = nullif(btrim(p ->> 'observacao'), '')
    where id = v_id returning * into r;
  end if;
  perform public.escala_log('colaborador', r.id::text, antes, to_jsonb(r), a.email);
  return r;
end $$;

-- Marca um dia do modelo de 4 semanas: minutos efetivos (0 = folga).
create or replace function public.escala_marcar_dia(p_colaborador bigint, p_semana smallint, p_dia smallint, p_minutos smallint)
returns void language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; v_setor text; ant smallint;
begin
  select setor into v_setor from public.escala_colaborador where id = p_colaborador;
  if v_setor is null then raise exception 'Colaborador % não existe', p_colaborador; end if;
  a := public.escala_exige_setor(v_setor);
  select minutos into ant from public.escala_modelo where colaborador_id = p_colaborador and semana = p_semana and dia = p_dia;
  insert into public.escala_modelo (colaborador_id, semana, dia, minutos) values (p_colaborador, p_semana, p_dia, p_minutos)
  on conflict (colaborador_id, semana, dia) do update set minutos = excluded.minutos;
  perform public.escala_log('modelo', p_colaborador || '/' || p_semana || '/' || p_dia,
                            to_jsonb(coalesce(ant, 0)), to_jsonb(p_minutos), a.email);
end $$;

-- Copia a semana de um colaborador para as outras três (atalho da tela).
create or replace function public.escala_replicar_semana(p_colaborador bigint, p_semana smallint)
returns void language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; v_setor text; antes jsonb;
begin
  select setor into v_setor from public.escala_colaborador where id = p_colaborador;
  if v_setor is null then raise exception 'Colaborador % não existe', p_colaborador; end if;
  a := public.escala_exige_setor(v_setor);
  select jsonb_agg(jsonb_build_array(semana, dia, minutos) order by semana, dia) into antes
  from public.escala_modelo where colaborador_id = p_colaborador;
  insert into public.escala_modelo (colaborador_id, semana, dia, minutos)
  select p_colaborador, w, d, coalesce((select minutos from public.escala_modelo
                                         where colaborador_id = p_colaborador and semana = p_semana and dia = d), 0)
  from generate_series(1, 4) w, generate_series(1, 7) d where w <> p_semana
  on conflict (colaborador_id, semana, dia) do update set minutos = excluded.minutos;
  perform public.escala_log('modelo', p_colaborador || '/replicar/' || p_semana, antes,
                            (select jsonb_agg(jsonb_build_array(semana, dia, minutos) order by semana, dia)
                             from public.escala_modelo where colaborador_id = p_colaborador), a.email);
end $$;

-- ---------------------------------------------------------------- escrita: parâmetros e acessos (admin)

create or replace function public.escala_salvar_parametro(p_chave text, p_valor text)
returns void language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; ant text;
begin
  a := public.escala_exige(array['admin']);
  select valor into ant from public.escala_parametro where chave = p_chave;
  if not found then raise exception 'Parâmetro % não existe', p_chave; end if;
  update public.escala_parametro set valor = btrim(p_valor) where chave = p_chave;
  perform public.escala_log('parametro', p_chave, to_jsonb(ant), to_jsonb(btrim(p_valor)), a.email);
end $$;

create or replace function public.escala_salvar_acesso(p_email text, p_papel text, p_nome text default null,
                                                       p_setores text[] default '{}', p_ativo boolean default true)
returns void language plpgsql security definer set search_path = public as $$
declare a public.escala_acesso; antes jsonb; e text := lower(btrim(p_email));
begin
  a := public.escala_exige(array['admin']);
  if e !~ '^[^@\s]+@[^@\s]+\.[^@\s]+$' then raise exception 'E-mail inválido: %', p_email using errcode = '22023'; end if;
  if e = a.email and (p_papel <> 'admin' or not p_ativo) then
    raise exception 'Você não pode tirar o seu próprio acesso de administrador' using errcode = '22023';
  end if;
  if exists (select 1 from unnest(coalesce(p_setores, '{}')) s where s not in (select codigo from public.escala_setor)) then
    raise exception 'Setor desconhecido em %', p_setores using errcode = '22023';
  end if;
  select to_jsonb(x) into antes from public.escala_acesso x where x.email = e;
  insert into public.escala_acesso (email, nome, papel, setores, ativo, criado_por)
  values (e, nullif(btrim(p_nome), ''), p_papel, case when p_papel = 'gestor' then coalesce(p_setores, '{}') else '{}' end, p_ativo, a.email)
  on conflict (email) do update set nome = excluded.nome, papel = excluded.papel, setores = excluded.setores, ativo = excluded.ativo;
  perform public.escala_log('acesso', e, antes, (select to_jsonb(x) from public.escala_acesso x where x.email = e), a.email);
end $$;

create or replace function public.escala_listar_acessos()
returns setof public.escala_acesso language plpgsql stable security definer set search_path = public as $$
begin
  perform public.escala_exige(array['admin']);
  return query select * from public.escala_acesso order by papel, email;
end $$;

-- ---------------------------------------------------------------- publicação (Brasa CMS / página estática)

create table if not exists public._brasa_parts_escala (part integer primary key, b text not null);
alter table public._brasa_parts_escala enable row level security;

create or replace function public.brasa_loader_escala()
returns text language sql stable security definer set search_path = public as $$
  select convert_from(decode(string_agg(b, '' order by part), 'base64'), 'UTF8') from public._brasa_parts_escala;
$$;

-- ---------------------------------------------------------------- permissões

revoke all on public.escala_setor, public.escala_subsetor, public.escala_funcionamento, public.escala_cobertura,
              public.escala_parametro, public.escala_colaborador, public.escala_modelo,
              public.escala_acesso, public.escala_hist, public._brasa_parts_escala
  from anon, authenticated;

revoke all on function public.escala_meu_acesso(), public.escala_exige(text[]), public.escala_exige_setor(text, text[]),
                       public.escala_log(text, text, jsonb, jsonb, text), public.escala_trg_provisionar_login(),
                       public.escala_email_autorizado(text), public.escala_eu(), public.escala_dados(), public.escala_historico(integer),
                       public.escala_salvar_funcionamento(text, text, smallint, jsonb), public.escala_salvar_cobertura(jsonb),
                       public.escala_remover_cobertura(bigint), public.escala_salvar_colaborador(jsonb),
                       public.escala_marcar_dia(bigint, smallint, smallint, smallint), public.escala_replicar_semana(bigint, smallint),
                       public.escala_salvar_parametro(text, text), public.escala_salvar_acesso(text, text, text, text[], boolean),
                       public.escala_listar_acessos(), public.brasa_loader_escala()
  from public, anon, authenticated;

-- o app confere o e-mail antes de pedir o código (chave anônima); o loader entrega o HTML do portal
grant execute on function public.escala_email_autorizado(text), public.brasa_loader_escala() to anon, authenticated, service_role;
grant execute on function public.escala_eu(), public.escala_dados(), public.escala_historico(integer),
                          public.escala_salvar_funcionamento(text, text, smallint, jsonb), public.escala_salvar_cobertura(jsonb),
                          public.escala_remover_cobertura(bigint), public.escala_salvar_colaborador(jsonb),
                          public.escala_marcar_dia(bigint, smallint, smallint, smallint), public.escala_replicar_semana(bigint, smallint),
                          public.escala_salvar_parametro(text, text), public.escala_salvar_acesso(text, text, text, text[], boolean),
                          public.escala_listar_acessos()
  to authenticated;

-- Primeiro administrador: cadastrar à mão no SQL Editor (troque o e-mail):
--   insert into public.escala_acesso (email, nome, papel, criado_por) values ('seu.email@dominio', 'Seu nome', 'admin', 'setup');
