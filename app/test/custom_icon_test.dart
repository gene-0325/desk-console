import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/services/icon_cache_service.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/console_screen.dart';
import 'package:desk_console/ui/widgets/action_button_tile.dart';

import 'test_helpers.dart';

// Valid minimal 1x1 PNG byte fixtures (distinct colors so swaps are verifiable).
final Uint8List _validRedPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==',
);
final Uint8List _validGreenPng = base64Decode(
  'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
);
final Uint8List _corruptBytes = Uint8List.fromList(const <int>[1, 2, 3, 4]);

const _iconAction = 'icon_0123456789abcdef.png';
const _iconActionAlt = 'icon_1111222233334444.png';
const _iconFolder = 'icon_fedcba9876543210.png';
const _iconChild = 'icon_a1b2c3d4e5f60789.png';
const _iconMissing = 'icon_0000000000000404.png';
const _iconNetFail = 'icon_0000000000000500.png';
const _iconCorrupt = 'icon_deadbeefcafebabe.png';

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Directory _createTempDir() {
  final dir = Directory.systemTemp.createTempSync(
    'desk_console_widget_icon_test_',
  );
  addTearDown(() {
    try {
      if (dir.existsSync()) {
        dir.deleteSync(recursive: true);
      }
    } on FileSystemException {
      // Best-effort cleanup on Windows temp directories.
    }
  });
  return dir;
}

/// Pumps multi-hop disk I/O + async image decoding cleanly inside widget tests.
Future<void> _pumpImages(WidgetTester tester) async {
  for (var i = 0; i < 14; i++) {
    await tester.pump();
    await tester.runAsync(() async {
      await Future<void>.delayed(const Duration(milliseconds: 15));
    });
  }
  await tester.pump();
}

void main() {
  const sampleConfig = ConnectionConfig(
    host: '192.168.1.100',
    port: 8765,
    token: 'demo-token',
  );

  group('Custom Button Icon Rendering & Fallback (Protocol v0.7)', () {
    testWidgets(
        'renders custom Image.memory on top-level action buttons, folder buttons, and folder child buttons, showing emoji while loading',
        (WidgetTester tester) async {
      _setViewport(tester, const Size(1280, 720));
      final tempDir = _createTempDir();

      final pendingActionFetch = Completer<IconHttpResponse>();
      final iconCache = IconCacheService(
        cacheDirectory: tempDir,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          expect(
            headers[HttpHeaders.authorizationHeader],
            'Bearer demo-token',
          );
          final name = uri.pathSegments.last;
          if (name == _iconAction) {
            return pendingActionFetch.future;
          }
          if (name == _iconFolder) {
            return IconHttpResponse(statusCode: 200, bytes: _validGreenPng);
          }
          if (name == _iconChild) {
            return IconHttpResponse(statusCode: 200, bytes: _validRedPng);
          }
          return const IconHttpResponse(statusCode: 404);
        },
      );

      late FakeWebSocketChannel channel;
      final controller = DeskConsoleController(
        settingsStorage: InMemorySettingsStorage(initialConfig: sampleConfig),
        iconCacheService: iconCache,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: ConsoleScreen(controller: controller),
          ),
        );

        await controller.initialize();
        await tester.pump();

        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.7.0',
          'protocol_version': '0.7',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'icon_image': _iconAction,
              'color': '#2563EB',
            },
            <String, Object?>{
              'id': 'folder_work',
              'kind': 'folder',
              'label': '工作工具',
              'icon': '📁',
              'icon_image': _iconFolder,
              'color': '#0F766E',
              'children': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'editor',
                  'kind': 'action',
                  'label': 'VS Code',
                  'icon': '💻',
                  'icon_image': _iconChild,
                  'color': '#007ACC',
                },
              ],
            },
          ],
        });
        await _pumpImages(tester);

        // While browser icon download is still pending, emoji fallback renders smoothly.
        expect(
          find.byKey(const Key('action_tile_fallback_emoji_browser')),
          findsOneWidget,
        );
        expect(find.text('🌐'), findsOneWidget);
        expect(
          find.byKey(const Key('action_tile_icon_image_browser')),
          findsNothing,
        );

        // Folder button already decoded its custom Image.memory.
        expect(
          find.byKey(const Key('action_tile_icon_image_folder_work')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('action_tile_icon_image_frame_folder_work')),
          findsOneWidget,
        );

        // Complete browser download -> transitions smoothly to decoded Image.memory.
        pendingActionFetch.complete(
          IconHttpResponse(statusCode: 200, bytes: _validRedPng),
        );
        await _pumpImages(tester);

        expect(
          find.byKey(const Key('action_tile_icon_image_browser')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('action_tile_icon_image_frame_browser')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('action_tile_fallback_emoji_browser')),
          findsNothing,
        );

        // Tap folder -> child button inside folder sub-grid renders custom Image.memory.
        await tester.tap(find.byKey(const Key('action_tile_folder_work')));
        await _pumpImages(tester);

        expect(
          find.byKey(const Key('folder_sub_grid_folder_work')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('action_tile_icon_image_editor')),
          findsOneWidget,
        );
        expect(
          find.byKey(const Key('action_tile_icon_image_frame_editor')),
          findsOneWidget,
        );
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'ironclad fallback renders emoji on 404, network error, corrupt bytes, and empty emoji without blank or crash',
        (WidgetTester tester) async {
      _setViewport(tester, const Size(1280, 720));
      final tempDir = _createTempDir();

      final iconCache = IconCacheService(
        cacheDirectory: tempDir,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          final name = uri.pathSegments.last;
          if (name == _iconMissing) {
            return const IconHttpResponse(statusCode: 404);
          }
          if (name == _iconNetFail) {
            throw const SocketException('Network unreachable');
          }
          if (name == _iconCorrupt) {
            return IconHttpResponse(statusCode: 200, bytes: _corruptBytes);
          }
          return const IconHttpResponse(statusCode: 401);
        },
      );

      late FakeWebSocketChannel channel;
      final controller = DeskConsoleController(
        settingsStorage: InMemorySettingsStorage(initialConfig: sampleConfig),
        iconCacheService: iconCache,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: ConsoleScreen(controller: controller),
          ),
        );

        await controller.initialize();
        await tester.pump();

        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.7.0',
          'protocol_version': '0.7',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'btn_404',
              'kind': 'action',
              'label': 'Missing',
              'icon': '🔍',
              'icon_image': _iconMissing,
              'color': '#2563EB',
            },
            <String, Object?>{
              'id': 'btn_net',
              'kind': 'action',
              'label': 'Offline',
              'icon': '📡',
              'icon_image': _iconNetFail,
              'color': '#0F766E',
            },
            <String, Object?>{
              'id': 'btn_corrupt',
              'kind': 'action',
              'label': 'Corrupt',
              'icon': '🧩',
              'icon_image': _iconCorrupt,
              'color': '#7C3AED',
            },
            <String, Object?>{
              'id': 'btn_empty_emoji',
              'kind': 'action',
              'label': 'Default Icon',
              'icon': '',
              'icon_image': _iconMissing,
              'color': '#D97706',
            },
          ],
        });
        await _pumpImages(tester);
        // Extra pump cycle so async Image.memory codec error triggers errorBuilder.
        await _pumpImages(tester);

        // 404 falls back to emoji.
        expect(
          find.byKey(const Key('action_tile_fallback_emoji_btn_404')),
          findsOneWidget,
        );
        expect(find.text('🔍'), findsOneWidget);

        // Network failure falls back to emoji.
        expect(
          find.byKey(const Key('action_tile_fallback_emoji_btn_net')),
          findsOneWidget,
        );
        expect(find.text('📡'), findsOneWidget);

        // Corrupt bytes trigger Image.memory errorBuilder -> falls back to emoji without crash.
        expect(
          find.byKey(const Key('action_tile_icon_image_frame_btn_corrupt')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('action_tile_fallback_emoji_btn_corrupt')),
          findsOneWidget,
        );
        expect(find.text('🧩'), findsOneWidget);

        // Empty emoji with failed image renders default icon rather than blank space.
        expect(
          find.byKey(const Key('action_tile_fallback_icon_btn_empty_emoji')),
          findsOneWidget,
        );

        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'buttons_updated swaps icon_image and clears icon_image back to emoji in place',
        (WidgetTester tester) async {
      _setViewport(tester, const Size(1280, 720));
      final tempDir = _createTempDir();

      final requestedFilenames = <String>[];
      final iconCache = IconCacheService(
        cacheDirectory: tempDir,
        httpFetcher: (
          Uri uri, {
          required Map<String, String> headers,
          required Duration timeout,
        }) async {
          final name = uri.pathSegments.last;
          requestedFilenames.add(name);
          if (name == _iconAction) {
            return IconHttpResponse(statusCode: 200, bytes: _validRedPng);
          }
          if (name == _iconActionAlt) {
            return IconHttpResponse(statusCode: 200, bytes: _validGreenPng);
          }
          return const IconHttpResponse(statusCode: 404);
        },
      );

      late FakeWebSocketChannel channel;
      final controller = DeskConsoleController(
        settingsStorage: InMemorySettingsStorage(initialConfig: sampleConfig),
        iconCacheService: iconCache,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: ConsoleScreen(controller: controller),
          ),
        );

        await controller.initialize();
        await tester.pump();

        // Initial welcome with icon A.
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.7.0',
          'protocol_version': '0.7',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'icon_image': _iconAction,
              'color': '#2563EB',
            },
          ],
        });
        await _pumpImages(tester);

        expect(requestedFilenames, <String>[_iconAction]);
        final imageBefore = tester.widget<Image>(
          find.byKey(const Key('action_tile_icon_image_browser')),
        );
        expect((imageBefore.image as MemoryImage).bytes, equals(_validRedPng));

        // 1. Live buttons_updated swaps icon_image from A to B in place.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'icon_image': _iconActionAlt,
              'color': '#2563EB',
            },
          ],
        });
        await _pumpImages(tester);

        expect(requestedFilenames, <String>[_iconAction, _iconActionAlt]);
        final imageAfterSwap = tester.widget<Image>(
          find.byKey(const Key('action_tile_icon_image_browser')),
        );
        expect(
          (imageAfterSwap.image as MemoryImage).bytes,
          equals(_validGreenPng),
        );
        expect(
          find.byKey(const Key('action_tile_icon_image_frame_browser')),
          findsOneWidget,
        );

        // 2. Live buttons_updated clears icon_image to null -> reverts to emoji immediately.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'icon_image': null,
              'color': '#2563EB',
            },
          ],
        });
        await tester.pump();
        await tester.pump();
        expect(controller.buttons.first.iconImage, isNull);

        expect(
          find.byKey(const Key('action_tile_icon_image_browser')),
          findsNothing,
        );
        expect(
          find.byKey(const Key('action_tile_fallback_emoji_browser')),
          findsOneWidget,
        );
        expect(find.text('🌐'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    for (final viewport in const <Size>[Size(800, 450), Size(1280, 720)]) {
      testWidgets(
          'zero RenderFlex overflow and zero BackdropFilter with custom icon images at ${viewport.width.toInt()}x${viewport.height.toInt()}',
          (WidgetTester tester) async {
        _setViewport(tester, viewport);
        final tempDir = _createTempDir();

        final iconCache = IconCacheService(
          cacheDirectory: tempDir,
          httpFetcher: (
            Uri uri, {
            required Map<String, String> headers,
            required Duration timeout,
          }) async =>
              IconHttpResponse(statusCode: 200, bytes: _validRedPng),
        );

        late FakeWebSocketChannel channel;
        final controller = DeskConsoleController(
          settingsStorage: InMemorySettingsStorage(initialConfig: sampleConfig),
          iconCacheService: iconCache,
          channelFactory: (Uri _) {
            channel = FakeWebSocketChannel();
            return channel;
          },
        );

        final children = List<Map<String, Object?>>.generate(11, (int i) {
          final idx = i + 1;
          return <String, Object?>{
            'id': 'child_$idx',
            'kind': 'action',
            'label': '自訂圖示工具按鈕 $idx',
            'icon': '⚡',
            'icon_image': _iconChild,
            'color': '#2563EB',
          };
        });

        final topActions = List<Map<String, Object?>>.generate(11, (int i) {
          final idx = i + 1;
          return <String, Object?>{
            'id': 'top_$idx',
            'kind': 'action',
            'label': '快捷啟動項目 $idx',
            'icon': '🚀',
            'icon_image': _iconAction,
            'color': '#0284C7',
          };
        });

        try {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData.dark(useMaterial3: true),
              home: ConsoleScreen(controller: controller),
            ),
          );

          await controller.initialize();
          await tester.pump();

          channel.serverSend(<String, Object?>{
            'type': 'welcome',
            'ok': true,
            'server_version': '0.7.0',
            'protocol_version': '0.7',
            'buttons': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'folder_icons',
                'kind': 'folder',
                'label': '超長自訂圖片資料夾名稱測試',
                'icon': '📁',
                'icon_image': _iconFolder,
                'color': '#0F766E',
                'children': children,
              },
              ...topActions,
            ],
          });
          await _pumpImages(tester);

          // Top-level 12 tiles with custom icon images: zero overflow, zero BackdropFilter.
          expect(find.byType(ActionButtonTile), findsNWidgets(12));
          expect(
            find.byKey(const Key('action_tile_icon_image_frame_folder_icons')),
            findsOneWidget,
          );
          expect(
            find.byKey(const Key('action_tile_icon_image_frame_top_1')),
            findsOneWidget,
          );
          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);

          // Enter folder sub-grid with 11 custom-icon children + Back tile.
          await tester.tap(find.byKey(const Key('action_tile_folder_icons')));
          await _pumpImages(tester);

          expect(find.byType(ActionButtonTile), findsNWidgets(11));
          expect(
            find.byKey(const Key('action_tile_icon_image_frame_child_1')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('folder_back_tile')), findsOneWidget);
          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
        }
      });
    }
  });
}
