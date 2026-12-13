-- CotizaPRO unificacion v2, PARTE 5 de 5. Ejecutar en orden, una por una.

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
union all select 'col snapshots.id', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_snapshots' and column_name='id')
union all select 'col snapshots.creado_por', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_snapshots' and column_name='creado_por')
union all select 'col miembros.user_id', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_miembros' and column_name='user_id')
union all select 'col encuestas.user_id', exists(select 1 from information_schema.columns where table_schema='public' and table_name='cotizapro_encuestas' and column_name='user_id')
union all select 'rpc cotizapro_cambiar_rol(uuid,uuid,text)', to_regprocedure('public.cotizapro_cambiar_rol(uuid,uuid,text)') is not null
union all select 'rpc cotizapro_transferir_propiedad(uuid,uuid)', to_regprocedure('public.cotizapro_transferir_propiedad(uuid,uuid)') is not null
order by objeto;
