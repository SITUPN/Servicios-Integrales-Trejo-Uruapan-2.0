-- CotizaPRO unificacion v2, PARTE 1 de 5. Ejecutar en orden, una por una.
-- CotizaPRO - UNIFICACION V2 2026-12-13 (idempotente, re-ejecutable aunque
-- una corrida anterior haya quedado parcial).
--
-- DIAGNOSTICO REAL del proyecto (reemplaza lo que suponia la 000500, que
-- fallo con "column user_id does not exist" y se revirtio entera):
--   - cotizapro_encuestas: existe y esta correcta.
--   - cotizapro_records: existe (workspace_id...), esquema ajeno, NO se toca.
--   - cotizapro_snapshots: existe pero es la LEGADA de otro esquema:
--     workspace_id, snapshot_key, payload, version, updated_by,
--     created_at, updated_at. Sin id, sin empresa, sin empresa_id.
--   - cotizapro_empresas / cotizapro_miembros / cotizapro_invitaciones:
--     NO existen.
-- La 000500 suponia que snapshots ya era la tabla de la app y le agregaba
-- columnas encima; con la legada eso choca (sin id para retencion/borrado,
-- columnas y politicas de otro esquema).
--
-- QUE HACE ESTA V2:
--   0. Si cotizapro_snapshots existe SIN empresa_id, la renombra a
--      cotizapro_snapshots_legado (o _legado_2, _3... si ese nombre ya
--      esta ocupado) SIN borrar datos, y le revoca acceso a anon y
--      authenticated (solo el dueno la ve en el panel; el reclamo de
--      respaldos viejos la lee via RPC security definer).
--   1. Crea las tablas exactas que llama la app (auditado contra
--      cloud-sync.ts y Survey.tsx): cotizapro_empresas, cotizapro_miembros,
--      cotizapro_invitaciones, cotizapro_snapshots (nueva, con id identity
--      y empresa_id) y cotizapro_encuestas si faltara.
--   2. Si alguna tabla ya existia parcial (corrida anterior), le agrega las
--      columnas que falten ANTES de crear indices/politicas/funciones que
--      las referencian, y asegura defaults de id.
--   3. RPC cotizapro_* exactas, RLS por membresia, anon sin acceso,
--      encuestas solo INSERT propio.
-- NO toca cotizapro_records ni organizations/profiles/etc. No borra datos.
-- Al final devuelve verificacion: todo debe decir true.
-- Sin credenciales. La clave service_role NUNCA va en la app.

create extension if not exists pgcrypto;


-- ---------------------------------------------------------------------------
-- 0. Snapshots legada de otro esquema -> cotizapro_snapshots_legado.
--    Solo si la tabla existe y NO tiene empresa_id (la de la app si lo
--    tiene; en re-corridas ya no se renombra nada).
-- ---------------------------------------------------------------------------

do $do$
declare
  v_destino text := 'cotizapro_snapshots_legado';
  v_n integer := 1;
begin
  if to_regclass('public.cotizapro_snapshots') is not null
     and not exists (select 1 from information_schema.columns
                     where table_schema = 'public'
                       and table_name = 'cotizapro_snapshots'
                       and column_name = 'empresa_id') then
    while to_regclass('public.' || v_destino) is not null loop
      v_n := v_n + 1;
      v_destino := 'cotizapro_snapshots_legado_' || v_n;
    end loop;
    execute format('alter table public.cotizapro_snapshots rename to %I',
                   v_destino);
    -- Datos viejos protegidos: nadie los lee desde la app; solo el dueno
    -- en el panel y la RPC de reclamo (security definer).
    execute format('alter table public.%I enable row level security',
                   v_destino);
    execute format('revoke all on public.%I from public, anon, authenticated',
                   v_destino);
    raise notice 'cotizapro_snapshots legada renombrada a % (datos intactos)',
                 v_destino;
  end if;
end
$do$;

-- ---------------------------------------------------------------------------
-- 1. Tablas que la app llama (crear si faltan)
-- ---------------------------------------------------------------------------

create table if not exists public.cotizapro_empresas (
  id            uuid primary key default gen_random_uuid(),
  nombre        text not null check (length(trim(nombre)) between 2 and 120),
  owner_id      uuid not null references auth.users (id) on delete restrict,
  -- Codigo de la etapa anterior (snapshots por codigo). Unico cuando existe:
  -- un codigo legado solo se puede reclamar una vez.
  codigo_legado text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now()
);
create table if not exists public.cotizapro_miembros (
  empresa_id uuid not null references public.cotizapro_empresas (id) on delete cascade,
  user_id    uuid not null references auth.users (id) on delete cascade,
  rol        text not null check (rol in ('propietario', 'admin', 'editor', 'lector')),
  -- Correo desnormalizado solo para mostrar la lista de miembros sin
  -- exponer auth.users. Se rellena al crear/aceptar, desde el JWT.
  email      text,
  created_at timestamptz not null default now(),
  primary key (empresa_id, user_id)
);
create table if not exists public.cotizapro_invitaciones (
  id          uuid primary key default gen_random_uuid(),
  empresa_id  uuid not null references public.cotizapro_empresas (id) on delete cascade,
  email       text not null check (email = lower(trim(email)) and position('@' in email) > 1),
  -- Nunca 'propietario': la propiedad solo se transfiere con su RPC.
  rol         text not null check (rol in ('admin', 'editor', 'lector')),
  creado_por  uuid references auth.users (id) on delete set null,
  expira_at   timestamptz not null default (now() + interval '14 days'),
  aceptada_at timestamptz,
  created_at  timestamptz not null default now()
);
create table if not exists public.cotizapro_snapshots (
  id              bigint generated always as identity primary key,
  -- Codigo legado (via anon anterior); los respaldos con cuenta usan
  -- empresa_id. Nullable: un respaldo con cuenta no lleva codigo.
  empresa         text,
  empresa_id      uuid references public.cotizapro_empresas (id) on delete cascade,
  creado_por      uuid references auth.users (id) on delete set null,
  dispositivo     text,
  app_version     text,
  tamano_bytes    bigint,
  checksum_sha256 text,
  created_at      timestamptz not null default now(),
  payload         jsonb not null
);

-- Encuesta inicial (las respuestas llegan al dueno en Table Editor).
create table if not exists public.cotizapro_encuestas (
  id             bigint generated always as identity primary key,
  created_at     timestamptz not null default now(),
  user_id        uuid references auth.users (id) on delete set null,
  email          text not null default '',
  giro           text not null default '',
  uso            text not null default '',
  tamano         text not null default '',
  ciudad         text not null default '',
  como_se_entero text not null default '',
  app_version    text not null default ''
);

-- ---------------------------------------------------------------------------
-- 2. Columnas que la app usa, por si alguna tabla ya existia con otra forma
-- ---------------------------------------------------------------------------

alter table public.cotizapro_empresas
  add column if not exists nombre text,
  add column if not exists owner_id uuid,
  add column if not exists codigo_legado text,
  add column if not exists created_at timestamptz not null default now(),
  add column if not exists updated_at timestamptz not null default now();

alter table public.cotizapro_miembros
  add column if not exists empresa_id uuid,
  add column if not exists user_id uuid,
  add column if not exists rol text,
  add column if not exists email text,
  add column if not exists created_at timestamptz not null default now();

alter table public.cotizapro_invitaciones
  add column if not exists empresa_id uuid,
  add column if not exists email text,
  add column if not exists rol text,
  add column if not exists creado_por uuid,
  add column if not exists expira_at timestamptz not null default (now() + interval '14 days'),
  add column if not exists aceptada_at timestamptz,
  add column if not exists created_at timestamptz not null default now();
