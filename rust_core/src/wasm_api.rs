#![cfg(feature = "wasm")]

use std::sync::{OnceLock, RwLock};

use serde::{Deserialize, Serialize};
use wasm_bindgen::prelude::*;

#[cfg(feature = "wasm-dsp")]
use crate::dsp::pipeline::DspPipeline;
use crate::trigram::SearchIndex;

#[derive(Deserialize)]
struct WasmCatalogEntry {
    id: String,
    text: String,
    weight: Option<f64>,
}

#[derive(Serialize)]
struct WasmSearchHit {
    id: String,
    score: f64,
}

static WASM_INDEX: OnceLock<RwLock<SearchIndex>> = OnceLock::new();

fn wasm_index() -> &'static RwLock<SearchIndex> {
    WASM_INDEX.get_or_init(|| RwLock::new(SearchIndex::new()))
}

/// Build or replace the in-memory WASM trigram/fuzzy catalog index.
#[wasm_bindgen]
pub fn init_catalog_index(entries_js: JsValue) -> Result<u32, JsValue> {
    let entries: Vec<WasmCatalogEntry> = serde_wasm_bindgen::from_value(entries_js)
        .map_err(|e| JsValue::from_str(&format!("Invalid catalog entries: {e}")))?;
    let mut guard = wasm_index().write().unwrap_or_else(|e| e.into_inner());
    guard.rebuild(
        entries
            .into_iter()
            .map(|e| (e.id, e.text, e.weight.unwrap_or(1.0))),
    );
    Ok(guard.len() as u32)
}

/// Query the WASM trigram/fuzzy catalog index and return ranked `{ id, score }` hits.
#[wasm_bindgen]
pub fn fuzzy_search_wasm(query: String, limit: u32) -> Result<JsValue, JsValue> {
    let guard = wasm_index().read().unwrap_or_else(|e| e.into_inner());
    let hits: Vec<WasmSearchHit> = guard
        .search(&query, limit as usize)
        .into_iter()
        .map(|h| WasmSearchHit {
            id: h.id,
            score: h.score,
        })
        .collect();
    serde_wasm_bindgen::to_value(&hits)
        .map_err(|e| JsValue::from_str(&format!("Failed to serialize hits: {e}")))
}

/// WASM-ready wrapper around [DspPipeline] for Web Audio `AudioWorklet`
/// / `Float32Array` in-place processing.
#[cfg(feature = "wasm-dsp")]
#[wasm_bindgen]
pub struct WasmDspProcessor {
    pipeline: DspPipeline,
    sample_rate: u32,
}

#[cfg(feature = "wasm-dsp")]
#[wasm_bindgen]
impl WasmDspProcessor {
    #[wasm_bindgen(constructor)]
    pub fn new(sample_rate: u32) -> Self {
        let sr = sample_rate.max(8000);
        Self {
            pipeline: DspPipeline::new(sr),
            sample_rate: sr,
        }
    }

    pub fn set_eq_gains(&mut self, gains_db: &[f32]) {
        self.pipeline.set_eq_gains(gains_db);
    }

    pub fn set_karaoke_strength(&mut self, strength: f32) {
        self.pipeline.set_karaoke_strength(strength);
    }

    pub fn set_preamp_db(&mut self, preamp_db: f32) {
        self.pipeline.set_preamp_db(preamp_db);
    }

    /// Process interleaved stereo `Float32Array` samples in-place with zero allocations.
    pub fn process_interleaved(&mut self, buffer: &mut [f32]) {
        self.pipeline
            .process_interleaved_f32(buffer, self.sample_rate);
    }
}
