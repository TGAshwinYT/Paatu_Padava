import 'dart:async';
import 'dart:convert';
import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:supabase_flutter/supabase_flutter.dart' as supa;
import 'package:http/http.dart' as http;
import '../../core/app_config.dart';
import 'supabase_service.dart';
import '../storage/sync_manager.dart';
import '../storage/settings_manager.dart';
import '../storage/playlist_manager.dart';
import '../storage/favorites_manager.dart';
import '../storage/history_manager.dart';
import 'encrypted_hive_helper.dart';
import 'secure_storage_service.dart';
import '../platform/app_logger.dart';

enum AuthActionResult { signedIn, otpRequired, failed }

class AuthUser {
  final String id;
  final String username;
  final String email;
  final String avatarUrl;
  final List<String> preferredLanguages;
  final List<String> favoriteArtists;
  final bool isGuest;

  AuthUser({
    required this.id,
    required this.username,
    required this.email,
    this.avatarUrl = '',
    this.preferredLanguages = const ['tamil', 'english'],
    this.favoriteArtists = const [],
    this.isGuest = false,
  });

  Map<String, dynamic> toJson() => {
    'id': id,
    'username': username,
    'email': email,
    'avatar_url': avatarUrl,
    'preferred_languages': preferredLanguages,
    'favorite_artists': favoriteArtists,
    'is_guest': isGuest,
  };

  factory AuthUser.fromJson(Map<dynamic, dynamic> json) {
    List<String> parseList(dynamic val) {
      if (val is List) return val.map((e) => e.toString().trim()).toList();
      if (val is String && val.isNotEmpty) {
        try {
          final decoded = jsonDecode(val);
          if (decoded is List) return decoded.map((e) => e.toString().trim()).toList();
        } catch (e) {
          AppLogger.debug('AuthUser', 'Failed to parse JSON list from $val: $e');
        }
      }
      return [];
    }

    return AuthUser(
      id: json['id']?.toString() ?? '',
      username: json['username']?.toString() ?? json['name']?.toString() ?? 'Listener',
      email: json['email']?.toString() ?? '',
      avatarUrl: json['avatar_url']?.toString() ?? json['avatar']?.toString() ?? '',
      preferredLanguages: parseList(json['preferred_languages'] ?? json['preferredLanguages']).isNotEmpty
          ? parseList(json['preferred_languages'] ?? json['preferredLanguages'])
          : ['tamil', 'english'],
      favoriteArtists: parseList(json['favorite_artists'] ?? json['favoriteArtists']),
      isGuest: json['is_guest'] == true,
    );
  }

  factory AuthUser.fromSupabase(supa.User user, {List<String>? languages, List<String>? artists}) {
    final meta = user.userMetadata ?? {};
    final username = meta['username']?.toString() ??
        meta['full_name']?.toString() ??
        meta['name']?.toString() ??
        (user.email != null && user.email!.contains('@') ? user.email!.split('@').first : 'Listener');
    final avatar = meta['avatar_url']?.toString() ?? meta['picture']?.toString() ?? '';

    return AuthUser(
      id: user.id,
      username: username,
      email: user.email ?? '',
      avatarUrl: avatar,
      preferredLanguages: languages ?? ['tamil', 'english'],
      favoriteArtists: artists ?? [],
      isGuest: false,
    );
  }

  factory AuthUser.guest() => AuthUser(
    id: 'guest',
    username: 'Guest Listener',
    email: 'guest@paatupaadava.app',
    isGuest: true,
  );
}

/// Unified Identity Manager driven strictly by Supabase Auth.
/// Completely eliminates dual-backend desynchronization and silent sync failures.
class AuthManager {
  static const String boxName = 'auth_box';
  static const String _secureTokenKey = 'auth_access_token';
  static const String _secureRefreshKey = 'auth_refresh_token';

  static final ValueNotifier<String?> tokenNotifier = ValueNotifier<String?>(null);
  static final ValueNotifier<AuthUser?> authNotifier = ValueNotifier<AuthUser?>(null);
  static final ValueNotifier<int> pendingGuestImportCountNotifier = ValueNotifier<int>(0);
  static final ValueNotifier<String?> authNoticeNotifier = ValueNotifier<String?>(null);

  static AuthUser? get currentUser => authNotifier.value;
  static AuthUser? get user => currentUser;
  static String? get token => tokenNotifier.value;
  static bool get isLoggedIn => currentUser != null && !currentUser!.isGuest;

  static Box get _box => Hive.box(boxName);
  static StreamSubscription? _authSub;
  static Future<String?>? _inFlightRefresh;

  /// Fast offline local user profile deserialization (< 2ms, zero network)
  static Future<void> initLocalCache() async {
    try {
      if (!Hive.isBoxOpen(boxName)) {
        await EncryptedHiveHelper.openEncryptedBox(boxName);
      }
      final savedUser = _box.get('user_profile');
      if (savedUser is Map) {
        authNotifier.value = AuthUser.fromJson(Map<String, dynamic>.from(savedUser));
      }
    } catch (e, st) {
      AppLogger.recordError(e, st, context: 'AuthManager.initLocalCache');
    }
  }

  static Future<void> init() async {
    if (!Hive.isBoxOpen(boxName)) {
      await EncryptedHiveHelper.openEncryptedBox(boxName);
    }

    // 1. Initial State from Supabase Client & SecureStorage
    final supaUser = SupabaseService.currentUser;
    if (supaUser != null) {
      final sessionToken = SupabaseService.client?.auth.currentSession?.accessToken;
      tokenNotifier.value = sessionToken;
      if (sessionToken != null && sessionToken.isNotEmpty) {
        await SecureStorageService.write(_secureTokenKey, sessionToken);
      }
      if (_box.isOpen && _box.containsKey('access_token')) {
        await _box.delete('access_token');
      }
      await _loadCachedUserOrSupabase(supaUser);
    } else {
      if (_box.isOpen && _box.containsKey('access_token')) {
        final legacyToken = _box.get('access_token')?.toString();
        if (legacyToken != null && legacyToken.isNotEmpty) {
          await SecureStorageService.write(_secureTokenKey, legacyToken);
        }
        await _box.delete('access_token');
      }
      final secureToken = await SecureStorageService.read(_secureTokenKey);
      if (secureToken != null && secureToken.isNotEmpty) {
        tokenNotifier.value = secureToken;
      }
      final savedUser = _box.get('user_profile');
      if (savedUser is Map) {
        final parsed = AuthUser.fromJson(savedUser);
        if (!parsed.isGuest &&
            SupabaseService.isInitialized &&
            SupabaseService.client?.auth.currentSession == null) {
          authNoticeNotifier.value = 'Session expired. Please sign in again.';
          tokenNotifier.value = null;
          await SecureStorageService.delete(_secureTokenKey);
          await _clearSessionData(includePending: false);
          await loginAsGuest();
        } else {
          authNotifier.value = parsed;
        }
      } else {
        await loginAsGuest();
      }
    }

    // 2. Listen to Supabase Auth state stream
    _authSub?.cancel();
    _authSub = SupabaseService.authStateChanges?.listen(
      (data) async {
        try {
          final user = data.session?.user ?? SupabaseService.currentUser;
          if (user != null) {
            final sessionToken = data.session?.accessToken;
            tokenNotifier.value = sessionToken;
            if (sessionToken != null && sessionToken.isNotEmpty) {
              await SecureStorageService.write(_secureTokenKey, sessionToken);
            }
            await _loadCachedUserOrSupabase(user);
            await _restoreOfflineLikesBackup(user.id);
            // Automatically sync cloud library on sign in / session refresh
            SyncManager.syncAll();
          } else if (data.event == supa.AuthChangeEvent.signedOut) {
            final prevUserId = currentUser?.id;
            tokenNotifier.value = null;
            await SecureStorageService.delete(_secureTokenKey);
            await _clearSessionData(
              includePending: false,
              prevUserId: prevUserId,
            );
            await loginAsGuest();
          }
        } catch (e, stack) {
          AppLogger.debug('AuthManager', 'Auth state handler notice: $e\n$stack');
        }
      },
      onError: (Object error, StackTrace stack) {
        // Network/TLS drops during Supabase token auto-refresh emit
        // AuthRetryableFetchException here; swallow as debug so offline/flaky
        // connections never trigger a fatal runZonedGuarded report.
        AppLogger.debug('AuthManager', 'Supabase auth stream notice: $error');
      },
    );
  }

  static Future<void> _loadCachedUserOrSupabase(supa.User supaUser) async {
    await PlaylistManager.onUserAuthenticated(supaUser.id);
    final savedUser = _box.get('user_profile');
    List<String> langs = ['tamil', 'english'];
    List<String> artists = [];

    if (savedUser is Map && savedUser['id'] == supaUser.id) {
      final cached = AuthUser.fromJson(savedUser);
      langs = cached.preferredLanguages;
      artists = cached.favoriteArtists;
    }

    // Load preferences from Supabase profiles
    try {
      final remoteLangs = await SupabaseService.fetchUserPreferences(supaUser.id);
      if (remoteLangs.isNotEmpty) langs = remoteLangs;
    } catch (e) {
      AppLogger.warn('AuthManager', 'Failed to fetch user preferences from Supabase: $e');
    }

    final authUser = AuthUser.fromSupabase(supaUser, languages: langs, artists: artists);
    authNotifier.value = authUser;
    await _box.put('user_profile', authUser.toJson());
    await PlaylistManager.onUserAuthenticated(supaUser.id);
    pendingGuestImportCountNotifier.value = PlaylistManager.hasUnhandledGuestPlaylists(supaUser.id)
        ? PlaylistManager.getGuestPlaylists().length
        : 0;
    SettingsManager.languagesNotifier.value = List<String>.from(langs);
    try { if (Hive.isBoxOpen(SettingsManager.boxName)) await Hive.box(SettingsManager.boxName).put('languages', langs); } catch (e) {
      AppLogger.debug('AuthManager', 'Handled exception: $e');
    }
    unawaited(SupabaseService.syncPendingUserTaste());
  }

  static Future<bool> login(String email, String password, {String? captchaToken}) async {
    final res = await SupabaseService.signIn(
      email: email,
      password: password,
      captchaToken: captchaToken,
    );
    if (res?.user != null) {
      final accessToken = res?.session?.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        authNoticeNotifier.value = 'Please confirm your email before signing in.';
        return false;
      }
      authNoticeNotifier.value = null;
      tokenNotifier.value = accessToken;
      await SecureStorageService.write(_secureTokenKey, accessToken);
      await _loadCachedUserOrSupabase(res!.user!);
      SyncManager.syncAll();
      return true;
    }
    return false;
  }

  static Future<bool> register(String username, String email, String password) async {
    final result = await registerWithResult(username, email, password);
    return result == AuthActionResult.signedIn;
  }

  static Future<AuthActionResult> registerWithResult(
    String username,
    String email,
    String password, {
    String? captchaToken,
  }) async {
    final res = await SupabaseService.signUp(
      email: email,
      password: password,
      username: username,
      captchaToken: captchaToken,
    );
    if (res?.user != null) {
      final accessToken = res?.session?.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        authNoticeNotifier.value = 'Enter the 6-digit verification code sent to $email.';
        return AuthActionResult.otpRequired;
      }
      await _finalizeAuthenticatedSession(res!.user!, accessToken);
      return AuthActionResult.signedIn;
    }
    return AuthActionResult.failed;
  }

  static Future<void> _finalizeAuthenticatedSession(supa.User user, String accessToken) async {
    authNoticeNotifier.value = null;
    tokenNotifier.value = accessToken;
    await SecureStorageService.write(_secureTokenKey, accessToken);
    await _loadCachedUserOrSupabase(user);
    SyncManager.syncAll();
  }

  static Future<bool> verifyEmailOtpAndSignIn({
    required String email,
    required String code,
    required supa.OtpType type,
    String? newPassword,
  }) async {
    // Validate new password BEFORE consuming the single-use recovery OTP.
    if (type == supa.OtpType.recovery && newPassword != null && newPassword.isNotEmpty) {
      SupabaseService.validatePassword(newPassword);
    }
    final res = await SupabaseService.verifyEmailOtp(
      email: email,
      token: code,
      type: type,
    );
    final user = res?.user;
    final accessToken = res?.session?.accessToken;
    if (user == null || accessToken == null || accessToken.isEmpty) {
      return false;
    }
    if (type == supa.OtpType.recovery && newPassword != null && newPassword.isNotEmpty) {
      await SupabaseService.updatePassword(newPassword);
    }
    await _finalizeAuthenticatedSession(user, accessToken);
    return true;
  }

  static Future<void> resendSignupOtp(String email, {String? captchaToken}) =>
      SupabaseService.resendSignupOtp(email, captchaToken: captchaToken);

  static Future<void> sendPasswordResetOtp(String email, {String? captchaToken}) =>
      SupabaseService.sendPasswordResetOtp(email, captchaToken: captchaToken);

  static Future<bool> loginWithGoogle([String? idToken]) async {
    final res = await SupabaseService.signInWithGoogle();
    if (res?.user != null) {
      final accessToken = res?.session?.accessToken;
      if (accessToken == null || accessToken.isEmpty) {
        authNoticeNotifier.value = 'Please confirm your email before signing in.';
        return false;
      }
      authNoticeNotifier.value = null;
      tokenNotifier.value = accessToken;
      await SecureStorageService.write(_secureTokenKey, accessToken);
      await _loadCachedUserOrSupabase(res!.user!);
      SyncManager.syncAll();
      return true;
    }
    return false;
  }

  static Future<void> loginAsGuest() async {
    final prevUserId = currentUser?.id;
    final guest = AuthUser.guest();
    authNotifier.value = guest;
    tokenNotifier.value = null;
    pendingGuestImportCountNotifier.value = 0;
    await SecureStorageService.delete(_secureTokenKey);
    await SecureStorageService.delete(_secureRefreshKey);
    if (_box.isOpen) {
      await _box.delete('access_token');
      await _box.put('user_profile', guest.toJson());
    }
    await PlaylistManager.clearAccountPlaylistsOnLogout(prevUserId, preserveBoxOnDisk: true);
  }

  static Future<void> logout() async {
    final prevUserId = currentUser?.id;
    bool syncSucceeded = false;
    if (prevUserId != null && prevUserId.isNotEmpty && prevUserId != 'guest') {
      try {
        await SyncManager.syncAll().timeout(const Duration(seconds: 4));
        syncSucceeded = SyncManager.syncStatusNotifier.value == SyncStatus.synced;
      } catch (e) {
        AppLogger.debug('AuthManager', 'Pre-logout sync flush notice: $e');
      }
    }
    await loginAsGuest();
    if (prevUserId != null && prevUserId.isNotEmpty && prevUserId != 'guest') {
      await _clearSessionData(
        includePending: syncSucceeded,
        prevUserId: prevUserId,
      );
    }
    await SupabaseService.signOut();
  }

  static Future<void> _clearSessionData({
    required bool includePending,
    String? prevUserId,
  }) async {
    // Preserve unsynced likes in a per-user backup box when pre-logout sync fails.
    if (!includePending &&
        prevUserId != null &&
        prevUserId.isNotEmpty &&
        prevUserId != 'guest' &&
        Hive.isBoxOpen('favorite_songs')) {
      try {
        final favBox = Hive.box('favorite_songs');
        if (favBox.isNotEmpty) {
          final backup = await Hive.openBox('offline_likes_backup_$prevUserId');
          await backup.putAll(favBox.toMap());
        }
      } catch (e) {
        AppLogger.debug('AuthManager', 'Offline likes backup notice: $e');
      }
    }
    final boxesToClear = includePending
        ? const [
            'favorite_songs',
            'history_box',
            'pending_history_box',
            'history_sessions_box',
          ]
        : const [
            'favorite_songs',
            'history_box',
            'history_sessions_box',
          ];
    for (final boxName in boxesToClear) {
      try {
        if (Hive.isBoxOpen(boxName)) {
          await Hive.box(boxName).clear();
        }
      } catch (e) {
        AppLogger.debug('AuthManager', 'Session clear ($boxName) notice: $e');
      }
    }
    FavoritesManager.favoritesNotifier.value = const [];
    HistoryManager.historyEntriesNotifier.value = const [];
    HistoryManager.historyNotifier.value = const [];
    HistoryManager.historySessionsNotifier.value = const [];
  }

  static Future<void> _restoreOfflineLikesBackup(String userId) async {
    final boxName = 'offline_likes_backup_$userId';
    try {
      final exists = await Hive.boxExists(boxName);
      if (!exists) return;
      final backup = await Hive.openBox(boxName);
      if (backup.isNotEmpty && Hive.isBoxOpen('favorite_songs')) {
        final favBox = Hive.box('favorite_songs');
        for (final key in backup.keys) {
          if (!favBox.containsKey(key)) {
            await favBox.put(key, backup.get(key));
          }
        }
        await backup.clear();
        await FavoritesManager.init();
      }
    } catch (e) {
      AppLogger.debug('AuthManager', 'Offline likes restore notice: $e');
    }
  }

  /// Revokes all active sessions across devices on both FastAPI backend and Supabase.
  static Future<bool> logoutEverywhere() async {
    bool allRevoked = true;
    final currentToken = token;
    if (currentToken != null && currentToken.isNotEmpty) {
      try {
        final res = await http.post(
          Uri.parse('${AppConfig.backendUrl}/api/auth/logout-all'),
          headers: {'Authorization': 'Bearer $currentToken'},
        ).timeout(const Duration(seconds: 5));
        if (res.statusCode < 200 || res.statusCode >= 300) {
          allRevoked = false;
          AppLogger.warn('AuthManager', 'Backend logout-all returned HTTP ${res.statusCode}');
        }
      } catch (e, st) {
        allRevoked = false;
        AppLogger.recordError(e, st, context: 'AuthManager.logoutEverywhere');
      }
    }
    final prevUserId = currentUser?.id;
    await loginAsGuest();
    await _clearSessionData(
      includePending: false,
      prevUserId: prevUserId,
    );
    try {
      await SupabaseService.signOut(global: true);
    } catch (e, st) {
      allRevoked = false;
      AppLogger.recordError(e, st, context: 'AuthManager.logoutEverywhere (Supabase)');
    }
    return allRevoked;
  }

  /// Silently refreshes authentication token via Supabase or backend /api/auth/refresh,
  /// deduplicating concurrent callers so rotating refresh tokens are never replayed.
  static Future<String?> silentRefresh() {
    final existing = _inFlightRefresh;
    if (existing != null) return existing;
    final future = _silentRefreshImpl().whenComplete(() {
      _inFlightRefresh = null;
    });
    _inFlightRefresh = future;
    return future;
  }

  static Future<String?> _silentRefreshImpl() async {
    // 1. Try Supabase session refresh if configured and active
    try {
      if (SupabaseService.client != null) {
        final res = await SupabaseService.client!.auth.refreshSession();
        final newToken = res.session?.accessToken;
        if (newToken != null && newToken.isNotEmpty) {
          tokenNotifier.value = newToken;
          await SecureStorageService.write(_secureTokenKey, newToken);
          debugPrint('[AuthManager] Silent token refresh succeeded via Supabase');
          return newToken;
        }
      }
    } catch (e) {
      debugPrint('[AuthManager] Supabase silentRefresh notice: $e');
    }

    // 2. Fallback: Call backend /api/auth/refresh with dedicated rotating refresh token
    final refreshToken = await SecureStorageService.read(_secureRefreshKey);
    if (refreshToken != null && refreshToken.isNotEmpty) {
      try {
        final uri = Uri.parse('${AppConfig.backendUrl}/api/auth/refresh');
        final response = await http.post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({'refresh_token': refreshToken}),
        ).timeout(const Duration(seconds: 6));

        if (response.statusCode == 200) {
          final data = jsonDecode(response.body);
          final newToken = data['access_token']?.toString();
          final newRefresh = data['refresh_token']?.toString();
          if (newToken != null && newToken.isNotEmpty) {
            tokenNotifier.value = newToken;
            await SecureStorageService.write(_secureTokenKey, newToken);
            if (newRefresh != null && newRefresh.isNotEmpty) {
              await SecureStorageService.write(_secureRefreshKey, newRefresh);
            }
            debugPrint('[AuthManager] Silent token refresh succeeded via backend /auth/refresh');
            return newToken;
          }
        } else if (response.statusCode == 401) {
          await SecureStorageService.delete(_secureRefreshKey);
        }
      } catch (e) {
        debugPrint('[AuthManager] Backend silentRefresh notice: $e');
      }
    }
    return null;
  }

  static Future<bool> updateLanguagePreferences(List<String> languages) async {
    final current = currentUser;
    if (current != null) {
      final updated = AuthUser(
        id: current.id,
        username: current.username,
        email: current.email,
        avatarUrl: current.avatarUrl,
        preferredLanguages: languages,
        favoriteArtists: current.favoriteArtists,
        isGuest: current.isGuest,
      );
      authNotifier.value = updated;
      await _box.put('user_profile', updated.toJson());

      // Keep SettingsManager notifier and storage in complete sync
      SettingsManager.languagesNotifier.value = List<String>.from(languages);
      try {
        if (Hive.isBoxOpen(SettingsManager.boxName)) {
          await Hive.box(SettingsManager.boxName).put('languages', languages);
        }
      } catch (e, st) {
        AppLogger.recordError(e, st, context: 'AuthManager.updateLanguagePreferences (Hive)');
      }

      if (isLoggedIn) {
        await SupabaseService.saveUserTaste(
          languages: languages,
          artistNames: current.favoriteArtists,
        );
      }
    }
    return true;
  }

  static Future<bool> updateArtistPreferences(List<String> artists) async {
    final current = currentUser;
    if (current != null) {
      final updated = AuthUser(
        id: current.id,
        username: current.username,
        email: current.email,
        avatarUrl: current.avatarUrl,
        preferredLanguages: current.preferredLanguages,
        favoriteArtists: artists,
        isGuest: current.isGuest,
      );
      authNotifier.value = updated;
      await _box.put('user_profile', updated.toJson());

      if (isLoggedIn) {
        await SupabaseService.saveUserTaste(
          languages: current.preferredLanguages,
          artistNames: artists,
        );
      }
    }
    return true;
  }
}
