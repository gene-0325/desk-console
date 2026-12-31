import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/metrics_page.dart';
import 'package:desk_console/ui/widgets/agy_usage_card.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/format_utils.dart';

import 'test_helpers.dart';

void _setLandscapeViewport(WidgetTester tester, {Size size = const Size(1280, 720)}) {
  tester.view.physicalSize = size;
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

  group('AgyUsageCard widget tests', () {
    testWidgets(
        'generically renders unknown groups & bucket IDs, full-quota label, local timestamp, and dynamic countdown timer',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      var currentNow = DateTime.utc(2026, 12, 31, 10, 42, 0);
      final fetchedAt = DateTime.utc(2026, 12, 31, 10, 42, 35);

      final usage = AgyUsageMessage(
        ok: true,
        fetchedAt: fetchedAt,
        stale: false,
        groups: <AgyUsageGroup>[
          AgyUsageGroup(
            name: 'Future Quantum Models',
            description: 'Custom unknown provider group',
            buckets: <AgyUsageBucket>[
              AgyUsageBucket(
                id: 'quantum-monthly',
                name: 'Monthly Compute',
                window: '30d',
                remainingFraction: 0.5649,
                remainingPercent: 56,
                resetTime: currentNow.add(const Duration(days: 4, hours: 6, minutes: 20)),
              ),
              AgyUsageBucket(
                id: 'quantum-burst',
                name: 'Burst Window',
                window: '15m',
                remainingFraction: 0.20,
                remainingPercent: 20,
                resetTime: currentNow.add(const Duration(minutes: 12)),
              ),
            ],
          ),
          const AgyUsageGroup(
            name: 'Experimental Third-Party Pool',
            buckets: <AgyUsageBucket>[
              AgyUsageBucket(
                id: 'exp-unlimited-cap',
                name: 'Weekly Pool',
                window: 'weekly',
                remainingFraction: 1.0,
                remainingPercent: 100,
                resetTime: null,
                description: null,
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AgyUsageCard(
                usage: usage,
                accentColor: DarkGlassPalette.defaultAccent,
                nowProvider: () => currentNow,
                countdownRefreshInterval: const Duration(seconds: 10),
                onRefresh: () {},
              ),
            ),
          ),
        ),
      );

      // Generic group & bucket rendering without hardcoded IDs.
      expect(find.byKey(const Key('agy_usage_card')), findsOneWidget);
      expect(find.text('Future Quantum Models'), findsOneWidget);
      expect(find.text('Experimental Third-Party Pool'), findsOneWidget);
      expect(find.byKey(const Key('agy_usage_bucket_quantum-monthly')), findsOneWidget);
      expect(find.byKey(const Key('agy_usage_bucket_quantum-burst')), findsOneWidget);
      expect(find.byKey(const Key('agy_usage_bucket_exp-unlimited-cap')), findsOneWidget);
      expect(find.text('30d'), findsOneWidget);
      expect(find.text('15m'), findsOneWidget);
      expect(find.text('56%'), findsOneWidget);
      expect(find.text('20%'), findsOneWidget);
      expect(find.text('100%'), findsOneWidget);

      // Full quota with null reset_time shows 尚未使用／滿額.
      expect(find.text('尚未使用／滿額'), findsOneWidget);

      // Local timestamp formatting.
      expect(
        find.text('更新於 ${FormatUtils.formatLocalTimeHms(fetchedAt)}'),
        findsOneWidget,
      );

      // Initial countdown values.
      expect(find.text('4天 6小時後重置'), findsOneWidget);
      expect(find.text('12分後重置'), findsOneWidget);

      // Advance clock by 12 minutes + trigger periodic timer -> burst bucket expires to 即將重置.
      currentNow = currentNow.add(const Duration(minutes: 12, seconds: 5));
      await tester.pump(const Duration(seconds: 10));
      expect(find.text('即將重置'), findsOneWidget);

      // Zero BackdropFilter anywhere.
      expect(find.byType(BackdropFilter), findsNothing);

      // Unmount cleanly without timer leak.
      await tester.pumpWidget(const SizedBox.shrink());
    });

    testWidgets(
        'preserves old groups, marks stale timestamp, and displays error banner when ok: false and stale: true',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      final fetchedAt = DateTime.utc(2026, 12, 31, 10, 39, 35);
      final staleUsage = AgyUsageMessage(
        ok: false,
        fetchedAt: fetchedAt,
        stale: true,
        error: 'agy CLI timed out after 10s',
        cooldownRemainingSeconds: 0,
        groups: const <AgyUsageGroup>[
          AgyUsageGroup(
            name: 'Gemini Models',
            buckets: <AgyUsageBucket>[
              AgyUsageBucket(
                id: 'gemini-weekly',
                name: 'Weekly Limit Remaining',
                window: 'weekly',
                remainingFraction: 0.56,
                remainingPercent: 56,
                resetTime: null,
              ),
            ],
          ),
        ],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AgyUsageCard(
                usage: staleUsage,
                accentColor: DarkGlassPalette.defaultAccent,
                onRefresh: () {},
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('agy_usage_stale_badge')), findsOneWidget);
      expect(find.text('舊資料'), findsOneWidget);
      expect(
        find.text('更新於 ${FormatUtils.formatLocalTimeHms(fetchedAt)}'),
        findsOneWidget,
      );
      expect(find.byKey(const Key('agy_usage_error_banner')), findsOneWidget);
      expect(find.text('agy CLI timed out after 10s'), findsOneWidget);

      // Preserved quota group is still displayed cleanly.
      expect(find.text('Gemini Models'), findsOneWidget);
      expect(find.text('56%'), findsOneWidget);
      expect(find.byKey(const Key('agy_usage_empty_error')), findsNothing);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets(
        'renders error state with retry button when ok: false and groups is empty',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      var refreshTapCount = 0;
      const emptyErrorUsage = AgyUsageMessage(
        ok: false,
        fetchedAt: null,
        stale: false,
        error: 'agy CLI not found on PATH',
        groups: <AgyUsageGroup>[],
      );

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.dark(useMaterial3: true),
          home: Scaffold(
            body: Padding(
              padding: const EdgeInsets.all(16),
              child: AgyUsageCard(
                usage: emptyErrorUsage,
                accentColor: DarkGlassPalette.defaultAccent,
                onRefresh: () => refreshTapCount += 1,
              ),
            ),
          ),
        ),
      );

      expect(find.byKey(const Key('agy_usage_empty_error')), findsOneWidget);
      expect(find.text('agy CLI not found on PATH'), findsOneWidget);
      expect(find.byKey(const Key('agy_usage_retry_button')), findsOneWidget);

      await tester.tap(find.byKey(const Key('agy_usage_retry_button')));
      await tester.pump();
      expect(refreshTapCount, 1);
      expect(find.byType(BackdropFilter), findsNothing);
    });

    testWidgets(
        'manual refresh sends refresh_agy_usage, shows loading spinner, syncs 30s cooldown disabled state, and re-enables after countdown',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester);

      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'refresh-${++reqSeq}',
        pingInterval: const Duration(minutes: 5),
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
                padding: const EdgeInsets.all(12),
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
          'buttons': const <Object?>[],
        });
        channel.serverSend(<String, Object?>{
          'type': 'metrics',
          'timestamp': 1735539480000,
          'cpu_percent': 22.0,
          'memory_percent': 48.0,
          'memory_used_bytes': 8589934592,
          'memory_total_bytes': 17179869184,
          'net_upload_bps': 1000,
          'net_download_bps': 4000,
          'uptime_seconds': 3600,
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
                  'id': 'gemini-5h',
                  'name': 'Five Hour Limit Remaining',
                  'window': '5h',
                  'remaining_fraction': 0.90,
                  'remaining_percent': 90,
                  'reset_time': '2026-12-31T14:49:35Z',
                },
              ],
            },
          ],
        });
        await tester.pump();

        expect(find.text('4小時 7分後重置'), findsOneWidget);

        // Tap refresh button -> sends refresh_agy_usage & shows in-flight spinner.
        final refreshButtonFinder =
            find.byKey(const Key('agy_usage_refresh_button'));
        expect(refreshButtonFinder, findsOneWidget);
        await tester.tap(refreshButtonFinder);
        await tester.pump();

        expect(channel.sentJsonMessages.last, <String, Object?>{
          'type': 'refresh_agy_usage',
          'request_id': 'refresh-1',
        });
        expect(
          find.byKey(const Key('agy_usage_refresh_loading')),
          findsOneWidget,
        );
        expect(
          tester.widget<OutlinedButton>(refreshButtonFinder).onPressed,
          isNull,
        );

        // Server responds with 30s cooldown.
        channel.serverSend(<String, Object?>{
          'type': 'agy_usage_refresh_result',
          'request_id': 'refresh-1',
          'ok': true,
          'cooldown_remaining_seconds': 30,
          'message': 'Usage refreshed',
        });
        await tester.pump();

        expect(
          find.byKey(const Key('agy_usage_refresh_loading')),
          findsNothing,
        );
        expect(find.text('30s'), findsOneWidget);
        expect(
          tester.widget<OutlinedButton>(refreshButtonFinder).onPressed,
          isNull,
        );

        // Advance 2 seconds -> displays 28s, still disabled & tapping sends nothing.
        final sentCountBeforeTap = channel.sentJsonMessages.length;
        await tester.pump(const Duration(seconds: 2));
        expect(find.text('28s'), findsOneWidget);
        await tester.tap(refreshButtonFinder);
        await tester.pump();
        expect(channel.sentJsonMessages.length, sentCountBeforeTap);

        // Advance remaining 28 seconds -> cooldown finishes and button re-enables.
        await tester.pump(const Duration(seconds: 28));
        expect(find.text('28s'), findsNothing);
        expect(find.text('重整'), findsOneWidget);
        expect(
          tester.widget<OutlinedButton>(refreshButtonFinder).onPressed,
          isNotNull,
        );

        // Tapping again now sends a second refresh_agy_usage request.
        await tester.tap(refreshButtonFinder);
        await tester.pump();
        expect(channel.sentJsonMessages.last, <String, Object?>{
          'type': 'refresh_agy_usage',
          'request_id': 'refresh-2',
        });
        expect(find.byType(BackdropFilter), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });
  });
}
