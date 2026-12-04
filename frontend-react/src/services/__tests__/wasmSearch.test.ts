import { beforeEach, describe, expect, it, vi } from 'vitest';
import {
  indexLocalCatalog,
  initWasmSearch,
  isWasmReady,
  resetWasmSearchForTest,
  searchLocalTracks,
  setWasmModuleForTest,
} from '../wasmSearch';

interface TestTrack {
  id: string;
  title: string;
  artist: string;
}

const SAMPLE_TRACKS: TestTrack[] = [
  { id: '1', title: 'Hukum - Thalaivar Alappara', artist: 'Anirudh Ravichander' },
  { id: '2', title: 'Vaseegara', artist: 'Bombay Jayashri' },
  { id: '3', title: 'Ponniyin Selvan', artist: 'A.R. Rahman' },
];

describe('wasmSearch service (WASM + JS fallback)', () => {
  beforeEach(() => {
    resetWasmSearchForTest();
  });

  it('falls back cleanly when WASM binary is not present', async () => {
    const ready = await initWasmSearch();
    expect(ready).toBe(false);
    expect(isWasmReady()).toBe(false);
    expect(indexLocalCatalog([{ id: '1', text: 'Hukum' }])).toBe(false);
  });

  it('filters local tracks accurately via JS fallback with zero crashes', () => {
    const hits = searchLocalTracks(
      SAMPLE_TRACKS,
      'rahman',
      (t) => t.id,
      (t) => `${t.title} ${t.artist}`,
    );
    expect(hits).toHaveLength(1);
    expect(hits[0].id).toBe('3');
  });

  it('indexes once per item array and queries WASM without rebuilding per keystroke', () => {
    const initSpy = vi.fn(() => SAMPLE_TRACKS.length);
    const searchSpy = vi.fn(() => [{ id: '1', score: 0.99 }]);
    setWasmModuleForTest({
      init_catalog_index: initSpy,
      fuzzy_search_wasm: searchSpy,
    });

    const r1 = searchLocalTracks(SAMPLE_TRACKS, 'huk', (t) => t.id, (t) => t.title);
    const r2 = searchLocalTracks(SAMPLE_TRACKS, 'huku', (t) => t.id, (t) => t.title);
    const r3 = searchLocalTracks(SAMPLE_TRACKS, 'hukum', (t) => t.id, (t) => t.title);

    expect(initSpy).toHaveBeenCalledTimes(1);
    expect(searchSpy).toHaveBeenCalledTimes(3);
    expect(r1[0].id).toBe('1');
    expect(r2[0].id).toBe('1');
    expect(r3[0].id).toBe('1');
  });

  it('preserves Tamil pulli marks so கல் and கல do not collide in JS fallback', () => {
    const tamilTracks: TestTrack[] = [
      { id: 't1', title: 'கல்', artist: 'Artist A' },
      { id: 't2', title: 'கல', artist: 'Artist B' },
      { id: 't3', title: 'பொன்னியின் செல்வன்', artist: 'A.R. Rahman' },
    ];
    const kalHits = searchLocalTracks(
      tamilTracks,
      'கல்',
      (t) => t.id,
      (t) => t.title,
    );
    expect(kalHits.map((t) => t.id)).toEqual(['t1']);

    const ponniyinHits = searchLocalTracks(
      tamilTracks,
      'செல்வன்',
      (t) => t.id,
      (t) => t.title,
    );
    expect(ponniyinHits.map((t) => t.id)).toEqual(['t3']);
  });

  it('returns all items when query is blank', () => {
    const hits = searchLocalTracks(
      SAMPLE_TRACKS,
      '   ',
      (t) => t.id,
      (t) => `${t.title} ${t.artist}`,
    );
    expect(hits).toHaveLength(SAMPLE_TRACKS.length);
  });
});
