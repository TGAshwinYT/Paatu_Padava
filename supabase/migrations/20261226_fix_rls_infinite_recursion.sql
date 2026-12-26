-- Migration: Fix PostgreSQL 42P17 infinite recursion between playlists and playlist_members RLS policies
-- Run this in the Supabase SQL Editor immediately to restore playlist sync.

CREATE OR REPLACE FUNCTION public.is_playlist_owner(p_playlist_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.playlists p
    WHERE p.id = p_playlist_id
      AND p.user_id = auth.uid()
  );
$$;

CREATE OR REPLACE FUNCTION public.is_playlist_member(p_playlist_id uuid)
RETURNS boolean
LANGUAGE sql
SECURITY DEFINER
STABLE
SET search_path = public
AS $$
  SELECT EXISTS (
    SELECT 1
    FROM public.playlist_members pm
    WHERE pm.playlist_id = p_playlist_id
      AND pm.user_id = auth.uid()
  );
$$;

GRANT EXECUTE ON FUNCTION public.is_playlist_owner(uuid) TO authenticated;
GRANT EXECUTE ON FUNCTION public.is_playlist_member(uuid) TO authenticated;

-- Break recursion on playlist_members (no direct SELECT on playlists under RLS)
DROP POLICY IF EXISTS "Members can view own memberships" ON public.playlist_members;
CREATE POLICY "Members can view own memberships"
  ON public.playlist_members
  FOR SELECT
  USING (
    user_id = auth.uid()
    OR public.is_playlist_owner(playlist_id)
  );

DROP POLICY IF EXISTS "Owners can remove members" ON public.playlist_members;
CREATE POLICY "Owners can remove members"
  ON public.playlist_members
  FOR DELETE
  USING (
    user_id = auth.uid()
    OR public.is_playlist_owner(playlist_id)
  );

-- Break recursion on playlists (no direct SELECT on playlist_members under RLS)
DROP POLICY IF EXISTS "Users can view own or joined playlists" ON public.playlists;
CREATE POLICY "Users can view own or joined playlists"
  ON public.playlists
  FOR SELECT
  USING (
    auth.uid() = user_id
    OR (
      is_collaborative = true
      AND public.is_playlist_member(id)
    )
  );
