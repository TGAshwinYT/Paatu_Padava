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
}
