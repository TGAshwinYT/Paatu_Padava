-- Step 6: Extend existing search_click_history (no duplicate click-logging system).
-- Adds idempotent event_id (so played_over_30s updates the same row), query metadata,
-- user-scoped SELECT/DELETE policies (privacy control), and song_click_stats for 90-day rollups.

alter table public.search_click_history
  add column if not exists event_id text,
  add column if not exists query text not null default '',
  add column if not exists shown_song_ids text[] not null default '{}',
  add column if not exists played_over_30s boolean not null default false,
  add column if not exists zero_results boolean not null default false;

create unique index if not exists idx_search_click_history_event_id
  on public.search_click_history (event_id)
  where event_id is not null;

create index if not exists idx_search_click_history_clicked_at
  on public.search_click_history (clicked_at desc);

drop policy if exists "Users read own search_click_history" on public.search_click_history;
create policy "Users read own search_click_history"
  on public.search_click_history for select
  to authenticated
  using ((select auth.uid()) = user_id);

drop policy if exists "Users delete own search_click_history" on public.search_click_history;
create policy "Users delete own search_click_history"
  on public.search_click_history for delete
  to authenticated
  using ((select auth.uid()) = user_id);

create table if not exists public.song_click_stats (
  song_id text primary key,
  total_clicks integer not null default 0 check (total_clicks >= 0),
  total_plays_30s integer not null default 0 check (total_plays_30s >= 0),
  updated_at timestamptz not null default now()
);

alter table public.song_click_stats enable row level security;
revoke all on table public.song_click_stats from anon, authenticated;
grant select on table public.song_click_stats to anon, authenticated;

drop policy if exists "Public read song_click_stats" on public.song_click_stats;
create policy "Public read song_click_stats"
  on public.song_click_stats for select
  to anon, authenticated
  using (true);
