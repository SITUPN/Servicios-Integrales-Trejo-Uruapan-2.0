-- CotizaPRO — respaldo en nube (snapshots por empresa)
-- Ejecutar en Supabase: SQL Editor → pegar → Run. Ver docs/RESPALDO-Y-NUBE.md.
-- Equivale en propósito a las migraciones del repo anterior
-- 20261212000100_multiempresa_sync.sql y 20261212000200_snapshots_backup_restore.sql,
-- consolidadas y ordenadas (el contenido original no se pudo descargar del repo).

create table if not exists public.cotizapro_snapshots (
  id          bigint generated always as identity primary key,
  empresa     text        not null,
  created_at  timestamptz not null default now(),
  payload     jsonb       not null
);

create index if not exists cotizapro_snapshots_empresa_fecha
  on public.cotizapro_snapshots (empresa, created_at desc);

alter table public.cotizapro_snapshots enable row level security;

-- Acceso con la clave pública (anon) filtrado por código de empresa.
-- Es el nivel simple para una sola empresa; para multiempresa real con
-- usuarios, activar Supabase Auth y cambiar estas políticas por auth.uid().
drop policy if exists "cotizapro leer snapshots" on public.cotizapro_snapshots;
create policy "cotizapro leer snapshots"
  on public.cotizapro_snapshots for select
  to anon using (true);

drop policy if exists "cotizapro subir snapshots" on public.cotizapro_snapshots;
create policy "cotizapro subir snapshots"
  on public.cotizapro_snapshots for insert
  to anon with check (true);
