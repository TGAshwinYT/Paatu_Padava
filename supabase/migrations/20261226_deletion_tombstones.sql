-- Migration: Cross-device deletion tombstones (A1, A2)
-- Run in the Supabase SQL Editor to prevent a second device with stale local cache
-- from re-uploading liked songs or playlists deleted on another device.

CREATE TABLE IF NOT EXISTS public.deletion_tombstones (
  user_id uuid NOT NULL REFERENCES auth.users(id) ON DELETE CASCADE,
  entity_type text NOT NULL CHECK (entity_type IN ('liked_song', 'playlist', 'playlist_track')),
  entity_id text NOT NULL,
  deleted_at timestamptz NOT NULL DEFAULT now(),
  PRIMARY KEY (user_id, entity_type, entity_id)
);

CREATE INDEX IF NOT EXISTS idx_deletion_tombstones_user_time
  ON public.deletion_tombstones (user_id, deleted_at DESC);

ALTER TABLE public.deletion_tombstones ENABLE ROW LEVEL SECURITY;

DROP POLICY IF EXISTS "Users manage own deletion tombstones" ON public.deletion_tombstones;
CREATE POLICY "Users manage own deletion tombstones"
  ON public.deletion_tombstones
  FOR ALL
  USING (auth.uid() = user_id)
  WITH CHECK (auth.uid() = user_id);
