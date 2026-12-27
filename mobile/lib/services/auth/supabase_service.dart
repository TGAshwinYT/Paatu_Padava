import 'dart:async';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:google_sign_in/google_sign_in.dart';
import '../../domain/models/song.dart';
import '../platform/app_logger.dart';
import 'desktop_oauth_helper.dart';
import 'secure_storage_service.dart';
import 'package:hive/hive.dart';

class SupabaseService {
  // Raw credentials injected via --dart-define in CI/CD or local runs
  static const String _envUrl = String.fromEnvironment('SUPABASE_URL');
  static const String _envAnonKey = String.fromEnvironment('SUPABASE_ANON_KEY');

  static String _cleanSecret(String raw) {
    var s = raw.trim();
    if ((s.startsWith('"') && s.endsWith('"')) || (s.startsWith("'") && s.endsWith("'"))) {
      s = s.substring(1, s.length - 1).trim();
    }
    while (s.endsWith('/')) {
      s = s.substring(0, s.length - 1).trim();
    }
    return s;
  }

  static String get supabaseUrl {
    final trimmed = _cleanSecret(_envUrl);
    if (trimmed.isNotEmpty) return trimmed;
    return 'https://placeholder.supabase.co';
  }

  static String get supabaseAnonKey {
    final trimmed = _cleanSecret(_envAnonKey);
    if (trimmed.isNotEmpty) return trimmed;
    return 'placeholder-anon-key';
  }

  /// Whether valid live Supabase credentials were provided
  static bool get isConfigured {
    final uri = Uri.tryParse(supabaseUrl);
    final hasValidHost = uri != null &&
        uri.hasScheme &&
        uri.host.isNotEmpty &&
        !supabaseUrl.contains('placeholder');
    final hasValidKey = supabaseAnonKey.isNotEmpty &&
        !supabaseAnonKey.contains('placeholder');
    return hasValidHost && hasValidKey;
  }

  static bool _isInitialized = false;
  static bool get isInitialized => _isInitialized;

  static String? _initError;
  static String? get initError => _initError;

  static SupabaseClient? get client {
    if (!_isInitialized) return null;
    try {
      return Supabase.instance.client;
    } catch (e) {
      AppLogger.log('SupabaseService', 'Client instance access notice: $e');
      return null;
    }
  }

  /// Current authenticated Supabase user
  static User? get currentUser => client?.auth.currentUser;

  /// Stream of Supabase authentication state changes
  static Stream<AuthState>? get authStateChanges => client?.auth.onAuthStateChange;

  /// Validates readiness before attempting any remote auth call,
  /// hiding internal configuration details from end users.
  static void ensureReady() {
    if (!isConfigured || !_isInitialized || client == null) {
      throw 'Account sync is unavailable right now.';
    }
  }

  static Future<void> init() async {
    _initError = null;
    if (!isConfigured) {
      debugPrint('[SupabaseService] Offline Mode: Supabase credentials not configured ($supabaseUrl).');
      _isInitialized = false;
      return;
    }

    try {
      await Supabase.initialize(
        url: supabaseUrl,
        anonKey: supabaseAnonKey,
        authOptions: FlutterAuthClientOptions(
          localStorage: SecureSupabaseLocalStorage(),
          authFlowType: AuthFlowType.pkce,
        ),
        debug: kDebugMode,
      );
      _isInitialized = true;
      debugPrint('[SupabaseService] Initialized successfully with $supabaseUrl');
    } catch (e) {
      _initError = e.toString().replaceAll('Exception:', '').trim();
      debugPrint('[SupabaseService] Init error (running in offline/resilient mode): $e');
      _isInitialized = false;
    }
  }

  /// Sign Up with Email and Password
  /// Retries transient TLS/socket drops (common on mobile data) up to 2 times.
  static Future<T> _withTransientAuthRetry<T>(Future<T> Function() action) async {
    const delays = [Duration(milliseconds: 400), Duration(milliseconds: 900)];
    for (int attempt = 0; ; attempt++) {
      try {
        return await action();
      } catch (e) {
        final msg = e.toString().toLowerCase();
        final isTransient = e is AuthRetryableFetchException ||
            e is HandshakeException ||
            e is SocketException ||
            e is TimeoutException ||
            msg.contains('handshake') ||
            msg.contains('connection terminated') ||
            msg.contains('connection reset');
        if (!isTransient || attempt >= delays.length) rethrow;
        await Future.delayed(delays[attempt]);
      }
    }
  }

  static void validatePassword(String password) {
    if (password.length < 8 ||
        !RegExp(r'[A-Za-z]').hasMatch(password) ||
        !RegExp(r'\d').hasMatch(password)) {
      throw 'Password must be at least 8 characters and include a letter and a number.';
    }
  }

  static String _mapOtpError(Object e, {bool isVerify = false}) {
    final msg = e is AuthException ? e.message.toLowerCase() : e.toString().toLowerCase();
    if (e is AuthRetryableFetchException || msg.contains('handshake')) {
      return 'Unable to reach the verification server. Please try again.';
    }
    if (msg.contains('rate limit') || msg.contains('too many') || msg.contains('security purposes')) {
      return 'Too many attempts. Please wait a minute before trying again.';
    }
    if (isVerify && (msg.contains('expired') || msg.contains('invalid') || msg.contains('token'))) {
      return 'Invalid or expired verification code. Please check the code or request a new one.';
    }
    if (!isVerify && msg.contains('email') && (msg.contains('invalid') || msg.contains('format'))) {
      return 'Please enter a valid email address.';
    }
    return e is AuthException ? e.message : 'Verification failed. Please try again.';
  }

  /// Maps errors specifically without false 422 assumptions
  static Future<AuthResponse?> signUp({
    required String email,
    required String password,
    String? username,
    String? captchaToken,
  }) async {
    ensureReady();
    validatePassword(password);
    final c = client!;

    try {
      final res = await c.auth.signUp(
        email: email.trim(),
        password: password,
        data: username != null ? {'username': username.trim()} : null,
        captchaToken: (captchaToken != null && captchaToken.isNotEmpty) ? captchaToken : null,
      );
      return res;
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (e is AuthRetryableFetchException || msg.contains('handshake')) {
        throw 'Unable to reach the login server. Please try again.';
      }
      if (msg.contains('already registered') || msg.contains('user already exists') || msg.contains('already in use')) {
        throw 'User already registered';
      }
      if (msg.contains('password') && (msg.contains('least') || msg.contains('short') || msg.contains('weak') || msg.contains('character'))) {
        throw 'Password must be at least 8 characters and include a letter and a number.';
      }
      if (msg.contains('email') && (msg.contains('invalid') || msg.contains('valid email') || msg.contains('format'))) {
        throw 'Please enter a valid email address.';
      }
      throw e.message;
    } on SocketException {
      throw 'Unable to connect to the authentication server. Please check your internet connection.';
    } on TimeoutException {
      throw 'Connection timed out. Please try again.';
    } catch (e) {
      final err = e.toString().toLowerCase();
      if (err.contains('socket') || err.contains('network') || err.contains('failed host lookup')) {
        throw 'Unable to connect to the authentication server. Please check your internet connection.';
      }
      if (err.contains('already registered') || err.contains('user already exists')) {
        throw 'User already registered';
      }
      rethrow;
    }
  }

  /// Sign In with Email and Password
  static Future<AuthResponse?> signIn({
    required String email,
    required String password,
    String? captchaToken,
  }) async {
    ensureReady();
    final c = client!;

    try {
      final res = await _withTransientAuthRetry(
        () => c.auth.signInWithPassword(
          email: email.trim(),
          password: password,
          captchaToken: (captchaToken != null && captchaToken.isNotEmpty) ? captchaToken : null,
        ),
      );
      return res;
    } on AuthException catch (e) {
      final msg = e.message.toLowerCase();
      if (msg.contains('email not confirmed') || msg.contains('confirm your email')) {
        throw 'Please verify your email with the 6-digit code before signing in.';
      }
      if (e.statusCode == '400' && (msg.contains('invalid login credentials') || msg.contains('invalid credentials') || msg.contains('invalid email or password'))) {
        throw 'Incorrect email or password. Please verify your credentials.';
      }
      if (e is AuthRetryableFetchException || msg.contains('handshake')) {
        throw 'Unable to reach the login server. Please try again.';
      }
      throw e.message;
    } on SocketException {
      throw 'Unable to connect to the authentication server. Please check your internet connection.';
    } on TimeoutException {
      throw 'Connection timed out. Please try again.';
    } catch (e) {
      final err = e.toString().toLowerCase();
      if (err.contains('socket') || err.contains('network') || err.contains('failed host lookup')) {
        throw 'Unable to connect to the authentication server. Please check your internet connection.';
      }
      rethrow;
    }
  }

  static const String googleWebClientId = String.fromEnvironment(
    'GOOGLE_WEB_CLIENT_ID',
    defaultValue: '',
  );

  /// Native Google Sign-In (or PKCE Loopback OAuth on Desktop)
  static Future<AuthResponse?> signInWithGoogle() async {
    ensureReady();
    final c = client!;
    if (!kIsWeb && (Platform.isWindows || Platform.isLinux || Platform.isMacOS)) {
      return DesktopOAuthHelper.signInWithGoogle(c);
    }
    if (!kIsWeb && Platform.isIOS) {
      await c.auth.signInWithOAuth(
        OAuthProvider.google,
        redirectTo: 'paatupadava://login-callback',
      );
      return null;
    }

    try {
      final googleSignIn = GoogleSignIn(
        serverClientId: googleWebClientId.isNotEmpty ? googleWebClientId : null,
        scopes: ['email', 'profile'],
      );
      final googleUser = await googleSignIn.signIn();
      if (googleUser == null) return null; // User cancelled cleanly

      final googleAuth = await googleUser.authentication;
      final accessToken = googleAuth.accessToken;
      final idToken = googleAuth.idToken;

      if (idToken == null || idToken.isEmpty) {
        throw 'Google Sign-In did not return a valid authentication token. Please use email and password sign-in.';
      }

      final res = await c.auth.signInWithIdToken(
        provider: OAuthProvider.google,
        idToken: idToken,
        accessToken: accessToken,
      );
      return res;
    } on AuthException catch (e) {
      throw e.message;
    } catch (e) {
      debugPrint('[SupabaseService] Google Sign-In error: $e');
      final errStr = e.toString();
      if (errStr.contains('ApiException: 10') ||
          errStr.contains('sign_in_failed') ||
          errStr.contains('DEVELOPER_ERROR') ||
          errStr.contains('PlatformException')) {
        throw 'Google Sign-In is not enabled on this APK or the SHA-1 fingerprint is still registering in Google Cloud. Please sign in with email and password.';
      }
      throw 'Google Sign-In was cancelled or failed. Please try again or use email sign-in.';
    }
  }

  /// Verifies a 6-digit email OTP code for signup confirmation or password recovery.
  static Future<AuthResponse?> verifyEmailOtp({
    required String email,
    required String token,
    required OtpType type,
  }) async {
    ensureReady();
    final cleanToken = token.replaceAll(RegExp(r'\D'), '');
    if (cleanToken.length != 6) {
      throw 'Please enter the 6-digit verification code.';
    }
    try {
      return await client!.auth.verifyOTP(
        email: email.trim(),
        token: cleanToken,
        type: type,
      );
    } on AuthException catch (e) {
      throw _mapOtpError(e, isVerify: true);
    } on SocketException {
      throw 'Unable to connect to the verification server. Please check your internet connection.';
    } on TimeoutException {
      throw 'Connection timed out. Please try again.';
    }
  }

  /// Resends the 6-digit signup verification code to [email].
  static Future<void> resendSignupOtp(String email, {String? captchaToken}) async {
    ensureReady();
    try {
      await client!.auth.resend(
        type: OtpType.signup,
        email: email.trim(),
        captchaToken: (captchaToken != null && captchaToken.isNotEmpty) ? captchaToken : null,
      );
    } on AuthException catch (e) {
      throw _mapOtpError(e);
    } on SocketException {
      throw 'Unable to connect to the verification server. Please check your internet connection.';
    } on TimeoutException {
      throw 'Connection timed out. Please try again.';
    }
  }

  /// Sends a 6-digit password recovery code to [email].
  static Future<void> sendPasswordResetOtp(String email, {String? captchaToken}) async {
    ensureReady();
    try {
      await client!.auth.resetPasswordForEmail(
        email.trim(),
        captchaToken: (captchaToken != null && captchaToken.isNotEmpty) ? captchaToken : null,
      );
    } on AuthException catch (e) {
      throw _mapOtpError(e);
    } on SocketException {
      throw 'Unable to connect to the verification server. Please check your internet connection.';
    } on TimeoutException {
      throw 'Connection timed out. Please try again.';
    }
  }

  /// Updates the signed-in user's password after verifying a recovery OTP.
  static Future<UserResponse> updatePassword(String newPassword) async {
    ensureReady();
    validatePassword(newPassword);
    try {
      return await client!.auth.updateUser(
        UserAttributes(password: newPassword),
      );
    } on AuthException catch (e) {
      throw _mapOtpError(e);
    } on SocketException {
      throw 'Unable to connect to the verification server. Please check your internet connection.';
    } on TimeoutException {
      throw 'Connection timed out. Please try again.';
    }
  }

  /// Sign Out
  static Future<void> signOut({bool global = false}) async {
    try {
      final c = client;
      if (c != null) {
        await c.auth.signOut(
          scope: global ? SignOutScope.global : SignOutScope.local,
        );
      }
      if (!kIsWeb && (Platform.isAndroid || Platform.isIOS)) {
        final googleSignIn = GoogleSignIn();
        if (await googleSignIn.isSignedIn()) {
          await googleSignIn.signOut();
        }
      }
    } catch (e, stack) {
      AppLogger.recordError(e, stack, context: 'SupabaseService.signOut');
    }
  }


  static Future<List<String>> fetchUserPreferences([String? userId]) async {
    final c = client;
    final user = currentUser;
    if (c == null || user == null) return [];
    final targetId = (userId != null && userId.isNotEmpty && userId != 'guest') ? userId : user.id;

    try {
      final data = await c
          .from('profiles')
          .select('preferred_languages')
          .eq('id', targetId)
          .maybeSingle();

      if (data != null && data['preferred_languages'] != null) {
        final raw = data['preferred_languages'];
        if (raw is List) {
          return raw.map((e) => e.toString().trim()).toList();
        }
      }
    } catch (e) {
      debugPrint('[SupabaseService] fetchUserPreferences error: $e');
    }
    return [];
  }


  static Future<List<Map<String, dynamic>>> fetchFavoriteArtists([String? userId]) async {
    final c = client;
    final user = currentUser;
    if (c == null || user == null) return [];
    final targetId = (userId != null && userId.isNotEmpty && userId != 'guest') ? userId : user.id;

    try {
      final List<dynamic> data = await c
          .from('user_favorite_artists')
          .select('artist_name, artist_image_url')
          .eq('user_id', targetId)
          .order('created_at', ascending: false);

      return data.map((item) => Map<String, dynamic>.from(item as Map)).toList();
    } catch (e) {
      debugPrint('[SupabaseService] fetchFavoriteArtists error: $e');
    }
    return [];
  }


  static Future<void> saveUserFavoriteArtists({
    String? userId,
    required List<Map<String, String>> artists,
  }) async {
    final c = client;
    final user = currentUser;
    final targetId = (userId != null && userId.isNotEmpty && userId != 'guest') ? userId : user?.id;
    if (targetId == null || targetId.isEmpty) return;

    try {
      final rows = artists.map((a) => {
        'user_id': targetId,
        'artist_name': a['name'] ?? '',
        'artist_image_url': a['image'] ?? '',
      }).where((r) => (r['artist_name'] as String).isNotEmpty).toList();

      if (rows.isNotEmpty) {
        await c!.from('user_favorite_artists').upsert(
          rows,
          onConflict: 'user_id, artist_name',
        );
      }
    } catch (e) {
      debugPrint('[SupabaseService] saveUserFavoriteArtists error: $e');
    }
  }


  static Future<void> saveUserTaste({
    String? userId,
    required List<String> languages,
    required List<String> artistNames,
  }) async {
    final c = client;
    final user = currentUser;
    final targetId = (userId != null && userId.isNotEmpty && userId != 'guest') ? userId : user?.id;
    if (targetId == null || targetId.isEmpty) return;

    try {
      if (c == null) throw Exception('Supabase offline');
      // 1. Upsert profile preferences
      await c.from('profiles').upsert({
        'id': targetId,
        'email': user?.email ?? '',
        'preferred_languages': languages,
      });

      // 2. Sync favorite artists into user_favorite_artists (delete removed, upsert current)
      await c.from('user_favorite_artists').delete().eq('user_id', targetId);
      if (artistNames.isNotEmpty) {
        final artistRows = artistNames
            .map((name) => {'user_id': targetId, 'artist_name': name})
            .toList();
        await c.from('user_favorite_artists').upsert(
          artistRows,
          onConflict: 'user_id, artist_name',
        );
      }
    } catch (e) {
      debugPrint('[SupabaseService] saveUserTaste offline notice: $e');
      try {
        if (Hive.isBoxOpen('auth_box')) {
          await Hive.box('auth_box').put('pending_user_taste', {
            'user_id': targetId,
            'languages': languages,
            'artists': artistNames,
          });
        }
      } catch (e) {
      AppLogger.debug('SupabaseService', 'Handled exception: $e');
    }
      return;
    }
    try {
      if (Hive.isBoxOpen('auth_box')) {
        await Hive.box('auth_box').delete('pending_user_taste');
      }
    } catch (e) {
      AppLogger.debug('SupabaseService', 'Handled exception: $e');
    }
  }

  static Future<void> syncPendingUserTaste() async {
    try {
      if (!Hive.isBoxOpen('auth_box')) return;
      final p = Hive.box('auth_box').get('pending_user_taste');
      if (p is Map) {
        final m = Map<String, dynamic>.from(p);
        final ownerId = m['user_id']?.toString();
        final activeId = currentUser?.id;
        if (activeId == null || (ownerId != null && ownerId.isNotEmpty && ownerId != activeId)) {
          return;
        }
        final langs = (m['languages'] as List?)?.map((e) => e.toString()).toList() ?? [];
        final artists = (m['artists'] as List?)?.map((e) => e.toString()).toList() ?? [];
        if (langs.isNotEmpty || artists.isNotEmpty) {
          await saveUserTaste(
            userId: activeId,
            languages: langs,
            artistNames: artists,
          );
        }
      }
    } catch (e) {
      AppLogger.debug('SupabaseService', 'Handled exception: $e');
    }
  }


  static Future<void> recordUserHistory(String? userId, Song song) async {
    final c = client;
    final user = currentUser;
    final targetId = (userId != null && userId.isNotEmpty && userId != 'guest') ? userId : user?.id;
    if (targetId == null || targetId.isEmpty) return;

    try {
      await c!.from('user_history').insert({
        'user_id': targetId,
        'song_id': song.id,
        'title': song.title,
        'artist': song.artist,
        'cover_url': song.coverUrl,
        'source': song.source,
        'played_at': DateTime.now().toIso8601String(),
      });
    } catch (e) {
      debugPrint('[SupabaseService] recordUserHistory error: $e');
      rethrow;
    }
  }
}
