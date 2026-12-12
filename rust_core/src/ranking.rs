use std::collections::HashSet;

const PRIME: u64 = 2_147_483_647;
const DIMENSIONS: usize = 64;

#[derive(Clone, Debug)]
pub struct TrackRankInput {
    pub id: String,
    pub title: String,
    pub artist: String,
    pub album: String,
    pub lyric_snippet: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct TrackRankResult {
    pub id: String,
    pub score: f64,
}

struct MinHashCoeffs {
    a: [u64; DIMENSIONS],
    b: [u64; DIMENSIONS],
}

fn coeffs() -> &'static MinHashCoeffs {
    use std::sync::OnceLock;
    static COEFFS: OnceLock<MinHashCoeffs> = OnceLock::new();
    COEFFS.get_or_init(|| {
        let mut a = [0u64; DIMENSIONS];
        let mut b = [0u64; DIMENSIONS];
        let mut seed: u64 = 42;
        for i in 0..DIMENSIONS {
            seed = (seed.wrapping_mul(1_103_515_245).wrapping_add(12345)) & 0x7FFF_FFFF;
            let mut ai = (seed % (PRIME - 1)) + 1;
            if ai % 2 == 0 {
                ai += 1;
            }
            seed = (seed.wrapping_mul(1_103_515_245).wrapping_add(12345)) & 0x7FFF_FFFF;
            let bi = seed % PRIME;
            a[i] = ai;
            b[i] = bi;
        }
        MinHashCoeffs { a, b }
    })
}

fn hash_token_fnv1a(token: &str) -> u64 {
    let mut hash: u64 = 0x811c_9dc5;
    for unit in token.encode_utf16() {
        hash ^= unit as u64;
        hash = hash.wrapping_mul(0x0100_0193) & 0x7FFF_FFFF;
    }
    hash
}

fn extract_shingles(text: &str, shingle_size: usize) -> HashSet<String> {
    let clean: String = text
        .to_ascii_lowercase()
        .chars()
        .filter(|c| c.is_ascii_alphanumeric())
        .collect();
    if clean.is_empty() {
        return HashSet::new();
    }
    if clean.len() <= shingle_size {
        let mut set = HashSet::with_capacity(1);
        set.insert(clean);
        return set;
    }
    let padded = format!("__{clean}__");
    let bytes = padded.as_bytes();
    let mut set = HashSet::with_capacity(bytes.len().saturating_sub(shingle_size) + 1);
    for i in 0..=(bytes.len() - shingle_size) {
        if let Ok(s) = std::str::from_utf8(&bytes[i..i + shingle_size]) {
            set.insert(s.to_string());
        }
    }
    set
}

pub fn minhash_signatures_batch(texts: &[String]) -> Vec<Vec<u32>> {
    let c = coeffs();
    texts
        .iter()
        .map(|text| {
            let shingles = extract_shingles(text, 3);
            if shingles.is_empty() {
                return vec![0u32; DIMENSIONS];
            }
            let hashes: Vec<u64> = shingles.iter().map(|s| hash_token_fnv1a(s)).collect();
            let mut mins = vec![PRIME as u32; DIMENSIONS];
            for h in hashes {
                for i in 0..DIMENSIONS {
                    let val = (((c.a[i].wrapping_mul(h).wrapping_add(c.b[i])) & 0x7FFF_FFFF) % PRIME)
                        as u32;
                    if val < mins[i] {
                        mins[i] = val;
                    }
                }
            }
            mins
        })
        .collect()
}

fn lexicon_weights(token: &str) -> &'static [(usize, f64)] {
    match token {
        "energy" | "workout" | "gym" => &[(0, 1.0)],
        "kuthu" => &[(0, 0.9), (6, 0.8)],
        "mass" | "dance" | "party" | "edm" => &[(0, 0.9)],
        "beat" => &[(0, 0.8)],
        "fast" => &[(0, 0.7)],
        "sad" | "sogam" | "heartbreak" | "breakup" => &[(1, 1.0)],
        "crying" | "cry" | "pain" | "depressed" => &[(1, 0.9)],
        "alone" => &[(1, 0.8), (3, 0.5)],
        "lonely" => &[(1, 0.9), (3, 0.6)],
        "love" | "romantic" | "romance" | "kaadhal" | "kadhal" => &[(2, 1.0)],
        "melody" => &[(2, 0.8), (3, 0.6)],
        "sweet" => &[(2, 0.7)],
        "duet" => &[(2, 0.9)],
        "chill" | "lofi" | "sleep" => &[(3, 1.0)],
        "rain" | "rainy" => &[(3, 0.9), (1, 0.4)],
        "night" | "late" => &[(3, 0.8)],
        "drive" => &[(3, 0.7)],
        "calm" | "peaceful" => &[(3, 0.9)],
        "acoustic" => &[(3, 0.9), (2, 0.5)],
        "slow" => &[(3, 0.8), (1, 0.4)],
        "devotional" | "god" | "bhakti" | "bhajan" => &[(4, 1.0)],
        "temple" | "prayer" | "divine" | "slokam" => &[(4, 0.9)],
        "retro" | "vintage" | "80s" | "90s" => &[(5, 1.0)],
        "classic" | "old" => &[(5, 0.9)],
        "golden" => &[(5, 0.8)],
        "folk" | "gramathu" => &[(6, 1.0)],
        "village" => &[(6, 0.9)],
        "thiruvizha" => &[(6, 0.9), (0, 0.7)],
        "dappankuthu" => &[(6, 1.0), (0, 0.9)],
        "motivation" | "motivational" => &[(7, 1.0), (0, 0.7)],
        "inspire" => &[(7, 0.9)],
        "victory" => &[(7, 1.0), (0, 0.8)],
        "success" => &[(7, 0.8)],
        "hope" => &[(7, 0.9), (2, 0.4)],
        // Tamil script mood keywords
        "குத்து" | "ஆட்டம்" | "நடனம்" | "கொண்டாட்டம்" => &[(0, 0.95), (6, 0.6)],
        "பீட்" => &[(0, 0.8)],
        "சோகம்" | "கண்ணீர்" | "வலி" | "பிரிவு" => &[(1, 1.0)],
        "தனிமை" => &[(1, 0.9), (3, 0.5)],
        "காதல்" | "அன்பு" | "நேசம்" => &[(2, 1.0)],
        "இனிமை" | "மெலடி" => &[(2, 0.8), (3, 0.6)],
        "மழை" | "இரவு" | "அமைதி" | "இதமான" => &[(3, 0.95)],
        "தாலாட்டு" => &[(3, 0.9), (2, 0.5)],
        "பக்தி" | "தெய்வீகம்" | "கோவில்" | "பாசுரம்" => &[(4, 1.0)],
        "பழைய" | "கிளாசிக்" => &[(5, 0.95)],
        "நாட்டுப்புற" | "கிராமிய" | "திருவிழா" | "தப்பாட்டம்" => &[(6, 1.0)],
        "வெற்றி" | "ஊக்கம்" | "நம்பிக்கை" | "வீரம்" => &[(7, 0.95)],
        _ => &[],
    }
}

fn normalize_vec(v: &mut [f64; 8]) -> bool {
    let sum_sq: f64 = v.iter().map(|x| x * x).sum();
    if sum_sq == 0.0 {
        return false;
    }
    let mag = sum_sq.sqrt();
    for x in v.iter_mut() {
        *x /= mag;
    }
    true
}

fn project_text_tokens(text: &str, vec: &mut [f64; 8]) -> bool {
    let mut matched = false;
    for tok in crate::normalizer::tokenize(text) {
        for &(dim, w) in lexicon_weights(&tok) {
            vec[dim] += w;
            matched = true;
        }
    }
    matched
}

pub fn rank_tracks_batch(
    query: &str,
    candidates: &[TrackRankInput],
    threshold: f64,
) -> Vec<TrackRankResult> {
    let mut q_vec = [0.0f64; 8];
    let has_semantic = project_text_tokens(query, &mut q_vec) && normalize_vec(&mut q_vec);

    let mut high: Vec<(usize, f64)> = Vec::new();
    let mut rest: Vec<(usize, f64)> = Vec::new();

    for (idx, song) in candidates.iter().enumerate() {
        let phonetic = crate::normalizer::phonetic_title_score(query, &song.title);
        let semantic_sim = if has_semantic {
            let mut s_vec = [0.0f64; 8];
            let combined = format!(
                "{} {} {} {}",
                song.title, song.artist, song.album, song.lyric_snippet
            );
            project_text_tokens(&combined, &mut s_vec);
            let artist_lower = song.artist.to_ascii_lowercase();
            if artist_lower.contains("anirudh") || artist_lower.contains("santhosh narayanan") {
                s_vec[0] += 0.5;
            }
            if artist_lower.contains("ilaiyaraaja")
                || artist_lower.contains("spb")
                || artist_lower.contains("janaki")
            {
                s_vec[5] += 0.7;
            }
            if artist_lower.contains("sid sriram") || artist_lower.contains("pradeep kumar") {
                s_vec[2] += 0.6;
                s_vec[3] += 0.5;
            }

            if normalize_vec(&mut s_vec) {
                let dot: f64 = q_vec.iter().zip(s_vec.iter()).map(|(a, b)| a * b).sum();
                dot.clamp(0.0, 1.0)
            } else {
                0.0
            }
        } else {
            0.0
        };

        let sim = semantic_sim.max(phonetic);

        if sim >= threshold {
            high.push((idx, sim));
        } else {
            rest.push((idx, sim));
        }
    }

    high.sort_by(|a, b| b.1.partial_cmp(&a.1).unwrap_or(std::cmp::Ordering::Equal));

    high.into_iter()
        .chain(rest)
        .map(|(idx, score)| TrackRankResult {
            id: candidates[idx].id.clone(),
            score,
        })
        .collect()
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn minhash_batch_detects_near_duplicates() {
        let sigs = minhash_signatures_batch(&[
            "Why This Kolaveri Di".into(),
            "Why This Kolaveri Di (Original)".into(),
            "Completely Different Track".into(),
        ]);
        assert_eq!(sigs.len(), 3);
        assert_eq!(sigs[0].len(), 64);
        let sim_close = sigs[0]
            .iter()
            .zip(sigs[1].iter())
            .filter(|(a, b)| a == b)
            .count() as f64
            / 64.0;
        let sim_diff = sigs[0]
            .iter()
            .zip(sigs[2].iter())
            .filter(|(a, b)| a == b)
            .count() as f64
            / 64.0;
        assert!(sim_close > sim_diff);
    }

    #[test]
    fn rank_tracks_batch_prioritizes_matching_semantic_intent() {
        let ranked = rank_tracks_batch(
            "rainy night sad drive",
            &[
                TrackRankInput {
                    id: "gym".into(),
                    title: "Gym Workout Mass".into(),
                    artist: "Anirudh".into(),
                    album: "".into(),
                    lyric_snippet: "".into(),
                },
                TrackRankInput {
                    id: "rain".into(),
                    title: "Rainy Night Sad".into(),
                    artist: "Sid Sriram".into(),
                    album: "".into(),
                    lyric_snippet: "".into(),
                },
            ],
            0.20,
        );
        assert_eq!(ranked[0].id, "rain");
        assert!(ranked[0].score > ranked[1].score);
    }

    #[test]
    fn rank_tracks_batch_supports_tamil_mood_keywords() {
        let ranked = rank_tracks_batch(
            "காதல் மழை",
            &[
                TrackRankInput {
                    id: "kuthu".into(),
                    title: "திருவிழா குத்து".into(),
                    artist: "Anirudh".into(),
                    album: "".into(),
                    lyric_snippet: "".into(),
                },
                TrackRankInput {
                    id: "love_rain".into(),
                    title: "காதல் மழை".into(),
                    artist: "Sid Sriram".into(),
                    album: "".into(),
                    lyric_snippet: "".into(),
                },
            ],
            0.20,
        );
        assert_eq!(ranked[0].id, "love_rain");
        assert!(ranked[0].score > ranked[1].score);
    }

    #[test]
    fn rank_tracks_batch_ranks_phonetic_title_matches() {
        let ranked = rank_tracks_batch(
            "punjiri",
            &[
                TrackRankInput {
                    id: "other".into(),
                    title: "Random Song".into(),
                    artist: "Other".into(),
                    album: "".into(),
                    lyric_snippet: "".into(),
                },
                TrackRankInput {
                    id: "punchiri".into(),
                    title: "Punchiri Thanchum".into(),
                    artist: "Vidyasagar".into(),
                    album: "".into(),
                    lyric_snippet: "".into(),
                },
            ],
            0.20,
        );
        assert_eq!(ranked[0].id, "punchiri");
        assert!(ranked[0].score > 0.8);
    }
}
