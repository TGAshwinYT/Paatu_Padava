/// Master Services Barrier for Paatu Padava Mobile.
/// Provides categorized exports across Remote Sources, Local Persistence, Platform Audio, and Core Utilities.
library;

export '../data/datasources/remote_datasources.dart';
export '../data/datasources/local_datasources.dart';
export '../platform/audio_platform.dart';
export '../platform/sync_platform.dart';

// Core domain services and utilities
export 'platform/app_logger.dart';
export 'platform/artist_sanitizer.dart';
export 'auth/auth_manager.dart';
export 'storage/collaborative_playlist_service.dart';
export 'network/connectivity_service.dart';
export 'network/des_decrypt.dart';
export 'platform/error_handler.dart';
export 'search/fuzzy_search_service.dart';
export 'audio/queue_cooldown_manager.dart';
export 'audio/radio_engine.dart';
export 'platform/recap_service.dart';
export 'search/search_service.dart';
export 'storage/sync_manager.dart';
