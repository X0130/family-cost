-- 在 Supabase SQL Editor 中粘贴执行一次即可支持双方手机 4G/5G 实时同步
create table if not exists public.family_sync_rooms (
  room_hash text primary key,
  payload jsonb not null,
  updated_at bigint not null
);

alter table public.family_sync_rooms enable row level security;

-- 通过高熵家庭口令 SHA-256 作为 room_hash 访问对应家庭房间
create policy "allow_room_read" on public.family_sync_rooms
  for select using (true);

create policy "allow_room_insert" on public.family_sync_rooms
  for insert with check (true);

create policy "allow_room_update" on public.family_sync_rooms
  for update using (true) with check (true);
