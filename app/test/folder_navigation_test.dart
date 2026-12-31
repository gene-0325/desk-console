import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/services/action_throttle.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/console_screen.dart';
import 'package:desk_console/ui/widgets/action_button_tile.dart';

import 'test_helpers.dart';

void _setViewport(WidgetTester tester, Size size) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

List<Map<String, Object?>> _buildChildren(int count, {String prefix = 'child'}) {
  return List<Map<String, Object?>>.generate(count, (int i) {
    final idx = i + 1;
    return <String, Object?>{
      'id': '${prefix}_$idx',
      'kind': 'action',
      'label': '工具 $idx',
      'icon': '⚡',
      'color': '#2563EB',
    };
  });
}

void main() {
  const sampleConfig = ConnectionConfig(
    host: '192.168.1.100',
    port: 8765,
    token: 'demo-token',
  );

  group('Button Folders / Sub-grid Widget Tests (Protocol v0.6)', () {
    testWidgets(
        'tapping folder opens 4x3 sub-grid without sending action, renders header + partial children + fixed bottom-right 上一頁, dispatches child action, and returns on Back',
        (WidgetTester tester) async {
      _setViewport(tester, const Size(1280, 720));

      final currentTime = DateTime(2026, 12, 31, 19, 0, 0);
      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        actionThrottle: ActionThrottle(
          cooldown: const Duration(seconds: 1),
          now: () => currentTime,
        ),
        now: () => currentTime,
        requestIdGenerator: () => 'req-${++reqSeq}',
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
          'server_version': '0.6.0',
          'protocol_version': '0.6',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'color': '#2563EB',
            },
            <String, Object?>{
              'id': 'folder_work',
              'kind': 'folder',
              'label': '工作工具',
              'icon': '📁',
              'color': '#0F766E',
              'children': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'editor',
                  'kind': 'action',
                  'label': 'VS Code',
                  'icon': '💻',
                  'color': '#007ACC',
                },
                <String, Object?>{
                  'id': 'terminal',
                  'kind': 'action',
                  'label': '終端機',
                  'icon': '⌨️',
                  'color': '#10B981',
                },
                <String, Object?>{
                  'id': 'notes',
                  'kind': 'action',
                  'label': '筆記',
                  'icon': '📝',
                  'color': '#F59E0B',
                },
              ],
            },
          ],
        });
        await tester.pump();

        // Top-level renders both tiles and a folder badge showing child count 3.
        expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
        expect(find.byType(ActionButtonTile), findsNWidgets(2));
        expect(find.byKey(const Key('folder_badge_folder_work')), findsOneWidget);
        expect(
          find.descendant(
            of: find.byKey(const Key('folder_badge_folder_work')),
            matching: find.text('3'),
          ),
          findsOneWidget,
        );
        expect(find.byType(BackdropFilter), findsNothing);

        final sentCountBeforeTap = channel.sentJsonMessages.length;

        // Tap folder -> opens sub-grid WITHOUT sending WebSocket `action`.
        await tester.tap(find.byKey(const Key('action_tile_folder_work')));
        await tester.pump();

        expect(channel.sentJsonMessages.length, sentCountBeforeTap);
        expect(
          channel.sentJsonMessages.where((m) => m['type'] == 'action'),
          isEmpty,
        );

        // Header shows active folder name; sub-grid renders 3 children + 8 empty slots + fixed Back.
        expect(find.byKey(const Key('active_folder_title')), findsOneWidget);
        expect(find.text('工作工具'), findsOneWidget);
        expect(
          find.byKey(const Key('folder_sub_grid_folder_work')),
          findsOneWidget,
        );
        expect(find.byType(ActionButtonTile), findsNWidgets(3));
        expect(find.byKey(const Key('action_tile_editor')), findsOneWidget);
        expect(find.byKey(const Key('action_tile_terminal')), findsOneWidget);
        expect(find.byKey(const Key('action_tile_notes')), findsOneWidget);
        expect(find.byKey(const Key('empty_slot_3')), findsOneWidget);
        expect(find.byKey(const Key('empty_slot_10')), findsOneWidget);
        expect(find.byKey(const Key('empty_slot_11')), findsNothing);
        expect(find.byKey(const Key('folder_back_tile')), findsOneWidget);
        expect(find.text('上一頁'), findsOneWidget);

        // Verify 上一頁 sits at the bottom-right 12th slot of the 4x3 grid.
        final gridRect = tester.getRect(
          find.byKey(const Key('folder_sub_grid_folder_work')),
        );
        final backRect = tester.getRect(
          find.byKey(const Key('folder_back_tile')),
        );
        expect(backRect.right, closeTo(gridRect.right, 2.0));
        expect(backRect.bottom, closeTo(gridRect.bottom, 2.0));

        // Tapping a child button sends standard `action` with child's `action_id`.
        await tester.tap(find.byKey(const Key('action_tile_editor')));
        await tester.pump();
        expect(channel.sentJsonMessages.last, <String, Object?>{
          'type': 'action',
          'request_id': 'req-1',
          'action_id': 'editor',
        });
        expect(
          find.byKey(const Key('action_tile_loading_editor')),
          findsOneWidget,
        );

        // Deliver action_result -> success feedback + SnackBar.
        channel.serverSend(<String, Object?>{
          'type': 'action_result',
          'request_id': 'req-1',
          'action_id': 'editor',
          'ok': true,
          'message': 'Launched VS Code',
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));
        expect(
          find.byKey(const Key('action_tile_success_editor')),
          findsOneWidget,
        );
        expect(find.text('Launched VS Code'), findsOneWidget);

        // 1-second debounce blocks rapid second tap on the same child.
        final countBeforeRapidTap = channel.sentJsonMessages.length;
        await tester.tap(find.byKey(const Key('action_tile_editor')));
        await tester.pump();
        expect(channel.sentJsonMessages.length, countBeforeRapidTap);

        // Tap bottom-right 上一頁 -> immediately returns to top-level 4x3 grid.
        await tester.tap(find.byKey(const Key('folder_back_tile')));
        await tester.pump();

        expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
        expect(find.byKey(const Key('folder_back_tile')), findsNothing);
        expect(find.text('快速啟動'), findsOneWidget);
        expect(find.text('瀏覽器'), findsOneWidget);
        expect(find.text('工作工具'), findsOneWidget);

        // Re-enter folder and test tapping the top header chip as quick back.
        await tester.tap(find.byKey(const Key('action_tile_folder_work')));
        await tester.pump();
        expect(
          find.byKey(const Key('folder_sub_grid_folder_work')),
          findsOneWidget,
        );

        await tester.tap(find.byKey(const Key('folder_header_back_button')));
        await tester.pump();
        expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'renders full 11-child folder in slots 0..10 with fixed 上一頁 at index 11 and clamps overflow children safely',
        (WidgetTester tester) async {
      _setViewport(tester, const Size(1280, 720));

      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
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

        // Send 11 children (full folder) and verify all 11 + Back fill the 12 slots.
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.6.0',
          'protocol_version': '0.6',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'folder_full',
              'kind': 'folder',
              'label': '滿載資料夾',
              'icon': '🧰',
              'color': '#0284C7',
              'children': _buildChildren(11, prefix: 'tool'),
            },
          ],
        });
        await tester.pump();

        await tester.tap(find.byKey(const Key('action_tile_folder_full')));
        await tester.pump();

        expect(find.byType(ActionButtonTile), findsNWidgets(11));
        expect(find.byType(FolderBackTile), findsOneWidget);
        for (var i = 1; i <= 11; i++) {
          expect(find.byKey(Key('action_tile_tool_$i')), findsOneWidget);
        }
        // No empty slots when all 11 child slots are occupied.
        expect(find.byKey(const Key('empty_slot_0')), findsNothing);
        expect(find.byKey(const Key('empty_slot_10')), findsNothing);
        expect(find.text('上一頁'), findsOneWidget);

        // Even if server sends 12 children defensively, UI caps at 11 + fixed 上一頁.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'folder_full',
              'kind': 'folder',
              'label': '滿載資料夾',
              'icon': '🧰',
              'color': '#0284C7',
              'children': _buildChildren(12, prefix: 'extra'),
            },
          ],
        });
        await tester.pump();

        expect(find.byType(ActionButtonTile), findsNWidgets(11));
        expect(find.byKey(const Key('action_tile_extra_11')), findsOneWidget);
        expect(find.byKey(const Key('action_tile_extra_12')), findsNothing);
        expect(find.byKey(const Key('folder_back_tile')), findsOneWidget);
        expect(find.text('上一頁'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'live-updates folder title & children in place on buttons_updated, and safely returns to top-level when folder is deleted or converted to action',
        (WidgetTester tester) async {
      _setViewport(tester, const Size(1280, 720));

      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'sync-req-${++reqSeq}',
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
          'server_version': '0.6.0',
          'protocol_version': '0.6',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'color': '#2563EB',
            },
            <String, Object?>{
              'id': 'folder_work',
              'kind': 'folder',
              'label': '工作工具',
              'icon': '📁',
              'color': '#0F766E',
              'children': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'editor',
                  'kind': 'action',
                  'label': 'VS Code',
                  'icon': '💻',
                  'color': '#007ACC',
                },
              ],
            },
          ],
        });
        await tester.pump();

        // Enter folder_work.
        await tester.tap(find.byKey(const Key('action_tile_folder_work')));
        await tester.pump();
        expect(find.text('工作工具'), findsOneWidget);
        expect(find.text('VS Code'), findsOneWidget);

        // 1. Live update while inside folder_work: renamed label + new child added.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'color': '#2563EB',
            },
            <String, Object?>{
              'id': 'folder_work',
              'kind': 'folder',
              'label': '開發套件',
              'icon': '🛠️',
              'color': '#059669',
              'children': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'editor',
                  'kind': 'action',
                  'label': 'VS Code',
                  'icon': '💻',
                  'color': '#007ACC',
                },
                <String, Object?>{
                  'id': 'docker',
                  'kind': 'action',
                  'label': 'Docker',
                  'icon': '🐳',
                  'color': '#0EA5E9',
                },
              ],
            },
          ],
        });
        await tester.pump();

        // Still inside the folder, WebSocket stays connected, title & children updated in place.
        expect(controller.isConnected, isTrue);
        expect(
          find.byKey(const Key('folder_sub_grid_folder_work')),
          findsOneWidget,
        );
        expect(find.text('開發套件'), findsOneWidget);
        expect(find.text('工作工具'), findsNothing);
        expect(find.byKey(const Key('action_tile_editor')), findsOneWidget);
        expect(find.byKey(const Key('action_tile_docker')), findsOneWidget);

        // Tapping newly synced child dispatches its action_id.
        await tester.tap(find.byKey(const Key('action_tile_docker')));
        await tester.pump();
        expect(channel.sentJsonMessages.last, <String, Object?>{
          'type': 'action',
          'request_id': 'sync-req-1',
          'action_id': 'docker',
        });

        // 2. Folder deleted via buttons_updated -> safely auto-returns to top-level.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'kind': 'action',
              'label': '瀏覽器',
              'icon': '🌐',
              'color': '#2563EB',
            },
          ],
        });
        await tester.pump();

        expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
        expect(find.byKey(const Key('folder_back_tile')), findsNothing);
        expect(find.text('快速啟動'), findsOneWidget);
        expect(find.text('瀏覽器'), findsOneWidget);
        expect(tester.takeException(), isNull);

        // 3. Re-adding a folder with the same ID must NOT yank user back into it.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'folder_work',
              'kind': 'folder',
              'label': '重建資料夾',
              'icon': '📁',
              'color': '#0F766E',
              'children': _buildChildren(1, prefix: 'rebuilt'),
            },
          ],
        });
        await tester.pump();
        expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
        expect(find.text('快速啟動'), findsOneWidget);

        // 4. Enter rebuilt folder, then server converts its kind to "action" -> returns to top-level.
        await tester.tap(find.byKey(const Key('action_tile_folder_work')));
        await tester.pump();
        expect(
          find.byKey(const Key('folder_sub_grid_folder_work')),
          findsOneWidget,
        );

        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'folder_work',
              'kind': 'action',
              'label': '一般動作',
              'icon': '🚀',
              'color': '#2563EB',
            },
          ],
        });
        await tester.pump();

        expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
        expect(find.text('快速啟動'), findsOneWidget);
        expect(find.text('一般動作'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    for (final viewport in const <Size>[Size(800, 450), Size(1280, 720)]) {
      testWidgets(
          'zero RenderFlex overflow and zero BackdropFilter at ${viewport.width.toInt()}x${viewport.height.toInt()} (top-level and inside 11-child folder)',
          (WidgetTester tester) async {
        _setViewport(tester, viewport);

        late FakeWebSocketChannel channel;
        final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
        final controller = DeskConsoleController(
          settingsStorage: storage,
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
            'server_version': '0.6.0',
            'protocol_version': '0.6',
            'buttons': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'folder_long',
                'kind': 'folder',
                'label': '超長工作開發工具與快捷鍵整合資料夾名稱測試',
                'icon': '📁',
                'color': '#0F766E',
                'children': _buildChildren(11, prefix: 'compact'),
              },
              ..._buildChildren(11, prefix: 'top'),
            ],
          });
          await tester.pump();

          // Top-level check: zero overflow, zero BackdropFilter.
          expect(find.byKey(const Key('console_button_grid')), findsOneWidget);
          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);

          // Open folder with very long name & 11 children.
          await tester.tap(find.byKey(const Key('action_tile_folder_long')));
          await tester.pump();

          expect(
            find.byKey(const Key('folder_sub_grid_folder_long')),
            findsOneWidget,
          );
          expect(find.byKey(const Key('active_folder_title')), findsOneWidget);
          expect(find.byType(ActionButtonTile), findsNWidgets(11));
          expect(find.byKey(const Key('folder_back_tile')), findsOneWidget);
          expect(find.text('上一頁'), findsOneWidget);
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
