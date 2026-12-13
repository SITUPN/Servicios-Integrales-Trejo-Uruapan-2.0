-- CotizaPRO — UNIFICACION FINAL 2026-12-13 (idempotente, correr UNA vez
-- en SQL Editor del proyecto real y se puede re-correr sin dano).
--
-- POR QUE: en el proyecto real conviven DOS esquemas. El que la app llama
-- (cotizapro_empresas/miembros/invitaciones/snapshots/encuestas + RPC
-- cotizapro_*) NO quedo creado; en su lugar existen organizations,
-- organization_members, profiles, user_settings y funciones sin prefijo
-- (crear_empresa_con_dueno, aceptar_invitacion, es_admin, mi_empresa_id,
-- mi_rol), que la app NO llama. Por eso crear empresa respondia 404
-- "Could not find the function public.cotizapro_crear_empresa(p_nombre)".
--
-- QUE HACE: crea/ajusta EXACTAMENTE lo que la app llama (auditado contra
-- cloud-sync.ts, cloud-auth.ts, Survey.tsx, Welcome.tsx, CloudSyncPanel):
--   Tablas: cotizapro_empresas, cotizapro_miembros,
--           cotizapro_invitaciones, cotizapro_snapshots,
--           cotizapro_encuestas (con add column if not exists por si
--           alguna ya existe con otra forma).
--   RPC:    cotizapro_crear_empresa(p_nombre),
--           cotizapro_reclamar_legado(p_codigo,p_nombre),
--           cotizapro_invitar(p_empresa,p_email,p_rol),
--           cotizapro_aceptar_invitaciones(),
--           cotizapro_quitar_miembro(p_empresa,p_user),
--           cotizapro_borrar_empresa(p_empresa),
--           cotizapro_borrar_mis_datos()
--           (+ cotizapro_cambiar_rol y cotizapro_transferir_propiedad).
--   RLS por membresia; anon sin acceso; encuestas solo INSERT propio.
-- NO toca organizations/profiles/etc. (quedan como estan; borrarlas es
-- decision aparte del dueno, esta migracion no borra datos).
-- Al final devuelve una tabla de verificacion: todo debe decir true.
-- Sin credenciales. La clave service_role NUNCA va en la app.

create extension if not exists pgcrypto;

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
  id         bigint generated always as identity primary key,
  empresa    text,
  created_at timestamptz not null default now(),
  payload    jsonb not null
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

create or replace function private.cotizapro_rol(p_empresa uuid)
returns text
language sql
stable
security definer
set search_path = ''
as $func$
  select m.rol
  from public.cotizapro_miembros m
  where m.empresa_id = p_empresa
    and m.user_id = auth.uid()
  limit 1;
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
create trigger cotizapro_snapshots_guard
  before insert on public.cotizapro_snapshots
  for each row execute function private.cotizapro_snapshot_guard();

create or replace function private.cotizapro_snapshot_retencion()
returns trigger
language plpgsql
security definer
set search_path = ''
as $func$
begin
  delete from public.cotizapro_snapshots s
  where s.empresa_id = new.empresa_id
    and s.id not in (
      select id from public.cotizapro_snapshots
      where empresa_id = new.empresa_id
      order by created_at desc, id desc
      limit 10
    );
  return new;
end;
$func$;

drop trigger if exists cotizapro_snapshots_retencion on public.cotizapro_snapshots;
create trigger cotizapro_snapshots_retencion
  after insert on public.cotizapro_snapshots
  for each row execute function private.cotizapro_snapshot_retencion();

-- ---------------------------------------------------------------------------
-- 3. RPC exactas que llama la app. Se borran antes por si existieran con
--    otro tipo de retorno (create or replace no puede cambiarlo).
-- ---------------------------------------------------------------------------

drop function if exists public.cotizapro_crear_empresa(text);
drop function if exists public.cotizapro_reclamar_legado(text, text);
drop function if exists public.cotizapro_invitar(uuid, text, text);
drop function if exists public.cotizapro_aceptar_invitaciones();
drop function if exists public.cotizapro_cambiar_rol(uuid, uuid, text);
drop function if exists public.cotizapro_quitar_miembro(uuid, uuid);
drop function if exists public.cotizapro_transferir_propiedad(uuid, uuid);
drop function if exists public.cotizapro_borrar_empresa(uuid);
drop function if exists public.cotizapro_borrar_mis_datos();

create or replace function public.cotizapro_crear_empresa(p_nombre text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_empresa uuid;
begin
  if auth.uid() is null then
    raise exception 'Se requiere iniciar sesion.';
  end if;
  if length(trim(coalesce(p_nombre, ''))) not between 2 and 120 then
    raise exception 'Nombre de empresa no valido (2 a 120 caracteres).';
  end if;
  insert into public.cotizapro_empresas (nombre, owner_id)
  values (trim(p_nombre), auth.uid())
  returning id into v_empresa;
  insert into public.cotizapro_miembros (empresa_id, user_id, rol, email)
  values (v_empresa, auth.uid(), 'propietario',
          lower(coalesce(auth.jwt() ->> 'email', '')));
  return v_empresa;
end;
$func$;

-- Reclama los snapshots viejos subidos por codigo de empresa: crea la
-- empresa, la liga al codigo y le asigna esos snapshots. Solo una vez por
-- codigo y solo si existen snapshots con ese codigo.
-- OJO: quien conozca el codigo y lo reclame primero se queda con los
-- respaldos. Reclamar en cuanto se corra esta migracion, antes de abrir el
-- registro al publico (docs/MULTIUSUARIO.md, seccion de migracion).
create or replace function public.cotizapro_reclamar_legado(p_codigo text, p_nombre text)
returns uuid
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_codigo text := lower(trim(coalesce(p_codigo, '')));
  v_empresa uuid;
  v_asignados integer;
begin
  if auth.uid() is null then
    raise exception 'Se requiere iniciar sesion.';
  end if;
  if v_codigo = '' then
    raise exception 'Falta el codigo de empresa anterior.';
  end if;
  if length(trim(coalesce(p_nombre, ''))) not between 2 and 120 then
    raise exception 'Nombre de empresa no valido (2 a 120 caracteres).';
  end if;
  if exists (select 1 from public.cotizapro_empresas
             where lower(codigo_legado) = v_codigo) then
    raise exception 'Ese codigo ya fue reclamado por una cuenta.';
  end if;
  if not exists (select 1 from public.cotizapro_snapshots
                 where lower(empresa) = v_codigo and empresa_id is null) then
    raise exception 'No hay respaldos anteriores con ese codigo. '
      'Crea la empresa nueva y sube un respaldo fresco.';
  end if;
  insert into public.cotizapro_empresas (nombre, owner_id, codigo_legado)
  values (trim(p_nombre), auth.uid(), v_codigo)
  returning id into v_empresa;
  insert into public.cotizapro_miembros (empresa_id, user_id, rol, email)
  values (v_empresa, auth.uid(), 'propietario',
          lower(coalesce(auth.jwt() ->> 'email', '')));
  update public.cotizapro_snapshots
     set empresa_id = v_empresa, creado_por = auth.uid()
   where lower(empresa) = v_codigo and empresa_id is null;
  get diagnostics v_asignados = row_count;
  raise notice 'Snapshots legados asignados: %', v_asignados;
  return v_empresa;
end;
$func$;

create or replace function public.cotizapro_invitar(
  p_empresa uuid, p_email text, p_rol text default 'editor')
returns uuid
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_email text := lower(trim(coalesce(p_email, '')));
  v_id uuid;
begin
  if private.cotizapro_rol(p_empresa) not in ('propietario', 'admin') then
    raise exception 'Solo propietario o admin pueden invitar.';
  end if;
  if p_rol not in ('admin', 'editor', 'lector') then
    raise exception 'Rol no valido para invitacion.';
  end if;
  if p_rol = 'admin'
     and private.cotizapro_rol(p_empresa) <> 'propietario' then
    raise exception 'Solo el propietario puede invitar administradores.';
  end if;
  if position('@' in v_email) <= 1 then
    raise exception 'Correo no valido.';
  end if;
  update public.cotizapro_invitaciones
     set rol = p_rol, creado_por = auth.uid(),
         expira_at = now() + interval '14 days'
   where empresa_id = p_empresa and email = v_email and aceptada_at is null
  returning id into v_id;
  if v_id is null then
    insert into public.cotizapro_invitaciones
      (empresa_id, email, rol, creado_por)
    values (p_empresa, v_email, p_rol, auth.uid())
    returning id into v_id;
  end if;
  return v_id;
end;
$func$;

-- Al iniciar sesion, la app llama esto: acepta las invitaciones vigentes
-- dirigidas al correo confirmado de la cuenta. Devuelve cuantas acepto.
create or replace function public.cotizapro_aceptar_invitaciones()
returns integer
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
  v_aceptadas integer := 0;
  r record;
begin
  if auth.uid() is null or v_email = '' then
    raise exception 'Se requiere iniciar sesion.';
  end if;
  for r in
    select id, empresa_id, rol
    from public.cotizapro_invitaciones
    where email = v_email and aceptada_at is null and expira_at > now()
  loop
    insert into public.cotizapro_miembros (empresa_id, user_id, rol, email)
    values (r.empresa_id, auth.uid(), r.rol, v_email)
    on conflict (empresa_id, user_id) do nothing;
    update public.cotizapro_invitaciones
       set aceptada_at = now()
     where id = r.id;
    v_aceptadas := v_aceptadas + 1;
  end loop;
  return v_aceptadas;
end;
$func$;

create or replace function public.cotizapro_cambiar_rol(
  p_empresa uuid, p_user uuid, p_rol text)
returns void
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_mi_rol text := private.cotizapro_rol(p_empresa);
  v_rol_actual text;
begin
  if v_mi_rol not in ('propietario', 'admin') then
    raise exception 'Solo propietario o admin pueden cambiar roles.';
  end if;
  if p_rol not in ('admin', 'editor', 'lector') then
    raise exception 'Rol no valido (la propiedad se transfiere aparte).';
  end if;
  if p_rol = 'admin' and v_mi_rol <> 'propietario' then
    raise exception 'Solo el propietario puede nombrar administradores.';
  end if;
  if p_user = auth.uid() then
    raise exception 'No puedes cambiar tu propio rol.';
  end if;
  select rol into v_rol_actual from public.cotizapro_miembros
   where empresa_id = p_empresa and user_id = p_user;
  if v_rol_actual is null then
    raise exception 'Esa persona no es miembro de la empresa.';
  end if;
  if v_rol_actual = 'propietario' then
    raise exception 'El rol del propietario no se cambia aqui.';
  end if;
  update public.cotizapro_miembros
     set rol = p_rol
   where empresa_id = p_empresa and user_id = p_user;
end;
$func$;

-- Quitar a un miembro (admin/propietario) o salirse uno mismo.
create or replace function public.cotizapro_quitar_miembro(
  p_empresa uuid, p_user uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_rol_actual text;
begin
  select rol into v_rol_actual from public.cotizapro_miembros
   where empresa_id = p_empresa and user_id = p_user;
  if v_rol_actual is null then
    raise exception 'Esa persona no es miembro de la empresa.';
  end if;
  if v_rol_actual = 'propietario' then
    raise exception 'El propietario no se puede quitar; transfiere la '
      'propiedad o borra la empresa.';
  end if;
  if p_user <> auth.uid()
     and private.cotizapro_rol(p_empresa) not in ('propietario', 'admin') then
    raise exception 'Solo propietario o admin pueden quitar miembros.';
  end if;
  delete from public.cotizapro_miembros
   where empresa_id = p_empresa and user_id = p_user;
end;
$func$;

create or replace function public.cotizapro_transferir_propiedad(
  p_empresa uuid, p_nuevo_owner uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $func$
begin
  if private.cotizapro_rol(p_empresa) <> 'propietario' then
    raise exception 'Solo el propietario puede transferir la empresa.';
  end if;
  if p_nuevo_owner = auth.uid() then
    raise exception 'Ya eres el propietario.';
  end if;
  if not exists (select 1 from public.cotizapro_miembros
                 where empresa_id = p_empresa and user_id = p_nuevo_owner) then
    raise exception 'La nueva persona propietaria debe ser miembro primero '
      '(invitala y que acepte).';
  end if;
  update public.cotizapro_miembros set rol = 'admin'
   where empresa_id = p_empresa and user_id = auth.uid();
  update public.cotizapro_miembros set rol = 'propietario'
   where empresa_id = p_empresa and user_id = p_nuevo_owner;
  update public.cotizapro_empresas set owner_id = p_nuevo_owner
   where id = p_empresa;
end;
$func$;

-- Borra la empresa con miembros, invitaciones y snapshots (cascade).
create or replace function public.cotizapro_borrar_empresa(p_empresa uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $func$
begin
  if private.cotizapro_rol(p_empresa) <> 'propietario' then
    raise exception 'Solo el propietario puede borrar la empresa.';
  end if;
  delete from public.cotizapro_empresas where id = p_empresa;
end;
$func$;

-- Borrado de datos de la cuenta (paso 1 de borrar la cuenta): elimina las
-- empresas donde la persona es propietaria unica, sus membresias y sus
-- invitaciones. Si es propietaria con mas miembros, se detiene y pide
-- transferir o borrar esas empresas primero, para no dejar a un equipo
-- sin sus respaldos. El usuario de auth.users se borra aparte con una
-- Edge Function con service_role o desde el panel (docs/MULTIUSUARIO.md);
-- nunca desde la app con una clave privilegiada.
create or replace function public.cotizapro_borrar_mis_datos()
returns void
language plpgsql
security definer
set search_path = ''
as $func$
declare
  v_email text := lower(coalesce(auth.jwt() ->> 'email', ''));
begin
  if auth.uid() is null then
    raise exception 'Se requiere iniciar sesion.';
  end if;
  if exists (
    select 1
    from public.cotizapro_empresas e
    where e.owner_id = auth.uid()
      and exists (select 1 from public.cotizapro_miembros m
                  where m.empresa_id = e.id and m.user_id <> auth.uid())
  ) then
    raise exception 'Eres propietario de empresas con mas miembros. '
      'Transfiere la propiedad o borra esas empresas antes de '
      'borrar tu cuenta.';
  end if;
  delete from public.cotizapro_empresas where owner_id = auth.uid();
  delete from public.cotizapro_miembros where user_id = auth.uid();
  if v_email <> '' then
    delete from public.cotizapro_invitaciones
     where email = v_email and aceptada_at is null;
  end if;
end;
$func$;

revoke all on function public.cotizapro_crear_empresa(text) from public, anon;
revoke all on function public.cotizapro_reclamar_legado(text, text) from public, anon;
revoke all on function public.cotizapro_invitar(uuid, text, text) from public, anon;
revoke all on function public.cotizapro_aceptar_invitaciones() from public, anon;
revoke all on function public.cotizapro_cambiar_rol(uuid, uuid, text) from public, anon;
revoke all on function public.cotizapro_quitar_miembro(uuid, uuid) from public, anon;
revoke all on function public.cotizapro_transferir_propiedad(uuid, uuid) from public, anon;
revoke all on function public.cotizapro_borrar_empresa(uuid) from public, anon;
revoke all on function public.cotizapro_borrar_mis_datos() from public, anon;

grant execute on function public.cotizapro_crear_empresa(text) to authenticated;
grant execute on function public.cotizapro_reclamar_legado(text, text) to authenticated;
grant execute on function public.cotizapro_invitar(uuid, text, text) to authenticated;
grant execute on function public.cotizapro_aceptar_invitaciones() to authenticated;
grant execute on function public.cotizapro_cambiar_rol(uuid, uuid, text) to authenticated;
grant execute on function public.cotizapro_quitar_miembro(uuid, uuid) to authenticated;
grant execute on function public.cotizapro_transferir_propiedad(uuid, uuid) to authenticated;
grant execute on function public.cotizapro_borrar_empresa(uuid) to authenticated;
grant execute on function public.cotizapro_borrar_mis_datos() to authenticated;

-- ---------------------------------------------------------------------------
-- RLS: todo cerrado para anon; authenticated solo segun membresia.
-- ---------------------------------------------------------------------------

alter table public.cotizapro_empresas enable row level security;
alter table public.cotizapro_miembros enable row level security;
alter table public.cotizapro_invitaciones enable row level security;
alter table public.cotizapro_snapshots enable row level security;

revoke all on public.cotizapro_empresas from public, anon, authenticated;
revoke all on public.cotizapro_miembros from public, anon, authenticated;
revoke all on public.cotizapro_invitaciones from public, anon, authenticated;
revoke all on public.cotizapro_snapshots from public, anon, authenticated;

grant select on public.cotizapro_empresas to authenticated;
-- Solo el nombre: owner_id y codigo_legado no se tocan directo.
grant update (nombre) on public.cotizapro_empresas to authenticated;
grant select on public.cotizapro_miembros to authenticated;
grant select on public.cotizapro_invitaciones to authenticated;
grant select, insert, delete on public.cotizapro_snapshots to authenticated;

alter table public.cotizapro_encuestas enable row level security;
revoke all on public.cotizapro_encuestas from public, anon, authenticated;
grant insert on public.cotizapro_encuestas to authenticated;
do $do$
begin
  if to_regclass('public.cotizapro_encuestas_id_seq') is not null then
    grant usage, select on sequence public.cotizapro_encuestas_id_seq to authenticated;
  end if;
end
$do$;

-- Fuera TODAS las politicas previas de estas 5 tablas (incluidas las del
-- esquema ajeno o la etapa anon por codigo): quedan solo las de abajo.
do $do$
declare r record;
begin
  for r in select policyname, tablename from pg_policies
           where schemaname='public'
             and tablename in ('cotizapro_empresas','cotizapro_miembros',
                               'cotizapro_invitaciones','cotizapro_snapshots',
                               'cotizapro_encuestas')
  loop
    execute format('drop policy if exists %I on public.%I', r.policyname, r.tablename);
  end loop;
end
$do$;

drop policy if exists "cotizapro empresas leer" on public.cotizapro_empresas;
create policy "cotizapro empresas leer"
  on public.cotizapro_empresas for select
  to authenticated
  using (owner_id = auth.uid()
         or private.cotizapro_rol(id) is not null);

drop policy if exists "cotizapro empresas renombrar" on public.cotizapro_empresas;
create policy "cotizapro empresas renombrar"
  on public.cotizapro_empresas for update
  to authenticated
  using (private.cotizapro_rol(id) in ('propietario', 'admin'))
  with check (private.cotizapro_rol(id) in ('propietario', 'admin'));

drop policy if exists "cotizapro miembros leer" on public.cotizapro_miembros;
create policy "cotizapro miembros leer"
  on public.cotizapro_miembros for select
  to authenticated
  using (private.cotizapro_rol(empresa_id) is not null);

drop policy if exists "cotizapro invitaciones leer" on public.cotizapro_invitaciones;
create policy "cotizapro invitaciones leer"
  on public.cotizapro_invitaciones for select
  to authenticated
  using (private.cotizapro_rol(empresa_id) in ('propietario', 'admin')
         or email = lower(coalesce(auth.jwt() ->> 'email', '')));

-- Lector queda fuera de snapshots a proposito (ver encabezado).
drop policy if exists "cotizapro snapshots leer" on public.cotizapro_snapshots;
create policy "cotizapro snapshots leer"
  on public.cotizapro_snapshots for select
  to authenticated
  using (private.cotizapro_rol(empresa_id)
         in ('propietario', 'admin', 'editor'));

drop policy if exists "cotizapro snapshots subir" on public.cotizapro_snapshots;
create policy "cotizapro snapshots subir"
  on public.cotizapro_snapshots for insert
  to authenticated
  with check (private.cotizapro_rol(empresa_id)
              in ('propietario', 'admin', 'editor'));

drop policy if exists "cotizapro snapshots borrar" on public.cotizapro_snapshots;
create policy "cotizapro snapshots borrar"
  on public.cotizapro_snapshots for delete
  to authenticated
  using (private.cotizapro_rol(empresa_id) in ('propietario', 'admin'));

-- Sin politica UPDATE en snapshots: un respaldo subido no se modifica,
-- se sube otro (y la retencion limpia los viejos).

-- Encuestas: insertar la propia, leer ninguna desde la app.
create policy "cotizapro insertar encuesta"
  on public.cotizapro_encuestas for insert
  to authenticated
  with check (user_id = auth.uid());

-- Recargar el cache de PostgREST para que las RPC aparezcan de inmediato
-- (sin esto, el 404 "schema cache" puede seguir unos minutos).
notify pgrst, 'reload schema';

-- ---------------------------------------------------------------------------
-- 4. Verificacion: todo debe salir true. Si algo sale false, NO entregar
--    la app como probada y revisar ese renglon.
-- ---------------------------------------------------------------------------

select 'tabla cotizapro_empresas' as objeto,
       to_regclass('public.cotizapro_empresas') is not null as ok
union all select 'tabla cotizapro_miembros', to_regclass('public.cotizapro_miembros') is not null
union all select 'tabla cotizapro_invitaciones', to_regclass('public.cotizapro_invitaciones') is not null
union all select 'tabla cotizapro_snapshots', to_regclass('public.cotizapro_snapshots') is not null
union all select 'tabla cotizapro_encuestas', to_regclass('public.cotizapro_encuestas') is not null
union all select 'rpc cotizapro_crear_empresa(text)', to_regprocedure('public.cotizapro_crear_empresa(text)') is not null
union all select 'rpc cotizapro_reclamar_legado(text,text)', to_regprocedure('public.cotizapro_reclamar_legado(text,text)') is not null
union all select 'rpc cotizapro_invitar(uuid,text,text)', to_regprocedure('public.cotizapro_invitar(uuid,text,text)') is not null
union all select 'rpc cotizapro_aceptar_invitaciones()', to_regprocedure('public.cotizapro_aceptar_invitaciones()') is not null
union all select 'rpc cotizapro_quitar_miembro(uuid,uuid)', to_regprocedure('public.cotizapro_quitar_miembro(uuid,uuid)') is not null
union all select 'rpc cotizapro_borrar_empresa(uuid)', to_regprocedure('public.cotizapro_borrar_empresa(uuid)') is not null
union all select 'rpc cotizapro_borrar_mis_datos()', to_regprocedure('public.cotizapro_borrar_mis_datos()') is not null
union all select 'col snapshots.empresa_id', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_snapshots' and column_name='empresa_id')
union all select 'col encuestas.como_se_entero', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_encuestas' and column_name='como_se_entero')
union all select 'tipo empresas.id=uuid', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_empresas' and column_name='id' and data_type='uuid')
union all select 'tipo miembros.empresa_id=uuid', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_miembros' and column_name='empresa_id' and data_type='uuid')
union all select 'tipo snapshots.payload=jsonb', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_snapshots' and column_name='payload' and data_type='jsonb')
order by objeto;
