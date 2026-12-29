import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/console_screen.dart';
import 'package:desk_console/ui/screens/settings_screen.dart';
import 'package:desk_console/ui/widgets/action_button_tile.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';

import 'test_helpers.dart';

void _setLandscapeViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(1280, 720);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  const sampleConfig = ConnectionConfig(
    host: '192.168.1.100',
    port: 8765,
    token: 'demo-token',
  );

  final sampleButtons = <Map<String, Object?>>[
    <String, Object?>{
      'id': 'browser',
      'label': '瀏覽器',
      'icon': '🌐',
      'color': '#2563EB',
    },
    <String, Object?>{
      'id': 'steam',
      'label': 'Steam',
      'icon': '🎮',
      'color': '#171A21',
    },
    <String, Object?>{
      'id': 'downloads',
      'label': '下載資料夾',
      'icon': '📁',
      'color': '#D97706',
    },
  ];

  group('ConsoleScreen widget tests', () {
    testWidgets('shows unconfigured prompt and red disconnected dot when unset',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      final storage = InMemorySettingsStorage();
      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) => FakeWebSocketChannel(),
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: ConsoleScreen(controller: controller),
          ),
        );

        expect(find.text('尚未設定電腦端連線'), findsOneWidget);
        expect(find.text('未連線'), findsOneWidget);

        final dot = tester.widget<Container>(
          find.byKey(const Key('connection_status_dot')),
        );
        final decoration = dot.decoration! as BoxDecoration;
        expect(decoration.color, ConsoleScreen.disconnectedColor);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'renders dynamic 4x3 (12-slot) grid, status dot colors, tap feedback, and SnackBar',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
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

        // While connecting before welcome -> amber dot.
        final connectingDot = tester.widget<Container>(
          find.byKey(const Key('connection_status_dot')),
        );
        expect(
          (connectingDot.decoration! as BoxDecoration).color,
          ConsoleScreen.connectingColor,
        );

        // Deliver welcome with 3 dynamic buttons.
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.1.0',
          'protocol_version': '0.2',
          'buttons': sampleButtons,
        });
        await tester.pump();

        // Connected -> green dot + status label.
        expect(find.text('已連線'), findsOneWidget);
        final connectedDot = tester.widget<Container>(
          find.byKey(const Key('connection_status_dot')),
        );
        expect(
          (connectedDot.decoration! as BoxDecoration).color,
          ConsoleScreen.connectedColor,
        );

        // Dynamic 4x3 grid: 3 ActionButtonTiles + 9 empty slots = 12 total slots.
        expect(find.byType(ActionButtonTile), findsNWidgets(3));
        expect(find.byKey(const Key('empty_slot_3')), findsOneWidget);
        expect(find.byKey(const Key('empty_slot_11')), findsOneWidget);
        expect(find.text('瀏覽器'), findsOneWidget);
        expect(find.text('Steam'), findsOneWidget);
        expect(find.text('下載資料夾'), findsOneWidget);

        // Tap browser button -> loading spinner shown & action sent.
        await tester.tap(find.byKey(const Key('action_tile_browser')));
        await tester.pump();
        expect(
          find.byKey(const Key('action_tile_loading_browser')),
          findsOneWidget,
        );

        // Deliver action_result -> success badge + SnackBar message.
        channel.serverSend(<String, Object?>{
          'type': 'action_result',
          'request_id': 'req-1',
          'action_id': 'browser',
          'ok': true,
          'message': 'Launched 瀏覽器',
        });
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 200));

        expect(
          find.byKey(const Key('action_tile_success_browser')),
          findsOneWidget,
        );
        expect(find.text('Launched 瀏覽器'), findsOneWidget);

        // After 1s visual feedback completes, success badge clears.
        await tester.pump(const Duration(seconds: 1));
        expect(
          find.byKey(const Key('action_tile_success_browser')),
          findsNothing,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets('shows authFailed panel and red indicator on close code 4001',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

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

        await channel.serverClose(
          code: ProtocolConstants.closeCodeUnauthorized,
          reason: 'Unauthorized',
        );
        await tester.pump();

        expect(find.text('驗證失敗'), findsOneWidget);
        expect(find.text('配對 Token 驗證失敗'), findsOneWidget);
        expect(
          find.byKey(const Key('auth_failed_settings_button')),
          findsOneWidget,
        );

        final dot = tester.widget<Container>(
          find.byKey(const Key('connection_status_dot')),
        );
        expect(
          (dot.decoration! as BoxDecoration).color,
          ConsoleScreen.disconnectedColor,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets('opens SettingsScreen via top-right button and via long press',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      final storage = InMemorySettingsStorage();
      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) => FakeWebSocketChannel(),
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: ConsoleScreen(controller: controller),
          ),
        );

        // 1. Open Settings via top-right icon button.
        await tester.tap(find.byKey(const Key('open_settings_button')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        // Navigate back to ConsoleScreen.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsNothing);

        // 2. Open Settings via long press on console screen (spec 5.1).
        await tester.longPress(
          find.byKey(const Key('console_long_press_detector')),
        );
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'live-updates 4x3 grid and dark_glass accent theme on buttons_updated without BackdropFilter',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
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
          'server_version': '0.2.0',
          'protocol_version': '0.3',
          'buttons': sampleButtons,
          'theme': <String, Object?>{
            'style': 'dark_glass',
            'accent': '#38BDF8',
          },
        });
        await tester.pump();

        // Zero live BackdropFilter blur widgets (vivo Y27 GPU optimization).
        expect(find.byType(BackdropFilter), findsNothing);

        final initialBg = tester.widget<DarkGlassBackground>(
          find.byKey(const Key('dark_glass_background')),
        );
        expect(initialBg.accentColor, const Color(0xFF38BDF8));
        expect(find.byType(ActionButtonTile), findsNWidgets(3));
        expect(find.text('Steam'), findsOneWidget);

        // Push buttons_updated with 4 buttons & new purple accent color.
        channel.serverSend(<String, Object?>{
          'type': 'buttons_updated',
          'buttons': <Map<String, Object?>>[
            <String, Object?>{
              'id': 'browser',
              'label': '瀏覽器',
              'icon': '🌐',
              'color': '#2563EB',
            },
            <String, Object?>{
              'id': 'vscode',
              'label': 'VS Code',
              'icon': '💻',
              'color': '#007ACC',
            },
            <String, Object?>{
              'id': 'terminal',
              'label': '終端機',
              'icon': '⌨️',
              'color': '#10B981',
            },
            <String, Object?>{
              'id': 'music',
              'label': '音樂',
              'icon': '🎵',
              'color': '#A855F7',
            },
          ],
          'theme': <String, Object?>{
            'style': 'dark_glass',
            'accent': '#A855F7',
          },
        });
        await tester.pump();

        // Connection stays green/connected, 4x3 (12-slot) grid updated live.
        expect(find.text('已連線'), findsOneWidget);
        expect(find.byType(ActionButtonTile), findsNWidgets(4));
        expect(find.byKey(const Key('empty_slot_4')), findsOneWidget);
        expect(find.byKey(const Key('empty_slot_11')), findsOneWidget);
        expect(find.text('Steam'), findsNothing);
        expect(find.text('VS Code'), findsOneWidget);
        expect(find.text('終端機'), findsOneWidget);
        expect(find.text('音樂'), findsOneWidget);

        final updatedBg = tester.widget<DarkGlassBackground>(
          find.byKey(const Key('dark_glass_background')),
        );
        expect(updatedBg.accentColor, const Color(0xFFA855F7));
        expect(find.byType(BackdropFilter), findsNothing);

        // Tapping newly synced button dispatches its action_id.
        await tester.tap(find.byKey(const Key('action_tile_vscode')));
        await tester.pump();
        expect(channel.sentJsonMessages.last, <String, Object?>{
          'type': 'action',
          'request_id': 'req-1',
          'action_id': 'vscode',
        });
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });
  });
}
