import { beforeEach, describe, expect, it } from 'vitest';
import {
  indexLocalCatalog,
  initWasmSearch,
  isWasmReady,
  resetWasmSearchForTest,
  searchLocalTracks,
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
