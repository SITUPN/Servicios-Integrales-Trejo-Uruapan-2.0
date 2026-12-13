-- CotizaPRO — encuesta inicial: las respuestas llegan al dueño del
-- proyecto Supabase (Ezequiel) y se consultan en Table Editor.
-- Ejecutar en Supabase: SQL Editor → pegar → Run.
-- RLS: cualquier usuario con cuenta puede INSERTAR su encuesta;
-- nadie puede leer encuestas desde la app (ni las propias ni las ajenas).
-- Solo el dueño del proyecto las ve en el panel de Supabase.

create table if not exists public.cotizapro_encuestas (
  id            bigint generated always as identity primary key,
  created_at    timestamptz not null default now(),
  user_id       uuid references auth.users (id) on delete set null,
  email         text not null default '',
  giro          text not null default '',
  uso           text not null default '',
  tamano        text not null default '',
  ciudad        text not null default '',
  como_se_entero text not null default '',
  app_version   text not null default ''
);

alter table public.cotizapro_encuestas enable row level security;

drop policy if exists "cotizapro insertar encuesta" on public.cotizapro_encuestas;
create policy "cotizapro insertar encuesta"
  on public.cotizapro_encuestas for insert
  to authenticated
  with check (user_id = auth.uid());

-- Sin políticas de select/update/delete: desde la app no se lee nada.
revoke all on public.cotizapro_encuestas from anon;
grant insert on public.cotizapro_encuestas to authenticated;
grant usage, select on sequence public.cotizapro_encuestas_id_seq to authenticated;
