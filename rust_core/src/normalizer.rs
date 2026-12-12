/// Fast ASCII/Unicode normalization, basic Latin diacritic folding, and tokenization.

/// Fold common Latin diacritics to their ASCII base character.
#[inline]
fn fold_diacritic(ch: char) -> char {
    match ch {
        'á' | 'à' | 'â' | 'ä' | 'ã' | 'å' | 'ā' => 'a',
        'é' | 'è' | 'ê' | 'ë' | 'ē' => 'e',
        'í' | 'ì' | 'î' | 'ï' | 'ī' => 'i',
        'ó' | 'ò' | 'ô' | 'ö' | 'õ' | 'ø' | 'ō' => 'o',
        'ú' | 'ù' | 'û' | 'ü' | 'ū' => 'u',
        'ñ' => 'n',
        'ç' => 'c',
        'ý' | 'ÿ' => 'y',
        'ž' => 'z',
        'š' => 's',
        _ => ch,
    }
}

/// Indic combining marks (virama, vowel signs, anusvara) are not `is_alphanumeric()`
/// but are part of the word; stripping them shatters Tamil/Hindi/Telugu words.
#[inline]
fn is_indic_mark(ch: char) -> bool {
    matches!(ch as u32, 0x0900..=0x0DFF)
        && !matches!(ch as u32, 0x0964 | 0x0965)
        && !ch.is_whitespace()
}

/// Normalize text by lowercasing, folding common diacritics, and collapsing separators.
pub fn normalize_text(input: &str) -> String {
    let mut out = String::with_capacity(input.len());
    let mut last_was_space = true;

    for raw_ch in input.chars() {
        if raw_ch == '\u{200C}' || raw_ch == '\u{200D}' {
            continue;
        }
        for lower_ch in raw_ch.to_lowercase() {
            let folded = fold_diacritic(lower_ch);
            if folded.is_alphanumeric() || is_indic_mark(folded) {
                out.push(folded);
                last_was_space = false;
            } else if !last_was_space {
                out.push(' ');
                last_was_space = true;
            }
        }
    }

    if out.ends_with(' ') {
        out.pop();
    }
    out
}

/// Split normalized text into non-empty tokens.
pub fn tokenize(input: &str) -> Vec<String> {
    normalize_text(input)
        .split_whitespace()
        .map(str::to_string)
        .collect()
}

/// Strict phonetic key keeping kadal/kathal, mari/maari, pan/ban, tamil/damil distinct.
pub fn strict_sound_key(input: &str) -> String {
    let norm = normalize_text(input);
    if norm.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(norm.len());
    for (idx, word) in norm.split_whitespace().enumerate() {
        if idx > 0 {
            out.push(' ');
        }
        let chars: Vec<char> = word.chars().collect();
        let mut i = 0;
        while i < chars.len() {
            let c1 = chars[i];
            let c2 = chars.get(i + 1).copied();
            match (c1, c2) {
                ('c', Some('h')) => { out.push('j'); i += 2; continue; }
                ('d', Some('h')) | ('t', Some('h')) => { out.push_str("th"); i += 2; continue; }
                ('b', Some('h')) | ('p', Some('h')) => { out.push_str("bh"); i += 2; continue; }
                ('z', Some('h')) => { out.push('z'); i += 2; continue; }
                _ => {}
            }
            match c1 {
                'c' | 'j' => out.push('j'),
                'w' => out.push('v'),
                'q' => out.push('k'),
                other => out.push(other),
            }
            i += 1;
        }
    }
    out
}

/// Converts Latin/Romanized text into a compact Indic phonetic sound key
/// ("punjiri" == "punchiri", "kaadhal" == "kaathal").
pub fn sound_key(input: &str) -> String {
    let norm = normalize_text(input);
    if norm.is_empty() {
        return String::new();
    }
    let mut out = String::with_capacity(norm.len());
    for (idx, word) in norm.split_whitespace().enumerate() {
        if idx > 0 {
            out.push(' ');
        }
        encode_phonetic_word(word, &mut out);
    }
    out
}

fn encode_phonetic_word(word: &str, out: &mut String) {
    let chars: Vec<char> = word.chars().collect();
    let mut i = 0;
    let mut last: Option<char> = None;

    let mut emit = |c: char| {
        if last != Some(c) {
            out.push(c);
            last = Some(c);
        }
    };

    while i < chars.len() {
        let c1 = chars[i];
        let c2 = chars.get(i + 1).copied();
        match (c1, c2) {
            ('c', Some('h')) => { emit('j'); i += 2; continue; }
            ('s', Some('h')) => { emit('s'); i += 2; continue; }
            ('t', Some('h')) | ('d', Some('h')) => { emit('t'); i += 2; continue; }
            ('p', Some('h')) | ('b', Some('h')) => { emit('p'); i += 2; continue; }
            ('k', Some('h')) | ('g', Some('h')) => { emit('k'); i += 2; continue; }
            ('z', Some('h')) => { emit('l'); i += 2; continue; }
            ('e', Some('i')) | ('a', Some('i')) => { emit('a'); i += 2; continue; }
            ('o', Some('u')) | ('a', Some('u')) => { emit('u'); i += 2; continue; }
            _ => {}
        }
        match c1 {
            'c' | 'j' => emit('j'),
            'd' | 't' => emit('t'),
            'b' | 'p' | 'f' => emit('p'),
            'g' | 'k' | 'q' => emit('k'),
            'z' | 'l' => emit('l'),
            'v' | 'w' => emit('v'),
            'e' | 'a' => emit('a'),
            'y' | 'i' => emit('i'),
            'o' | 'u' => emit('u'),
            'h' if i == 0 => emit('h'),
            'h' => {}
            other => emit(other),
        }
        i += 1;
    }
}

/// Bounded Damerau-Levenshtein distance <= 1 on two sound keys.
pub fn is_near_sound_match(a: &str, b: &str) -> bool {
    if a == b {
        return true;
    }
    let ac: Vec<char> = a.chars().collect();
    let bc: Vec<char> = b.chars().collect();
    if ac.len().abs_diff(bc.len()) > 1 || ac.len() < 4 || bc.len() < 4 {
        return false;
    }
    let (mut i, mut j, mut edits) = (0usize, 0usize, 0usize);
    while i < ac.len() && j < bc.len() {
        if ac[i] == bc[j] {
            i += 1;
            j += 1;
            continue;
        }
        edits += 1;
        if edits > 1 {
            return false;
        }
        if ac.len() == bc.len()
            && i + 1 < ac.len()
            && j + 1 < bc.len()
            && ac[i] == bc[j + 1]
            && ac[i + 1] == bc[j]
        {
            i += 2;
            j += 2;
        } else if ac.len() > bc.len() {
            i += 1;
        } else if bc.len() > ac.len() {
            j += 1;
        } else {
            i += 1;
            j += 1;
        }
    }
    if i < ac.len() || j < bc.len() {
        edits += 1;
    }
    edits <= 1
}

/// Computes a [0.0, 1.0] phonetic title similarity score for batch ranking.
pub fn phonetic_title_score(query: &str, title: &str) -> f64 {
    let q_key = strict_sound_key(query);
    if q_key.chars().count() < 3 {
        return 0.0;
    }
    let t_key = strict_sound_key(title);
    if t_key.is_empty() {
        return 0.0;
    }
    if t_key == q_key {
        return 1.0;
    }
    if t_key.starts_with(&q_key) {
        return 0.85;
    }
    if t_key.contains(&q_key) {
        return 0.70;
    }
    let q_tokens: Vec<&str> = q_key.split_whitespace().filter(|t| t.len() >= 3).collect();
    if q_tokens.is_empty() {
        return 0.0;
    }
    let t_tokens: Vec<&str> = t_key.split_whitespace().filter(|t| t.len() >= 3).collect();
    let matched = q_tokens
        .iter()
        .filter(|qt| t_tokens.iter().any(|tt| *tt == **qt || is_near_sound_match(qt, tt)))
        .count();
    if matched == 0 {
        0.0
    } else {
        0.65 * (matched as f64 / q_tokens.len() as f64)
    }
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn normalizes_case_diacritics_and_punctuation() {
        assert_eq!(normalize_text("  Café  del_Mar!! "), "cafe del mar");
        assert_eq!(normalize_text("A.R. Rahman - Roja"), "a r rahman roja");
    }

    #[test]
    fn preserves_unicode_indic_characters() {
        assert_eq!(normalize_text("பொன்னியின் செல்வன்!"), "பொன்னியின் செல்வன்");
        assert_eq!(normalize_text("க்\u{200D}ஷ"), "க்ஷ");
        assert_eq!(normalize_text("க்\u{200C}ஷ"), "க்ஷ");
    }

    #[test]
    fn tokenizes_cleanly() {
        assert_eq!(
            tokenize("Anirudh_Ravichander (Hukum)"),
            vec!["anirudh", "ravichander", "hukum"]
        );
    }

    #[test]
    fn sound_key_matches_phonetic_variants() {
        assert_eq!(sound_key("punjiri"), sound_key("punchiri"));
        assert_eq!(sound_key("kaadhal"), sound_key("kaathal"));
        assert!(is_near_sound_match(&sound_key("punjiri"), &sound_key("punijiri")));
        assert!(phonetic_title_score("punjiri", "Punchiri Thanchum") >= 0.85);
    }
}
