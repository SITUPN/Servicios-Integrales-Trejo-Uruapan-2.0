-- CotizaPRO permisos 2026-12-13 (autocontenido, idempotente).
-- Corrige 403 permission denied for table cotizapro_snapshots:
-- faltaban GRANT de tabla a authenticated (la parte 5 solo traia politicas).
-- Ejecutar completo en SQL Editor de Supabase.

alter table public.cotizapro_empresas enable row level security;
alter table public.cotizapro_miembros enable row level security;
alter table public.cotizapro_invitaciones enable row level security;
alter table public.cotizapro_snapshots enable row level security;
alter table public.cotizapro_encuestas enable row level security;

revoke all on public.cotizapro_empresas, public.cotizapro_miembros,
  public.cotizapro_invitaciones, public.cotizapro_snapshots,
  public.cotizapro_encuestas from anon, public;
grant select, update on public.cotizapro_empresas to authenticated;
grant select on public.cotizapro_miembros to authenticated;
grant select on public.cotizapro_invitaciones to authenticated;
grant select, insert, delete on public.cotizapro_snapshots to authenticated;
grant insert on public.cotizapro_encuestas to authenticated;

-- Secuencias de identity: insertar sin id las necesita.
do $do$
declare
  v_seq text;
begin
  v_seq := pg_get_serial_sequence('public.cotizapro_encuestas', 'id');
  if v_seq is not null then
    execute format('grant usage, select on sequence %s to authenticated', v_seq);
  end if;
  v_seq := pg_get_serial_sequence('public.cotizapro_snapshots', 'id');
  if v_seq is not null then
    execute format('grant usage, select on sequence %s to authenticated', v_seq);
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

