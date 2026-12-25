-- Migration: Collaborative playlist RLS hardening (J3) and server-side track position assignment (J6)
-- Apply this in the Supabase SQL Editor for the Paatu Padava project.

-- 1. J3: Ensure disabled collaborative playlists cannot be discovered or edited via invite_code.
--    Note: Adjust policy names below if your existing policies use different names.
ALTER TABLE public.playlists ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.playlist_tracks ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Allow reading collaborative playlists" ON public.playlists;
CREATE POLICY "Allow reading collaborative playlists"
  ON public.playlists
  FOR SELECT
  USING (
    auth.uid() = user_id
    OR (is_collaborative = true AND is_public = true)
  );

DROP POLICY IF EXISTS "Allow inserting tracks into own or collaborative playlists" ON public.playlist_tracks;
CREATE POLICY "Allow inserting tracks into own or collaborative playlists"
  ON public.playlist_tracks
  FOR INSERT
  WITH CHECK (
    EXISTS (
      SELECT 1
      FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (p.user_id = auth.uid() OR (p.is_collaborative = true AND p.is_public = true))
    )
  );

DROP POLICY IF EXISTS "Allow deleting tracks from own or collaborative playlists" ON public.playlist_tracks;
CREATE POLICY "Allow deleting tracks from own or collaborative playlists"
  ON public.playlist_tracks
  FOR DELETE
  USING (
    EXISTS (
      SELECT 1
      FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (p.user_id = auth.uid() OR (p.is_collaborative = true AND p.is_public = true))
    )
  );

-- 2. J6: Atomically assign playlist_tracks.position on the server when NULL or colliding.
--    Backwards-compatible with older clients that still send a client-computed position.
CREATE OR REPLACE FUNCTION public.assign_playlist_track_position()
RETURNS trigger
LANGUAGE plpgsql
AS $$
DECLARE
  next_pos integer;
BEGIN
  -- Serialize concurrent inserts into the same playlist
  PERFORM pg_advisory_xact_lock(hashtext(NEW.playlist_id::text));

  IF NEW.position IS NULL OR EXISTS (
    SELECT 1
    FROM public.playlist_tracks
    WHERE playlist_id = NEW.playlist_id
      AND position = NEW.position
      AND track_id <> NEW.track_id
  ) THEN
    SELECT COALESCE(MAX(position), -1) + 1
      INTO next_pos
      FROM public.playlist_tracks
     WHERE playlist_id = NEW.playlist_id;
    NEW.position := next_pos;
  END IF;

  RETURN NEW;
END;
$$;

DROP TRIGGER IF EXISTS trg_assign_playlist_track_position ON public.playlist_tracks;
CREATE TRIGGER trg_assign_playlist_track_position
  BEFORE INSERT ON public.playlist_tracks
  FOR EACH ROW
  EXECUTE FUNCTION public.assign_playlist_track_position();
