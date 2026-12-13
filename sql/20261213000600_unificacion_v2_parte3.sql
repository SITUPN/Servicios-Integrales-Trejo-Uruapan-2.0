-- CotizaPRO unificacion v2, PARTE 3 de 5. Ejecutar en orden, una por una.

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
  v_hay_nuevos boolean;
  v_hay_legado boolean;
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
  -- Respaldos reclamables: los de la tabla nueva con codigo (empresa) y
  -- los de la legada renombrada (snapshot_key o workspace_id = codigo).
  v_hay_nuevos := exists (select 1 from public.cotizapro_snapshots
                          where lower(empresa) = v_codigo
                            and empresa_id is null);
  if to_regclass('public.cotizapro_snapshots_legado') is not null then
    execute 'select exists (select 1 from public.cotizapro_snapshots_legado '
         || 'where lower(snapshot_key::text) = $1 '
         || 'or lower(workspace_id::text) = $1)'
      into v_hay_legado using v_codigo;
  end if;
  if not v_hay_nuevos and not coalesce(v_hay_legado, false) then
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
  -- Copiar (sin borrar) los de la tabla legada renombrada, si los hay.
  -- El trigger de guard valida formato/tamano y pone creado_por.
  if coalesce(v_hay_legado, false) then
    execute 'insert into public.cotizapro_snapshots '
         || '(empresa, empresa_id, payload, created_at) '
         || 'select $1, $2, payload::jsonb, created_at '
         || 'from public.cotizapro_snapshots_legado '
         || 'where lower(snapshot_key::text) = $1 '
         || 'or lower(workspace_id::text) = $1 '
         || 'order by created_at'
      using v_codigo, v_empresa;
  end if;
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
