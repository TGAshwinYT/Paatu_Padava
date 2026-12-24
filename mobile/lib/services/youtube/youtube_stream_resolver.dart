part of '../youtube_client.dart';

final http.Client _innertubeHttpClient = http.Client();

Future<String?> _resolveDirectInnertubeStreamImpl(
  String cleanId, {
  Duration timeout = const Duration(seconds: 7),
}) async {
  final allConfigs = InnerTubeConfigService.healthyClientConfigs;
  final configuredNames = InnerTubeConfigService.clientConfigs
      .map((c) => c['name']?.toString() ?? '')
      .where((n) => n.isNotEmpty)
      .toList();
  final healthyNames = allConfigs
      .map((c) => c['name']?.toString() ?? '')
      .where((n) => n.isNotEmpty)
      .toSet();
  final skipped = configuredNames.where((n) => !healthyNames.contains(n)).toList();
  if (skipped.isNotEmpty) {
    AppLogger.log('YouTubeClient', 'InnerTube skipped demoted/unhealthy clients for $cleanId: ${skipped.join(', ')}');
  }
  if (allConfigs.isEmpty) return null;

  bool isPrimaryClient(Map<String, dynamic> c) {
    final name = c['name']?.toString() ?? '';
    return name == 'VISIONOS' || name == 'ANDROID_VR' || name.startsWith('IOS');
  }

  final primaryConfigs = allConfigs.where(isPrimaryClient).toList();
  final secondaryConfigs = allConfigs.where((c) => !isPrimaryClient(c)).toList();
  AppLogger.log(
    'YouTubeClient',
    'InnerTube race for $cleanId: primary=[${primaryConfigs.map((c) => c['name']).join(', ')}] secondary=[${secondaryConfigs.map((c) => c['name']).join(', ')}] (budget=${timeout.inMilliseconds}ms)',
  );

  return await _raceInnertubeConfigs(
    cleanId,
    primaryConfigs: primaryConfigs,
    secondaryConfigs: secondaryConfigs,
    timeout: timeout,
  ).timeout(timeout, onTimeout: () => null);
}

Future<String?> _raceInnertubeConfigs(
  String cleanId, {
  required List<Map<String, dynamic>> primaryConfigs,
  required List<Map<String, dynamic>> secondaryConfigs,
  required Duration timeout,
}) async {
  final total = primaryConfigs.length + secondaryConfigs.length;
  if (total == 0) return null;

  final completer = Completer<String?>();
  final raceDeadline = DateTime.now().add(timeout);
  final deadlineTimer = Timer(timeout, () {
    if (!completer.isCompleted) {
      completer.complete(null);
    }
  });
  int remaining = total;
  int removedOrPrivateVotes = 0;

  // Kick off background WebView PoToken mint if not cached yet so WEB_REMIX/IOS
  // can use it on this or subsequent attempts without blocking primary clients.
  final Future<PoTokenPair?> potFuture = YouTubePoTokenService.getOrMint(videoId: cleanId);

  void launchConfig(Map<String, dynamic> config, {Duration delay = Duration.zero}) {
    () async {
      final clientName = config['name']?.toString() ?? 'unknown';
      final sw = Stopwatch()..start();
      try {
        if (delay > Duration.zero) {
          await Future<void>.delayed(delay);
          if (completer.isCompleted || DateTime.now().isAfter(raceDeadline)) return null;
        }
        PoTokenPair? potPair = YouTubePoTokenService.cachedPair;
        bool hadPotToken = potPair != null;
        if (potPair == null && (clientName == 'WEB_REMIX' || clientName.startsWith('IOS'))) {
          potPair = await potFuture.timeout(const Duration(milliseconds: 2500), onTimeout: () => null);
          hadPotToken = potPair != null && potPair.poToken.isNotEmpty;
          if (completer.isCompleted || DateTime.now().isAfter(raceDeadline)) return null;
        }
        final uri = Uri.parse('https://www.youtube.com/youtubei/v1/player?prettyPrint=false');
        final clientPayload = Map<String, dynamic>.from(config['client'] as Map);
        // VISIONOS / ANDROID_VR use a plain visitor ID and no web PO token.
        final bool noPot = clientName == 'VISIONOS' || clientName == 'ANDROID_VR';
        if (noPot) potPair = null;
        final headers = Map<String, String>.from(config['headers']);
        final visitorData = noPot
            ? await YouTubeVisitorId.get()
            : (potPair?.visitorData ?? '');
        if (visitorData.isNotEmpty) {
          clientPayload['visitorData'] = visitorData;
          headers['X-Goog-Visitor-Id'] = visitorData;
        }
        final bodyMap = <String, dynamic>{
          'context': {'client': clientPayload},
          'videoId': cleanId,
          'contentCheckOk': true,
          'racyCheckOk': true,
        };
        if (potPair != null && potPair.poToken.isNotEmpty) {
          bodyMap['serviceIntegrityDimensions'] = {'poToken': potPair.poToken};
        }
        final payload = jsonEncode(bodyMap);

        final response = await _innertubeHttpClient
            .post(uri, headers: headers, body: payload)
            .timeout(const Duration(seconds: 8));

        if (completer.isCompleted || DateTime.now().isAfter(raceDeadline)) return null;

        if (response.statusCode == 403 || response.statusCode == 429) {
          final snippet = response.body.replaceAll(RegExp(r'\s+'), ' ').trim();
          final preview = snippet.length > 200 ? snippet.substring(0, 200) : snippet;
          AppLogger.log('YouTubeClient', 'InnerTube $clientName rejected (${response.statusCode}) for $cleanId (${sw.elapsedMilliseconds}ms): $preview');
          if (noPot) YouTubeVisitorId.clear();
          final skippedPotDemotion = !noPot && !hadPotToken && (clientName == 'WEB_REMIX' || clientName.startsWith('IOS'));
          if (clientName.isNotEmpty && !skippedPotDemotion) {
            DynamicScraperConfigService.reportClientFailure(clientName, 'HTTP ${response.statusCode}');
          }
          return null;
        }

        if (response.statusCode != 200) {
          final snippet = response.body.replaceAll(RegExp(r'\s+'), ' ').trim();
          final preview = snippet.length > 200 ? snippet.substring(0, 200) : snippet;
          AppLogger.log('YouTubeClient',
              'InnerTube $clientName HTTP ${response.statusCode} for $cleanId (${sw.elapsedMilliseconds}ms): $preview');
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
            if (playStatus == 'LOGIN_REQUIRED' && reason.toLowerCase().contains('not a bot')) {
              if (noPot) YouTubeVisitorId.clear();
              if (clientName.isNotEmpty && (noPot || hadPotToken || (clientName != 'WEB_REMIX' && !clientName.startsWith('IOS')))) {
                DynamicScraperConfigService.reportClientFailure(clientName, 'Bot challenge');
              }
            }
            if (_isRemovedOrPrivateReasonImpl(reason)) removedOrPrivateVotes++;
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
        String prepareStreamUrl(Map<dynamic, dynamic> f) {
          final raw = f['url']?.toString() ?? '';
          return YouTubePoTokenService.appendPotIfNeeded(raw, potPair?.poToken);
        }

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
          for (final tag in const [140, 251, 250, 249]) {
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

        final hlsUrl = streamingData['hlsManifestUrl']?.toString();
        bool hlsProbed = false;
        Future<String?> tryHls() async {
          if (hlsProbed || hlsUrl == null || hlsUrl.isEmpty) return null;
          hlsProbed = true;
          if (await _probeStreamUrlImpl(hlsUrl)) {
            AppLogger.log('YouTubeClient', 'InnerTube $clientName HLS verified for $cleanId in ${sw.elapsedMilliseconds}ms');
            return hlsUrl;
          }
          AppLogger.log('YouTubeClient', 'InnerTube $clientName HLS probe failed for $cleanId (${sw.elapsedMilliseconds}ms)');
          return null;
        }
        // Without a PO token, IOS direct googlevideo URLs can get 403 mid-stream
        // past ~64-589 KB; prefer HLS (.m3u8) first for IOS when un-tokenized.
        if (clientName.startsWith('IOS') && (potPair == null || potPair.poToken.isEmpty)) {
          final hlsMatch = await tryHls();
          if (hlsMatch != null) return hlsMatch;
        }
        for (final candidate in candidateUrls.take(2)) {
          if (completer.isCompleted) return null;
          if (await _probeStreamUrlImpl(candidate)) {
            AppLogger.log('YouTubeClient', 'InnerTube $clientName verified for $cleanId in ${sw.elapsedMilliseconds}ms');
            return candidate;
          }
        }
        final hlsFallback = await tryHls();
        if (hlsFallback != null) return hlsFallback;
        AppLogger.log('YouTubeClient',
            'InnerTube $clientName: 0 playable URLs (${candidateUrls.length} direct, ${audioFormats.length} audio formats) for $cleanId (${sw.elapsedMilliseconds}ms)');
      }
      } catch (e) {
        AppLogger.log('YouTubeClient', 'InnerTube $clientName notice for $cleanId (${sw.elapsedMilliseconds}ms): $e');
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
  final secondaryDelay = timeout.inMilliseconds > 1500
      ? const Duration(milliseconds: 900)
      : Duration.zero;
  for (final config in secondaryConfigs) {
    launchConfig(config, delay: secondaryDelay);
  }

  try {
    return await completer.future.timeout(timeout, onTimeout: () => null);
  } catch (e) {
    AppLogger.debug('YoutubeClient', 'Handled exception: $e');
    return null;
  } finally {
    deadlineTimer.cancel();
  }
}

Future<String?> _resolveAndVerifyStreamImpl(String cleanId, {Duration? timeout}) async {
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
  final deadline = DateTime.now().add(timeout ?? const Duration(seconds: 12));
  Duration remainingBudget() {
    final rem = deadline.difference(DateTime.now());
    return rem.isNegative ? Duration.zero : rem;
  }

  try {
    final rem = remainingBudget();
    if (rem > const Duration(milliseconds: 500)) {
      final raceBudget = rem < const Duration(seconds: 7) ? rem : const Duration(seconds: 7);
      final directUrl = await _resolveDirectInnertubeStreamImpl(cleanId, timeout: raceBudget)
          .timeout(raceBudget, onTimeout: () => null);
      if (directUrl != null && directUrl.isNotEmpty && !failedSet.contains(directUrl)) {
        return directUrl;
      }
    }
  } catch (e) {
    AppLogger.debug('YoutubeClient', 'Handled exception: $e');
  }

  for (int attempt = 1; attempt <= 2; attempt++) {
    if (YouTubeClient.isKnownUnplayable(cleanId)) {
      AppLogger.log('YouTubeClient',
          'Skipping YouTubeExplode attempt $attempt for $cleanId — marked permanently unplayable (${YouTubeClient.unplayableReason(cleanId)}).');
      break;
    }
    final rem = remainingBudget();
    if (rem <= const Duration(milliseconds: 1500)) {
      AppLogger.log('YouTubeClient', 'Skipping YouTubeExplode attempt $attempt for $cleanId — budget exhausted (${rem.inMilliseconds}ms left)');
      break;
    }
    final manifestTimeout = rem < const Duration(seconds: 6) ? rem : const Duration(seconds: 6);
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
          .timeout(manifestTimeout);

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
        for (final tag in const [140, 251, 250, 249]) {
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
