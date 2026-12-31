import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/app.dart';
import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/console_screen.dart';
import 'package:desk_console/ui/screens/metrics_page.dart';
import 'package:desk_console/ui/screens/settings_screen.dart';
import 'package:desk_console/ui/widgets/action_button_tile.dart';
import 'package:desk_console/ui/widgets/ai_sessions_card.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/ui/widgets/sparkline_chart.dart';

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

    testWidgets(
        'supports 3-page swipe and bottom indicator tap, renders M2 metrics (with & without GPU) and M3 clock/battery',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final mockDeviceControl = DeviceControlService(
        enableWakelock: () async {},
        disableWakelock: () async {},
        onSetNightDim: (_) async {},
        batteryStatusProvider: () async => const BatteryStatus(
          level: 78,
          isCharging: true,
          state: BatteryChargingState.charging,
        ),
      );

      final controller = DeskConsoleController(
        settingsStorage: storage,
        deviceControlService: mockDeviceControl,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: ConsoleScreen(
              controller: controller,
              deviceControlService: mockDeviceControl,
              clockNow: () => DateTime(2026, 12, 30, 14, 35, 9),
            ),
          ),
        );

        await controller.initialize();
        await tester.pump();

        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.4.0',
          'protocol_version': '0.4',
          'buttons': sampleButtons,
        });
        await tester.pump();

        // Page 0: Quick Launch.
        expect(find.text('快速啟動'), findsOneWidget);
        expect(find.byType(ActionButtonTile), findsNWidgets(3));

        // Swipe left to Page 1: Metrics Page (before first metrics arrives).
        // Use bounded pumps because the waiting state renders a spinner.
        await tester.fling(
          find.byKey(const Key('console_page_view')),
          const Offset(-800, 0),
          1200,
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('數據監測'), findsOneWidget);
        expect(find.byKey(const Key('metrics_waiting_panel')), findsOneWidget);

        // Send metrics WITHOUT GPU -> GPU card must be completely hidden.
        channel.serverSend(<String, Object?>{
          'type': 'metrics',
          'timestamp': 1735536000000,
          'cpu_percent': 24.5,
          'memory_percent': 58.2,
          'memory_used_bytes': 9998696448,
          'memory_total_bytes': 17179869184,
          'net_upload_bps': 125000,
          'net_download_bps': 1480000,
          'uptime_seconds': 102135,
        });
        await tester.pump();

        expect(find.byKey(const Key('metrics_cpu_card')), findsOneWidget);
        expect(find.text('24.5%'), findsOneWidget);
        expect(find.text('58.2%'), findsOneWidget);
        expect(find.text('9.3 / 16.0 GB'), findsOneWidget);
        expect(find.text('1天 04:22:15'), findsOneWidget);
        expect(find.text('1.41 MB/s'), findsOneWidget);
        expect(find.text('122.1 KB/s'), findsOneWidget);
        expect(find.byType(SparklineChart), findsNWidgets(2));
        expect(find.byKey(const Key('metrics_gpu_card')), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);

        // Send metrics WITH GPU -> GPU card renders name, %, VRAM, and °C.
        channel.serverSend(<String, Object?>{
          'type': 'metrics',
          'timestamp': 1735536001000,
          'cpu_percent': 31.0,
          'memory_percent': 60.0,
          'memory_used_bytes': 10307921510,
          'memory_total_bytes': 17179869184,
          'net_upload_bps': 256000,
          'net_download_bps': 2097152,
          'uptime_seconds': 102136,
          'gpu': <String, Object?>{
            'name': 'NVIDIA RTX 4070',
            'utilization_percent': 42.5,
            'vram_used_bytes': 3221225472,
            'vram_total_bytes': 8589934592,
            'temperature_c': 54.0,
          },
        });
        await tester.pump();

        expect(find.byKey(const Key('metrics_gpu_card')), findsOneWidget);
        expect(find.text('NVIDIA RTX 4070'), findsOneWidget);
        expect(find.text('42.5%'), findsOneWidget);
        expect(find.text('3.0 / 8.0 GB'), findsOneWidget);
        expect(find.text('54°C'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // Swipe left to Page 2: Clock & Status Page.
        // Use bounded pumps because ClockStatusPage runs a 1s periodic clock timer.
        await tester.fling(
          find.byKey(const Key('console_page_view')),
          const Offset(-800, 0),
          1200,
        );
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }

        expect(find.text('時鐘與狀態'), findsOneWidget);
        expect(find.text('14:35'), findsOneWidget);
        expect(find.text(':09'), findsOneWidget);
        expect(find.text('2026年12月30日 星期三'), findsOneWidget);
        expect(find.byKey(const Key('clock_pc_status_card')), findsOneWidget);
        expect(find.text('78%'), findsOneWidget);
        expect(find.text('充電中 ⚡'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // Tap bottom indicator 0 -> jumps back to Page 0 (Quick Launch).
        await tester.tap(find.byKey(const Key('page_indicator_0')));
        for (var i = 0; i < 6; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
        expect(find.text('快速啟動'), findsOneWidget);
        expect(find.byType(ActionButtonTile), findsNWidgets(3));
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'Night Dim mode toggles from Settings, persists, invokes DeviceControlService, and activates top-level overlay',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      final nightDimCalls = <bool>[];
      final storage = InMemorySettingsStorage();
      final mockDeviceControl = DeviceControlService(
        enableWakelock: () async {},
        disableWakelock: () async {},
        onSetNightDim: (bool enabled) async {
          nightDimCalls.add(enabled);
        },
      );
      final controller = DeskConsoleController(
        settingsStorage: storage,
        deviceControlService: mockDeviceControl,
        channelFactory: (Uri _) => FakeWebSocketChannel(),
      );

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            deviceControlService: mockDeviceControl,
            autoInitialize: false,
          ),
        );
        await tester.pump();

        // Initially off -> overlay opacity 0.0 and no moon badge.
        AnimatedOpacity dimOverlay() => tester.widget<AnimatedOpacity>(
              find.byKey(const Key('night_dim_overlay')),
            );
        expect(dimOverlay().opacity, 0.0);
        expect(find.byKey(const Key('night_dim_status_badge')), findsNothing);

        // Open Settings and enable Night Dim switch.
        await tester.tap(find.byKey(const Key('open_settings_button')));
        await tester.pumpAndSettle();
        expect(find.text('常亮全亮'), findsOneWidget);

        await tester.tap(find.byKey(const Key('settings_night_dim_switch')));
        await tester.pumpAndSettle();

        expect(find.text('夜間調暗（護眼省電）'), findsOneWidget);
        expect(controller.nightDimEnabled, isTrue);
        expect(storage.nightDimEnabled, isTrue);
        expect(nightDimCalls, contains(true));
        expect(dimOverlay().opacity, DeskConsoleApp.nightDimOverlayOpacity);

        // Return to ConsoleScreen -> moon badge visible & overlay still active.
        await tester.pageBack();
        await tester.pumpAndSettle();
        expect(find.byKey(const Key('night_dim_status_badge')), findsOneWidget);
        expect(dimOverlay().opacity, DeskConsoleApp.nightDimOverlayOpacity);
        expect(find.byType(BackdropFilter), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'MetricsPage preserves Codex ai_sessions, filters replaced Claude/Antigravity process chips, and renders AgyUsageCard alongside GPU at compact 800x450 without overflow',
        (WidgetTester tester) async {
      // Test tight compact landscape viewport to guarantee zero RenderFlex overflow.
      tester.view.physicalSize = const Size(800, 450);
      tester.view.devicePixelRatio = 1.0;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);

      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );
      final fixedNow = DateTime.utc(2026, 12, 31, 10, 42, 35);

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Scaffold(
              body: Padding(
                padding: const EdgeInsets.all(10),
                child: AnimatedBuilder(
                  animation: controller,
                  builder: (BuildContext _, Widget? __) => MetricsPage(
                    controller: controller,
                    accentColor: DarkGlassPalette.defaultAccent,
                    nowProvider: () => fixedNow,
                  ),
                ),
              ),
            ),
          ),
        );

        await controller.initialize();
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.5.0',
          'protocol_version': '0.5',
          'buttons': sampleButtons,
        });
        channel.serverSend(<String, Object?>{
          'type': 'metrics',
          'timestamp': 1735539480000,
          'cpu_percent': 35.0,
          'memory_percent': 62.5,
          'memory_used_bytes': 10737418240,
          'memory_total_bytes': 17179869184,
          'net_upload_bps': 150000,
          'net_download_bps': 1250000,
          'uptime_seconds': 9000,
          'gpu': <String, Object?>{
            'name': 'NVIDIA GeForce RTX 4060',
            'utilization_percent': 28.0,
            'vram_used_bytes': 2147483648,
            'vram_total_bytes': 8589934592,
            'temperature_c': 49.0,
          },
        });
        await tester.pump();

        // Empty aiSessions & null agyUsage -> both cards hidden.
        expect(find.byKey(const Key('metrics_gpu_card')), findsOneWidget);
        expect(find.byKey(const Key('ai_sessions_card')), findsNothing);
        expect(find.byKey(const Key('agy_usage_card')), findsNothing);
        expect(find.byType(AiSessionsCard), findsNothing);

        // Deliver ai_sessions containing Codex plus legacy Claude/Antigravity entries,
        // along with Protocol v0.5 agy_usage.
        channel.serverSend(<String, Object?>{
          'type': 'ai_sessions',
          'timestamp': 1735539481000,
          'sessions': <Map<String, Object?>>[
            <String, Object?>{
              'agent': 'antigravity',
              'workspace': 'phone-desktop-control',
              'state': 'working',
              'last_activity_at': '2026-12-31T10:42:00Z',
              'source': 'orca',
            },
            <String, Object?>{
              'agent': 'codex',
              'workspace': 'desk-console',
              'state': 'waiting',
              'last_activity_at': '2026-12-31T10:39:35Z',
              'source': 'codex_local',
              'quota': <String, Object?>{
                'used_percent': 14.0,
                'window_minutes': 43200,
                'resets_at': 1738131300,
              },
            },
            <String, Object?>{
              'agent': 'claude',
              'workspace': 'notes',
              'state': 'idle',
              'last_activity_at': '2026-12-31T08:10:00Z',
              'source': 'claude_local',
            },
          ],
          'note': 'Read-only local Codex state',
        });
        channel.serverSend(<String, Object?>{
          'type': 'agy_usage',
          'ok': true,
          'fetched_at': '2026-12-31T10:42:35Z',
          'stale': false,
          'error': null,
          'cooldown_remaining_seconds': 0,
          'groups': <Map<String, Object?>>[
            <String, Object?>{
              'name': 'Gemini Models',
              'buckets': <Map<String, Object?>>[
                <String, Object?>{
                  'id': 'gemini-weekly',
                  'name': 'Weekly Limit Remaining',
                  'window': 'weekly',
                  'remaining_fraction': 0.56,
                  'remaining_percent': 56,
                  'reset_time': '2027-01-04T17:21:43Z',
                },
              ],
            },
          ],
        });
        await tester.pump();

        // GPU card, Antigravity quota card, and Codex AI Sessions strip all render cleanly.
        expect(find.byKey(const Key('metrics_gpu_card')), findsOneWidget);
        expect(find.byKey(const Key('agy_usage_card')), findsOneWidget);
        expect(find.byKey(const Key('ai_sessions_card')), findsOneWidget);
        expect(find.text('Antigravity 額度'), findsOneWidget);
        expect(find.text('Gemini Models'), findsOneWidget);
        expect(find.text('56%'), findsOneWidget);

        // Codex is preserved in AiSessionsCard; unreadable Claude/Antigravity chips are replaced.
        final aiCardFinder = find.byKey(const Key('ai_sessions_card'));
        expect(
          find.descendant(of: aiCardFinder, matching: find.text('Codex')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.text('等待中')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.text('3分鐘前')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.text('額度 14%')),
          findsOneWidget,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.text('Antigravity')),
          findsNothing,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.text('Claude')),
          findsNothing,
        );

        // Strictly read-only: zero Allow/Deny or button widgets inside AiSessionsCard.
        expect(
          find.descendant(of: aiCardFinder, matching: find.textContaining('Allow')),
          findsNothing,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.textContaining('Deny')),
          findsNothing,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.byType(ElevatedButton)),
          findsNothing,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.byType(FilledButton)),
          findsNothing,
        );
        expect(
          find.descendant(of: aiCardFinder, matching: find.byType(IconButton)),
          findsNothing,
        );
        expect(find.byType(BackdropFilter), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });
  });
}
