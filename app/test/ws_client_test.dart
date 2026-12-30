import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/action_throttle.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/reconnect_policy.dart';
import 'package:desk_console/services/ws_client.dart';

import 'test_helpers.dart';

Future<void> _pumpEventQueue([int turns = 4]) async {
  for (var i = 0; i < turns; i++) {
    await Future<void>.delayed(Duration.zero);
  }
}

void main() {
  const sampleConfig = ConnectionConfig(
    host: '192.168.1.100',
    port: 8765,
    token: 'test-pairing-token',
  );

  final sampleButtons = <Map<String, Object?>>[
    <String, Object?>{
      'id': 'browser',
      'label': '瀏覽器',
      'icon': '🌐',
      'color': '#2563EB',
    },
    <String, Object?>{
      'id': 'downloads',
      'label': '下載資料夾',
      'icon': '📁',
      'color': '#D97706',
    },
  ];

  group('DeskConsoleController', () {
    test('loads saved settings, sends hello, and populates buttons on welcome',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final createdChannels = <FakeWebSocketChannel>[];
      final requestedUris = <Uri>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri uri) {
          requestedUris.add(uri);
          final ch = FakeWebSocketChannel();
          createdChannels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();

      expect(requestedUris, <Uri>[Uri.parse('ws://192.168.1.100:8765/ws')]);
      expect(createdChannels, hasLength(1));

      final channel = createdChannels.first;
      expect(channel.sentJsonMessages, hasLength(1));
      expect(channel.sentJsonMessages.first, <String, Object?>{
        'type': 'hello',
        'token': 'test-pairing-token',
        'app_version': '0.1.0',
        'protocol_version': '0.4',
      });

      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.2.0',
        'protocol_version': '0.3',
        'buttons': sampleButtons,
        'theme': <String, Object?>{
          'style': 'dark_glass',
          'accent': '#22D3EE',
        },
      });
      await _pumpEventQueue();

      expect(controller.connectionState, ConsoleConnectionState.connected);
      expect(controller.isConnected, isTrue);
      expect(controller.serverVersion, '0.2.0');
      expect(
        controller.theme,
        const ConsoleThemeConfig(style: 'dark_glass', accent: '#22D3EE'),
      );
      expect(controller.buttons, hasLength(2));
      expect(controller.buttons.first.id, 'browser');
      expect(controller.buttons.last.id, 'downloads');
    });

    test(
        'applies buttons_updated live without reconnecting, prunes stale state, and triggers newly added actions',
        () async {
      var reqCounter = 0;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final createdChannels = <FakeWebSocketChannel>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'live-req-${++reqCounter}',
        buttonFeedbackDuration: const Duration(seconds: 5),
        channelFactory: (Uri _) {
          final ch = FakeWebSocketChannel();
          createdChannels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();
      expect(createdChannels, hasLength(1));

      final channel = createdChannels.first;
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.2.0',
        'protocol_version': '0.3',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      expect(controller.isConnected, isTrue);
      expect(controller.theme, ConsoleThemeConfig.defaults);

      // Put `downloads` into a temporary feedback state before removing it.
      expect(controller.triggerAction('downloads'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'action_result',
        'request_id': 'live-req-1',
        'action_id': 'downloads',
        'ok': true,
        'message': 'Opened downloads',
      });
      await _pumpEventQueue();
      expect(
        controller.buttonStateFor('downloads'),
        ActionButtonVisualState.success,
      );

      // Server broadcasts buttons_updated with new button & updated theme.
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
        ],
        'theme': <String, Object?>{
          'style': 'dark_glass',
          'accent': '#F472B6',
        },
      });
      await _pumpEventQueue();

      // Connection stayed alive with zero reconnects.
      expect(createdChannels, hasLength(1));
      expect(controller.connectionState, ConsoleConnectionState.connected);
      expect(controller.isConnected, isTrue);
      expect(
        controller.buttons.map((ConsoleButton b) => b.id).toList(),
        <String>['browser', 'vscode'],
      );
      expect(
        controller.theme,
        const ConsoleThemeConfig(style: 'dark_glass', accent: '#F472B6'),
      );
      // Removed button's feedback state was pruned back to idle.
      expect(
        controller.buttonStateFor('downloads'),
        ActionButtonVisualState.idle,
      );

      // Tapping newly added button sends its action_id on the live socket.
      expect(controller.triggerAction('vscode'), isTrue);
      expect(channel.sentJsonMessages.last, <String, Object?>{
        'type': 'action',
        'request_id': 'live-req-2',
        'action_id': 'vscode',
      });

      // Receiving buttons_updated without theme preserves existing theme.
      channel.serverSend(<String, Object?>{
        'type': 'buttons_updated',
        'buttons': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'vscode',
            'label': 'VS Code',
            'icon': '💻',
            'color': '#007ACC',
          },
        ],
      });
      await _pumpEventQueue();
      expect(
        controller.theme,
        const ConsoleThemeConfig(style: 'dark_glass', accent: '#F472B6'),
      );
    });

    test('enters authFailed on close code 4001 and stops auto-reconnect',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final createdChannels = <FakeWebSocketChannel>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(milliseconds: 25),
          maxDelay: Duration(milliseconds: 100),
        ),
        channelFactory: (Uri _) {
          final ch = FakeWebSocketChannel();
          createdChannels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();
      expect(createdChannels, hasLength(1));

      await createdChannels.first.serverClose(
        code: ProtocolConstants.closeCodeUnauthorized,
        reason: 'Unauthorized',
      );
      await _pumpEventQueue();

      expect(controller.connectionState, ConsoleConnectionState.authFailed);
      expect(controller.authErrorMessage, isNotNull);

      // Wait longer than reconnect backoff and verify no retry was scheduled.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(createdChannels, hasLength(1));
      expect(controller.connectionState, ConsoleConnectionState.authFailed);
    });

    test('enters authFailed on welcome with ok: false and stops reconnect',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final createdChannels = <FakeWebSocketChannel>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(milliseconds: 25),
          maxDelay: Duration(milliseconds: 100),
        ),
        channelFactory: (Uri _) {
          final ch = FakeWebSocketChannel();
          createdChannels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();

      createdChannels.first.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': false,
        'server_version': '0.1.0',
        'protocol_version': '0.2',
        'buttons': const <Object?>[],
        'message': 'Invalid token',
      });
      await _pumpEventQueue();

      expect(controller.connectionState, ConsoleConnectionState.authFailed);
      expect(controller.authErrorMessage, 'Invalid token');

      await Future<void>.delayed(const Duration(milliseconds: 70));
      expect(createdChannels, hasLength(1));
    });

    test(
        'dispatches action, tracks request_id feedback, handles failure/timeout, and enforces 1s throttle',
        () async {
      var currentTime = DateTime(2026, 12, 29, 12, 0, 0);
      var reqCounter = 0;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      final controller = DeskConsoleController(
        settingsStorage: storage,
        actionThrottle: ActionThrottle(
          cooldown: const Duration(seconds: 1),
          now: () => currentTime,
        ),
        requestIdGenerator: () => 'req-${++reqCounter}',
        now: () => currentTime,
        actionTimeout: const Duration(milliseconds: 60),
        buttonFeedbackDuration: const Duration(milliseconds: 40),
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );
      addTearDown(controller.dispose);

      final events = <ActionFeedbackEvent>[];
      final sub = controller.feedbackEvents.listen(events.add);
      addTearDown(sub.cancel);

      await controller.initialize();
      await _pumpEventQueue();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.1.0',
        'protocol_version': '0.2',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // 1. Trigger success action.
      expect(controller.triggerAction('browser'), isTrue);
      expect(
        controller.buttonStateFor('browser'),
        ActionButtonVisualState.loading,
      );
      expect(channel.sentJsonMessages.last, <String, Object?>{
        'type': 'action',
        'request_id': 'req-1',
        'action_id': 'browser',
      });

      // Duplicate tap while loading / within 1s cooldown must be blocked.
      expect(controller.triggerAction('browser'), isFalse);

      // Server replies ok: true.
      channel.serverSend(<String, Object?>{
        'type': 'action_result',
        'request_id': 'req-1',
        'action_id': 'browser',
        'ok': true,
        'message': 'Launched 瀏覽器',
      });
      await _pumpEventQueue();

      expect(
        controller.buttonStateFor('browser'),
        ActionButtonVisualState.success,
      );
      expect(events, hasLength(1));
      expect(events.last.ok, isTrue);
      expect(events.last.message, 'Launched 瀏覽器');

      // Still throttled before 1s elapses even after completion.
      expect(controller.triggerAction('browser'), isFalse);

      // Visual state resets back to idle after feedback duration.
      await Future<void>.delayed(const Duration(milliseconds: 60));
      expect(
        controller.buttonStateFor('browser'),
        ActionButtonVisualState.idle,
      );

      // 2. Different button is allowed immediately; test ok: false response.
      expect(controller.triggerAction('downloads'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'action_result',
        'request_id': 'req-2',
        'action_id': 'downloads',
        'ok': false,
        'error_code': ProtocolErrorCode.unknownAction,
        'message': 'Unknown action_id: downloads',
      });
      await _pumpEventQueue();

      expect(
        controller.buttonStateFor('downloads'),
        ActionButtonVisualState.failure,
      );
      expect(events.last.ok, isFalse);
      expect(events.last.errorCode, ProtocolErrorCode.unknownAction);

      // 3. Advance clock past 1s cooldown and verify action timeout handling.
      currentTime = currentTime.add(const Duration(seconds: 2));
      expect(controller.triggerAction('browser'), isTrue);
      expect(
        controller.buttonStateFor('browser'),
        ActionButtonVisualState.loading,
      );

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(
        controller.buttonStateFor('browser'),
        ActionButtonVisualState.failure,
      );
      expect(events.last.ok, isFalse);
      expect(events.last.message, contains('逾時'));
    });

    test('schedules exponential backoff reconnect and resets counter on welcome',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final channels = <FakeWebSocketChannel>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(milliseconds: 30),
          maxDelay: Duration(milliseconds: 120),
        ),
        channelFactory: (Uri _) {
          final ch = FakeWebSocketChannel();
          channels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();
      expect(channels, hasLength(1));

      // Non-4001 drop triggers first reconnect (30ms).
      await channels[0].serverClose(code: 1006, reason: 'Network drop');
      await _pumpEventQueue();
      expect(controller.connectionState, ConsoleConnectionState.reconnecting);
      expect(controller.reconnectAttempt, 1);
      expect(controller.nextReconnectDelay, const Duration(milliseconds: 30));

      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(channels, hasLength(2));

      // Second drop triggers 60ms backoff.
      await channels[1].serverClose(code: 1006, reason: 'Still offline');
      await _pumpEventQueue();
      expect(controller.reconnectAttempt, 2);
      expect(controller.nextReconnectDelay, const Duration(milliseconds: 60));

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(channels, hasLength(3));

      // Successful welcome resets reconnectAttempt back to 0.
      channels[2].serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.1.0',
        'protocol_version': '0.2',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      expect(controller.connectionState, ConsoleConnectionState.connected);
      expect(controller.reconnectAttempt, 0);
    });

    test('handles ping/pong heartbeat, echoes server ping, and reconnects on pong timeout',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final channels = <FakeWebSocketChannel>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        pingInterval: const Duration(milliseconds: 50),
        pongTimeout: const Duration(milliseconds: 40),
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(milliseconds: 30),
          maxDelay: Duration(milliseconds: 120),
        ),
        channelFactory: (Uri _) {
          final ch = FakeWebSocketChannel();
          channels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();
      channels.first.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.1.0',
        'protocol_version': '0.2',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // Forward-compatibility: unknown future message types & malformed frames ignored.
      channels.first.serverSend(<String, Object?>{
        'type': 'future_event_v99',
        'value': 31.2,
      });
      channels.first.serverSendRaw('not-json');
      await _pumpEventQueue();
      expect(controller.isConnected, isTrue);

      // Server-initiated ping must be echoed with matching timestamp pong.
      channels.first.serverSend(<String, Object?>{
        'type': 'ping',
        'timestamp': 1735452000123,
      });
      await _pumpEventQueue();
      expect(
        channels.first.sentJsonMessages.any(
          (Map<String, Object?> msg) =>
              msg['type'] == 'pong' && msg['timestamp'] == 1735452000123,
        ),
        isTrue,
      );

      // Wait for client ping; respond with matching pong -> stays connected.
      await Future<void>.delayed(const Duration(milliseconds: 65));
      final sentPings = channels.first.sentJsonMessages
          .where((Map<String, Object?> msg) => msg['type'] == 'ping')
          .toList();
      expect(sentPings, isNotEmpty);

      final firstPingTs = sentPings.first['timestamp']! as int;
      channels.first.serverSend(<String, Object?>{
        'type': 'pong',
        'timestamp': firstPingTs,
      });
      await Future<void>.delayed(const Duration(milliseconds: 30));
      expect(controller.isConnected, isTrue);

      // Let next ping go unanswered past pongTimeout -> triggers reconnect.
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(
        controller.connectionState == ConsoleConnectionState.reconnecting ||
            channels.length >= 2,
        isTrue,
      );
    });

    test('tracks latestMetrics and caps rolling histories at 60 samples',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.4.0',
        'protocol_version': '0.4',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // Emit 65 metrics samples; rolling histories must stay capped at 60.
      for (var i = 1; i <= 65; i++) {
        channel.serverSend(<String, Object?>{
          'type': 'metrics',
          'timestamp': 1735452000000 + i * 1000,
          'cpu_percent': i.toDouble(),
          'memory_percent': 55.0,
          'memory_used_bytes': 8589934592,
          'memory_total_bytes': 17179869184,
          'net_upload_bps': i * 100,
          'net_download_bps': i * 1000,
          'uptime_seconds': 3600 + i,
        });
      }
      await _pumpEventQueue();

      expect(controller.latestMetrics, isNotNull);
      expect(controller.latestMetrics!.cpuPercent, 65.0);
      expect(controller.cpuHistory, hasLength(60));
      expect(controller.cpuHistory.first, 6.0);
      expect(controller.cpuHistory.last, 65.0);
      expect(controller.netDownHistory, hasLength(60));
      expect(controller.netDownHistory.first, 6000.0);
      expect(controller.netDownHistory.last, 65000.0);
      expect(controller.netUpHistory, hasLength(60));
      expect(controller.netUpHistory.first, 600.0);
      expect(controller.netUpHistory.last, 6500.0);
    });

    test('loads, toggles, and persists Night Dim mode via DeviceControlService',
        () async {
      final storage = InMemorySettingsStorage(nightDimEnabled: true);
      final appliedNightDim = <bool>[];
      final deviceControl = DeviceControlService(
        enableWakelock: () async {},
        disableWakelock: () async {},
        onSetNightDim: (bool enabled) async {
          appliedNightDim.add(enabled);
        },
      );

      final controller = DeskConsoleController(
        settingsStorage: storage,
        deviceControlService: deviceControl,
        channelFactory: (Uri _) => FakeWebSocketChannel(),
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      expect(controller.nightDimEnabled, isTrue);
      expect(appliedNightDim, <bool>[true]);

      await controller.setNightDimEnabled(false);
      expect(controller.nightDimEnabled, isFalse);
      expect(storage.nightDimEnabled, isFalse);
      expect(storage.saveNightDimCount, 1);
      expect(appliedNightDim, <bool>[true, false]);
    });

    test(
        'updates aiSessions and aiSessionsNote in place without disconnecting or disturbing buttons/metrics',
        () async {
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final channels = <FakeWebSocketChannel>[];

      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) {
          final ch = FakeWebSocketChannel();
          channels.add(ch);
          return ch;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await _pumpEventQueue();
      expect(channels, hasLength(1));

      channels.first.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.4.0',
        'protocol_version': '0.4',
        'buttons': sampleButtons,
      });
      channels.first.serverSend(<String, Object?>{
        'type': 'metrics',
        'timestamp': 1735539600000,
        'cpu_percent': 20.0,
        'memory_percent': 50.0,
        'memory_used_bytes': 8589934592,
        'memory_total_bytes': 17179869184,
        'net_upload_bps': 1000,
        'net_download_bps': 5000,
        'uptime_seconds': 3600,
      });
      await _pumpEventQueue();

      expect(controller.aiSessions, isEmpty);
      expect(controller.aiSessionsNote, isNull);

      channels.first.serverSend(<String, Object?>{
        'type': 'ai_sessions',
        'timestamp': 1735539601000,
        'sessions': <Map<String, Object?>>[
          <String, Object?>{
            'agent': 'antigravity',
            'workspace': 'phone-desktop-control',
            'state': 'working',
            'last_activity_at': '2026-12-30T06:15:00Z',
            'source': 'orca',
          },
          <String, Object?>{
            'agent': 'codex',
            'workspace': 'phone-desktop-control',
            'state': 'idle',
            'last_activity_at': '2026-12-30T06:12:00Z',
            'source': 'orca',
            'quota': <String, Object?>{
              'used_percent': 14.0,
              'window_minutes': 43200,
              'resets_at': 1738131300,
            },
          },
        ],
        'note': 'Read-only local state',
      });
      await _pumpEventQueue();

      expect(channels, hasLength(1));
      expect(controller.isConnected, isTrue);
      expect(controller.buttons, hasLength(2));
      expect(controller.latestMetrics, isNotNull);
      expect(controller.aiSessions, hasLength(2));
      expect(controller.aiSessions.first.agent, 'antigravity');
      expect(controller.aiSessions.last.quota?.usedPercent, 14.0);
      expect(controller.aiSessionsNote, 'Read-only local state');
    });
  });
}
