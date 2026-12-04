export interface WasmCatalogEntry {
  id: string;
  text: string;
  weight?: number;
}

export interface WasmSearchHit {
  id: string;
  score: number;
}

export interface RustWasmExports {
  default?: () => Promise<unknown>;
  init_catalog_index: (entries: WasmCatalogEntry[]) => number;
  fuzzy_search_wasm: (query: string, limit: number) => WasmSearchHit[];
}

let wasmModule: RustWasmExports | null = null;
let wasmReady = false;
let initAttempted = false;
let initPromise: Promise<boolean> | null = null;

// Cache the id->item map per items array reference so init_catalog_index only
// runs once per list update rather than on every keystroke.
let lastIndexedItems: readonly unknown[] | null = null;
let lastIdMap = new Map<string, unknown>();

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
  lastIndexedItems = null;
  lastIdMap = new Map<string, unknown>();
}

export function setWasmModuleForTest(mod: RustWasmExports): void {
  wasmModule = mod;
  wasmReady = true;
  initAttempted = true;
  lastIndexedItems = null;
  lastIdMap = new Map<string, unknown>();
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

export function ensureItemsIndexed<T>(
  items: readonly T[],
  getId: (item: T, index: number) => string,
  getText: (item: T) => string,
): boolean {
  if (!isWasmReady() || !wasmModule) return false;
  if (lastIndexedItems === items) return true;

  try {
    const idMap = new Map<string, T>();
    const entries: WasmCatalogEntry[] = items.map((item, idx) => {
      const id = getId(item, idx);
      idMap.set(id, item);
      return { id, text: getText(item), weight: 1.0 };
    });
    wasmModule.init_catalog_index(entries);
    lastIndexedItems = items;
    lastIdMap = idMap;
    return true;
  } catch {
    lastIndexedItems = null;
    return false;
  }
}

function normalizeForJs(input: string): string {
  return input
    .normalize('NFD')
    .replace(/[\u0300-\u036f]/g, '')
    .replace(/[\u200c\u200d]/g, '')
    .normalize('NFC')
    .toLowerCase()
    .replace(/[^\p{L}\p{N}\p{M}\s]+/gu, ' ')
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
 * available (rebuilding only when `items` changes), falling back cleanly to JS.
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

  if (ensureItemsIndexed(items, getId, getText) && wasmModule) {
    try {
      const hits = wasmModule.fuzzy_search_wasm(trimmed, limit);
      const out: T[] = [];
      for (const hit of hits) {
        const matched = lastIdMap.get(hit.id) as T | undefined;
        if (matched !== undefined) out.push(matched);
      }
      return out;
    } catch {
      // Fall through to JS fallback
    }
  }

  return jsFallbackFilter(items, trimmed, getText, limit);
}
