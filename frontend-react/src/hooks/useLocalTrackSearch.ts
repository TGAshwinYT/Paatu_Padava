import { useEffect, useMemo, useState } from 'react';
import {
  ensureItemsIndexed,
  initWasmSearch,
  isWasmReady,
  searchLocalTracks,
} from '../services/wasmSearch';

export interface LocalTrackLike {
  id?: string | number;
  title?: string;
  name?: string;
  artist?: string;
  primaryArtists?: string;
  album?: string;
}

const getTrackId = <T extends LocalTrackLike>(item: T, idx: number) =>
  String(item.id ?? idx);

const getTrackText = <T extends LocalTrackLike>(item: T) =>
  [item.title ?? item.name ?? '', item.artist ?? item.primaryArtists ?? '', item.album ?? '']
    .filter(Boolean)
    .join(' ');

export function useLocalTrackSearch<T extends LocalTrackLike>(items: readonly T[]) {
  const [localQuery, setLocalQuery] = useState('');
  const [wasmReady, setWasmReady] = useState(() => isWasmReady());

  useEffect(() => {
    let active = true;
    initWasmSearch().then((ready) => {
      if (active && ready) setWasmReady(true);
    });
    return () => {
      active = false;
    };
  }, []);

  useEffect(() => {
    if (wasmReady) {
      ensureItemsIndexed(items, getTrackId, getTrackText);
    }
  }, [items, wasmReady]);

  const filteredItems = useMemo(
    () => searchLocalTracks(items, localQuery, getTrackId, getTrackText),
    [items, localQuery],
  );

  return { localQuery, setLocalQuery, filteredItems, wasmReady };
}
