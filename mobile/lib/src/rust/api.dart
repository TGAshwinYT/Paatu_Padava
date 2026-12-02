/// Dart API surface mirroring `rust_core/src/api.rs`.
///
/// When `flutter_rust_bridge_codegen generate` is executed, this file is
/// regenerated from `rust_core/src/api.rs`. Until codegen runs in CI or
/// locally with Rust installed, this provides the exact typed FFI contract
/// and safe library-loading failure behavior.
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

int buildCatalogIndex({required List<CatalogEntryInput> entries}) =>
    RustLib.instance.api.crateApiBuildCatalogIndex(entries: entries);

List<FuzzySearchHit> fuzzySearch({
  required String query,
  required int limit,
}) =>
    RustLib.instance.api.crateApiFuzzySearch(query: query, limit: limit);
