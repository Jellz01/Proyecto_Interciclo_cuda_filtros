-- =====================================================================
-- UPSGlam · Modelo relacional (Supabase PostgreSQL)
-- Ejecutar en: Supabase Dashboard > SQL Editor (en orden 001, 002, 003)
-- La autenticación y las contraseñas son responsabilidad de Supabase Auth
-- (esquema auth.*). Aquí solo se guardan perfiles y datos de la app.
-- =====================================================================

create extension if not exists pgcrypto;

-- ---------- Tipos ----------
do $$ begin
  create type processing_status as enum ('PENDING','PROCESSING','COMPLETED','FAILED','REJECTED');
exception when duplicate_object then null; end $$;

do $$ begin
  create type filter_kind as enum ('CONVOLUTION','TRANSFORM','COMPOSITION');
exception when duplicate_object then null; end $$;

-- ---------- Perfiles (1:1 con auth.users) ----------
create table if not exists public.profiles (
  id          uuid primary key references auth.users(id) on delete cascade,
  username    text not null unique
              check (char_length(username) between 3 and 30 and username ~ '^[a-zA-Z0-9_.]+$'),
  full_name   text check (char_length(full_name) <= 80),
  bio         text check (char_length(bio) <= 300),
  avatar_url  text,
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);

-- Crea el perfil automáticamente cuando Supabase Auth registra un usuario.
create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
declare
  base_name text;
begin
  base_name := coalesce(nullif(new.raw_user_meta_data->>'username',''),
                        split_part(new.email,'@',1));
  base_name := regexp_replace(base_name, '[^a-zA-Z0-9_.]', '_', 'g');
  if char_length(base_name) < 3 then base_name := base_name || '_usr'; end if;
  base_name := left(base_name, 22);
  -- Evita colisiones de username agregando sufijo
  if exists (select 1 from public.profiles where username = base_name) then
    base_name := base_name || '_' || substr(replace(new.id::text,'-',''),1,6);
  end if;
  insert into public.profiles (id, username, full_name)
  values (new.id, base_name, new.raw_user_meta_data->>'full_name');
  return new;
end $$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
  after insert on auth.users
  for each row execute function public.handle_new_user();

-- ---------- Catálogo de filtros ----------
create table if not exists public.filters (
  code          text primary key check (code ~ '^[a-z_]+$'),
  name          text not null,
  description   text not null,
  kind          filter_kind not null,
  -- Esquema de parámetros permitido: {"param": {"type":"int|float|enum","min":..,"max":..,"default":..,"values":[..],"odd":true}}
  params_schema jsonb not null default '{}'::jsonb,
  enabled       boolean not null default true,
  sort_order    int not null default 0
);

-- ---------- Solicitudes de procesamiento (historial) ----------
create table if not exists public.processing_requests (
  id               uuid primary key default gen_random_uuid(),
  user_id          uuid not null references public.profiles(id) on delete cascade,
  filter_code      text not null references public.filters(code),
  params           jsonb not null default '{}'::jsonb,
  status           processing_status not null default 'PENDING',
  client_key       text,                       -- clave de idempotencia (evita envíos duplicados)
  original_path    text,                       -- ruta en Storage (bucket privado)
  result_path      text,                       -- ruta en Storage (bucket privado)
  original_mime    text check (original_mime in ('image/png','image/jpeg')),
  original_bytes   int check (original_bytes > 0),
  width            int check (width > 0),
  height           int check (height > 0),
  error_code       text,
  error_message    text,
  created_at       timestamptz not null default now(),   -- recibido por el backend
  queued_at        timestamptz,                          -- entra a la cola del backend
  started_at       timestamptz,                          -- se envía al servicio GPU
  finished_at      timestamptz,                          -- termina (éxito o fallo)
  gpu_service_ms   numeric(12,3),                        -- tiempo HTTP del servicio GPU (ida y vuelta)
  total_ms         numeric(12,3),                        -- created_at -> finished_at
  constraint uq_client_key unique (user_id, client_key),
  constraint chk_result_on_success check (status <> 'COMPLETED' or result_path is not null),
  constraint chk_error_on_failure check (status not in ('FAILED','REJECTED') or error_code is not null)
);
create index if not exists idx_requests_user_created on public.processing_requests(user_id, created_at desc);
create index if not exists idx_requests_status on public.processing_requests(status);

-- ---------- Métricas GPU por solicitud ----------
-- Campos NULL = "no disponible" (p. ej. fallo antes del lanzamiento del kernel). No se inventan valores.
create table if not exists public.gpu_metrics (
  request_id     uuid primary key references public.processing_requests(id) on delete cascade,
  filter_code    text not null references public.filters(code),
  image_width    int check (image_width > 0),
  image_height   int check (image_height > 0),
  block_x int, block_y int, block_z int,
  grid_x  int, grid_y  int, grid_z  int,
  threads_total  bigint,
  kernel_launches int check (kernel_launches >= 0),
  gpu_time       numeric(14,4) check (gpu_time >= 0),
  gpu_time_unit  text not null default 'ms' check (gpu_time_unit in ('ms')),
  status         text not null check (status in ('COMPLETED','FAILED','REJECTED')),
  gpu_name       text,
  service_task_id text,                      -- id interno del servicio Python (correlación de logs)
  raw            jsonb,                      -- respuesta original del servicio (evidencia)
  recorded_at    timestamptz not null default now(),
  -- hilos lanzados = bloque * grid (todas las dimensiones) cuando hay un único lanzamiento.
  -- Si el filtro usa varios kernels, threads_total es la suma de hilos de todos los lanzamientos.
  constraint chk_threads check (
    threads_total is null or block_x is null or grid_x is null
    or coalesce(kernel_launches,1) > 1
    or threads_total = (block_x::bigint*coalesce(block_y,1)*coalesce(block_z,1))
                     * (grid_x::bigint*coalesce(grid_y,1)*coalesce(grid_z,1))
  )
);

-- ---------- Publicaciones ----------
create table if not exists public.posts (
  id          uuid primary key default gen_random_uuid(),
  user_id     uuid not null references public.profiles(id) on delete cascade,
  request_id  uuid not null unique references public.processing_requests(id) on delete restrict,
  image_path  text not null,                 -- ruta en bucket público
  caption     text check (char_length(caption) <= 500),
  created_at  timestamptz not null default now(),
  updated_at  timestamptz not null default now()
);
create index if not exists idx_posts_created on public.posts(created_at desc, id desc);
create index if not exists idx_posts_user on public.posts(user_id, created_at desc);

-- Solo se publica un resultado COMPLETADO y propio
create or replace function public.check_post_request()
returns trigger language plpgsql as $$
begin
  if not exists (select 1 from public.processing_requests r
                 where r.id = new.request_id and r.user_id = new.user_id and r.status = 'COMPLETED') then
    raise exception 'La solicitud % no pertenece al usuario o no está completada', new.request_id
      using errcode = '23514';
  end if;
  return new;
end $$;
drop trigger if exists trg_check_post_request on public.posts;
create trigger trg_check_post_request before insert or update of request_id on public.posts
  for each row execute function public.check_post_request();

-- ---------- Likes ----------
create table if not exists public.likes (
  post_id    uuid not null references public.posts(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  created_at timestamptz not null default now(),
  primary key (post_id, user_id)
);

-- ---------- Comentarios ----------
create table if not exists public.comments (
  id         uuid primary key default gen_random_uuid(),
  post_id    uuid not null references public.posts(id) on delete cascade,
  user_id    uuid not null references public.profiles(id) on delete cascade,
  content    text not null check (char_length(btrim(content)) between 1 and 500),
  created_at timestamptz not null default now()
);
create index if not exists idx_comments_post on public.comments(post_id, created_at);

-- ---------- updated_at automático ----------
create or replace function public.touch_updated_at()
returns trigger language plpgsql as $$ begin new.updated_at := now(); return new; end $$;
drop trigger if exists trg_profiles_touch on public.profiles;
create trigger trg_profiles_touch before update on public.profiles for each row execute function public.touch_updated_at();
drop trigger if exists trg_posts_touch on public.posts;
create trigger trg_posts_touch before update on public.posts for each row execute function public.touch_updated_at();

-- ---------- Vista de feed ----------
create or replace view public.feed_view with (security_invoker = true) as
select p.id, p.user_id, pr.username, pr.avatar_url, p.request_id, p.image_path, p.caption,
       p.created_at, p.updated_at, r.filter_code,
       (select count(*) from public.likes l where l.post_id = p.id)    as like_count,
       (select count(*) from public.comments c where c.post_id = p.id) as comment_count
from public.posts p
join public.profiles pr on pr.id = p.user_id
join public.processing_requests r on r.id = p.request_id;
