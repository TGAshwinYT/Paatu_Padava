/// Generates up to 2 high-probability Indic Romanized spelling variants for
/// ambiguous consonant clusters (e.g. "punjiri" -> ["punchiri"]) used ONLY
/// when primary JioSaavn results are weak.
class PhoneticVariantGenerator {
  PhoneticVariantGenerator._();

  static const List<({String from, String to})> _rules = [
    (from: 'nj', to: 'nch'),
    (from: 'nch', to: 'nj'),
    (from: 'nc', to: 'nch'),
    (from: 'zh', to: 'l'),
    (from: 'nd', to: 'nth'),
    (from: 'nth', to: 'nd'),
    (from: 'ch', to: 'j'),
    (from: 'j', to: 'ch'),
    (from: 'th', to: 'dh'),
    (from: 'dh', to: 'th'),
    (from: 'aa', to: 'a'),
    (from: 'ee', to: 'i'),
    (from: 'oo', to: 'u'),
  ];

  /// Returns up to [maxVariants] distinct phonetic rewrites of [query].
  /// Returns an empty list for short (< 3 chars) or non-ambiguous queries.
  static List<String> generate(String query, {int maxVariants = 2}) {
    final clean = query.trim();
    if (clean.length < 3 || maxVariants <= 0) return const [];

    final lower = clean.toLowerCase();
    final variants = <String>[];
    final seen = <String>{lower};

    for (final rule in _rules) {
      if (variants.length >= maxVariants) break;
      if (!lower.contains(rule.from)) continue;

      final candidate = lower.replaceFirst(rule.from, rule.to);
      if (candidate.length >= 3 && seen.add(candidate)) {
        variants.add(candidate);
      }
    }
    return variants;
  }
}
