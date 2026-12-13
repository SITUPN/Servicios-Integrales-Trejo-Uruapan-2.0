-- CotizaPRO unificacion v2, PARTE 2 de 5. Ejecutar en orden, una por una.


alter table public.cotizapro_snapshots
  add column if not exists empresa text,
  add column if not exists empresa_id uuid,
  add column if not exists creado_por uuid,
  add column if not exists dispositivo text,
  add column if not exists app_version text,
  add column if not exists tamano_bytes bigint,
  add column if not exists checksum_sha256 text,
  add column if not exists payload jsonb,
  add column if not exists created_at timestamptz not null default now();

alter table public.cotizapro_encuestas
  add column if not exists user_id uuid,
  add column if not exists email text not null default '',
  add column if not exists giro text not null default '',
  add column if not exists uso text not null default '',
  add column if not exists tamano text not null default '',
  add column if not exists ciudad text not null default '',
  add column if not exists como_se_entero text not null default '',
  add column if not exists app_version text not null default '',
  add column if not exists created_at timestamptz not null default now();


-- Ids y defaults si alguna tabla quedo parcial de una corrida anterior
-- (la app inserta sin id en snapshots/encuestas y las RPC sin id en
-- empresas/invitaciones: sin default/identity eso truena al usarla).
do $do$
begin
  if not exists (select 1 from information_schema.columns
                 where table_schema='public' and table_name='cotizapro_snapshots'
                   and column_name='id') then
    alter table public.cotizapro_snapshots
      add column id bigint generated always as identity;
  end if;
  if not exists (select 1 from information_schema.columns
                 where table_schema='public' and table_name='cotizapro_encuestas'
                   and column_name='id') then
    alter table public.cotizapro_encuestas
      add column id bigint generated always as identity;
  end if;
  if not exists (select 1 from information_schema.columns
                 where table_schema='public' and table_name='cotizapro_empresas'
                   and column_name='id') then
    alter table public.cotizapro_empresas
      add column id uuid not null default gen_random_uuid();
  end if;
  if not exists (select 1 from information_schema.columns
                 where table_schema='public' and table_name='cotizapro_invitaciones'
                   and column_name='id') then
    alter table public.cotizapro_invitaciones
      add column id uuid not null default gen_random_uuid();
  end if;
end
$do$;

-- Defaults de id uuid por si la columna existia sin default (no pisa un
-- default ya puesto: solo aplica si column_default es null).
do $do$
begin
  if exists (select 1 from information_schema.columns
             where table_schema='public' and table_name='cotizapro_empresas'
               and column_name='id' and column_default is null
               and is_identity = 'NO') then
    alter table public.cotizapro_empresas
      alter column id set default gen_random_uuid();
  end if;
  if exists (select 1 from information_schema.columns
             where table_schema='public' and table_name='cotizapro_invitaciones'
               and column_name='id' and column_default is null
               and is_identity = 'NO') then
    alter table public.cotizapro_invitaciones
      alter column id set default gen_random_uuid();
  end if;
end
$do$;

-- La columna vieja "empresa" (codigo legado) no debe bloquear inserts nuevos.
do $do$
begin
  if exists (select 1 from information_schema.columns
             where table_schema='public' and table_name='cotizapro_snapshots'
               and column_name='empresa') then
    alter table public.cotizapro_snapshots alter column empresa drop not null;
  end if;
end
$do$;

-- Unicidad (empresa_id,user_id): la necesita el ON CONFLICT al aceptar
-- invitaciones. Si la tabla preexistia sin PK/unico, se intenta crear;
-- si hay duplicados, avisa y sigue (revisar a mano).
do $do$
begin
  begin
    create unique index if not exists cotizapro_miembros_empresa_user_unico
      on public.cotizapro_miembros (empresa_id, user_id);
  exception when others then
    raise notice 'No se pudo crear unico miembros(empresa_id,user_id): %', sqlerrm;
  end;
end
$do$;

-- Indices (los unicos van protegidos: duplicados viejos no tumban todo)
do $do$ begin
  create unique index if not exists cotizapro_empresas_codigo_legado_unico
    on public.cotizapro_empresas (lower(codigo_legado))
    where codigo_legado is not null;
exception when others then raise notice 'Indice unico omitido: %', sqlerrm; end $do$;
create index if not exists cotizapro_empresas_owner_idx
  on public.cotizapro_empresas (owner_id);
create index if not exists cotizapro_miembros_user_idx
  on public.cotizapro_miembros (user_id);
do $do$ begin
  create unique index if not exists cotizapro_invitaciones_pendiente_unica
    on public.cotizapro_invitaciones (empresa_id, email)
    where aceptada_at is null;
exception when others then raise notice 'Indice unico omitido: %', sqlerrm; end $do$;
create index if not exists cotizapro_invitaciones_email_idx
  on public.cotizapro_invitaciones (email)
  where aceptada_at is null;
create index if not exists cotizapro_snapshots_empresa_id_fecha
  on public.cotizapro_snapshots (empresa_id, created_at desc);

-- ---------------------------------------------------------------------------
-- Funciones auxiliares de RLS (schema private, no expuesto por PostgREST).
-- security definer evita la recursion clasica: la politica de miembros
-- consultando la propia tabla de miembros.
-- ---------------------------------------------------------------------------

create schema if not exists private;
revoke all on schema private from public, anon;
grant usage on schema private to authenticated;

-- plpgsql a proposito: el cuerpo no se valida al crear, asi una tabla
-- parcial de una corrida anterior no tumba la migracion aqui.
create or replace function private.cotizapro_rol(p_empresa uuid)
returns text
language plpgsql
stable
security definer
set search_path = ''
as $func$
declare
  v_rol text;
begin
  select m.rol into v_rol
  from public.cotizapro_miembros m
  where m.empresa_id = p_empresa
    and m.user_id = auth.uid()
  limit 1;
  return v_rol;
end;
$func$;

revoke all on function private.cotizapro_rol(uuid) from public, anon;
grant execute on function private.cotizapro_rol(uuid) to authenticated;

-- ---------------------------------------------------------------------------
-- Triggers: updated_at, validacion/tamano de snapshot y retencion.
-- Limite 25 MB por snapshot y 10 snapshots por empresa: con el plan
-- gratuito (500 MB de base) una empresa no puede llenar el proyecto sola.
-- ---------------------------------------------------------------------------

create or replace function private.cotizapro_touch_updated_at()
returns trigger
language plpgsql
set search_path = ''
as $func$
begin
  new.updated_at := now();
  return new;
end;
$func$;

drop trigger if exists cotizapro_empresas_touch on public.cotizapro_empresas;
create trigger cotizapro_empresas_touch
  before update on public.cotizapro_empresas
  for each row execute function private.cotizapro_touch_updated_at();

create or replace function private.cotizapro_snapshot_guard()
returns trigger
language plpgsql
set search_path = ''
as $func$
begin
  if new.empresa_id is null then
    raise exception 'El respaldo debe pertenecer a una empresa (empresa_id).';
  end if;
  if jsonb_typeof(new.payload) <> 'object'
     or new.payload ->> 'app' <> 'CotizaPRO'
     or jsonb_typeof(new.payload -> 'sqliteBase64') <> 'string'
     or jsonb_typeof(new.payload -> 'blobs') <> 'object' then
    raise exception 'Formato de respaldo no valido.';
  end if;
  -- El autor es siempre quien trae el JWT, diga lo que diga el cliente.
  new.creado_por := auth.uid();
  new.tamano_bytes := pg_column_size(new.payload);
  if new.tamano_bytes > 26214400 then  -- 25 MB
    raise exception 'Respaldo demasiado grande (% bytes, maximo 25 MB). '
      'Usa el respaldo en archivo o reduce fotos.', new.tamano_bytes;
  end if;
  return new;
end;
$func$;

drop trigger if exists cotizapro_snapshots_guard on public.cotizapro_snapshots;
