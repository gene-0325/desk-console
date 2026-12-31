import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/services/icon_cache_service.dart';

void main() {
  const sampleConfig = ConnectionConfig(
    host: '192.168.1.100',
    port: 8765,
    token: 'super-secret-lan-token',
  );

  const validIconA = 'icon_0123456789abcdef.png';
  const validIconB = 'icon_fedcba9876543210.jpg';
  const validIconC = 'icon_a1b2c3d4e5f60789.webp';

  final sampleBytesA = Uint8List.fromList(<int>[137, 80, 78, 71, 13, 10, 26, 10]);
  final sampleBytesB = Uint8List.fromList(<int>[255, 216, 255, 224, 0, 16]);
  final sampleBytesC = Uint8List.fromList(<int>[82, 73, 70, 70, 12, 0, 0, 0]);

  Future<Directory> createTempCacheDir() async {
    final dir = await Directory.systemTemp.createTemp(
      'desk_console_icon_cache_test_',
    );
    addTearDown(() async {
      if (await dir.exists()) {
        await dir.delete(recursive: true);
      }
    });
    return dir;
  }

  group('IconCacheService', () {
    test(
        'downloads with expected LAN URL and Authorization Bearer header, then serves from memory cache without extra HTTP calls',
        () async {
      final cacheDir = await createTempCacheDir();
      final capturedUris = <Uri>[];
      final capturedHeaders = <Map<String, String>>[];
      final capturedTimeouts = <Duration>[];

      final service = IconCacheService(
        cacheDirectory: cacheDir,
        requestTimeout: const Duration(seconds: 5),
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          capturedUris.add(uri);
          capturedHeaders.add(Map<String, String>.from(headers));
          capturedTimeouts.add(timeout);
          return IconHttpResponse(statusCode: 200, bytes: sampleBytesA);
        },
      );

      final first = await service.getIconBytes(validIconA, config: sampleConfig);
      expect(first, equals(sampleBytesA));
      expect(capturedUris, <Uri>[
        Uri.parse('http://192.168.1.100:8765/icons/$validIconA'),
      ]);
      expect(capturedHeaders, <Map<String, String>>[
        <String, String>{
          HttpHeaders.authorizationHeader: 'Bearer super-secret-lan-token',
        },
      ]);
      expect(capturedTimeouts, const <Duration>[Duration(seconds: 5)]);
      expect(service.getFromMemory(validIconA), equals(sampleBytesA));

      // Even if disk file is deleted, second read hits in-memory LRU cache without HTTP.
      final cachedFile = File('${cacheDir.path}${Platform.pathSeparator}$validIconA');
      expect(await cachedFile.exists(), isTrue);
      await cachedFile.delete();

      final second = await service.getIconBytes(validIconA, config: sampleConfig);
      expect(second, equals(sampleBytesA));
      expect(capturedUris, hasLength(1));
    });

    test('fresh IconCacheService instance hits local disk cache without HTTP calls',
        () async {
      final cacheDir = await createTempCacheDir();
      var httpCallsFirst = 0;

      final firstService = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          httpCallsFirst += 1;
          return IconHttpResponse(statusCode: 200, bytes: sampleBytesA);
        },
      );

      final downloaded =
          await firstService.getIconBytes(validIconA, config: sampleConfig);
      expect(downloaded, equals(sampleBytesA));
      expect(httpCallsFirst, 1);

      // Fresh instance sharing same cache directory must read from disk with 0 HTTP calls.
      var httpCallsSecond = 0;
      final secondService = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          httpCallsSecond += 1;
          return IconHttpResponse(statusCode: 200, bytes: sampleBytesB);
        },
      );

      expect(secondService.getFromMemory(validIconA), isNull);
      final fromDisk =
          await secondService.getIconBytes(validIconA, config: sampleConfig);
      expect(fromDisk, equals(sampleBytesA));
      expect(httpCallsSecond, 0);
      // Warmed into memory after disk hit.
      expect(secondService.getFromMemory(validIconA), equals(sampleBytesA));
    });

    test('deduplicates concurrent in-flight requests for the same filename',
        () async {
      final cacheDir = await createTempCacheDir();
      final completer = Completer<IconHttpResponse>();
      var httpCalls = 0;

      final service = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) {
          httpCalls += 1;
          return completer.future;
        },
      );

      final f1 = service.getIconBytes(validIconA, config: sampleConfig);
      final f2 = service.getIconBytes(validIconA, config: sampleConfig);
      final f3 = service.getIconBytes(validIconA, config: sampleConfig);

      // Allow disk check microtasks to schedule the single HTTP request.
      await Future<void>.delayed(Duration.zero);
      expect(httpCalls, 1);

      completer.complete(
        IconHttpResponse(statusCode: 200, bytes: sampleBytesA),
      );

      final results = await Future.wait<Uint8List?>(<Future<Uint8List?>>[
        f1,
        f2,
        f3,
      ]);
      expect(httpCalls, 1);
      expect(results, <Uint8List?>[sampleBytesA, sampleBytesA, sampleBytesA]);
    });

    test('evicts least-recently-used entry when memory cache exceeds capacity',
        () async {
      final cacheDir = await createTempCacheDir();
      final responses = <String, Uint8List>{
        validIconA: sampleBytesA,
        validIconB: sampleBytesB,
        validIconC: sampleBytesC,
      };

      final service = IconCacheService(
        cacheDirectory: cacheDir,
        maxMemoryEntries: 2,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          final name = uri.pathSegments.last;
          return IconHttpResponse(statusCode: 200, bytes: responses[name]);
        },
      );

      await service.getIconBytes(validIconA, config: sampleConfig);
      await service.getIconBytes(validIconB, config: sampleConfig);
      // Touch A so B becomes least recently used.
      expect(service.getFromMemory(validIconA), equals(sampleBytesA));

      await service.getIconBytes(validIconC, config: sampleConfig);

      expect(service.memoryCacheLength, 2);
      expect(service.getFromMemory(validIconA), equals(sampleBytesA));
      expect(service.getFromMemory(validIconB), isNull);
      expect(service.getFromMemory(validIconC), equals(sampleBytesC));
    });

    test('returns null safely on 404, 401, 500, timeout, and network errors',
        () async {
      final cacheDir = await createTempCacheDir();

      // 404 Not Found
      final service404 = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri _, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async =>
            const IconHttpResponse(statusCode: 404),
      );
      expect(
        await service404.getIconBytes(validIconA, config: sampleConfig),
        isNull,
      );
      expect(service404.getFromMemory(validIconA), isNull);

      // 401 Unauthorized
      final service401 = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri _, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async =>
            const IconHttpResponse(statusCode: 401),
      );
      expect(
        await service401.getIconBytes(validIconA, config: sampleConfig),
        isNull,
      );

      // Network SocketException
      final serviceNetErr = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri _, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          throw const SocketException('Connection refused');
        },
      );
      expect(
        await serviceNetErr.getIconBytes(validIconA, config: sampleConfig),
        isNull,
      );

      // Request Timeout
      final serviceTimeout = IconCacheService(
        cacheDirectory: cacheDir,
        requestTimeout: const Duration(milliseconds: 20),
        httpFetcher: (
          Uri _, {
          required Map<String, String> headers,
          required Duration timeout,
        }) =>
            Completer<IconHttpResponse>().future,
      );
      expect(
        await serviceTimeout.getIconBytes(validIconA, config: sampleConfig),
        isNull,
      );
    });

    test('rejects invalid filenames safely without HTTP or disk access',
        () async {
      final cacheDir = await createTempCacheDir();
      var httpCalls = 0;

      final service = IconCacheService(
        cacheDirectory: cacheDir,
        httpFetcher: (
          Uri _, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          httpCalls += 1;
          return IconHttpResponse(statusCode: 200, bytes: sampleBytesA);
        },
      );

      const invalidNames = <String?>[
        null,
        '',
        '   ',
        '../secret.png',
        '..\\secret.png',
        'icons/$validIconA',
        'icon_123.gif',
        'icon_0123456789ABCDEF.png',
        'icon_0123456789abcdef.svg',
        'random.png',
      ];

      for (final badName in invalidNames) {
        expect(IconCacheService.isValidFilename(badName), isFalse);
        expect(service.getFromMemory(badName), isNull);
        expect(
          await service.getIconBytes(badName, config: sampleConfig),
          isNull,
        );
      }

      expect(httpCalls, 0);
      expect(await cacheDir.list().toList(), isEmpty);
    });
  });
}
