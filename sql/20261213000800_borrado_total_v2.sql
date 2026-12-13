-- CotizaPRO - BORRADO TOTAL V2 2026-12-13 (pedido por Ezequiel: empezar de cero)
-- Corrige el fallo de la v1: el trigger private.cotizapro_proteger_propietario
-- impedia borrar miembros (protege al propietario de cada empresa).
-- Solucion: desactivar los triggers de usuario en cotizapro_miembros antes de
-- borrar y reactivarlos despues, todo dentro de la misma transaccion.
-- Borra TODOS los datos de la app y TODOS los usuarios de autenticacion.
-- No borra tablas, funciones, triggers ni permisos: la app sigue lista.
begin;
-- Desactivar triggers de usuario (incluye cotizapro_proteger_propietario)
alter table public.cotizapro_miembros disable trigger user;
delete from public.cotizapro_snapshots;
delete from public.cotizapro_invitaciones;
delete from public.cotizapro_miembros;
delete from public.cotizapro_empresas;
delete from public.cotizapro_encuestas;
-- Reactivar triggers de usuario
alter table public.cotizapro_miembros enable trigger user;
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
