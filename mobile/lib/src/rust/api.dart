// Dart API surface matching `rust_core/src/api.rs` until overwritten by
// `flutter_rust_bridge_codegen generate` (v2.13.0).
import 'frb_generated.dart';

class CatalogEntryInput {
  final String id;
  final String text;
  final double weight;

  const CatalogEntryInput({
    required this.id,
    required this.text,
    required this.weight,
  });
}

class FuzzySearchHit {
  final String id;
  final double score;

  const FuzzySearchHit({
    required this.id,
    required this.score,
  });
}

Future<int> buildCatalogIndex({required List<CatalogEntryInput> entries}) =>
    RustLib.instance.api.crateApiBuildCatalogIndex(entries: entries);

List<FuzzySearchHit> fuzzySearch({
  required String query,
  required int limit,
}) =>
    RustLib.instance.api.crateApiFuzzySearch(query: query, limit: limit);

Future<List<FuzzySearchHit>> fuzzySearchAsync({
  required String query,
  required int limit,
}) =>
    RustLib.instance.api.crateApiFuzzySearchAsync(query: query, limit: limit);
