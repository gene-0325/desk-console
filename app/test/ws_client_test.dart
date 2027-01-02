import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/action_throttle.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/reconnect_policy.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/utils/approval_hash.dart';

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
        'protocol_version': '0.9',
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

    test(
        'never dispatches action for folder id and preserves/prunes child button states on buttons_updated',
        () async {
      var reqCounter = 0;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'folder-req-${++reqCounter}',
        buttonFeedbackDuration: const Duration(seconds: 5),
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
        'server_version': '0.6.0',
        'protocol_version': '0.6',
        'buttons': <Map<String, Object?>>[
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
            ],
          },
        ],
      });
      await _pumpEventQueue();

      final messageCountBeforeFolderCall = channel.sentJsonMessages.length;

      // Attempting to trigger a folder ID must be blocked without sending action.
      expect(controller.triggerAction('folder_work'), isFalse);
      expect(channel.sentJsonMessages.length, messageCountBeforeFolderCall);

      // Triggering child actions sends action_id and records feedback state.
      expect(controller.triggerAction('editor'), isTrue);
      expect(controller.triggerAction('terminal'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'action_result',
        'request_id': 'folder-req-1',
        'action_id': 'editor',
        'ok': true,
        'message': 'Launched VS Code',
      });
      channel.serverSend(<String, Object?>{
        'type': 'action_result',
        'request_id': 'folder-req-2',
        'action_id': 'terminal',
        'ok': true,
        'message': 'Launched 終端機',
      });
      await _pumpEventQueue();

      expect(
        controller.buttonStateFor('editor'),
        ActionButtonVisualState.success,
      );
      expect(
        controller.buttonStateFor('terminal'),
        ActionButtonVisualState.success,
      );

      // buttons_updated keeps `editor` inside the folder but removes `terminal`.
      channel.serverSend(<String, Object?>{
        'type': 'buttons_updated',
        'buttons': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'folder_work',
            'kind': 'folder',
            'label': '工作工具 v2',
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
      await _pumpEventQueue();

      // Surviving child retains its active state; removed child is pruned to idle.
      expect(
        controller.buttonStateFor('editor'),
        ActionButtonVisualState.success,
      );
      expect(
        controller.buttonStateFor('terminal'),
        ActionButtonVisualState.idle,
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

    test(
        'handles agy_usage push, stale cache preservation, manual refresh_agy_usage, and cooldown countdown',
        () async {
      var reqCounter = 0;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'agy-req-${++reqCounter}',
        agyRefreshTimeout: const Duration(milliseconds: 80),
        agyCooldownTickInterval: const Duration(milliseconds: 25),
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
        'server_version': '0.5.0',
        'protocol_version': '0.5',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      expect(controller.agyUsage, isNull);
      expect(controller.isAgyUsageRefreshing, isFalse);
      expect(controller.agyCooldownRemainingSeconds, 0);

      // 1. Server pushes valid agy_usage snapshot.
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
      await _pumpEventQueue();

      expect(controller.agyUsage, isNotNull);
      expect(controller.agyUsage!.ok, isTrue);
      expect(controller.agyUsage!.groups, hasLength(1));

      // 2. Stale error push without groups defensively preserves prior groups & fetchedAt.
      channel.serverSend(<String, Object?>{
        'type': 'agy_usage',
        'ok': false,
        'fetched_at': null,
        'stale': true,
        'error': 'agy CLI timed out after 10s',
        'cooldown_remaining_seconds': 0,
        'groups': const <Object?>[],
      });
      await _pumpEventQueue();

      expect(controller.agyUsage!.ok, isFalse);
      expect(controller.agyUsage!.stale, isTrue);
      expect(controller.agyUsage!.error, 'agy CLI timed out after 10s');
      expect(controller.agyUsage!.groups, hasLength(1));
      expect(
        controller.agyUsage!.fetchedAt,
        DateTime.utc(2026, 12, 31, 10, 42, 35),
      );

      // 3. Manual refresh sends refresh_agy_usage with request_id & blocks duplicates in flight.
      expect(controller.refreshAgyUsage(), isTrue);
      expect(controller.isAgyUsageRefreshing, isTrue);
      expect(controller.refreshAgyUsage(), isFalse);
      expect(channel.sentJsonMessages.last, <String, Object?>{
        'type': 'refresh_agy_usage',
        'request_id': 'agy-req-1',
      });

      // 4. Server replies ok: true with cooldown_remaining_seconds: 3.
      channel.serverSend(<String, Object?>{
        'type': 'agy_usage_refresh_result',
        'request_id': 'agy-req-1',
        'ok': true,
        'cooldown_remaining_seconds': 3,
        'message': 'Usage refreshed',
      });
      await _pumpEventQueue();

      expect(controller.isAgyUsageRefreshing, isFalse);
      expect(controller.isAgyRefreshOnCooldown, isTrue);
      expect(controller.agyCooldownRemainingSeconds, 3);
      expect(controller.agyRefreshErrorMessage, isNull);
      // Blocked during cooldown.
      expect(controller.refreshAgyUsage(), isFalse);

      // Wait for 3 cooldown ticks (3 * 25ms) -> cooldown clears back to 0.
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(controller.agyCooldownRemainingSeconds, 0);
      expect(controller.isAgyRefreshOnCooldown, isFalse);

      // 5. Server replies COOLDOWN -> syncs remaining seconds & surfaces error message.
      expect(controller.refreshAgyUsage(), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'agy_usage_refresh_result',
        'request_id': 'agy-req-2',
        'ok': false,
        'error_code': ProtocolErrorCode.cooldown,
        'cooldown_remaining_seconds': 2,
        'message': 'Refresh on cooldown',
      });
      await _pumpEventQueue();

      expect(controller.isAgyUsageRefreshing, isFalse);
      expect(controller.agyCooldownRemainingSeconds, 2);
      expect(controller.agyRefreshErrorMessage, 'Refresh on cooldown');

      // Wait for cooldown to expire, then verify timeout clears loading state.
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.agyCooldownRemainingSeconds, 0);
      expect(controller.refreshAgyUsage(), isTrue);
      expect(controller.isAgyUsageRefreshing, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(controller.isAgyUsageRefreshing, isFalse);
      expect(controller.agyRefreshErrorMessage, contains('逾時'));
    });

    test(
        'deduplicates approval_request queue, enforces hash/expiry locks, handles approval_result & approval_resolved, disconnect fail-closed, and 5s timeout',
        () async {
      var reqCounter = 0;
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval({
        required String ref,
        String title = 'Run command',
        String fullContent = 'echo ok',
        String? overrideHash,
        Duration ttl = const Duration(seconds: 60),
      }) {
        final sha = overrideHash ??
            ApprovalHash.computeContentSha256(
              source: 'orca_worker',
              agent: 'antigravity',
              sessionLabel: 'desk-console',
              kind: 'command',
              title: title,
              fullContent: fullContent,
            );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': title,
          'full_content': fullContent,
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(ttl).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'appr-req-${++reqCounter}',
        now: () => fakeNow,
        approvalDecisionTimeout: const Duration(milliseconds: 60),
        approvalForwardTimeout: const Duration(milliseconds: 120),
        approvalAlreadyResolvedAutoDismissDelay:
            const Duration(milliseconds: 80),
        approvalTickInterval: const Duration(milliseconds: 25),
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(seconds: 10),
          maxDelay: Duration(seconds: 30),
        ),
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
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // 1. Queue deduplication by approval_ref.
      channel.serverSend(makeApproval(ref: 'ref-1'));
      channel.serverSend(makeApproval(ref: 'ref-1', title: 'Duplicate'));
      channel.serverSend(makeApproval(ref: 'ref-tampered', overrideHash: '0' * 64));
      await _pumpEventQueue();

      expect(controller.approvalQueue, hasLength(2));
      expect(controller.approvalQueue[0].approvalRef, 'ref-1');
      expect(controller.approvalQueue[0].request.title, 'Run command');
      expect(controller.approvalQueue[0].hashValid, isTrue);
      expect(controller.approvalQueue[1].approvalRef, 'ref-tampered');
      expect(controller.approvalQueue[1].hashValid, isFalse);

      // 2. Tampered item cannot be denied (returns false & sends zero frames).
      final sentBeforeTampered = channel.sentJsonMessages.length;
      expect(controller.denyApproval('ref-tampered'), isFalse);
      expect(channel.sentJsonMessages.length, sentBeforeTampered);

      // 3. Valid item Deny transitions to sending, blocks double-tap, resolves on approval_result.
      expect(controller.denyApproval('ref-1'), isTrue);
      expect(controller.approvalQueue[0].status, ApprovalItemStatus.sending);
      expect(controller.denyApproval('ref-1'), isFalse);
      expect(channel.sentJsonMessages.last['type'], 'approval_decision');
      expect(channel.sentJsonMessages.last['decision'], 'deny');
      expect(channel.sentJsonMessages.last['approval_ref'], 'ref-1');

      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'appr-req-1',
        'approval_ref': 'ref-1',
        'ok': true,
        'outcome': ApprovalOutcome.denied,
        'message': 'Deny decision recorded and forwarded',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue[0].status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue[0].outcome, ApprovalOutcome.denied);
      expect(controller.denyApproval('ref-1'), isFalse);

      // Card stays in queue until user explicitly dismisses it.
      expect(controller.dismissApproval('ref-1'), isTrue);
      expect(controller.dismissApproval('ref-tampered'), isTrue);
      expect(controller.approvalQueue, isEmpty);

      // 4. In-flight timeout (5s in prod, 60ms here) transitions to unknownResult (never success).
      channel.serverSend(makeApproval(ref: 'ref-timeout'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-timeout'), isTrue);
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.sending);

      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.unknownResult,
      );
      expect(
        controller.approvalQueue.first.statusMessage,
        '結果不明，請至電腦確認',
      );
      expect(controller.dismissApproval('ref-timeout'), isTrue);

      // 5. approval_resolved(already_resolved) locks immediately and auto-dismisses within 2s.
      channel.serverSend(makeApproval(ref: 'ref-ext'));
      await _pumpEventQueue();
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-ext',
        'outcome': ApprovalOutcome.alreadyResolved,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Already handled on PC',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.isResolved, isTrue);
      expect(
        controller.approvalQueue.first.outcome,
        ApprovalOutcome.alreadyResolved,
      );
      expect(
        controller.approvalQueue.first.statusMessage,
        '此請求已在電腦端處理',
      );
      expect(controller.denyApproval('ref-ext'), isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 120));
      expect(controller.approvalQueue, isEmpty);

      // 6. Disconnect fail-closed: keeps pending card visible and locks Deny immediately.
      channel.serverSend(makeApproval(ref: 'ref-disc'));
      await _pumpEventQueue();
      expect(
        controller.approvalQueue.first.canDeny(
          isConnected: controller.isConnected,
          now: fakeNow,
        ),
        isTrue,
      );

      await channel.serverClose(code: 1006, reason: 'Network drop');
      await _pumpEventQueue();

      expect(controller.isConnected, isFalse);
      expect(controller.approvalQueue, hasLength(1));
      expect(
        controller.approvalQueue.first.canDeny(
          isConnected: controller.isConnected,
          now: fakeNow,
        ),
        isFalse,
      );
      expect(controller.denyApproval('ref-disc'), isFalse);
      expect(controller.dismissApproval('ref-disc'), isTrue);
    });

    test(
        'two-phase deny_requested -> forwarding -> denied and delivery_failed',
        () async {
      var reqCounter = 0;
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(String ref) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(const Duration(seconds: 60)).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'fwd-req-${++reqCounter}',
        now: () => fakeNow,
        approvalDecisionTimeout: const Duration(milliseconds: 50),
        approvalForwardTimeout: const Duration(milliseconds: 250),
        approvalAlreadyResolvedAutoDismissDelay:
            const Duration(milliseconds: 50),
        approvalTickInterval: const Duration(milliseconds: 30),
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
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
        'pending_approval_refs': const <String>[],
      });
      await _pumpEventQueue();

      // Case A: deny_requested -> forwarding -> approval_resolved(denied).
      channel.serverSend(makeApproval('ref-ok'));
      await _pumpEventQueue();

      expect(controller.denyApproval('ref-ok'), isTrue);
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.sending);

      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'fwd-req-1',
        'approval_ref': 'ref-ok',
        'ok': true,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Forwarded to coordinator',
      });
      await _pumpEventQueue();

      final forwardingItem = controller.approvalQueue.first;
      expect(forwardingItem.status, ApprovalItemStatus.forwarding);
      expect(forwardingItem.isForwarding, isTrue);
      expect(forwardingItem.outcome, ApprovalOutcome.denyRequested);
      expect(forwardingItem.statusMessage, '已送出，等待電腦端執行拒絕…');
      expect(
        forwardingItem.canDeny(isConnected: true, now: fakeNow),
        isFalse,
      );
      expect(
        forwardingItem.canDismiss(isConnected: true, now: fakeNow),
        isTrue,
      );

      // Verify 5s ack timer was cancelled (wait past 50ms ack timeout -> stays forwarding).
      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.forwarding);

      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-ok',
        'outcome': ApprovalOutcome.denied,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Denied by coordinator',
      });
      await _pumpEventQueue();

      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.denied);
      expect(controller.approvalQueue.first.statusMessage, '已拒絕此請求');
      expect(controller.dismissApproval('ref-ok'), isTrue);

      // Case B: forwarding -> approval_resolved(delivery_failed) locks and NEVER auto-dismisses.
      channel.serverSend(makeApproval('ref-fail'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-fail'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'fwd-req-2',
        'approval_ref': 'ref-fail',
        'ok': true,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Forwarded',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.isForwarding, isTrue);

      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-fail',
        'outcome': ApprovalOutcome.deliveryFailed,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Coordinator busy',
      });
      await _pumpEventQueue();

      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(
        controller.approvalQueue.first.outcome,
        ApprovalOutcome.deliveryFailed,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(
          controller.approvalQueue.first.outcome!,
        ),
        isTrue,
      );
      expect(controller.denyApproval('ref-fail'), isFalse);

      // Wait longer than already_resolved delay (50ms) -> still visible before 2.0s failure auto-dismiss.
      await Future<void>.delayed(const Duration(milliseconds: 100));
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.dismissApproval('ref-fail'), isTrue);
    });

    test(
        'forwarding timeout and disconnect transition to unknownResult, and late approval_resolved overwrites it',
        () async {
      var reqCounter = 0;
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(String ref) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(const Duration(seconds: 60)).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'to-req-${++reqCounter}',
        now: () => fakeNow,
        approvalDecisionTimeout: const Duration(milliseconds: 80),
        approvalForwardTimeout: const Duration(milliseconds: 70),
        approvalAlreadyResolvedAutoDismissDelay:
            const Duration(milliseconds: 60),
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(seconds: 10),
          maxDelay: Duration(seconds: 30),
        ),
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
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // 1. Forwarding timeout -> unknownResult, dismissible, never auto-dismisses.
      channel.serverSend(makeApproval('ref-fwd-to'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-fwd-to'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'to-req-1',
        'approval_ref': 'ref-fwd-to',
        'ok': true,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Forwarded',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.isForwarding, isTrue);

      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.unknownResult,
      );
      expect(
        controller.approvalQueue.first.statusMessage,
        '電腦端回應逾時，請直接於電腦端確認',
      );
      expect(
        controller.approvalQueue.first.canDismiss(
          isConnected: true,
          now: fakeNow,
        ),
        isTrue,
      );
      expect(controller.denyApproval('ref-fwd-to'), isFalse);

      // 2. Late approval_resolved(denied) after unknownResult overwrites accurately.
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-fwd-to',
        'outcome': ApprovalOutcome.denied,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Late denied',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.denied);
      expect(controller.approvalQueue.first.statusMessage, '已拒絕此請求');
      expect(controller.dismissApproval('ref-fwd-to'), isTrue);

      // 3. Late approval_resolved(delivery_failed) after unknownResult overwrites accurately.
      channel.serverSend(makeApproval('ref-late-fail'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-late-fail'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 110));
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.unknownResult,
      );
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-late-fail',
        'outcome': ApprovalOutcome.deliveryFailed,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Late delivery failed',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(
        controller.approvalQueue.first.outcome,
        ApprovalOutcome.deliveryFailed,
      );
      expect(controller.dismissApproval('ref-late-fail'), isTrue);

      // 4. Disconnect while forwarding cancels forward timer and transitions to unknownResult.
      channel.serverSend(makeApproval('ref-disc-fwd'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-disc-fwd'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'to-req-3',
        'approval_ref': 'ref-disc-fwd',
        'ok': true,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Forwarded',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.isForwarding, isTrue);

      await channel.serverClose(code: 1006, reason: 'Drop');
      await _pumpEventQueue();
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.unknownResult,
      );
      expect(controller.approvalQueue.first.statusMessage, contains('連線中斷'));
      expect(
        controller.approvalQueue.first.canDismiss(
          isConnected: false,
          now: fakeNow,
        ),
        isTrue,
      );
    });

    test(
        'countdown ticker expires pending and sending at 0s (and locks pending <= 3s), but never expires forwarding against old expiresAt',
        () async {
      var reqCounter = 0;
      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(String ref, Duration ttl) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(ttl).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'tick-req-${++reqCounter}',
        now: () => fakeNow,
        approvalDecisionTimeout: const Duration(seconds: 5),
        approvalForwardTimeout: const Duration(seconds: 60),
        approvalTickInterval: const Duration(milliseconds: 25),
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
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      var tickNotifications = 0;
      void onNotify() => tickNotifications += 1;
      controller.addListener(onNotify);

      // 1. Pending state: enforces <= 3s lock and expires locally at 0s.
      channel.serverSend(makeApproval('ref-exp-pend', const Duration(seconds: 10)));
      await _pumpEventQueue();
      expect(
        controller.approvalQueue.first.canDeny(isConnected: true, now: fakeNow),
        isTrue,
      );

      fakeNow = fakeNow.add(const Duration(seconds: 7));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(controller.approvalQueue.first.remainingSecondsAt(fakeNow), 3);
      expect(
        controller.approvalQueue.first.isNearExpiryLockedAt(fakeNow),
        isTrue,
      );
      expect(
        controller.approvalQueue.first.canDeny(isConnected: true, now: fakeNow),
        isFalse,
      );
      expect(controller.denyApproval('ref-exp-pend'), isFalse);

      fakeNow = fakeNow.add(const Duration(seconds: 3));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.expired);
      expect(controller.approvalQueue.first.expiredLocally, isTrue);
      expect(controller.dismissApproval('ref-exp-pend'), isTrue);

      // 2. Expiry while in `sending` state still flips to expired at 0s.
      channel.serverSend(makeApproval('ref-exp-send', const Duration(seconds: 10)));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-exp-send'), isTrue);
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.sending);

      tickNotifications = 0;
      fakeNow = fakeNow.add(const Duration(seconds: 4));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(tickNotifications, greaterThan(0));
      expect(controller.approvalQueue.first.remainingSecondsAt(fakeNow), 6);
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.sending);

      fakeNow = fakeNow.add(const Duration(seconds: 6));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.expired);
      expect(controller.approvalQueue.first.expiredLocally, isTrue);
      expect(controller.dismissApproval('ref-exp-send'), isTrue);

      // 3. `forwarding` state must NOT expire when original `expiresAt` hits 0s,
      // and must still accept a late server `approval_resolved(denied)`.
      channel.serverSend(makeApproval('ref-exp-fwd', const Duration(seconds: 10)));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-exp-fwd'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'tick-req-2',
        'approval_ref': 'ref-exp-fwd',
        'ok': true,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Forwarded',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.isForwarding, isTrue);

      tickNotifications = 0;
      fakeNow = fakeNow.add(const Duration(seconds: 5));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(tickNotifications, greaterThan(0));
      expect(controller.approvalQueue.first.remainingSecondsAt(fakeNow), 5);
      expect(controller.approvalQueue.first.isForwarding, isTrue);

      // Advance well past original 10s expiresAt -> stays forwarding, never expired.
      fakeNow = fakeNow.add(const Duration(seconds: 15));
      await Future<void>.delayed(const Duration(milliseconds: 40));
      final stillForwarding = controller.approvalQueue.first;
      expect(stillForwarding.status, ApprovalItemStatus.forwarding);
      expect(stillForwarding.isForwarding, isTrue);
      expect(stillForwarding.expiredLocally, isFalse);
      expect(stillForwarding.isExpiredAt(fakeNow), isFalse);
      expect(stillForwarding.remainingSecondsAt(fakeNow), 0);

      // Late server approval_resolved(denied) still settles cleanly.
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-exp-fwd',
        'outcome': ApprovalOutcome.denied,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Denied during 60s grace',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.denied);
      expect(controller.approvalQueue.first.statusMessage, '已拒絕此請求');
      expect(controller.approvalQueue.first.isExpiredAt(fakeNow), isFalse);
      controller.removeListener(onNotify);
    });

    testWidgets(
        'default approvalForwardTimeout is 60s (45s and 59s do not time out; 60s transitions to unknownResult even past original expiresAt)',
        (WidgetTester tester) async {
      var reqCounter = 0;
      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(String ref, Duration ttl) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(ttl).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      // Use default approvalForwardTimeout & approvalAlreadyResolvedAutoDismissDelay.
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'def-req-${++reqCounter}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          // Echo heartbeat pings so the live WebSocket stays up across 60s.
          channel.fakeSink.onAdd = (Object? data) {
            if (data is String) {
              final decoded = jsonDecode(data);
              if (decoded is Map<String, dynamic> &&
                  decoded['type'] == 'ping') {
                channel.serverSend(<String, Object?>{
                  'type': 'pong',
                  'timestamp': decoded['timestamp'],
                });
              }
            }
          };
          return channel;
        },
      );
      addTearDown(controller.dispose);

      expect(controller.approvalForwardTimeout, const Duration(seconds: 60));
      expect(
        controller.approvalAlreadyResolvedAutoDismissDelay,
        const Duration(milliseconds: 600),
      );

      await controller.initialize();
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await tester.pump();

      // User taps Deny at T=55s (5s left of 60s TTL) -> forwarding.
      channel.serverSend(makeApproval('ref-60s', const Duration(seconds: 60)));
      await tester.pump();
      fakeNow = fakeNow.add(const Duration(seconds: 55));
      expect(controller.denyApproval('ref-60s'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'def-req-1',
        'approval_ref': 'ref-60s',
        'ok': true,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Forwarded',
      });
      await tester.pump();
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.forwarding);

      // Advance 45s (40s past old 60s expiresAt): must NOT expire or time out yet.
      fakeNow = fakeNow.add(const Duration(seconds: 45));
      await tester.pump(const Duration(seconds: 45));
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.forwarding);
      expect(controller.approvalQueue.first.expiredLocally, isFalse);
      expect(controller.approvalQueue.first.isExpiredAt(fakeNow), isFalse);

      // Advance another 14s (59s total in forwarding): still forwarding.
      fakeNow = fakeNow.add(const Duration(seconds: 14));
      await tester.pump(const Duration(seconds: 14));
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.forwarding);

      // Advance final 1s (60s total in forwarding): transitions to unknownResult.
      fakeNow = fakeNow.add(const Duration(seconds: 1));
      await tester.pump(const Duration(seconds: 1));
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.unknownResult,
      );
      expect(
        controller.approvalQueue.first.statusMessage,
        '電腦端回應逾時，請直接於電腦端確認',
      );
    });

    testWidgets(
        'default already_resolved locks immediately and auto-dismisses at exactly 600ms (still present at 599ms)',
        (WidgetTester tester) async {
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      final sha = ApprovalHash.computeContentSha256(
        source: 'orca_worker',
        agent: 'antigravity',
        sessionLabel: 'desk-console',
        kind: 'command',
        title: 'Run ref-600ms',
        fullContent: 'echo ref-600ms',
      );

      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await tester.pump();

      channel.serverSend(<String, Object?>{
        'type': 'approval_request',
        'approval_ref': 'ref-600ms',
        'source': 'orca_worker',
        'agent': 'antigravity',
        'session_label': 'desk-console',
        'kind': 'command',
        'title': 'Run ref-600ms',
        'full_content': 'echo ref-600ms',
        'content_complete': true,
        'content_sha256': sha,
        'allowed_actions': <String>['deny'],
        'created_at': fakeNow.toIso8601String(),
        'expires_at': fakeNow.add(const Duration(seconds: 60)).toIso8601String(),
        'server_now': fakeNow.toIso8601String(),
      });
      await tester.pump();
      expect(controller.approvalQueue, hasLength(1));

      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-600ms',
        'outcome': ApprovalOutcome.alreadyResolved,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Resolved on PC',
      });
      await tester.pump();

      // Immediately locked with expected message.
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.isResolved, isTrue);
      expect(
        controller.approvalQueue.first.statusMessage,
        '此請求已在電腦端處理',
      );
      expect(
        controller.approvalQueue.first.canDeny(isConnected: true, now: fakeNow),
        isFalse,
      );
      expect(controller.denyApproval('ref-600ms'), isFalse);

      // At 599ms: still present.
      await tester.pump(const Duration(milliseconds: 599));
      expect(controller.approvalQueue, hasLength(1));

      // At 600ms (+1ms): automatically removed.
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);
    });

    test(
        'approval_result with ok: false never enters forwarding or green success even with unknown or unexpected outcome',
        () async {
      var reqCounter = 0;
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(String ref) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(const Duration(seconds: 60)).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'okfalse-req-${++reqCounter}',
        now: () => fakeNow,
        approvalAlreadyResolvedAutoDismissDelay:
            const Duration(milliseconds: 40),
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
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // 1. ok: false with unknown outcome -> locked failure terminal, never forwarding, never green, no auto-dismiss.
      channel.serverSend(makeApproval('ref-unk'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-unk'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'okfalse-req-1',
        'approval_ref': 'ref-unk',
        'ok': false,
        'outcome': 'something_unknown',
        'message': 'Unexpected error',
      });
      await _pumpEventQueue();

      final unkItem = controller.approvalQueue.first;
      expect(unkItem.status, ApprovalItemStatus.resolved);
      expect(unkItem.isForwarding, isFalse);
      expect(unkItem.outcome, 'something_unknown');
      expect(ApprovalOutcome.isFailureOutcome(unkItem.outcome!), isTrue);
      expect(unkItem.statusMessage, contains('未能替你拒絕'));
      expect(controller.denyApproval('ref-unk'), isFalse);

      await Future<void>.delayed(const Duration(milliseconds: 80));
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.dismissApproval('ref-unk'), isTrue);

      // 2. ok: false with deny_requested or denied -> coerced fail-closed to delivery_failed.
      channel.serverSend(makeApproval('ref-buggy-denyreq'));
      await _pumpEventQueue();
      expect(controller.denyApproval('ref-buggy-denyreq'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'okfalse-req-2',
        'approval_ref': 'ref-buggy-denyreq',
        'ok': false,
        'outcome': ApprovalOutcome.denyRequested,
        'message': 'Rejected',
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.isForwarding, isFalse);
      expect(
        controller.approvalQueue.first.outcome,
        ApprovalOutcome.deliveryFailed,
      );
      expect(controller.dismissApproval('ref-buggy-denyreq'), isTrue);
    });

    test(
        'welcome.pending_approval_refs reconciles stale local cards on reconnect and stays backward-compatible when omitted',
        () async {
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final channels = <FakeWebSocketChannel>[];

      Map<String, Object?> makeApproval(String ref) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(const Duration(seconds: 60)).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        reconnectPolicy: const ReconnectPolicy(
          initialDelay: Duration(milliseconds: 20),
          maxDelay: Duration(milliseconds: 40),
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
      channels.last.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
        'pending_approval_refs': const <String>[],
      });
      await _pumpEventQueue();

      // Receive two pending approval requests.
      channels.last.serverSend(makeApproval('ref-still-open'));
      channels.last.serverSend(makeApproval('ref-resolved-offline'));
      await _pumpEventQueue();
      expect(controller.approvalQueue, hasLength(2));

      // Disconnect and reconnect with legacy welcome (no pending_approval_refs) -> keeps both pending.
      await channels.last.serverClose(code: 1006, reason: 'Drop 1');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(channels, hasLength(2));
      channels.last.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.7.0',
        'protocol_version': '0.7',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();
      expect(controller.approvalQueue[0].status, ApprovalItemStatus.pending);
      expect(controller.approvalQueue[1].status, ApprovalItemStatus.pending);

      // Disconnect and reconnect with v0.8 welcome listing only ref-still-open -> locks ref-resolved-offline.
      await channels.last.serverClose(code: 1006, reason: 'Drop 2');
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(channels, hasLength(3));
      channels.last.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
        'pending_approval_refs': <String>['ref-still-open'],
      });
      await _pumpEventQueue();

      expect(controller.approvalQueue[0].status, ApprovalItemStatus.pending);
      expect(
        controller.approvalQueue[0].canDeny(isConnected: true, now: fakeNow),
        isTrue,
      );
      expect(controller.approvalQueue[1].status, ApprovalItemStatus.resolved);
      expect(
        controller.approvalQueue[1].statusMessage,
        '斷線期間狀態已變更，請至電腦確認',
      );
      expect(
        controller.approvalQueue[1].canDeny(isConnected: true, now: fakeNow),
        isFalse,
      );
      expect(controller.denyApproval('ref-resolved-offline'), isFalse);
    });

    test(
        'already_resolved auto-dismiss timer cancels cleanly on manual dismissApproval and dispose',
        () async {
      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(String ref) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(const Duration(seconds: 60)).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        approvalAlreadyResolvedAutoDismissDelay:
            const Duration(milliseconds: 60),
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      await controller.initialize();
      await _pumpEventQueue();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await _pumpEventQueue();

      // Manual dismiss before auto-dismiss fires -> cancels timer without error.
      channel.serverSend(makeApproval('ref-manual'));
      await _pumpEventQueue();
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-manual',
        'outcome': ApprovalOutcome.alreadyResolved,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Handled on PC',
      });
      await _pumpEventQueue();
      expect(controller.dismissApproval('ref-manual'), isTrue);
      await Future<void>.delayed(const Duration(milliseconds: 90));
      expect(controller.approvalQueue, isEmpty);

      // Dispose while auto-dismiss timer is pending -> cancels cleanly without throwing.
      channel.serverSend(makeApproval('ref-dispose'));
      await _pumpEventQueue();
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-dispose',
        'outcome': ApprovalOutcome.alreadyResolved,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Handled on PC',
      });
      await _pumpEventQueue();
      controller.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 90));
    });

    testWidgets(
        'auto-dismisses denied (1.5s), already_resolved (0.6s), failure/unknown (2.0s), and expired (3.0s) while manual dismiss cancels timer without closing next item',
        (WidgetTester tester) async {
      var reqCounter = 0;
      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(
        String ref, {
        Duration ttl = const Duration(seconds: 60),
        String? overrideHash,
      }) {
        final sha = overrideHash ??
            ApprovalHash.computeContentSha256(
              source: 'orca_worker',
              agent: 'antigravity',
              sessionLabel: 'desk-console',
              kind: 'command',
              title: 'Run $ref',
              fullContent: 'echo $ref',
            );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(ttl).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'ad-req-${++reqCounter}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          channel.fakeSink.onAdd = (Object? data) {
            if (data is String) {
              final decoded = jsonDecode(data);
              if (decoded is Map<String, dynamic> &&
                  decoded['type'] == 'ping') {
                channel.serverSend(<String, Object?>{
                  'type': 'pong',
                  'timestamp': decoded['timestamp'],
                });
              }
            }
          };
          return channel;
        },
      );
      addTearDown(controller.dispose);

      expect(
        controller.approvalDeniedAutoDismissDelay,
        const Duration(milliseconds: 1500),
      );
      expect(
        controller.approvalAlreadyResolvedAutoDismissDelay,
        const Duration(milliseconds: 600),
      );
      expect(
        controller.approvalFailureAutoDismissDelay,
        const Duration(milliseconds: 2000),
      );
      expect(
        controller.approvalExpiredAutoDismissDelay,
        const Duration(milliseconds: 3000),
      );

      await controller.initialize();
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await tester.pump();

      // 1. denied -> 1.5s auto-dismiss (1499ms still present, 1500ms removed).
      channel.serverSend(makeApproval('ref-denied'));
      await tester.pump();
      expect(controller.denyApproval('ref-denied'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'ad-req-1',
        'approval_ref': 'ref-denied',
        'ok': true,
        'outcome': ApprovalOutcome.denied,
        'message': 'Denied',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1499));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);

      // 2. delivery_failed -> 2.0s auto-dismiss (1999ms still present, 2000ms removed).
      channel.serverSend(makeApproval('ref-deliv-fail'));
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-deliv-fail',
        'outcome': ApprovalOutcome.deliveryFailed,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Bridge failed',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1999));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);

      // 3. invalid_hash server outcome -> 2.0s auto-dismiss.
      channel.serverSend(makeApproval('ref-inv-hash'));
      await tester.pump();
      expect(controller.denyApproval('ref-inv-hash'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'ad-req-2',
        'approval_ref': 'ref-inv-hash',
        'ok': false,
        'outcome': ApprovalOutcome.invalidHash,
        'message': 'Hash mismatch on server',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1999));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);

      // 4. unknownResult (5s send timeout) -> 2.0s auto-dismiss.
      channel.serverSend(makeApproval('ref-send-to'));
      await tester.pump();
      expect(controller.denyApproval('ref-send-to'), isTrue);
      fakeNow = fakeNow.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.unknownResult,
      );
      await tester.pump(const Duration(milliseconds: 1999));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);

      // 5. Local ticker expired -> 3.0s auto-dismiss (2999ms still present, 3000ms removed).
      channel.serverSend(
        makeApproval('ref-local-exp', ttl: const Duration(seconds: 10)),
      );
      await tester.pump();
      fakeNow = fakeNow.add(const Duration(seconds: 10));
      await tester.pump(const Duration(seconds: 1));
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.expired);
      await tester.pump(const Duration(milliseconds: 2999));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);

      // 6. Server-broadcast expired -> 3.0s auto-dismiss.
      channel.serverSend(makeApproval('ref-srv-exp'));
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-srv-exp',
        'outcome': ApprovalOutcome.expired,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Expired on PC',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 2999));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);

      // 7. Manual early dismiss cancels pending auto-dismiss timer and does NOT close the next item.
      channel.serverSend(makeApproval('ref-early-1'));
      channel.serverSend(makeApproval('ref-early-2'));
      await tester.pump();
      expect(controller.denyApproval('ref-early-1'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'ad-req-4',
        'approval_ref': 'ref-early-1',
        'ok': true,
        'outcome': ApprovalOutcome.denied,
        'message': 'Denied',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      expect(controller.dismissApproval('ref-early-1'), isTrue);
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.approvalRef, 'ref-early-2');
      // Advance well past ref-early-1's original 1.5s timer -> ref-early-2 stays open.
      await tester.pump(const Duration(seconds: 3));
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.approvalRef, 'ref-early-2');
      expect(controller.dismissApproval('ref-early-2'), isTrue);

      // 8. Local hashValid == false does NOT auto-dismiss (fail-closed until manual dismiss).
      channel.serverSend(
        makeApproval('ref-local-tamper', overrideHash: '0' * 64),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 5));
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.hashValid, isFalse);
      expect(controller.dismissApproval('ref-local-tamper'), isTrue);
    });

    testWidgets(
        'queued item (index >= 1) already_resolved is removed directly, and promoted item resets full 60s TTL and sends approval_displayed once',
        (WidgetTester tester) async {
      var reqCounter = 0;
      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(
        String ref, {
        Duration ttl = const Duration(seconds: 60),
      }) {
        final sha = ApprovalHash.computeContentSha256(
          source: 'orca_worker',
          agent: 'antigravity',
          sessionLabel: 'desk-console',
          kind: 'command',
          title: 'Run $ref',
          fullContent: 'echo $ref',
        );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': 'command',
          'title': 'Run $ref',
          'full_content': 'echo $ref',
          'content_complete': true,
          'content_sha256': sha,
          'allowed_actions': <String>['deny'],
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(ttl).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      List<Map<String, Object?>> displayedFramesFor(String ref) =>
          channel.sentJsonMessages
              .where(
                (Map<String, Object?> m) =>
                    m['type'] == 'approval_displayed' &&
                    m['approval_ref'] == ref,
              )
              .toList();

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'q-req-${++reqCounter}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          channel.fakeSink.onAdd = (Object? data) {
            if (data is String) {
              final decoded = jsonDecode(data);
              if (decoded is Map<String, dynamic> &&
                  decoded['type'] == 'ping') {
                channel.serverSend(<String, Object?>{
                  'type': 'pong',
                  'timestamp': decoded['timestamp'],
                });
              }
            }
          };
          return channel;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': sampleButtons,
      });
      await tester.pump();

      // Push 3 approvals: ref-1 (active), ref-skip (queued index 1), ref-2 (queued index 2).
      channel.serverSend(makeApproval('ref-1'));
      channel.serverSend(makeApproval('ref-skip'));
      channel.serverSend(makeApproval('ref-2'));
      await tester.pump();

      expect(controller.approvalQueue, hasLength(3));
      // Only index 0 (ref-1) sent approval_displayed.
      expect(displayedFramesFor('ref-1'), hasLength(1));
      expect(displayedFramesFor('ref-skip'), isEmpty);
      expect(displayedFramesFor('ref-2'), isEmpty);

      // Queued item (index 1) receives already_resolved -> removed immediately, no timer, never shown.
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-skip',
        'outcome': ApprovalOutcome.alreadyResolved,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Handled on PC while queued',
      });
      await tester.pump();

      expect(
        controller.approvalQueue.map((ApprovalQueueItem e) => e.approvalRef),
        <String>['ref-1', 'ref-2'],
      );
      expect(displayedFramesFor('ref-skip'), isEmpty);

      // Advance 40 seconds while ref-1 is active: ref-1 drops to 20s, ref-2 keeps full 60s.
      fakeNow = fakeNow.add(const Duration(seconds: 40));
      await tester.pump(const Duration(seconds: 40));
      expect(controller.approvalQueue[0].remainingSecondsAt(fakeNow), 20);
      expect(controller.approvalQueue[1].remainingSecondsAt(fakeNow), 60);
      expect(controller.approvalQueue[1].isExpiredAt(fakeNow), isFalse);
      expect(controller.approvalQueue[1].isNearExpiryLockedAt(fakeNow), isFalse);
      expect(displayedFramesFor('ref-2'), isEmpty);

      // Tap Deny on ref-1 -> denied -> 1.5s auto-dismiss promotes ref-2 immediately.
      expect(controller.denyApproval('ref-1'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'q-req-1',
        'approval_ref': 'ref-1',
        'ok': true,
        'outcome': ApprovalOutcome.denied,
        'message': 'Denied ref-1',
      });
      await tester.pump();

      fakeNow = fakeNow.add(const Duration(milliseconds: 1500));
      await tester.pump(const Duration(milliseconds: 1500));

      // ref-2 is now index 0 with full 60s TTL anchored to T=41.5s, and sent approval_displayed ONCE.
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.approvalRef, 'ref-2');
      expect(controller.approvalQueue.first.remainingSecondsAt(fakeNow), 60);
      expect(
        controller.approvalQueue.first.canDeny(isConnected: true, now: fakeNow),
        isTrue,
      );
      expect(displayedFramesFor('ref-2'), hasLength(1));
      expect(displayedFramesFor('ref-2').first, <String, Object?>{
        'type': 'approval_displayed',
        'approval_ref': 'ref-2',
      });

      // Advance 5s on ref-2 -> counts down cleanly to 55s and does NOT duplicate approval_displayed.
      fakeNow = fakeNow.add(const Duration(seconds: 5));
      await tester.pump(const Duration(seconds: 5));
      expect(controller.approvalQueue.first.remainingSecondsAt(fakeNow), 55);
      expect(displayedFramesFor('ref-2'), hasLength(1));

      // ref-2 can be denied normally and auto-dismisses after 1.5s.
      expect(controller.denyApproval('ref-2'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'q-req-2',
        'approval_ref': 'ref-2',
        'ok': true,
        'outcome': ApprovalOutcome.denied,
        'message': 'Denied ref-2',
      });
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 1500));
      expect(controller.approvalQueue, isEmpty);
    });

    testWidgets(
        'Phase B allowApproval enforces preconditions, enters allow_requested forwarding with 60s grace, handles allowed (1.5s) and delivery_failed (2.0s)',
        (WidgetTester tester) async {
      var reqCounter = 0;
      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      late FakeWebSocketChannel channel;

      Map<String, Object?> makeApproval(
        String ref, {
        String kind = 'command',
        String title = 'Run echo ok',
        String fullContent = 'echo ok',
        bool contentComplete = true,
        List<String> allowedActions = const <String>['allow', 'deny'],
        Duration ttl = const Duration(seconds: 60),
        String? overrideSha,
      }) {
        final sha = overrideSha ??
            ApprovalHash.computeContentSha256(
              source: 'orca_worker',
              agent: 'antigravity',
              sessionLabel: 'desk-console',
              kind: kind,
              title: title,
              fullContent: fullContent,
            );
        return <String, Object?>{
          'type': 'approval_request',
          'approval_ref': ref,
          'source': 'orca_worker',
          'agent': 'antigravity',
          'session_label': 'desk-console',
          'kind': kind,
          'title': title,
          'full_content': fullContent,
          'content_complete': contentComplete,
          'content_sha256': sha,
          'allowed_actions': allowedActions,
          'created_at': fakeNow.toIso8601String(),
          'expires_at': fakeNow.add(ttl).toIso8601String(),
          'server_now': fakeNow.toIso8601String(),
        };
      }

      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'allow-req-${++reqCounter}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          channel.fakeSink.onAdd = (Object? data) {
            if (data is String) {
              final decoded = jsonDecode(data);
              if (decoded is Map<String, dynamic> &&
                  decoded['type'] == 'ping') {
                channel.serverSend(<String, Object?>{
                  'type': 'pong',
                  'timestamp': decoded['timestamp'],
                });
              }
            }
          };
          return channel;
        },
      );
      addTearDown(controller.dispose);

      await controller.initialize();
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.9.0',
        'protocol_version': '0.9',
        'buttons': sampleButtons,
      });
      await tester.pump();

      // 1. Truncated file_edit even with server content_complete=true is rejected by client guard.
      channel.serverSend(
        makeApproval(
          'ref-bad-diff',
          kind: 'file_edit',
          title: 'Truncated diff',
          fullContent: '@@ -1,5 +1,5 @@\n-a\n+b\n',
          contentComplete: true,
        ),
      );
      await tester.pump();
      expect(controller.approvalQueue.first.localCompletenessOk, isFalse);
      expect(controller.approvalQueue.first.effectiveContentComplete, isFalse);
      expect(controller.approvalQueue.first.canAllow, isFalse);
      expect(controller.allowApproval('ref-bad-diff'), isFalse);
      expect(controller.dismissApproval('ref-bad-diff'), isTrue);

      // 2. Non-eligible kind ("other") is rejected by client guard.
      channel.serverSend(
        makeApproval(
          'ref-other-kind',
          kind: 'other',
          title: 'Other prompt',
          fullContent: 'Confirm?',
        ),
      );
      await tester.pump();
      expect(controller.approvalQueue.first.canAllow, isFalse);
      expect(controller.allowApproval('ref-other-kind'), isFalse);
      expect(controller.dismissApproval('ref-other-kind'), isTrue);

      // 3. Deny-only server allowed_actions is rejected by client guard.
      channel.serverSend(
        makeApproval(
          'ref-deny-only',
          allowedActions: const <String>['deny'],
        ),
      );
      await tester.pump();
      expect(controller.approvalQueue.first.canAllow, isFalse);
      expect(controller.allowApproval('ref-deny-only'), isFalse);
      expect(controller.dismissApproval('ref-deny-only'), isTrue);

      // 4. <= 3s near-expiry rejects allowApproval.
      channel.serverSend(
        makeApproval('ref-near-exp', ttl: const Duration(seconds: 3)),
      );
      await tester.pump();
      expect(controller.allowApproval('ref-near-exp'), isFalse);
      expect(controller.dismissApproval('ref-near-exp'), isTrue);

      // 5. Valid small file_edit -> allow_requested (forwarding, 60s grace) -> allowed (1.5s auto-dismiss).
      const validDiff = '@@ -1,2 +1,2 @@\n keep\n-old\n+new\n';
      channel.serverSend(
        makeApproval(
          'ref-allow-ok',
          kind: 'file_edit',
          title: 'Small valid diff',
          fullContent: validDiff,
          ttl: const Duration(seconds: 20),
        ),
      );
      channel.serverSend(makeApproval('ref-allow-fail'));
      await tester.pump();

      expect(controller.approvalQueue.first.canAllow, isTrue);
      expect(controller.allowApproval('ref-allow-ok'), isTrue);
      expect(
        controller.approvalQueue.first.pendingDecision,
        ApprovalDecisionMessage.decisionAllow,
      );
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.sending);

      final sentAllow = channel.sentJsonMessages
          .where((Map<String, Object?> m) => m['type'] == 'approval_decision')
          .last;
      expect(sentAllow['decision'], 'allow');
      expect(sentAllow['reason'], 'Allowed from desk-console');
      expect(sentAllow['approval_ref'], 'ref-allow-ok');

      // Receive Phase 1 allow_requested -> forwarding with 60s grace (never expires at old 20s TTL).
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'allow-req-1',
        'approval_ref': 'ref-allow-ok',
        'ok': true,
        'outcome': ApprovalOutcome.allowRequested,
        'message': 'Forwarded allow',
      });
      await tester.pump();
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.forwarding,
      );
      expect(
        controller.approvalQueue.first.statusMessage,
        '已送出，等待電腦端執行允許…',
      );

      // Advance 25s past original 20s TTL: must stay forwarding, NOT expired.
      fakeNow = fakeNow.add(const Duration(seconds: 25));
      await tester.pump(const Duration(seconds: 25));
      expect(
        controller.approvalQueue.first.status,
        ApprovalItemStatus.forwarding,
      );
      expect(controller.approvalQueue.first.isExpiredAt(fakeNow), isFalse);

      // Receive final allowed -> green message & 1.5s auto-dismiss promoting ref-allow-fail.
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-allow-ok',
        'outcome': ApprovalOutcome.allowed,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'Allowed on PC',
      });
      await tester.pump();
      expect(controller.approvalQueue.first.status, ApprovalItemStatus.resolved);
      expect(controller.approvalQueue.first.outcome, ApprovalOutcome.allowed);
      expect(controller.approvalQueue.first.statusMessage, '已允許此請求');

      await tester.pump(const Duration(milliseconds: 1499));
      expect(controller.approvalQueue.first.approvalRef, 'ref-allow-ok');
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, hasLength(1));
      expect(controller.approvalQueue.first.approvalRef, 'ref-allow-fail');

      // 6. allow_requested -> delivery_failed shows allow failure message & auto-dismisses at 2.0s.
      expect(controller.allowApproval('ref-allow-fail'), isTrue);
      channel.serverSend(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'allow-req-2',
        'approval_ref': 'ref-allow-fail',
        'ok': true,
        'outcome': ApprovalOutcome.allowRequested,
        'message': 'Forwarded allow',
      });
      await tester.pump();
      channel.serverSend(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-allow-fail',
        'outcome': ApprovalOutcome.deliveryFailed,
        'resolved_at': fakeNow.toIso8601String(),
        'message': 'allow_failed',
      });
      await tester.pump();
      expect(
        controller.approvalQueue.first.statusMessage,
        '未能替你允許，請直接於電腦端處理',
      );
      await tester.pump(const Duration(milliseconds: 1999));
      expect(controller.approvalQueue, hasLength(1));
      await tester.pump(const Duration(milliseconds: 1));
      expect(controller.approvalQueue, isEmpty);
    });
  });
}
