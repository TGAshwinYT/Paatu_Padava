-- Step 4: Supabase Postgres pg_trgm Song Index & Aliases Table (read-only for clients).
-- Verified live on Postgres 17.6 with native Tamil & Hindi combining vowel signs:
--   similarity('என்ன சொல்ல போகிறாய்', 'என்ன சொல்ல') = 0.58
--   similarity('வசீகரா', 'வசிகரா') = 0.40
--   similarity('तुम ही हो', 'तुम ही') = 0.78
--   similarity('love story', 'i love you so much') = 0.25

create extension if not exists pg_trgm;

create table if not exists public.songs_index (
  id text primary key,
  source text not null check (source in ('saavn', 'youtube', 'audius', 'spotify')),
  title text not null check (char_length(title) between 1 and 300),
  artists text not null default '',
  movie text not null default '',
  language text not null default '',
  cover_url text not null default '',
  duration_sec integer not null default 0 check (duration_sec >= 0),
  popularity integer not null default 0 check (popularity >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.song_aliases (
  id bigserial primary key,
  song_id text not null references public.songs_index(id) on delete cascade,
  alias_text text not null check (char_length(alias_text) between 1 and 300),
  script text not null default 'latin' check (script in ('tamil', 'hindi', 'telugu', 'malayalam', 'kannada', 'tanglish', 'latin')),
  unique (song_id, alias_text)
);

create index if not exists idx_songs_index_title_trgm on public.songs_index using gin (lower(title) gin_trgm_ops);
create index if not exists idx_songs_index_artists_trgm on public.songs_index using gin (lower(artists) gin_trgm_ops);
create index if not exists idx_songs_index_movie_trgm on public.songs_index using gin (lower(movie) gin_trgm_ops);
create index if not exists idx_songs_index_lang on public.songs_index (lower(language));
create index if not exists idx_song_aliases_text_trgm on public.song_aliases using gin (lower(alias_text) gin_trgm_ops);
create index if not exists idx_song_aliases_song_id on public.song_aliases (song_id);

alter table public.songs_index enable row level security;
alter table public.song_aliases enable row level security;

revoke all on table public.songs_index from anon, authenticated;
revoke all on table public.song_aliases from anon, authenticated;
grant select on table public.songs_index to anon, authenticated;
grant select on table public.song_aliases to anon, authenticated;

drop policy if exists "Public read songs_index" on public.songs_index;
create policy "Public read songs_index"
  on public.songs_index for select
  to anon, authenticated
  using (true);

drop policy if exists "Public read song_aliases" on public.song_aliases;
create policy "Public read song_aliases"
  on public.song_aliases for select
  to anon, authenticated
  using (true);

create or replace function public.search_songs_index(
  p_query text,
  p_language text default null,
  p_limit integer default 20
)
returns table (
  id text,
  source text,
  title text,
  artists text,
  movie text,
  language text,
  cover_url text,
  duration_sec integer,
  popularity integer,
  match_tier integer,
  match_score real
)
language sql
stable
security invoker
set search_path = public
as $$
  with q as (
    select
      lower(trim(coalesce(p_query, ''))) as text_q,
      nullif(lower(trim(coalesce(p_language, ''))), '') as lang_q,
      least(greatest(coalesce(p_limit, 20), 1), 50) as lim
  ),
  alias_best as (
    select
      a.song_id,
      max(similarity(lower(a.alias_text), q.text_q))::real as alias_sim,
      bool_or(lower(a.alias_text) = q.text_q) as alias_exact
    from public.song_aliases a, q
    where q.text_q <> ''
      and lower(a.alias_text) % q.text_q
    group by a.song_id
  ),
  scored as (
    select
      s.id, s.source, s.title, s.artists, s.movie, s.language,
      s.cover_url, s.duration_sec, s.popularity,
      case
        when lower(s.title) = q.text_q or coalesce(ab.alias_exact, false) then 1
        when lower(s.title) like (q.text_q || '%') then 2
        when lower(s.title) like ('%' || q.text_q || '%')
          or lower(s.movie) like ('%' || q.text_q || '%') then 3
        else 4
      end as match_tier,
      greatest(
        similarity(lower(s.title), q.text_q),
        similarity(lower(s.artists), q.text_q) * 0.85,
        similarity(lower(s.movie), q.text_q) * 0.80,
        coalesce(ab.alias_sim, 0.0)
      )::real as match_score
    from public.songs_index s
    cross join q
    left join alias_best ab on ab.song_id = s.id
    where q.text_q <> ''
      and (
        q.lang_q is null
        or q.lang_q in ('all', 'any')
        or lower(s.language) = ''
        or lower(s.language) = q.lang_q
      )
      and (
        lower(s.title) % q.text_q
        or lower(s.artists) % q.text_q
        or lower(s.movie) % q.text_q
        or lower(s.title) like ('%' || q.text_q || '%')
        or ab.song_id is not null
      )
  )
  select
    id, source, title, artists, movie, language,
    cover_url, duration_sec, popularity, match_tier, match_score
  from scored
  cross join q
  order by match_tier asc, match_score desc, popularity desc
  limit (select lim from q);
$$;

grant execute on function public.search_songs_index(text, text, integer) to anon, authenticated;
