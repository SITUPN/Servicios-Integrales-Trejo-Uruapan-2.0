-- CotizaPRO correctivo 2026-12-13: re-aplica multiusuario (idempotente) y recarga cache PostgREST
-- CotizaPRO — cuentas por usuario (Supabase Auth) + RLS por empresa.
--
-- Reemplaza el esquema simple de 20261213000100_snapshots_respaldo_nube.sql
-- (snapshot completo por "codigo de empresa" con la clave anon), que NO es
-- seguro para una app publica: cualquiera con la clave anon y el codigo
-- podia leer/subir respaldos de esa empresa.
--
-- Esquema nuevo:
--   cotizapro_empresas     una fila por negocio, con owner_id (auth.users)
--   cotizapro_miembros     quien pertenece a cada empresa y con que rol
--   cotizapro_invitaciones invitaciones por correo pendientes de aceptar
--   cotizapro_snapshots    respaldos completos, ahora ligados a empresa_id
--                          (se reutiliza la tabla anterior; los snapshots
--                          viejos por codigo se reclaman con
--                          cotizapro_reclamar_legado, ver docs/MULTIUSUARIO.md)
--
-- Roles: propietario > admin > editor > lector.
--   propietario: todo, incluido borrar la empresa y transferirla.
--   admin:       miembros, invitaciones y borrar snapshots.
--   editor:      subir y bajar respaldos.
--   lector:      NO accede a snapshots (un respaldo completo contiene
--                precios, margenes y datos de clientes de toda la empresa).
--
-- Requisitos antes de correrla (docs/MULTIUSUARIO.md):
--   1. Proyecto Supabase creado y Auth correo/contrasena activado, con
--      confirmacion de correo ACTIVADA (las invitaciones se aceptan por
--      correo; sin confirmacion, cualquiera podria registrarse con el
--      correo de otra persona y aceptar su invitacion).
--   2. Haber corrido antes 20261213000100 (o no: esta migracion crea la
--      tabla de snapshots si no existe, asi que tambien sirve en limpio).
--
-- AVISO: al correrla se eliminan las politicas anon. La version vieja de la
-- app deja de poder subir/bajar por codigo de empresa en ese momento; los
-- datos locales y el respaldo en archivo no se afectan.
--
-- Sin credenciales en este archivo. La clave service_role NUNCA va en la app.

create extension if not exists pgcrypto;

-- ---------------------------------------------------------------------------
-- Tablas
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

create unique index if not exists cotizapro_empresas_codigo_legado_unico
  on public.cotizapro_empresas (lower(codigo_legado))
  where codigo_legado is not null;

create index if not exists cotizapro_empresas_owner_idx
  on public.cotizapro_empresas (owner_id);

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

create index if not exists cotizapro_miembros_user_idx
  on public.cotizapro_miembros (user_id);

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

create unique index if not exists cotizapro_invitaciones_pendiente_unica
  on public.cotizapro_invitaciones (empresa_id, email)
  where aceptada_at is null;

create index if not exists cotizapro_invitaciones_email_idx
  on public.cotizapro_invitaciones (email)
  where aceptada_at is null;

-- Snapshots: se reutiliza la tabla de la migracion anterior si ya existe.
create table if not exists public.cotizapro_snapshots (
  id         bigint generated always as identity primary key,
  empresa    text,
  created_at timestamptz not null default now(),
  payload    jsonb not null
);

alter table public.cotizapro_snapshots
  add column if not exists empresa_id uuid
    references public.cotizapro_empresas (id) on delete cascade,
  add column if not exists creado_por uuid
    references auth.users (id) on delete set null,
  add column if not exists dispositivo text,
  add column if not exists app_version text,
  add column if not exists tamano_bytes bigint,
  add column if not exists checksum_sha256 text
    check (checksum_sha256 is null or checksum_sha256 ~ '^[0-9a-f]{64}$');

-- La columna vieja "empresa" (codigo en texto) queda solo como referencia
-- historica de los snapshots sin reclamar; los nuevos usan empresa_id.
alter table public.cotizapro_snapshots alter column empresa drop not null;

create index if not exists cotizapro_snapshots_empresa_id_fecha
  on public.cotizapro_snapshots (empresa_id, created_at desc);

comment on table public.cotizapro_empresas is
  'Negocios de CotizaPRO. owner_id es el propietario (auth.users).';
comment on table public.cotizapro_miembros is
  'Membresia y rol por empresa. Solo se modifica via RPC security definer.';
comment on table public.cotizapro_snapshots is
  'Respaldos completos por empresa. Inmutables: sin UPDATE, retencion 10.';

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
-- RPC: unica via para crear empresas, reclamar legado y tocar membresias.
-- El cliente nunca inserta directo en empresas/miembros/invitaciones.
-- ---------------------------------------------------------------------------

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

-- Politicas viejas de la etapa por codigo (clave anon): fuera.
drop policy if exists "cotizapro leer snapshots" on public.cotizapro_snapshots;
drop policy if exists "cotizapro subir snapshots" on public.cotizapro_snapshots;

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

notify pgrst, 'reload schema';
