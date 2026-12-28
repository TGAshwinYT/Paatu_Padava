/// Centralized Application Configuration & Build-Time Environment Defines
class AppConfig {
  /// Base URL for the Paatu Padava FastAPI backend on Hugging Face Spaces.
  /// Overridable at build time via `--dart-define=BACKEND_URL=https://...`
  static const String backendUrl = String.fromEnvironment(
    'BACKEND_URL',
    defaultValue: 'https://tgashwinyt-paatu-padava.hf.space',
  );

  /// Optional slim Vercel update-check API base URL (tried first, falls back to [backendUrl]).
  /// Set at build time via `--dart-define=VERCEL_UPDATE_BASE_URL=https://...`
  static const String vercelUpdateBaseUrl = String.fromEnvironment(
    'VERCEL_UPDATE_BASE_URL',
    defaultValue: '',
  );

  /// App Version String
  static const String appVersion = String.fromEnvironment(
    'APP_VERSION',
    defaultValue: '2.5.0',
  );

  /// Enable Google Sign In
  static const bool enableGoogleSignIn = bool.fromEnvironment(
    'ENABLE_GOOGLE_SIGN_IN',
    defaultValue: false,
  );

  /// Optional build-time override for Spotify Client ID (empty by default for security)
  static const String spotifyClientId = String.fromEnvironment(
    'SPOTIFY_CLIENT_ID',
    defaultValue: '',
  );
}
