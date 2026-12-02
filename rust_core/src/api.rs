use std::sync::{Mutex, OnceLock, RwLock};

use crate::dsp::pipeline::DspPipeline;
use crate::trigram::SearchIndex;

#[derive(Clone, Debug)]
pub struct CatalogEntryInput {
    pub id: String,
    pub text: String,
    pub weight: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct FuzzySearchHit {
    pub id: String,
    pub score: f64,
}

static INDEX: OnceLock<RwLock<SearchIndex>> = OnceLock::new();

fn global_index() -> &'static RwLock<SearchIndex> {
    INDEX.get_or_init(|| RwLock::new(SearchIndex::new()))
}

/// Replace the in-memory Rust catalog index with [entries].
pub fn build_catalog_index(entries: Vec<CatalogEntryInput>) -> u32 {
    let mut guard = global_index().write().unwrap_or_else(|e| e.into_inner());
    guard.rebuild(entries.into_iter().map(|e| (e.id, e.text, e.weight)));
    guard.len() as u32
}

/// Query the in-memory Rust trigram + fuzzy index, returning top [limit] ranked hits.
pub fn fuzzy_search(query: String, limit: u32) -> Vec<FuzzySearchHit> {
    let guard = global_index().read().unwrap_or_else(|e| e.into_inner());
    guard
        .search(&query, limit as usize)
        .into_iter()
        .map(|h| FuzzySearchHit {
            id: h.id,
            score: h.score,
        })
        .collect()
}

static DSP_PIPELINE: OnceLock<Mutex<DspPipeline>> = OnceLock::new();

fn global_dsp() -> &'static Mutex<DspPipeline> {
    DSP_PIPELINE.get_or_init(|| Mutex::new(DspPipeline::new(44100)))
}

/// Update 5-band or 10-band parametric EQ gains (in dB).
pub fn dsp_set_eq_gains(gains_db: Vec<f32>) {
    let mut guard = global_dsp().lock().unwrap_or_else(|e| e.into_inner());
    guard.set_eq_gains(&gains_db);
}

/// Update Mid/Side karaoke vocal attenuation strength in `[0.0, 1.0]`.
pub fn dsp_set_karaoke_strength(strength: f32) {
    let mut guard = global_dsp().lock().unwrap_or_else(|e| e.into_inner());
    guard.set_karaoke_strength(strength);
}

/// Update limiter preamp / makeup gain in dB.
pub fn dsp_set_preamp_db(preamp_db: f32) {
    let mut guard = global_dsp().lock().unwrap_or_else(|e| e.into_inner());
    guard.set_preamp_db(preamp_db);
}

/// Process an interleaved stereo f32 PCM buffer through the Rust DSP pipeline.
pub fn dsp_process_interleaved_f32(mut samples: Vec<f32>, sample_rate: u32) -> Vec<f32> {
    let mut guard = global_dsp().lock().unwrap_or_else(|e| e.into_inner());
    guard.process_interleaved_f32(&mut samples, sample_rate);
    samples
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn api_build_and_search_roundtrip() {
        let count = build_catalog_index(vec![
            CatalogEntryInput {
                id: "t1".into(),
                text: "Kaavaalaa".into(),
                weight: 1.0,
            },
            CatalogEntryInput {
                id: "t2".into(),
                text: "Why This Kolaveri Di".into(),
                weight: 1.0,
            },
        ]);
        assert_eq!(count, 2);

        let hits = fuzzy_search("kolaveri".into(), 5);
        assert!(!hits.is_empty());
        assert_eq!(hits[0].id, "t2");
    }
}
