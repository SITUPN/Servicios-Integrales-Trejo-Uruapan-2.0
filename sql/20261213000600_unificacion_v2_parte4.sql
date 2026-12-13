-- CotizaPRO unificacion v2, PARTE 4 de 5. Ejecutar en orden, una por una.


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
