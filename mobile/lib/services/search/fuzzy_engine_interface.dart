/// Entry submitted to a fuzzy search engine index.
class FuzzyCatalogEntry {
  final String id;
  final String text;
  final double weight;

  const FuzzyCatalogEntry({
    required this.id,
    required this.text,
    this.weight = 1.0,
  });
}

/// Ranked hit returned by a fuzzy search engine.
class FuzzyEngineHit {
  final String id;
  final double score;

  const FuzzyEngineHit({
    required this.id,
    required this.score,
  });
}

/// Abstraction over Dart and Rust fuzzy search backends.
abstract class FuzzyEngine {
  String get name;
  bool get isAvailable;

  Future<bool> init();
  Future<int> buildIndex(List<FuzzyCatalogEntry> entries);
  List<FuzzyEngineHit> search(String query, {int limit = 10});
}
