-- =====================================================================
-- UPSGlam · Seguridad (RLS), Storage y Realtime
-- El backend WebFlux se conecta por R2DBC con el rol "postgres" (bypass RLS)
-- y aplica la propiedad en cada consulta (WHERE user_id = :auth_uid).
-- Las políticas RLS protegen además cualquier acceso directo con la anon key
-- (defensa en profundidad): nadie puede leer/escribir datos ajenos.
-- =====================================================================

alter table public.profiles            enable row level security;
alter table public.filters             enable row level security;
alter table public.processing_requests enable row level security;
alter table public.gpu_metrics         enable row level security;
alter table public.posts               enable row level security;
alter table public.likes               enable row level security;
alter table public.comments            enable row level security;

-- Perfiles: lectura pública para usuarios autenticados; edición solo propia
drop policy if exists profiles_select on public.profiles;
create policy profiles_select on public.profiles for select to authenticated using (true);
drop policy if exists profiles_update on public.profiles;
create policy profiles_update on public.profiles for update to authenticated
  using (id = auth.uid()) with check (id = auth.uid());

-- Filtros: solo lectura
drop policy if exists filters_select on public.filters;
create policy filters_select on public.filters for select to authenticated using (enabled);

-- Historial y métricas: solo el propietario
drop policy if exists requests_select_own on public.processing_requests;
create policy requests_select_own on public.processing_requests for select to authenticated
  using (user_id = auth.uid());
drop policy if exists metrics_select_own on public.gpu_metrics;
create policy metrics_select_own on public.gpu_metrics for select to authenticated
  using (exists (select 1 from public.processing_requests r where r.id = request_id and r.user_id = auth.uid()));

-- Publicaciones: todos leen, solo el dueño crea/edita/elimina
drop policy if exists posts_select on public.posts;
create policy posts_select on public.posts for select to authenticated using (true);
drop policy if exists posts_insert on public.posts;
create policy posts_insert on public.posts for insert to authenticated with check (user_id = auth.uid());
drop policy if exists posts_update on public.posts;
create policy posts_update on public.posts for update to authenticated
  using (user_id = auth.uid()) with check (user_id = auth.uid());
drop policy if exists posts_delete on public.posts;
create policy posts_delete on public.posts for delete to authenticated using (user_id = auth.uid());

-- Likes
drop policy if exists likes_select on public.likes;
create policy likes_select on public.likes for select to authenticated using (true);
drop policy if exists likes_insert on public.likes;
create policy likes_insert on public.likes for insert to authenticated with check (user_id = auth.uid());
drop policy if exists likes_delete on public.likes;
create policy likes_delete on public.likes for delete to authenticated using (user_id = auth.uid());

-- Comentarios: el autor del comentario o el dueño del post pueden eliminar
drop policy if exists comments_select on public.comments;
create policy comments_select on public.comments for select to authenticated using (true);
drop policy if exists comments_insert on public.comments;
create policy comments_insert on public.comments for insert to authenticated with check (user_id = auth.uid());
drop policy if exists comments_delete on public.comments;
create policy comments_delete on public.comments for delete to authenticated
  using (user_id = auth.uid() or exists (select 1 from public.posts p where p.id = post_id and p.user_id = auth.uid()));

-- ---------------------------------------------------------------------
-- Storage
--   upsglam-private : originales y resultados (privado, URLs firmadas)
--                     ruta: {user_id}/{request_id}/original.{ext} | result.png
--   upsglam-public  : imágenes publicadas (lectura pública)
--                     ruta: {user_id}/{post_id}.png
-- ---------------------------------------------------------------------
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('upsglam-private','upsglam-private', false, 52428800, array['image/png','image/jpeg'])
on conflict (id) do update set public = excluded.public,
  file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('upsglam-public','upsglam-public', true, 52428800, array['image/png','image/jpeg'])
on conflict (id) do update set public = excluded.public,
  file_size_limit = excluded.file_size_limit, allowed_mime_types = excluded.allowed_mime_types;

-- Un usuario solo puede leer/escribir/borrar dentro de su carpeta {auth.uid()}/...
-- (el backend usa la service_role key, pero aplica la misma regla en código).
drop policy if exists "private_own_read" on storage.objects;
create policy "private_own_read" on storage.objects for select to authenticated
  using (bucket_id = 'upsglam-private' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "private_own_insert" on storage.objects;
create policy "private_own_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'upsglam-private' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "private_own_delete" on storage.objects;
create policy "private_own_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'upsglam-private' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "public_read" on storage.objects;
create policy "public_read" on storage.objects for select to anon, authenticated
  using (bucket_id = 'upsglam-public');
drop policy if exists "public_own_insert" on storage.objects;
create policy "public_own_insert" on storage.objects for insert to authenticated
  with check (bucket_id = 'upsglam-public' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "public_own_delete" on storage.objects;
create policy "public_own_delete" on storage.objects for delete to authenticated
  using (bucket_id = 'upsglam-public' and (storage.foldername(name))[1] = auth.uid()::text);
-- Sin política UPDATE: nadie puede sobrescribir objetos existentes vía API pública.

-- ---------------------------------------------------------------------
-- Realtime (opcional): la app recibe likes/comentarios por SSE del backend,
-- pero también se habilita la publicación de Supabase Realtime por si se
-- desea consumir directamente.
-- ---------------------------------------------------------------------
do $$ begin
  alter publication supabase_realtime add table public.likes, public.comments, public.posts;
exception when others then null; end $$;
