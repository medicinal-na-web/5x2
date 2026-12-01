-- Portal da Escala 5x2: base de setores.
--
-- Esta primeira versão guarda a estrutura que o resto do portal vai usar:
--   escala_setor          os 5 setores da planilha Escala_5x2.xlsx
--   escala_subsetor       subdivisões (Produção tem 10; os demais, 1)
--   escala_funcionamento  horário de funcionamento por setor e dia da semana, em duas vigências:
--                         'atual' (antes da 5x2) e '5x2' (novo). Cada linha diz se o horário está
--                         confirmado, é provisório ou ainda está a confirmar.
--   escala_cobertura      quantas pessoas precisam estar presentes (setor, subsetor ou função) por dia
--   escala_parametro      meta semanal, jornada, intervalo etc. (aba Configurações da planilha)
--   escala_colaborador    quem está em cada setor/subsetor
--   escala_modelo         o modelo ilustrativo de 4 semanas da planilha (minutos por dia)
--
-- Dia da semana: 1 = segunda ... 7 = domingo (ISO, igual a extract(isodow)).
-- Tabelas fechadas (RLS sem política): o portal vai falar só por funções escala_*, como no Portal de Compras.

-- ---------------------------------------------------------------- setores

create table if not exists public.escala_setor (
  codigo     text primary key check (codigo ~ '^[A-Z_]+$'),
  nome       text not null,
  ordem      smallint not null default 0,
  observacao text
);
comment on table public.escala_setor is 'Setores da escala 5x2.';

create table if not exists public.escala_subsetor (
  id     bigint generated always as identity primary key,
  setor  text not null references public.escala_setor(codigo) on update cascade,
  nome   text not null,
  ordem  smallint not null default 0,
  unique (setor, nome)
);
comment on table public.escala_subsetor is 'Subsetores (ex.: Produção > Pesagem). Setor sem divisão tem um subsetor com o próprio nome.';

-- ---------------------------------------------------------------- funcionamento

create table if not exists public.escala_funcionamento (
  setor         text not null references public.escala_setor(codigo) on update cascade,
  vigencia      text not null check (vigencia in ('atual', '5x2')),
  dia           smallint not null check (dia between 1 and 7),
  aberto        boolean,                      -- null = ainda não definido
  abre          time,
  fecha         time,
  intervalo_ini time,
  intervalo_fim time,
  situacao      text not null default 'a_confirmar' check (situacao in ('confirmado', 'provisorio', 'a_confirmar')),
  observacao    text,
  alterado_em   timestamptz not null default now(),
  alterado_por  text,
  primary key (setor, vigencia, dia),
  check (aberto is not false or (abre is null and fecha is null)),
  check (abre is null or fecha is null or fecha > abre),
  check ((intervalo_ini is null) = (intervalo_fim is null) and (intervalo_ini is null or intervalo_fim > intervalo_ini))
);
comment on table public.escala_funcionamento is
  'Horário de funcionamento por setor e dia. vigencia atual = antes da 5x2; 5x2 = novo horário. situacao marca o que ainda é hipótese.';

-- ---------------------------------------------------------------- cobertura mínima

create table if not exists public.escala_cobertura (
  id          bigint generated always as identity primary key,
  setor       text not null references public.escala_setor(codigo) on update cascade,
  subsetor_id bigint references public.escala_subsetor(id),
  funcao      text,                           -- quando a regra é por função (ex.: gerente da loja)
  dia         smallint not null check (dia between 1 and 7),
  minimo      smallint not null check (minimo >= 0),
  maximo      smallint check (maximo is null or maximo >= minimo),
  situacao    text not null default 'a_confirmar' check (situacao in ('confirmado', 'provisorio', 'a_confirmar')),
  observacao  text
);
comment on table public.escala_cobertura is 'Mínimo (e máximo opcional) de pessoas presentes por setor/subsetor/função em cada dia da semana.';

-- ---------------------------------------------------------------- parâmetros

create table if not exists public.escala_parametro (
  chave      text primary key,
  valor      text not null,
  observacao text
);
comment on table public.escala_parametro is 'Parâmetros gerais da escala (aba Configurações da planilha). Durações em minutos.';

-- ---------------------------------------------------------------- colaboradores e modelo

create table if not exists public.escala_colaborador (
  id          bigint generated always as identity primary key,
  nome        text not null,
  funcao      text not null,
  setor       text not null references public.escala_setor(codigo) on update cascade,
  subsetor_id bigint references public.escala_subsetor(id),
  marcacao    text,                           -- data entre parênteses na planilha (ex.: 17/11); significado a confirmar
  ativo       boolean not null default true,
  observacao  text,
  unique (setor, nome)
);
comment on table public.escala_colaborador is 'Colaboradores por setor. Carga inicial: planilha Escala_5x2.xlsx.';

create table if not exists public.escala_modelo (
  colaborador_id bigint not null references public.escala_colaborador(id) on delete cascade,
  semana         smallint not null check (semana between 1 and 4),
  dia            smallint not null check (dia between 1 and 7),
  minutos        smallint not null check (minutos between 0 and 600),   -- 0 = folga; máximo 10h por dia
  primary key (colaborador_id, semana, dia)
);
comment on table public.escala_modelo is 'Modelo de 4 semanas (sem datas) da planilha: minutos efetivos por dia; 0 = folga.';

alter table public.escala_setor         enable row level security;
alter table public.escala_subsetor      enable row level security;
alter table public.escala_funcionamento enable row level security;
alter table public.escala_cobertura     enable row level security;
alter table public.escala_parametro     enable row level security;
alter table public.escala_colaborador   enable row level security;
alter table public.escala_modelo        enable row level security;

-- ---------------------------------------------------------------- dados iniciais (planilha)

insert into public.escala_setor (codigo, nome, ordem, observacao) values
  ('PRODUCAO',         'Produção',         1, 'Seg a sex. Sábado sem escala na planilha.'),
  ('ADMINISTRATIVO',   'Administrativo',   2, 'Seg a sex. Inclui financeiro, RH, compras, qualidade, caixa e visitadoras.'),
  ('COMERCIAL_ONLINE', 'Comercial Online', 3, 'Seg a sex; sexta com turno até 20h.'),
  ('LOJA',             'Loja',             4, 'Seg a sáb. Gerente todos os sábados; retirada com sábado livre (provisório).'),
  ('LOGISTICA',        'Logística',        5, 'Seg a sáb. Três pessoas por sábado, em alternância.')
on conflict (codigo) do nothing;

insert into public.escala_parametro (chave, valor, observacao) values
  ('meta_semanal_min',      '2520',    '42 horas efetivas por semana'),
  ('jornada_dia_min',       '504',     '8h24 por dia trabalhado (42h / 5)'),
  ('sabado_loja_min',       '504',     'Provisório: ajustar ao horário real'),
  ('sabado_logistica_min',  '504',     'Provisório: ajustar ao horário real'),
  ('intervalo_min',         '60',      'Uma hora, hipótese'),
  ('jornada_max_dia_min',   '600',     'Teto de 10h por dia usado na conferência da planilha'),
  ('entrada_padrao',        '08:00',   'Horário sugerido'),
  ('saida_sexta_online',    '20:00',   'Fechamento do Comercial Online na sexta'),
  ('modelo_semanas',        '4',       'Alternância ilustrativa, sem datas'),
  ('validacao',             'pendente','Confirmar legislação, CCT e horários antes de implantar')
on conflict (chave) do nothing;

-- Funcionamento na 5x2 (aba Resumo da planilha: "Horários sugeridos")
insert into public.escala_funcionamento (setor, vigencia, dia, aberto, abre, fecha, intervalo_ini, intervalo_fim, situacao, observacao)
select s, '5x2', d,
       case when d <= 5 then true when d = 7 then false end,
       case when d <= 5 then '08:00'::time end, case when d <= 5 then '17:24'::time end,
       case when d <= 5 then '12:00'::time end, case when d <= 5 then '13:00'::time end,
       case when d <= 5 then 'provisorio' else 'a_confirmar' end,
       case when d = 6 then 'Sem escala no sábado na planilha' end
from unnest(array['PRODUCAO', 'ADMINISTRATIVO']) s, generate_series(1, 7) d
on conflict do nothing;

insert into public.escala_funcionamento (setor, vigencia, dia, aberto, abre, fecha, intervalo_ini, intervalo_fim, situacao, observacao) values
  ('COMERCIAL_ONLINE', '5x2', 1, true, '08:00', '17:24', '12:00', '13:00', 'provisorio', null),
  ('COMERCIAL_ONLINE', '5x2', 2, true, '08:00', '17:24', '12:00', '13:00', 'provisorio', null),
  ('COMERCIAL_ONLINE', '5x2', 3, true, '08:00', '17:24', '12:00', '13:00', 'provisorio', null),
  ('COMERCIAL_ONLINE', '5x2', 4, true, '08:00', '17:24', '12:00', '13:00', 'provisorio', null),
  ('COMERCIAL_ONLINE', '5x2', 5, true, '09:36', '20:00', '13:00', '15:00', 'provisorio', 'Sexta: entrada 9h36, intervalo de 2h, fechamento 20h'),
  ('COMERCIAL_ONLINE', '5x2', 6, null, null, null, null, null, 'a_confirmar', 'Planilha tem um vendedor no sábado da semana 1'),
  ('COMERCIAL_ONLINE', '5x2', 7, false, null, null, null, null, 'a_confirmar', null)
on conflict do nothing;

insert into public.escala_funcionamento (setor, vigencia, dia, aberto, situacao, observacao)
select s, '5x2', d, d <= 6, 'a_confirmar',
       case when d = 6 then 'Sábado com jornada de 8h24 (provisório)' when d <= 5 then 'Horário a confirmar' end
from unnest(array['LOJA', 'LOGISTICA']) s, generate_series(1, 7) d
on conflict do nothing;

-- Cobertura citada na planilha
insert into public.escala_cobertura (setor, funcao, dia, minimo, maximo, situacao, observacao) values
  ('LOGISTICA', null,                6, 3, 3,    'provisorio', 'Três por sábado, alternados'),
  ('LOJA',      'GERENTE COMERCIAL', 6, 1, null, 'provisorio', 'Gerente da loja todos os sábados'),
  ('LOJA',      'RETIRADA',          6, 0, null, 'a_confirmar', 'Retirada: sábado livre provisoriamente (mas a planilha põe retirada no sábado nas semanas 1 e 2)');
