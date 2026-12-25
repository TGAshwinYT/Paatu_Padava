-- Migration: Complete collaborative playlist membership & RLS hardening (M2, M3)
-- Run in Supabase SQL Editor AFTER inspecting existing policies:
--   SELECT schemaname, tablename, policyname, cmd, qual, with_check
--   FROM pg_policies
--   WHERE tablename IN ('playlists', 'playlist_tracks', 'playlist_members');
-- Drop any old permissive policies under other names if they exist.

CREATE TABLE IF NOT EXISTS public.playlist_members (
  playlist_id uuid NOT NULL REFERENCES public.playlists(id) ON DELETE CASCADE,
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  joined_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (playlist_id, user_id)
);

ALTER TABLE public.playlist_members ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.playlists ENABLE ROW LEVEL SECURITY;
ALTER TABLE public.playlist_tracks ENABLE ROW LEVEL SECURITY;

-- Backfill owners as optional reference? Not required; policies always check p.user_id = auth.uid().

-- Secure RPC to join a collaborative playlist ONLY with a valid invite code
CREATE OR REPLACE FUNCTION public.join_collaborative_playlist(p_invite_code text)
RETURNS uuid
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public
AS $$
DECLARE
  v_playlist_id uuid;
  v_uid uuid := auth.uid();
BEGIN
  IF v_uid IS NULL THEN
    RAISE EXCEPTION 'Authentication required';
  END IF;

  SELECT id
    INTO v_playlist_id
    FROM public.playlists
   WHERE is_collaborative = true
     AND is_public = true
     AND invite_code IS NOT NULL
     AND invite_code = upper(btrim(p_invite_code))
   LIMIT 1;

  IF v_playlist_id IS NULL THEN
    RAISE EXCEPTION 'Invalid or disabled invite code';
  END IF;

  INSERT INTO public.playlist_members (playlist_id, user_id)
  VALUES (v_playlist_id, v_uid)
  ON CONFLICT (playlist_id, user_id) DO NOTHING;

  RETURN v_playlist_id;
END;
$$;

GRANT EXECUTE ON FUNCTION public.join_collaborative_playlist(text) TO authenticated;

-- Helper predicate: user is owner OR verified member of an active collaborative playlist
-- playlist_members policies
DROP POLICY IF EXISTS "Members can view own memberships" ON public.playlist_members;
CREATE POLICY "Members can view own memberships"
  ON public.playlist_members
  FOR SELECT
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_members.playlist_id AND p.user_id = auth.uid()
    )
  );

DROP POLICY IF EXISTS "Owners can remove members" ON public.playlist_members;
CREATE POLICY "Owners can remove members"
  ON public.playlist_members
  FOR DELETE
  USING (
    user_id = auth.uid()
    OR EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_members.playlist_id AND p.user_id = auth.uid()
    )
  );

-- playlists policies (replaces permissive J3 draft policy)
DROP POLICY IF EXISTS "Allow reading collaborative playlists" ON public.playlists;
DROP POLICY IF EXISTS "Users can view own or joined playlists" ON public.playlists;
CREATE POLICY "Users can view own or joined playlists"
  ON public.playlists
  FOR SELECT
  USING (
    auth.uid() = user_id
    OR (
      is_collaborative = true
      AND EXISTS (
        SELECT 1 FROM public.playlist_members pm
        WHERE pm.playlist_id = playlists.id AND pm.user_id = auth.uid()
      )
    )
  );

DROP POLICY IF EXISTS "Users can create own playlists" ON public.playlists;
CREATE POLICY "Users can create own playlists"
  ON public.playlists
  FOR INSERT
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can update own playlists" ON public.playlists;
CREATE POLICY "Users can update own playlists"
  ON public.playlists
  FOR UPDATE
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);

DROP POLICY IF EXISTS "Users can delete own playlists" ON public.playlists;
CREATE POLICY "Users can delete own playlists"
  ON public.playlists
  FOR DELETE
  USING (auth.uid() = user_id);

-- playlist_tracks policies (full SELECT / INSERT / UPDATE / DELETE)
DROP POLICY IF EXISTS "Allow inserting tracks into own or collaborative playlists" ON public.playlist_tracks;
DROP POLICY IF EXISTS "Allow deleting tracks from own or collaborative playlists" ON public.playlist_tracks;
DROP POLICY IF EXISTS "Users can read tracks from own or joined playlists" ON public.playlist_tracks;
DROP POLICY IF EXISTS "Users can insert tracks into own or joined playlists" ON public.playlist_tracks;
DROP POLICY IF EXISTS "Users can update tracks in own or joined playlists" ON public.playlist_tracks;
DROP POLICY IF EXISTS "Users can delete tracks from own or joined playlists" ON public.playlist_tracks;

CREATE POLICY "Users can read tracks from own or joined playlists"
  ON public.playlist_tracks
  FOR SELECT
  USING (
    EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (
          p.user_id = auth.uid()
          OR (
            p.is_collaborative = true
            AND EXISTS (
              SELECT 1 FROM public.playlist_members pm
              WHERE pm.playlist_id = p.id AND pm.user_id = auth.uid()
            )
          )
        )
    )
  );

CREATE POLICY "Users can insert tracks into own or joined playlists"
  ON public.playlist_tracks
  FOR INSERT
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (
          p.user_id = auth.uid()
          OR (
            p.is_collaborative = true
            AND EXISTS (
              SELECT 1 FROM public.playlist_members pm
              WHERE pm.playlist_id = p.id AND pm.user_id = auth.uid()
            )
          )
        )
    )
  );

CREATE POLICY "Users can update tracks in own or joined playlists"
  ON public.playlist_tracks
  FOR UPDATE
  USING (
    EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (
          p.user_id = auth.uid()
          OR (
            p.is_collaborative = true
            AND EXISTS (
              SELECT 1 FROM public.playlist_members pm
              WHERE pm.playlist_id = p.id AND pm.user_id = auth.uid()
            )
          )
        )
    )
  )
  WITH CHECK (
    EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (
          p.user_id = auth.uid()
          OR (
            p.is_collaborative = true
            AND EXISTS (
              SELECT 1 FROM public.playlist_members pm
              WHERE pm.playlist_id = p.id AND pm.user_id = auth.uid()
            )
          )
        )
    )
  );

CREATE POLICY "Users can delete tracks from own or joined playlists"
  ON public.playlist_tracks
  FOR DELETE
  USING (
    EXISTS (
      SELECT 1 FROM public.playlists p
      WHERE p.id = playlist_tracks.playlist_id
        AND (
          p.user_id = auth.uid()
          OR (
            p.is_collaborative = true
            AND EXISTS (
              SELECT 1 FROM public.playlist_members pm
              WHERE pm.playlist_id = p.id AND pm.user_id = auth.uid()
            )
          )
        )
    )
  );
