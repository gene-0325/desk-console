import 'dart:async';
import 'dart:collection';
import 'dart:io';
import 'dart:typed_data' show BytesBuilder;

import 'package:flutter/foundation.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';

/// HTTP GET result returned by an [IconHttpFetcher].
@immutable
class IconHttpResponse {
  const IconHttpResponse({
    required this.statusCode,
    this.bytes,
  });

  final int statusCode;
  final Uint8List? bytes;
}

/// Injectable HTTP GET signature for [IconCacheService] unit/widget tests.
typedef IconHttpFetcher = Future<IconHttpResponse> Function(
  Uri uri, {
  required Map<String, String> headers,
  required Duration timeout,
});

/// Secure LAN icon downloader and dual-layer cache (Protocol v0.7, §9.6).
///
/// Cache layers (keyed by immutable validated `icon_image` filename):
/// 1. In-memory LRU cache (default 64 entries) to avoid redundant disk I/O and
///    prevent frame flicker across widget rebuilds.
/// 2. Local temporary disk cache under `Directory.systemTemp/desk_console_icons`
///    (or an injected custom [Directory]) so icons persist across reconnects and
///    app restarts without re-downloading.
///
/// Security & reliability guarantees:
/// - Re-validates every filename against `^icon_[a-f0-9]{16}\.(png|jpg|webp)$`
///   before touching disk or issuing HTTP requests.
/// - Attaches `Authorization: Bearer <token>` on LAN HTTP GET requests and
///   **never logs the token**.
/// - Deduplicates concurrent in-flight requests for the same filename.
/// - Enforces request timeout protection (default 5 seconds) and returns `null`
///   safely on 404, 401, non-200 status, timeout, or network/IO errors.
class IconCacheService {
  IconCacheService({
    IconHttpFetcher? httpFetcher,
    Directory? cacheDirectory,
    this.maxMemoryEntries = defaultMaxMemoryEntries,
    this.requestTimeout = defaultRequestTimeout,
    this.maxDownloadBytes = defaultMaxDownloadBytes,
  })  : _httpFetcher = httpFetcher,
        _cacheDirectory = cacheDirectory ?? _defaultCacheDirectory();

  static const int defaultMaxMemoryEntries = 64;
  static const Duration defaultRequestTimeout = Duration(seconds: 5);
  static const int defaultMaxDownloadBytes = 1024 * 1024; // 1 MiB defensive cap
  static const String defaultCacheFolderName = 'desk_console_icons';

  final IconHttpFetcher? _httpFetcher;
  final Directory _cacheDirectory;
  final int maxMemoryEntries;
  final Duration requestTimeout;
  final int maxDownloadBytes;

  final LinkedHashMap<String, Uint8List> _memoryCache =
      LinkedHashMap<String, Uint8List>();
  final Map<String, Future<Uint8List?>> _inFlight =
      <String, Future<Uint8List?>>{};

  /// Active local disk cache directory.
  Directory get cacheDirectory => _cacheDirectory;

  /// Number of entries currently stored in the in-memory LRU cache.
  int get memoryCacheLength => _memoryCache.length;

  /// Returns whether [filename] strictly conforms to Protocol v0.7 naming.
  static bool isValidFilename(String? filename) =>
      ConsoleButton.normalizeIconImage(filename) != null;

  /// Builds the LAN icon download URI `http://<host>:<port>/icons/<filename>`,
  /// returning `null` if [filename] or host/port is invalid.
  static Uri? buildIconUri({
    required String host,
    required int port,
    required String? filename,
  }) {
    final safeName = ConsoleButton.normalizeIconImage(filename);
    if (safeName == null) {
      return null;
    }
    final normalizedHost = host.trim();
    if (ConnectionConfig.validateHost(normalizedHost) != null ||
        ConnectionConfig.validatePort(port) != null) {
      return null;
    }
    return Uri(
      scheme: 'http',
      host: normalizedHost,
      port: port,
      path: '${ConnectionConfig.iconsPathPrefix}/$safeName',
    );
  }

  /// Synchronous in-memory LRU lookup to render cached icons with zero flicker.
  Uint8List? getFromMemory(String? filename) {
    final safeName = ConsoleButton.normalizeIconImage(filename);
    if (safeName == null) {
      return null;
    }
    return _touchMemory(safeName);
  }

  /// Loads icon bytes for [filename] using [config]'s host, port, and token.
  ///
  /// Returns `null` safely if [filename] or [config] is invalid, or on any
  /// non-200 HTTP response, timeout, or network/IO failure.
  Future<Uint8List?> getIconBytes(
    String? filename, {
    required ConnectionConfig config,
  }) {
    return getIconBytesForEndpoint(
      filename,
      host: config.normalizedHost,
      port: config.port,
      token: config.normalizedToken,
    );
  }

  /// Loads icon bytes for [filename] from memory cache, disk cache, or LAN
  /// HTTP GET `http://<host>:<port>/icons/<filename>` with Bearer auth.
  Future<Uint8List?> getIconBytesForEndpoint(
    String? filename, {
    required String host,
    required int port,
    required String token,
  }) async {
    final safeName = ConsoleButton.normalizeIconImage(filename);
    if (safeName == null) {
      return null;
    }

    // Layer 1: In-memory LRU cache hit.
    final memHit = _touchMemory(safeName);
    if (memHit != null) {
      return memHit;
    }

    // Deduplicate concurrent loads for the same immutable icon filename.
    final existing = _inFlight[safeName];
    if (existing != null) {
      return existing;
    }

    final future = _loadFromDiskOrNetwork(
      safeName,
      host: host,
      port: port,
      token: token,
    );
    _inFlight[safeName] = future;
    try {
      return await future;
    } finally {
      if (identical(_inFlight[safeName], future)) {
        _inFlight.remove(safeName);
      }
    }
  }

  /// Clears only the in-memory LRU cache (leaves disk cache intact).
  void clearMemoryCache() {
    _memoryCache.clear();
  }

  Future<Uint8List?> _loadFromDiskOrNetwork(
    String safeName, {
    required String host,
    required int port,
    required String token,
  }) async {
    // Layer 2: Local temp disk cache hit.
    final diskBytes = await _readFromDisk(safeName);
    if (diskBytes != null && diskBytes.isNotEmpty) {
      _putMemory(safeName, diskBytes);
      return diskBytes;
    }

    // Layer 3: Authenticated LAN HTTP GET.
    final uri = buildIconUri(host: host, port: port, filename: safeName);
    final normalizedToken = token.trim();
    if (uri == null || normalizedToken.isEmpty) {
      return null;
    }

    try {
      final fetcher = _httpFetcher ?? _defaultHttpFetcher;
      final response = await fetcher(
        uri,
        headers: <String, String>{
          HttpHeaders.authorizationHeader: 'Bearer $normalizedToken',
        },
        timeout: requestTimeout,
      ).timeout(requestTimeout);

      final bytes = response.bytes;
      if (response.statusCode != HttpStatus.ok ||
          bytes == null ||
          bytes.isEmpty ||
          bytes.length > maxDownloadBytes) {
        return null;
      }

      _putMemory(safeName, bytes);
      await _writeToDisk(safeName, bytes);
      return bytes;
    } catch (_) {
      // Never leak tokens or throw uncaught errors; callers fall back to emoji.
      return null;
    }
  }

  Uint8List? _touchMemory(String safeName) {
    final existing = _memoryCache.remove(safeName);
    if (existing == null) {
      return null;
    }
    _memoryCache[safeName] = existing;
    return existing;
  }

  void _putMemory(String safeName, Uint8List bytes) {
    if (maxMemoryEntries <= 0) {
      return;
    }
    _memoryCache.remove(safeName);
    _memoryCache[safeName] = bytes;
    while (_memoryCache.length > maxMemoryEntries) {
      _memoryCache.remove(_memoryCache.keys.first);
    }
  }

  File _diskFileFor(String safeName) {
    // Defensive double-check before constructing any local path.
    assert(ConsoleButton.iconImagePattern.hasMatch(safeName));
    return File('${_cacheDirectory.path}${Platform.pathSeparator}$safeName');
  }

  Future<Uint8List?> _readFromDisk(String safeName) async {
    try {
      final file = _diskFileFor(safeName);
      if (!await file.exists()) {
        return null;
      }
      final bytes = await file.readAsBytes();
      if (bytes.isEmpty || bytes.length > maxDownloadBytes) {
        return null;
      }
      return bytes;
    } catch (_) {
      return null;
    }
  }

  Future<void> _writeToDisk(String safeName, Uint8List bytes) async {
    try {
      await _cacheDirectory.create(recursive: true);
      final target = _diskFileFor(safeName);
      final tempFile = File(
        '${target.path}.${DateTime.now().microsecondsSinceEpoch}.tmp',
      );
      await tempFile.writeAsBytes(bytes);
      try {
        await tempFile.rename(target.path);
      } catch (_) {
        // Fallback when atomic rename hits an existing file lock on Windows.
        await target.writeAsBytes(bytes);
        try {
          if (await tempFile.exists()) {
            await tempFile.delete();
          }
        } catch (_) {
          // Ignore temp cleanup failure.
        }
      }
    } catch (_) {
      // Disk caching is best-effort; memory cache already serves the icon.
    }
  }

  static Directory _defaultCacheDirectory() {
    return Directory(
      '${Directory.systemTemp.path}${Platform.pathSeparator}$defaultCacheFolderName',
    );
  }

  Future<IconHttpResponse> _defaultHttpFetcher(
    Uri uri, {
    required Map<String, String> headers,
    required Duration timeout,
  }) async {
    final client = HttpClient()..connectionTimeout = timeout;
    try {
      final request = await client.getUrl(uri).timeout(timeout);
      headers.forEach((String name, String value) {
        request.headers.set(name, value);
      });
      final response = await request.close().timeout(timeout);
      if (response.statusCode != HttpStatus.ok) {
        await response.drain<void>().timeout(timeout);
        return IconHttpResponse(statusCode: response.statusCode);
      }

      final builder = BytesBuilder(copy: false);
      await for (final chunk in response.timeout(timeout)) {
        if (builder.length + chunk.length > maxDownloadBytes) {
          return const IconHttpResponse(
            statusCode: HttpStatus.requestEntityTooLarge,
          );
        }
        builder.add(chunk);
      }
      return IconHttpResponse(
        statusCode: response.statusCode,
        bytes: builder.takeBytes(),
      );
    } finally {
      client.close(force: true);
    }
  }
}
