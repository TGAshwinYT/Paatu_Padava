export interface WasmCatalogEntry {
  id: string;
  text: string;
  weight?: number;
}

export interface WasmSearchHit {
  id: string;
  score: number;
}

interface RustWasmExports {
  default?: () => Promise<unknown>;
  init_catalog_index: (entries: WasmCatalogEntry[]) => number;
  fuzzy_search_wasm: (query: string, limit: number) => WasmSearchHit[];
}

let wasmModule: RustWasmExports | null = null;
let wasmReady = false;
let initAttempted = false;
let initPromise: Promise<boolean> | null = null;

// Resolved by Vite only when `src/wasm-pkg/rust_core.js` exists; empty `{}` otherwise.
const wasmLoaders = import.meta.glob('../wasm-pkg/rust_core.js');

export function isWasmReady(): boolean {
  return wasmReady && wasmModule !== null;
}

export async function initWasmSearch(): Promise<boolean> {
  if (wasmReady) return true;
  if (initAttempted && initPromise) return initPromise;

  initAttempted = true;
  initPromise = (async () => {
    try {
      const loader = wasmLoaders['../wasm-pkg/rust_core.js'];
      if (!loader) {
        wasmReady = false;
        return false;
      }
      const mod = (await loader()) as RustWasmExports;
      if (typeof mod.default === 'function') {
        await mod.default();
      }
      if (
        typeof mod.init_catalog_index === 'function' &&
        typeof mod.fuzzy_search_wasm === 'function'
      ) {
        wasmModule = mod;
        wasmReady = true;
        return true;
      }
      wasmReady = false;
      return false;
    } catch {
      wasmModule = null;
      wasmReady = false;
      return false;
    }
  })();

  return initPromise;
}

export function resetWasmSearchForTest(): void {
  wasmModule = null;
  wasmReady = false;
  initAttempted = false;
  initPromise = null;
}

export function indexLocalCatalog(entries: WasmCatalogEntry[]): boolean {
  if (!isWasmReady() || !wasmModule) return false;
  try {
    wasmModule.init_catalog_index(entries);
    return true;
  } catch {
    return false;
  }
}

function normalizeForJs(input: string): string {
  return input
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .toLowerCase()
    .replace(/[^a-z0-9\u0900-\u0dff\s]+/g, ' ')
    .trim();
}

function jsFallbackFilter<T>(
  items: readonly T[],
  query: string,
  getText: (item: T) => string,
  limit: number,
): T[] {
  const normQuery = normalizeForJs(query);
  if (!normQuery) return items.slice(0, limit);
  const queryTokens = normQuery.split(/\s+/).filter(Boolean);

  const scored: Array<{ item: T; score: number }> = [];
  for (const item of items) {
    const normText = normalizeForJs(getText(item));
    if (!normText) continue;

    if (normText === normQuery) {
      scored.push({ item, score: 1.0 });
    } else if (normText.startsWith(normQuery)) {
      scored.push({ item, score: 0.95 });
    } else if (normText.includes(normQuery)) {
      scored.push({ item, score: 0.85 });
    } else if (queryTokens.every((qt) => normText.includes(qt))) {
      scored.push({ item, score: 0.75 });
    }
  }

  scored.sort((a, b) => b.score - a.score);
  return scored.slice(0, limit).map((s) => s.item);
}

/**
 * Searches local library/playlist/history items using the Rust WASM index when
 * available, falling back cleanly to normalized JS token/substring filtering.
 */
export function searchLocalTracks<T>(
  items: readonly T[],
  query: string,
  getId: (item: T, index: number) => string,
  getText: (item: T) => string,
  limit = items.length,
): T[] {
  const trimmed = query.trim();
  if (!trimmed) return items.slice(0, limit);

  if (isWasmReady() && wasmModule) {
    try {
      const idMap = new Map<string, T>();
      const entries: WasmCatalogEntry[] = items.map((item, idx) => {
        const id = getId(item, idx);
        idMap.set(id, item);
        return { id, text: getText(item), weight: 1.0 };
      });
      wasmModule.init_catalog_index(entries);
      const hits = wasmModule.fuzzy_search_wasm(trimmed, limit);
      const out: T[] = [];
      for (const hit of hits) {
        const matched = idMap.get(hit.id);
        if (matched !== undefined) out.push(matched);
      }
      return out;
    } catch {
      // Fall through to JS fallback
    }
  }

  return jsFallbackFilter(items, trimmed, getText, limit);
}
