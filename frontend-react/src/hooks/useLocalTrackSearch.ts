import { useEffect, useMemo, useState } from 'react';
import { initWasmSearch, isWasmReady, searchLocalTracks } from '../services/wasmSearch';

export interface LocalTrackLike {
  id?: string | number;
  title?: string;
  name?: string;
  artist?: string;
  primaryArtists?: string;
  album?: string;
}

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

  const filteredItems = useMemo(
    () =>
      searchLocalTracks(
        items,
        localQuery,
        (item, idx) => String(item.id ?? idx),
        (item) =>
          [item.title ?? item.name ?? '', item.artist ?? item.primaryArtists ?? '', item.album ?? '']
            .filter(Boolean)
            .join(' '),
      ),
    [items, localQuery, wasmReady],
  );

  return { localQuery, setLocalQuery, filteredItems, wasmReady };
}
