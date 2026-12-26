-- Public read-only announcements / inbox cards for Paatu Padava Mobile.
-- Allows posting update notices, maintenance banners, or cross-promotion cards
-- directly from Supabase Dashboard without shipping an app update or using HF.

create table if not exists public.app_announcements (
  id text primary key,
  tag text not null default 'NEWS',
  title text not null,
  body text not null default '',
  image_url text,
  cta_label text,
  cta_url text,
  dismissible boolean not null default true,
  is_active boolean not null default true,
  priority integer not null default 0,
  created_at timestamptz not null default now(),
  expires_at timestamptz
);

alter table public.app_announcements enable row level security;

drop policy if exists "Anyone can read active announcements" on public.app_announcements;
create policy "Anyone can read active announcements"
  on public.app_announcements
  for select
  using (
    is_active = true
    and (expires_at is null or expires_at > now())
  );

