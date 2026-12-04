use std::collections::{HashMap, HashSet};

use crate::normalizer::{normalize_text, tokenize};

#[derive(Clone, Debug)]
pub struct CatalogEntry {
    pub id: String,
    pub text: String,
    pub normalized: String,
    pub char_len: usize,
    pub tokens: Vec<String>,
    pub weight: f64,
}

#[derive(Clone, Debug, PartialEq)]
pub struct SearchHit {
    pub id: String,
    pub score: f64,
}

#[derive(Default)]
struct ScoringScratch {
    a_chars: Vec<char>,
    b_chars: Vec<char>,
    row_prev2: Vec<usize>,
    row_prev: Vec<usize>,
    row_curr: Vec<usize>,
    a_matches: Vec<bool>,
    b_matches: Vec<bool>,
}

impl ScoringScratch {
    fn load_chars(&mut self, a: &str, b: &str) {
        self.a_chars.clear();
        self.a_chars.extend(a.chars());
        self.b_chars.clear();
        self.b_chars.extend(b.chars());
    }

    /// Optimal String Alignment (restricted Damerau-Levenshtein) normalized to [0.0, 1.0].
    /// Reuses internal DP rows to avoid per-call heap allocations.
    fn normalized_damerau_levenshtein(&mut self, a: &str, b: &str) -> f64 {
        self.load_chars(a, b);
        let n = self.a_chars.len();
        let m = self.b_chars.len();
        if n == 0 && m == 0 {
            return 1.0;
        }
        if n == 0 || m == 0 {
            return 0.0;
        }

        self.row_prev2.resize(m + 1, 0);
        self.row_prev.resize(m + 1, 0);
        self.row_curr.resize(m + 1, 0);

        for (j, cell) in self.row_prev.iter_mut().enumerate().take(m + 1) {
            *cell = j;
        }

        for i in 1..=n {
            self.row_curr[0] = i;
            for j in 1..=m {
                let cost = usize::from(self.a_chars[i - 1] != self.b_chars[j - 1]);
                let mut val = (self.row_prev[j] + 1)
                    .min(self.row_curr[j - 1] + 1)
                    .min(self.row_prev[j - 1] + cost);

                if i > 1
                    && j > 1
                    && self.a_chars[i - 1] == self.b_chars[j - 2]
                    && self.a_chars[i - 2] == self.b_chars[j - 1]
                {
                    val = val.min(self.row_prev2[j - 2] + cost);
                }
                self.row_curr[j] = val;
            }
            std::mem::swap(&mut self.row_prev2, &mut self.row_prev);
            std::mem::swap(&mut self.row_prev, &mut self.row_curr);
        }

        let dist = self.row_prev[m];
        let max_len = n.max(m) as f64;
        1.0 - (dist as f64 / max_len)
    }

    /// Jaro-Winkler similarity in [0.0, 1.0] reusing internal scratch buffers.
    fn jaro_winkler(&mut self, a: &str, b: &str) -> f64 {
        self.load_chars(a, b);
        let len_a = self.a_chars.len();
        let len_b = self.b_chars.len();
        if len_a == 0 && len_b == 0 {
            return 1.0;
        }
        if len_a == 0 || len_b == 0 {
            return 0.0;
        }

        let match_dist = (len_a.max(len_b) / 2).saturating_sub(1);
        self.a_matches.clear();
        self.a_matches.resize(len_a, false);
        self.b_matches.clear();
        self.b_matches.resize(len_b, false);
        let mut matches = 0usize;

        for i in 0..len_a {
            let start = i.saturating_sub(match_dist);
            let end = (i + match_dist + 1).min(len_b);
            for j in start..end {
                if !self.b_matches[j] && self.a_chars[i] == self.b_chars[j] {
                    self.a_matches[i] = true;
                    self.b_matches[j] = true;
                    matches += 1;
                    break;
                }
            }
        }

        if matches == 0 {
            return 0.0;
        }

        let mut transpositions = 0usize;
        let mut k = 0usize;
        for i in 0..len_a {
            if !self.a_matches[i] {
                continue;
            }
            while !self.b_matches[k] {
                k += 1;
            }
            if self.a_chars[i] != self.b_chars[k] {
                transpositions += 1;
            }
            k += 1;
        }

        let m = matches as f64;
        let jaro =
            (m / len_a as f64 + m / len_b as f64 + (m - (transpositions as f64 / 2.0)) / m) / 3.0;

        let prefix_len = self
            .a_chars
            .iter()
            .zip(self.b_chars.iter())
            .take(4)
            .take_while(|(ca, cb)| ca == cb)
            .count();

        jaro + (prefix_len as f64 * 0.1 * (1.0 - jaro))
    }
}

/// Pack 3 Unicode scalar values (each <= 21 bits) losslessly into a 63-bit `u64` key.
#[inline]
pub fn pack_trigram(c0: char, c1: char, c2: char) -> u64 {
    ((c0 as u64) << 42) | ((c1 as u64) << 21) | (c2 as u64)
}

/// Extract unique packed `u64` character trigrams with boundary padding.
pub fn extract_trigrams(normalized: &str) -> Vec<u64> {
    if normalized.is_empty() {
        return Vec::new();
    }
    let mut chars = Vec::with_capacity(normalized.chars().count() + 3);
    chars.push(' ');
    chars.push(' ');
    chars.extend(normalized.chars());
    chars.push(' ');

    if chars.len() < 3 {
        return Vec::new();
    }

    let mut seen = HashSet::with_capacity(chars.len());
    let mut out = Vec::with_capacity(chars.len());
    for win in chars.windows(3) {
        let key = pack_trigram(win[0], win[1], win[2]);
        if seen.insert(key) {
            out.push(key);
        }
    }
    out
}

#[derive(Default)]
pub struct SearchIndex {
    entries: Vec<CatalogEntry>,
    trigrams: HashMap<u64, Vec<usize>>,
}

impl SearchIndex {
    pub fn new() -> Self {
        Self::default()
    }

    /// Build or replace the in-memory trigram inverted index.
    pub fn rebuild<I>(&mut self, items: I)
    where
        I: IntoIterator<Item = (String, String, f64)>,
    {
        self.entries.clear();
        self.trigrams.clear();

        for (id, text, weight) in items {
            let normalized = normalize_text(&text);
            if normalized.is_empty() {
                continue;
            }
            let char_len = normalized.chars().count();
            let tokens = tokenize(&normalized);
            let idx = self.entries.len();

            for gram in extract_trigrams(&normalized) {
                self.trigrams.entry(gram).or_default().push(idx);
            }

            self.entries.push(CatalogEntry {
                id,
                text,
                normalized,
                char_len,
                tokens,
                weight: weight.max(0.1),
            });
        }
    }

    pub fn len(&self) -> usize {
        self.entries.len()
    }

    pub fn is_empty(&self) -> bool {
        self.entries.is_empty()
    }

    /// Search using packed u64 trigram pre-filtering + Damerau-Levenshtein & Jaro-Winkler hybrid scoring.
    pub fn search(&self, query: &str, limit: usize) -> Vec<SearchHit> {
        if limit == 0 || self.entries.is_empty() {
            return Vec::new();
        }

        let norm_query = normalize_text(query);
        if norm_query.is_empty() {
            return Vec::new();
        }
        let query_len = norm_query.chars().count();
        let query_tokens = tokenize(&norm_query);
        let query_trigrams = extract_trigrams(&norm_query);

        // Count trigram overlaps per candidate index.
        let mut overlap_counts: HashMap<usize, usize> = HashMap::new();
        for gram in &query_trigrams {
            if let Some(posting) = self.trigrams.get(gram) {
                for &idx in posting {
                    *overlap_counts.entry(idx).or_insert(0) += 1;
                }
            }
        }

        // For very short queries (< 4 chars), fallback to scanning entries if no trigrams exist.
        let candidate_indices: Vec<usize> = if overlap_counts.is_empty() && query_len < 4 {
            (0..self.entries.len()).collect()
        } else {
            let mut ranked: Vec<(usize, usize)> = overlap_counts.into_iter().collect();
            ranked.sort_unstable_by(|a, b| {
                b.1.cmp(&a.1)
                    .then_with(|| {
                        let len_diff_a = self.entries[a.0].char_len.abs_diff(query_len);
                        let len_diff_b = self.entries[b.0].char_len.abs_diff(query_len);
                        len_diff_a.cmp(&len_diff_b)
                    })
                    .then_with(|| {
                        self.entries[b.0]
                            .weight
                            .partial_cmp(&self.entries[a.0].weight)
                            .unwrap_or(std::cmp::Ordering::Equal)
                    })
                    .then_with(|| a.0.cmp(&b.0))
            });
            ranked.into_iter().take(250).map(|(idx, _)| idx).collect()
        };

        let mut scratch = ScoringScratch::default();
        let mut hits: Vec<SearchHit> = Vec::new();
        for idx in candidate_indices {
            let entry = &self.entries[idx];
            let base_score = score_entry(&norm_query, &query_tokens, entry, &mut scratch);
            if base_score >= 0.35 {
                let weighted =
                    (base_score * (1.0 + (entry.weight - 1.0).clamp(-0.2, 0.25))).min(1.0);
                hits.push(SearchHit {
                    id: entry.id.clone(),
                    score: weighted,
                });
            }
        }

        hits.sort_by(|a, b| {
            b.score
                .partial_cmp(&a.score)
                .unwrap_or(std::cmp::Ordering::Equal)
                .then_with(|| a.id.cmp(&b.id))
        });
        if let Some(top) = hits.first() {
            let cutoff = (top.score * 0.65).max(0.45);
            let top_id = top.id.clone();
            hits.retain(|h| h.id == top_id || h.score >= cutoff);
        }
        hits.truncate(limit);
        hits
    }
}

fn score_entry(
    norm_query: &str,
    query_tokens: &[String],
    entry: &CatalogEntry,
    scratch: &mut ScoringScratch,
) -> f64 {
    if entry.normalized == norm_query {
        return 1.0;
    }
    if entry.normalized.starts_with(norm_query) {
        return 0.96;
    }
    if entry.normalized.contains(norm_query) {
        return 0.90;
    }

    let jw_full = scratch.jaro_winkler(norm_query, &entry.normalized);
    let dl_full = scratch.normalized_damerau_levenshtein(norm_query, &entry.normalized);

    let mut token_best = 0.0_f64;
    if !query_tokens.is_empty() && !entry.tokens.is_empty() {
        let mut sum = 0.0_f64;
        for qt in query_tokens {
            let mut best_for_qt = 0.0_f64;
            for et in &entry.tokens {
                if et == qt {
                    best_for_qt = 1.0;
                    break;
                }
                if et.starts_with(qt) || et.contains(qt) {
                    best_for_qt = best_for_qt.max(0.88);
                } else {
                    let jw = scratch.jaro_winkler(qt, et);
                    let dl = scratch.normalized_damerau_levenshtein(qt, et);
                    let sim = 0.55 * jw + 0.45 * dl;
                    best_for_qt = best_for_qt.max(sim);
                }
            }
            sum += best_for_qt;
        }
        token_best = sum / query_tokens.len() as f64;
    }

    (0.45 * token_best + 0.30 * jw_full + 0.25 * dl_full).min(0.99)
}

#[cfg(test)]
mod tests {
    use super::*;

    fn sample_index() -> SearchIndex {
        let mut idx = SearchIndex::new();
        idx.rebuild(vec![
            ("1".into(), "Anirudh Ravichander".into(), 1.0),
            ("2".into(), "A.R. Rahman".into(), 1.0),
            ("3".into(), "Hukum - Thalaivar Alappara".into(), 1.0),
            ("4".into(), "Vaseegara".into(), 1.0),
            ("5".into(), "Ponniyin Selvan".into(), 1.0),
            ("6".into(), "பொன்னியின் செல்வன்".into(), 1.0),
        ]);
        idx
    }

    #[test]
    fn exact_and_prefix_matches_rank_first() {
        let idx = sample_index();
        let hits = idx.search("Hukum", 5);
        assert!(!hits.is_empty());
        assert_eq!(hits[0].id, "3");
        assert!(hits[0].score > 0.9);
    }

    #[test]
    fn tolerates_typos_and_transpositions() {
        let idx = sample_index();
        let hits = idx.search("aniruhd", 3);
        assert!(!hits.is_empty());
        assert_eq!(hits[0].id, "1");

        let hits2 = idx.search("vasegara", 3);
        assert!(!hits2.is_empty());
        assert_eq!(hits2[0].id, "4");
    }

    #[test]
    fn partial_token_and_tamil_indic_matches_work() {
        let idx = sample_index();
        let hits = idx.search("rahman", 3);
        assert!(!hits.is_empty());
        assert_eq!(hits[0].id, "2");

        let tamil_hits = idx.search("செல்வன்", 3);
        assert!(!tamil_hits.is_empty());
        assert_eq!(tamil_hits[0].id, "6");
    }

    #[test]
    fn packed_trigram_keys_distinguish_distinct_trigrams() {
        assert_ne!(pack_trigram('a', 'b', 'c'), pack_trigram('c', 'b', 'a'));
        assert_ne!(pack_trigram('க', 'ா', 'த'), pack_trigram('க', 'த', 'ா'));
    }

    #[test]
    fn tied_candidates_exceeding_250_cutoff_remain_deterministic() {
        let mut idx = SearchIndex::new();
        let items = (0..300)
            .map(|i| (format!("id_{i:03}"), format!("alpha beta {i:03}"), 1.0))
            .collect::<Vec<_>>();
        idx.rebuild(items);

        let first = idx.search("alpha", 10);
        for _ in 0..5 {
            assert_eq!(idx.search("alpha", 10), first);
        }
    }

    #[test]
    fn relative_cutoff_prunes_weak_trailing_results() {
        let mut idx = SearchIndex::new();
        idx.rebuild(vec![
            ("good".into(), "Kolaveri Di".into(), 1.0),
            ("weak".into(), "Kala Chashma".into(), 1.0),
        ]);
        let hits = idx.search("kolavari", 5);
        assert!(!hits.is_empty());
        assert_eq!(hits[0].id, "good");
        let min_allowed = (hits[0].score * 0.65).max(0.45);
        assert!(hits.iter().skip(1).all(|h| h.score >= min_allowed));
    }
}
