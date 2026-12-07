-- =====================================================================
-- UPSGlam · Seguidores (seguir / dejar de seguir, estilo Instagram)
-- Ejecutar en Supabase > SQL Editor después de 001, 002 y 003.
-- =====================================================================
create table if not exists public.follows (
  follower_id uuid not null references public.profiles(id) on delete cascade,
  followed_id uuid not null references public.profiles(id) on delete cascade,
  created_at  timestamptz not null default now(),
  primary key (follower_id, followed_id),
  constraint chk_no_self_follow check (follower_id <> followed_id)
);
create index if not exists idx_follows_followed on public.follows(followed_id);

alter table public.follows enable row level security;

drop policy if exists follows_select on public.follows;
create policy follows_select on public.follows for select to authenticated using (true);
drop policy if exists follows_insert on public.follows;
create policy follows_insert on public.follows for insert to authenticated with check (follower_id = auth.uid());
drop policy if exists follows_delete on public.follows;
create policy follows_delete on public.follows for delete to authenticated using (follower_id = auth.uid());

do $$ begin
  alter publication supabase_realtime add table public.follows;
exception when others then null; end $$;
