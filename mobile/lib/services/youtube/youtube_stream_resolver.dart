part of '../youtube_client.dart';

final http.Client _innertubeHttpClient = http.Client();
final Map<String, List<String>> _verifiedCandidateUrls = {};
final Map<String, Set<String>> _failedCandidateUrls = {};

void _recordFailedCandidateUrlImpl(String cleanId, String url) {
  if (cleanId.isEmpty || url.isEmpty) return;
  if (_failedCandidateUrls.length >= 100 && !_failedCandidateUrls.containsKey(cleanId)) {
    _failedCandidateUrls.remove(_failedCandidateUrls.keys.first);
  }
  _failedCandidateUrls.putIfAbsent(cleanId, () => <String>{}).add(url);
}

void _clearCandidateUrlCachesImpl() {
  _verifiedCandidateUrls.clear();
  _failedCandidateUrls.clear();
}

String? _nextVerifiedCandidateUrlImpl(String cleanId) {
  final list = _verifiedCandidateUrls[cleanId];
  if (list == null || list.isEmpty) return null;
  final failed = _failedCandidateUrls[cleanId] ?? const <String>{};
  for (final url in list) {
    if (!failed.contains(url) && !YouTubeClient.isLinkExpired(url)) {
      return url;
    }
  }
  _verifiedCandidateUrls.remove(cleanId);
  return null;
}

Future<bool> _probeStreamUrlImpl(String url) async {
  if (url.isEmpty) return false;
  try {
    final uri = Uri.parse(url);
    final host = uri.host.toLowerCase();
    final isGoogleVideo = host.contains('googlevideo.com');
    final isHls = url.contains('.m3u8') || url.contains('hls_variant');
    final clen = int.tryParse(uri.queryParameters['clen'] ?? '') ?? 0;
    final useChunkProbe =
        isGoogleVideo && !isHls && (clen > 0 || YouTubeChunkProxy.usesHeaderRange(url));
    const int probeBytes = 65536;
    final Uri probeUri = useChunkProbe
        ? YouTubeChunkProxy.buildChunkUri(url, 0, probeBytes - 1)
        : uri;
    final Map<String, String> headers;
    if (useChunkProbe) {
      headers = YouTubeChunkProxy.buildChunkHeaders(url, 0, probeBytes - 1);
    } else if (isGoogleVideo) {
      final ua = YouTubeClient.userAgentForUrl(url);
      headers = isHls
          ? {'User-Agent': ua, 'Accept': '*/*'}
          : {'Range': 'bytes=0-1024', 'User-Agent': ua, 'Accept': '*/*'};
    } else {
      headers = {'Range': 'bytes=0-1024', 'Accept': '*/*'};
    }
    final client = http.Client();
    try {
      final req = http.Request('GET', probeUri)..headers.addAll(headers);
      final streamed = await client.send(req).timeout(const Duration(seconds: 5));
      final isValid = streamed.statusCode == 200 || streamed.statusCode == 206;
      if (isValid && useChunkProbe) {
        final collected = <int>[];
        await for (final chunk in streamed.stream.timeout(const Duration(seconds: 5))) {
          if (collected.length < probeBytes) {
            final remaining = probeBytes - collected.length;
            collected.addAll(chunk.length <= remaining ? chunk : chunk.sublist(0, remaining));
          }
          if (collected.length >= probeBytes) break;
        }
        if (collected.isNotEmpty) {
          YouTubeChunkProxy.cacheProbePrefix(url, Uint8List.fromList(collected));
        }
      } else if (!isValid) {
        AppLogger.log('YouTubeClient', 'Stream probe rejected URL: HTTP ${streamed.statusCode} for $url');
      }
      return isValid;
    } finally {
      client.close();
    }
  } catch (e) {
    AppLogger.log('YouTubeClient', 'Stream probe network/timeout error: $e');
    return false;
  }
}

Future<String?> _resolveDirectInnertubeStreamImpl(String cleanId) async {
  final allConfigs = InnerTubeConfigService.healthyClientConfigs;
  if (allConfigs.isEmpty) return null;

  bool isPrimaryClient(Map<String, dynamic> c) {
    final name = c['name']?.toString() ?? '';
    return name == 'ANDROID_VR' || name.startsWith('IOS');
  }

  final primaryConfigs = allConfigs.where(isPrimaryClient).toList();
  final secondaryConfigs = allConfigs.where((c) => !isPrimaryClient(c)).toList();

  return await _raceInnertubeConfigs(
    cleanId,
    primaryConfigs: primaryConfigs,
    secondaryConfigs: secondaryConfigs,
  ).timeout(const Duration(seconds: 12), onTimeout: () => null);
}

Future<String?> _raceInnertubeConfigs(
  String cleanId, {
  required List<Map<String, dynamic>> primaryConfigs,
  required List<Map<String, dynamic>> secondaryConfigs,
}) async {
  final total = primaryConfigs.length + secondaryConfigs.length;
  if (total == 0) return null;

  final completer = Completer<String?>();
  int remaining = total;
  int removedOrPrivateVotes = 0;

  void launchConfig(Map<String, dynamic> config, {Duration delay = Duration.zero}) {
    () async {
      try {
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
          if (completer.isCompleted) return null;
        }
        final uri = Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false');
        final payload = jsonEncode({
          'context': {'client': config['client']},
          'videoId': cleanId,
        });

        final response = await _innertubeHttpClient
            .post(uri, headers: Map<String, String>.from(config['headers']), body: payload)
            .timeout(const Duration(seconds: 8));

        if (response.statusCode == 403 ||
            response.statusCode == 429 ||
            response.body.toLowerCase().contains('not a bot')) {
          final clientName = config['name']?.toString() ?? '';
          if (clientName.isNotEmpty) {
            final reason = response.statusCode == 403 || response.statusCode == 429
                ? 'HTTP ${response.statusCode}'
                : 'Bot challenge';
            DynamicScraperConfigService.reportClientFailure(clientName, reason);
          }
          return null;
        }

        if (response.statusCode == 200) {
          final data = jsonDecode(response.body) as Map<String, dynamic>?;
          if (data == null) return null;

          final playability = data['playabilityStatus'] as Map<String, dynamic>?;
          final playStatus = playability?['status']?.toString() ?? '';
          if (playStatus == 'LOGIN_REQUIRED' ||
              playStatus == 'AGE_CHECK_REQUIRED' ||
              playStatus == 'AGE_VERIFICATION_REQUIRED' ||
              playStatus == 'UNPLAYABLE' ||
              playStatus == 'VIDEO_UNAVAILABLE' ||
              playStatus == 'ERROR') {
            final reason = playability?['reason']?.toString() ?? playStatus;
            final lowerReason = reason.toLowerCase();
            final isRemovedOrPrivate = lowerReason.contains('removed') ||
                lowerReason.contains('private') ||
                lowerReason.contains('terminated') ||
                lowerReason.contains('copyright');
            if (isRemovedOrPrivate) {
              removedOrPrivateVotes++;
            }
            AppLogger.log('YouTubeClient',
                'InnerTube ${config['name']}: playabilityStatus=$playStatus ($reason) for $cleanId');
            return null;
          }

        final streamingData = data['streamingData'] as Map<String, dynamic>?;
        if (streamingData == null) return null;

        final formats = (streamingData['adaptiveFormats'] as List<dynamic>?) ?? [];
        final audioFormats = formats.where((f) {
          final mime = f['mimeType']?.toString().toLowerCase() ?? '';
          return mime.startsWith('audio/');
        }).toList();

        final candidateUrls = <String>[];
        String prepareStreamUrl(Map<dynamic, dynamic> f) => f['url']?.toString() ?? '';

        if (audioFormats.isNotEmpty) {
          final quality = SettingsManager.effectiveStreamingQuality;
          if (quality == '96kbps') {
            for (final f in audioFormats) {
              final bitrate = (f['bitrate'] as num?)?.toInt() ?? 0;
              if (bitrate > 0 && bitrate <= 100000) {
                final url = prepareStreamUrl(f);
                if (url.isNotEmpty && !candidateUrls.contains(url)) candidateUrls.add(url);
              }
            }
          }
          final preferredTags = Platform.isAndroid
              ? const [251, 140, 250, 249]
              : const [140, 251, 250, 249];
          for (final tag in preferredTags) {
            for (final f in audioFormats) {
              if (f['itag'] == tag) {
                final url = prepareStreamUrl(f);
                if (url.isNotEmpty && !candidateUrls.contains(url)) candidateUrls.add(url);
              }
            }
          }
          final sorted = List.from(audioFormats)
            ..sort((a, b) => ((b['bitrate'] as num?) ?? 0).compareTo((a['bitrate'] as num?) ?? 0));
          for (final f in sorted) {
            final url = prepareStreamUrl(f);
            if (url.isNotEmpty && !candidateUrls.contains(url)) candidateUrls.add(url);
          }
        }

        for (final candidate in candidateUrls.take(2)) {
          if (await _probeStreamUrlImpl(candidate)) {
            AppLogger.log('YouTubeClient', 'InnerTube ${config['name']} direct stream verified for $cleanId');
            return candidate;
          }
        }

        final hlsUrl = streamingData['hlsManifestUrl']?.toString();
        if (hlsUrl != null && hlsUrl.isNotEmpty && await _probeStreamUrlImpl(hlsUrl)) {
          AppLogger.log('YouTubeClient', 'Method A: Returned verified HLS .m3u8 URL from ${config['name']} for $cleanId');
          return hlsUrl;
        }
      }
      } catch (e) {
        AppLogger.log('YouTubeClient', 'InnerTube ${config['name']} direct resolution notice for $cleanId: $e');
      }
      return null;
    }().then((url) {
      if (url != null && url.isNotEmpty && !completer.isCompleted) {
        completer.complete(url);
      } else {
        remaining--;
        if (remaining <= 0 && !completer.isCompleted) {
          if (removedOrPrivateVotes >= 2) {
            YouTubeClient.markPermanentlyUnplayable(cleanId, 'Removed or private across $removedOrPrivateVotes clients');
          }
          completer.complete(null);
        }
      }
    });
  }

  for (final config in primaryConfigs) {
    launchConfig(config);
  }
  for (final config in secondaryConfigs) {
    launchConfig(config, delay: const Duration(milliseconds: 400));
  }

  try {
    return await completer.future.timeout(const Duration(seconds: 12), onTimeout: () => null);
  } catch (e) {
    AppLogger.debug('YoutubeClient', 'Handled exception: $e');
    return null;
  }
}

Future<String?> _resolveAndVerifyStreamImpl(String cleanId) async {
  if (YouTubeClient.isKnownUnplayable(cleanId)) {
    AppLogger.log('YouTubeClient',
        'Skipping stream resolution for $cleanId — permanently unplayable (${YouTubeClient.unplayableReason(cleanId)}).');
    return null;
  }

  final cachedNext = _nextVerifiedCandidateUrlImpl(cleanId);
  if (cachedNext != null) {
    AppLogger.log('YouTubeClient', 'Using fallback verified candidate URL for $cleanId');
    return cachedNext;
  }

  final failedSet = _failedCandidateUrls[cleanId] ?? const <String>{};

  try {
    final directUrl = await _resolveDirectInnertubeStreamImpl(cleanId)
        .timeout(const Duration(seconds: 7), onTimeout: () => null);
    if (directUrl != null && directUrl.isNotEmpty && !failedSet.contains(directUrl)) {
      return directUrl;
    }
  } catch (e) {
    AppLogger.debug('YoutubeClient', 'Handled exception: $e');
  }

  for (int attempt = 1; attempt <= 2; attempt++) {
    try {
      final manifest = await YouTubeClient._yt.videos.streamsClient
          .getManifest(
            cleanId,
            ytClients: [
              YoutubeApiClient.ios,
              YoutubeApiClient.androidVr,
              YoutubeApiClient.tv,
            ],
          )
          .timeout(const Duration(seconds: 8));

      final audioStreams = manifest.audioOnly;
      if (audioStreams.isNotEmpty) {
        final candidates = <AudioStreamInfo>[];
        final quality = SettingsManager.effectiveStreamingQuality;

        void addStream(AudioStreamInfo s) {
          if (!candidates.contains(s)) candidates.add(s);
        }

        if (quality == '96kbps') {
          for (final s in audioStreams) {
            if (s.bitrate.kiloBitsPerSecond <= 100) addStream(s);
          }
        }
        final preferredTags = Platform.isAndroid
            ? const [251, 140, 250, 249]
            : const [140, 251, 250, 249];
        for (final tag in preferredTags) {
          for (final s in audioStreams) {
            if (s.tag == tag) addStream(s);
          }
        }
        final sortedStreams = List<AudioStreamInfo>.from(audioStreams)
          ..sort((a, b) => b.bitrate.compareTo(a.bitrate));
        for (final s in sortedStreams) {
          addStream(s);
        }

        final verifiedUrls = <String>[];
        for (final candidate in candidates) {
          final url = candidate.url.toString();
          if (failedSet.contains(url)) continue;
          if (await _probeStreamUrlImpl(url)) {
            final cTag = Uri.tryParse(url)?.queryParameters['c'] ?? '-';
            AppLogger.log('YouTubeClient', 'YouTubeExplode stream verified for $cleanId (c=$cTag, itag=${candidate.tag})');
            verifiedUrls.add(url);
            if (verifiedUrls.length >= 3) break;
          }
        }

        if (verifiedUrls.length < 3 && manifest.muxed.isNotEmpty) {
          final sortedMuxed = List.from(manifest.muxed)..sort((a, b) => b.bitrate.compareTo(a.bitrate));
          for (final muxed in sortedMuxed) {
            final url = muxed.url.toString();
            if (failedSet.contains(url)) continue;
            if (await _probeStreamUrlImpl(url)) {
              verifiedUrls.add(url);
              if (verifiedUrls.length >= 3) break;
            }
          }
        }

        if (verifiedUrls.isNotEmpty) {
          if (_verifiedCandidateUrls.length >= 100) {
            _verifiedCandidateUrls.remove(_verifiedCandidateUrls.keys.first);
          }
          _verifiedCandidateUrls[cleanId] = verifiedUrls;
          return verifiedUrls.first;
        }
      }
    } catch (e) {
      AppLogger.log('YouTubeClient', 'YouTubeExplode attempt $attempt notice for $cleanId: $e');
      final errStr = e.toString().toLowerCase();
      if (errStr.contains('videounavailable') ||
          errStr.contains('videorequirespurchase') ||
          errStr.contains('videoprivated')) {
        YouTubeClient.markPermanentlyUnplayable(cleanId, e.toString());
        break;
      }
      if (e.toString().contains('HttpClientClosedException')) {
        YouTubeClient.refreshClient();
      }
    }
  }
  return null;
}
