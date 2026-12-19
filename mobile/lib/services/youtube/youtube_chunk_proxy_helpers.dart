part of 'youtube_chunk_proxy.dart';

class _ProxiedStreamEntry {
  String remoteUrl;
  int contentLength;
  final String contentType;
  final Future<String?> Function()? onRefreshUrl;
  final String itag;
  bool refreshUsed = false;
  bool loggedStart = false;

  _ProxiedStreamEntry({
    required this.remoteUrl,
    required this.contentLength,
    required this.contentType,
    required this.itag,
    this.onRefreshUrl,
  });
}

int? _parseContentRangeTotalImpl(String? contentRange) {
  if (contentRange == null || contentRange.isEmpty) return null;
  final slashIdx = contentRange.lastIndexOf('/');
  if (slashIdx < 0 || slashIdx == contentRange.length - 1) return null;
  final totalStr = contentRange.substring(slashIdx + 1).trim();
  if (totalStr == '*') return null;
  return int.tryParse(totalStr);
}

bool _isValidRefreshImpl(_ProxiedStreamEntry entry, String candidateUrl) {
  final uri = Uri.tryParse(candidateUrl);
  if (uri == null || candidateUrl.isEmpty) return false;
  final newItag = uri.queryParameters['itag'] ?? '';
  final newClen = int.tryParse(uri.queryParameters['clen'] ?? '') ?? 0;
  if (entry.itag.isNotEmpty && newItag.isNotEmpty && newItag != entry.itag) {
    return false;
  }
  if (entry.contentLength > 0 && newClen > 0 && newClen != entry.contentLength) {
    return false;
  }
  return true;
}

(int start, int end, bool isPartial) _parseRangeHeaderImpl(
  String? header,
  int totalLength,
) {
  if (header == null || header.isEmpty || totalLength <= 0) {
    return (0, totalLength > 0 ? totalLength - 1 : 0, false);
  }
  final match = RegExp(r'^bytes=(\d*)-(\d*)$').firstMatch(header.trim());
  if (match == null) {
    return (0, totalLength - 1, false);
  }
  final startStr = match.group(1) ?? '';
  final endStr = match.group(2) ?? '';
  final start = startStr.isEmpty ? 0 : (int.tryParse(startStr) ?? 0);
  final end = endStr.isEmpty
      ? totalLength - 1
      : (int.tryParse(endStr) ?? (totalLength - 1)).clamp(start, totalLength - 1);
  return (start.clamp(0, totalLength - 1), end, true);
}
