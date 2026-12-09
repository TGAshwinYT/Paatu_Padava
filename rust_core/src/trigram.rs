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
    word_set: HashSet<String>,
    word_casing: HashMap<String, String>,
    word_deletes: HashMap<String, Vec<String>>,
}

fn generate_word_deletes(word: &str, max_distance: usize) -> HashSet<String> {
    let mut deletes = HashSet::new();
    let chars: Vec<char> = word.chars().collect();
    if max_distance == 0 || chars.len() <= 1 {
        return deletes;
    }
    let mut queue = vec![chars];
    for _depth in 0..max_distance {
        let mut next = Vec::new();
        for cur in queue {
            if cur.len() <= 1 {
                continue;
            }
            for i in 0..cur.len() {
                let mut d = String::with_capacity(cur.len() - 1);
                for (j, &ch) in cur.iter().enumerate() {
                    if i != j {
                        d.push(ch);
                    }
                }
                if deletes.insert(d.clone()) {
                    next.push(d.chars().collect());
                }
            }
        }
        queue = next;
    }
    deletes
}

impl SearchIndex {
    pub fn new() -> Self {
        Self::default()
    }

    /// Build or replace the in-memory trigram + word-correction inverted index.
    pub fn rebuild<I>(&mut self, items: I)
    where
        I: IntoIterator<Item = (String, String, f64)>,
    {
        self.entries.clear();
        self.trigrams.clear();
        self.word_set.clear();
        self.word_casing.clear();
        self.word_deletes.clear();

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

            for raw_tok in text.split_whitespace() {
                let clean = raw_tok.trim_matches(|c: char| !c.is_alphanumeric() && !('\u{0900}'..='\u{0DFF}').contains(&c));
                let norm_chunk = normalize_text(raw_tok);
                for lower in norm_chunk.split_whitespace() {
                    if lower.chars().count() < 3 {
                        continue;
                    }
                    if self.word_set.insert(lower.to_string()) {
                        let casing = if clean.chars().count() >= 3 && normalize_text(clean) == lower {
                            clean.to_string()
                        } else {
                            lower.to_string()
                        };
                        self.word_casing.insert(lower.to_string(), casing);
                        for del in generate_word_deletes(lower, 2) {
                            self.word_deletes
                                .entry(del)
                                .or_default()
                                .push(lower.to_string());
                        }
                    }
                }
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

    /// Word-by-word and `artist + song` typo correction over the indexed catalog vocabulary.
    pub fn correct_query_words(&self, query: &str) -> Option<SearchHit> {
        let raw_tokens: Vec<&str> = query.split_whitespace().filter(|t| !t.is_empty()).collect();
        if raw_tokens.len() < 2 || raw_tokens.len() > 6 || self.word_set.is_empty() {
            return None;
        }

        let mut scratch = ScoringScratch::default();
        let mut out_tokens: Vec<String> = Vec::with_capacity(raw_tokens.len());
        let mut changed = 0usize;
        let mut known_or_matched = 0usize;

        for raw_tok in raw_tokens {
            let norm_tok = normalize_text(raw_tok);
            if norm_tok.is_empty() {
                continue;
            }
            if self.word_set.contains(&norm_tok) {
                out_tokens.push(raw_tok.to_string());
                known_or_matched += 1;
                continue;
            }
            let char_len = norm_tok.chars().count();
            if char_len < 4 {
                out_tokens.push(raw_tok.to_string());
                continue;
            }

            let max_dist = if char_len >= 6 { 2 } else { 1 };
            let mut candidates: HashSet<&str> = HashSet::new();
            if let Some(list) = self.word_deletes.get(&norm_tok) {
                for w in list {
                    candidates.insert(w.as_str());
                }
            }
            for del in generate_word_deletes(&norm_tok, max_dist) {
                if self.word_set.contains(&del) {
                    if let Some(exact) = self.word_set.get(&del) {
                        candidates.insert(exact.as_str());
                    }
                }
                if let Some(list) = self.word_deletes.get(&del) {
                    for w in list {
                        candidates.insert(w.as_str());
                    }
                }
            }

            let tok_first = norm_tok.chars().next();
            let mut best: Option<(&str, usize, f64)> = None;
            for cand in candidates {
                let cand_len = cand.chars().count();
                if cand_len.abs_diff(char_len) > max_dist {
                    continue;
                }
                let dl_sim = scratch.normalized_damerau_levenshtein(&norm_tok, cand);
                let dist = ((1.0 - dl_sim) * (char_len.max(cand_len) as f64)).round() as usize;
                if dist == 0 || dist > max_dist {
                    continue;
                }
                let jw = scratch.jaro_winkler(&norm_tok, cand);
                let min_jw = if dist >= 2 { 0.82 } else { 0.72 };
                if jw < min_jw {
                    continue;
                }
                if dist >= 2 && char_len <= 7 && cand.chars().next() != tok_first {
                    continue;
                }
                let replace = match best {
                    None => true,
                    Some((best_cand, best_dist, best_jw)) => {
                        dist < best_dist
                            || (dist == best_dist
                                && (jw > best_jw + 1e-9
                                    || ((jw - best_jw).abs() <= 1e-9 && cand < best_cand)))
                    }
                };
                if replace {
                    best = Some((cand, dist, jw));
                }
            }

            if let Some((cand, _, _)) = best {
                let formatted = if raw_tok == raw_tok.to_lowercase() {
                    cand.to_string()
                } else {
                    self.word_casing
                        .get(cand)
                        .cloned()
                        .unwrap_or_else(|| cand.to_string())
                };
                out_tokens.push(formatted);
                changed += 1;
                known_or_matched += 1;
            } else {
                out_tokens.push(raw_tok.to_string());
            }
        }

        if changed == 0 || known_or_matched == 0 {
            return None;
        }

        let corrected = out_tokens.join(" ");
        let norm_q = normalize_text(query);
        let norm_c = normalize_text(&corrected);
        if norm_q == norm_c {
            return None;
        }
        let score = scratch.normalized_damerau_levenshtein(&norm_q, &norm_c)
            .max(scratch.jaro_winkler(&norm_q, &norm_c));
        if score < 0.70 {
            return None;
        }
        Some(SearchHit {
            id: corrected,
            score,
        })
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

    #[test]
    fn correct_query_words_fixes_artist_plus_song_typo() {
        let mut idx = SearchIndex::new();
        idx.rebuild(vec![
            ("a1".into(), "Anirudh Ravichander".into(), 1.0),
            ("s1".into(), "Hukum - Thalaivar Alappara".into(), 1.0),
        ]);
        let hit = idx.correct_query_words("anirudh hukm").expect("should correct");
        assert_eq!(hit.id, "anirudh hukum");
        assert!(hit.score >= 0.78);
    }

    #[test]
    fn correct_query_words_preserves_tamil_combining_marks_and_pulli() {
        let mut idx = SearchIndex::new();
        idx.rebuild(vec![
            ("t1".into(), "காதல் பாடல் தொகுப்பு".into(), 1.0),
            ("t2".into(), "பொன்னியின் செல்வன்".into(), 1.0),
        ]);
        // Typo missing one pulli/char in தொகுப்பு ("தொகுபு") should correct cleanly without stripping pulli from காதல்/பாடல்
        let hit = idx
            .correct_query_words("காதல் பாடல் தொகுபு")
            .expect("should correct Tamil word without shattering pulli marks");
        assert_eq!(hit.id, "காதல் பாடல் தொகுப்பு");

        // Exact valid Tamil query must not be modified
        assert!(idx.correct_query_words("காதல் பாடல் தொகுப்பு").is_none());
    }

    #[test]
    fn correct_query_words_does_not_rewrite_unknown_paadal_to_kaadhal() {
        let mut idx = SearchIndex::new();
        idx.rebuild(vec![
            ("a1".into(), "Anirudh Ravichander".into(), 1.0),
            ("s1".into(), "Kaadhal Enbathu".into(), 1.0),
        ]);
        let hit = idx.correct_query_words("anirudh paadal");
        assert!(hit.is_none(), "valid unknown word 'paadal' must not become 'kaadhal': {hit:?}");
    }

    #[test]
    fn correct_query_words_tie_breaking_is_deterministic() {
        let mut idx = SearchIndex::new();
        idx.rebuild(vec![
            ("a1".into(), "Anirudh Ravichander".into(), 1.0),
            ("s1".into(), "Malar".into(), 1.0),
            ("s2".into(), "Kalar".into(), 1.0),
        ]);
        let first = idx.correct_query_words("anirudh palar").map(|h| h.id);
        for _ in 0..10 {
            assert_eq!(idx.correct_query_words("anirudh palar").map(|h| h.id), first);
        }
    }
}
