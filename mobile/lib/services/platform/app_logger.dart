import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

enum LogLevel { debug, info, warn, error }

/// Lightweight rolling file logger + bounded in-memory ring buffer for diagnosing
/// crashes, playback lifecycle, and stream resolution on client devices.
class AppLogger {
  static const String _logFileName = 'paatu_app_log.txt';
  static const int _maxFileSizeBytes = 512 * 1024; // 512 KB cap
  static const int _maxRecentEntries = 250;

  static File? _logFile;
  static Directory? _baseDir;
  static IOSink? _sink;
  static int _approxBytesWritten = 0;
  static Timer? _flushTimer;
  static StreamController<({String text, bool flushNow})> _queue =
      StreamController<({String text, bool flushNow})>();
  static StreamSubscription<void>? _queueSub;
  static final ListQueue<String> _recentEntries = ListQueue<String>(_maxRecentEntries);
  static bool _initialized = false;

  /// Closes flush timer and log file sink
  static Future<void> dispose() async {
    _flushTimer?.cancel();
    _flushTimer = null;
    await _queueSub?.cancel();
    _queueSub = null;
    if (!_queue.isClosed) {
      await _queue.close();
    }
    try {
      await _sink?.flush();
      await _sink?.close();
    } catch (_) {}
    _sink = null;
    _logFile = null;
    _baseDir = null;
    _initialized = false;
  }

  /// Returns a snapshot of the bounded in-memory runtime trace ring buffer.
  static List<String> get recentRuntimeTrace => List<String>.unmodifiable(_recentEntries);
  static final List<String> _preInitBuffer = [];

  static Future<Directory> _resolveBaseDir() async {
    if (_baseDir != null) return _baseDir!;
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      _baseDir = await getApplicationSupportDirectory();
    } else {
      _baseDir = await getApplicationDocumentsDirectory();
    }
    return _baseDir!;
  }

  /// Initialize file sink and background sequential processor
  static Future<void> init({Directory? baseDir}) async {
    if (baseDir != null) _baseDir ??= baseDir;
    if (_initialized) return;
    try {
      final dir = await _resolveBaseDir();
      _logFile = File('${dir.path}/$_logFileName');
      if (!await _logFile!.exists()) {
        await _logFile!.create(recursive: true);
      } else {
        _approxBytesWritten = await _logFile!.length();
      }
      _sink = _logFile!.openWrite(mode: FileMode.append);
      _flushTimer = Timer.periodic(const Duration(seconds: 5), (_) {
        _sink?.flush();
      });
      _initialized = true;

      // Drain queue sequentially via asyncMap to guarantee strict FIFO ordering without concurrent write races
      _queue = StreamController<({String text, bool flushNow})>();
      _queueSub = _queue.stream.asyncMap((item) async {
        await _writeToFile(item.text, flushNow: item.flushNow);
      }).listen((_) {});

      // Flush messages logged prior to initialization
      for (final buffered in _preInitBuffer) {
        _queue.add((text: buffered, flushNow: false));
      }
      _preInitBuffer.clear();

      log('AppLogger', 'Logger initialized successfully. Platform: ${Platform.operatingSystem}');
    } catch (e) {
      debugPrint('[AppLogger] Initialization error: $e');
    }
  }

  /// Logs a structured message with ISO-8601 timestamp, log level, and component tag.
  /// Always records [info], [warn], and [error] in the in-memory ring buffer so release
  /// diagnostics include stream/proxy breadcrumbs without extra disk I/O.
  static void log(String tag, String message, {LogLevel level = LogLevel.info}) {
    final timestamp = DateTime.now().toIso8601String();
    final levelStr = level.name.toUpperCase();
    final entry = '[$timestamp] [$levelStr] [$tag] $message\n';

    if (level.index >= LogLevel.info.index) {
      _recentEntries.addLast(entry);
      while (_recentEntries.length > _maxRecentEntries) {
        _recentEntries.removeFirst();
      }
    }

    // In release mode, gate file logging to warn and error only to conserve disk I/O and battery
    if (kReleaseMode && level.index < LogLevel.warn.index) {
      return;
    }

    if (!kReleaseMode) {
      debugPrint(entry.trim());
    }

    final shouldFlush = level.index >= LogLevel.warn.index;
    if (_initialized) {
      _queue.add((text: entry, flushNow: shouldFlush));
    } else if (_preInitBuffer.length < 500) {
      _preInitBuffer.add(entry);
    }
  }

  static void debug(String tag, String message) => log(tag, message, level: LogLevel.debug);
  static void info(String tag, String message) => log(tag, message, level: LogLevel.info);
  static void warn(String tag, String message) => log(tag, message, level: LogLevel.warn);

  /// Records an uncaught exception or fatal error with full stack trace
  static void recordError(dynamic error, StackTrace? stackTrace, {String? context}) {
    final ctx = context != null ? ' ($context)' : '';
    final entry = 'ERROR$ctx: $error\n${stackTrace ?? StackTrace.current}\n';
    log('CRASH/FATAL', entry, level: LogLevel.error);
  }

  /// Appends message to buffered sink and rolls log if file exceeds size cap
  static Future<void> _writeToFile(String text, {bool flushNow = false}) async {
    try {
      if (_sink == null) return;
      _sink!.write(text);
      _approxBytesWritten += text.length;
      if (flushNow) {
        await _sink!.flush();
      }

      if (_approxBytesWritten > _maxFileSizeBytes) {
        await _sink!.flush();
        await _sink!.close();
        _sink = null;

        if (await _logFile!.exists()) {
          final content = await _logFile!.readAsString();
          final lines = content.split('\n');
          final halfLines = lines.sublist((lines.length / 2).floor());
          await _logFile!.writeAsString('--- LOG ROLLED ---\n${halfLines.join('\n')}\n', mode: FileMode.write);
          _approxBytesWritten = await _logFile!.length();
        }
        _sink = _logFile!.openWrite(mode: FileMode.append);
      }
    } catch (e) {
      debugPrint('[AppLogger] Write failure: $e');
    }
  }

  /// Retrieves persisted error/warn log + recent in-memory runtime trace for in-app viewing or export.
  static Future<String> getLogContent() async {
    final buf = StringBuffer();
    try {
      await _sink?.flush();
    } catch (_) {}

    if (_recentEntries.isNotEmpty) {
      buf.writeln('--- RECENT RUNTIME TRACE (LAST ${_recentEntries.length} EVENTS) ---');
      for (final line in _recentEntries) {
        buf.write(line);
      }
      buf.writeln();
    }

    try {
      if (_logFile == null) {
        final dir = await _resolveBaseDir();
        _logFile = File('${dir.path}/$_logFileName');
      }
      if (await _logFile!.exists()) {
        final raw = (await _logFile!.readAsString()).replaceAll('\x00', '');
        if (raw.trim().isNotEmpty) {
          buf.writeln('--- PERSISTED LOG FILE ---');
          buf.write(raw);
        }
      }
    } catch (e) {
      buf.writeln('Failed to read persisted logs: $e');
    }

    final result = buf.toString().trim();
    return result.isEmpty ? 'No log entries recorded yet.' : result;
  }

  /// Clears the log file and in-memory ring buffer
  static Future<void> clearLog() async {
    _recentEntries.clear();
    try {
      if (_logFile != null && await _logFile!.exists()) {
        await _sink?.flush();
        await _sink?.close();
        _sink = null;
        final header = '--- LOG CLEARED AT ${DateTime.now().toIso8601String()} ---\n';
        await _logFile!.writeAsString(header, mode: FileMode.write);
        _approxBytesWritten = header.length;
        _sink = _logFile!.openWrite(mode: FileMode.append);
      }
    } catch (e) {
      debugPrint('[AppLogger] Clear log error: $e');
    }
  }

  /// Gets the absolute path of the log file for sharing
  static String? get logFilePath => _logFile?.path;
}
