use std::sync::{OnceLock, RwLock};

use crate::ranking::{
    minhash_signatures_batch as minhash_batch_impl,
    rank_tracks_batch as rank_tracks_batch_impl,
    TrackRankInput,
    TrackRankResult,
};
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

/// Replace the in-memory Rust catalog index with `entries` (runs asynchronously via FRB).
pub fn build_catalog_index(entries: Vec<CatalogEntryInput>) -> u32 {
    let mut guard = global_index().write().unwrap_or_else(|e| e.into_inner());
    guard.rebuild(entries.into_iter().map(|e| (e.id, e.text, e.weight)));
    guard.len() as u32
}

/// Query the in-memory Rust trigram + fuzzy index synchronously (`1-5 ms` on small catalogs),
/// returning top `limit` ranked hits.
#[flutter_rust_bridge::frb(sync)]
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

/// Asynchronous variant of [fuzzy_search] for large catalogs (30k+ tracks) so
/// searches run off the Dart UI thread.
pub fn fuzzy_search_async(query: String, limit: u32) -> Vec<FuzzySearchHit> {
    fuzzy_search(query, limit)
}

/// Word-by-word and `artist + song` typo correction over the indexed Rust vocabulary.
#[flutter_rust_bridge::frb(sync)]
pub fn correct_query_words(query: String) -> Option<FuzzySearchHit> {
    let guard = global_index().read().unwrap_or_else(|e| e.into_inner());
    guard
        .correct_query_words(&query)
        .map(|h| FuzzySearchHit {
            id: h.id,
            score: h.score,
        })
}

/// Batch 64-dimensional MinHash signatures matching `MinHash` in Dart.
#[flutter_rust_bridge::frb(sync)]
pub fn minhash_signatures_batch(texts: Vec<String>) -> Vec<Vec<u32>> {
    minhash_batch_impl(&texts)
}

/// Batch 8D semantic intent ranking replacing Dart `compute()` isolate overhead.
#[flutter_rust_bridge::frb(sync)]
pub fn rank_tracks_batch(
    query: String,
    candidates: Vec<TrackRankInput>,
    threshold: f64,
) -> Vec<TrackRankResult> {
    rank_tracks_batch_impl(&query, &candidates, threshold)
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
