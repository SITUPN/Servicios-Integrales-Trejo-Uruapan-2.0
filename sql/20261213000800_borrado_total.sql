-- CotizaPRO - BORRADO TOTAL 2026-12-13 (pedido por Ezequiel: empezar de cero)
-- Borra TODOS los datos de la app y TODOS los usuarios de autenticacion.
-- No borra tablas, funciones ni permisos: la app sigue lista para registrarse.
begin;
delete from public.cotizapro_snapshots;
delete from public.cotizapro_invitaciones;
delete from public.cotizapro_miembros;
delete from public.cotizapro_empresas;
delete from public.cotizapro_encuestas;
-- Tablas legadas si existen
do $$ begin
  if to_regclass('public.cotizapro_snapshots_legado') is not null then
    execute 'delete from public.cotizapro_snapshots_legado';
  end if;
  if to_regclass('public.cotizapro_records') is not null then
    execute 'delete from public.cotizapro_records';
  end if;
end $$;
-- Usuarios de la app (auth): cascada limpia identidades y sesiones
delete from auth.users;
commit;
notify pgrst, 'reload schema';
-- Verificacion: todo debe salir 0
select 'empresas' as tabla, count(*) as filas from public.cotizapro_empresas
union all select 'miembros', count(*) from public.cotizapro_miembros
union all select 'snapshots', count(*) from public.cotizapro_snapshots
union all select 'encuestas', count(*) from public.cotizapro_encuestas
union all select 'usuarios_auth', count(*) from auth.users;
