import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/utils/color_utils.dart';
import 'package:desk_console/utils/format_utils.dart';

void main() {
  group('ProtocolMessages encoding and decoding', () {
    test('HelloMessage encodes expected v0.4 JSON fields', () {
      const hello = HelloMessage(token: 'sample-test-token');
      final decoded = jsonDecode(hello.toJsonString()) as Map<String, dynamic>;

      expect(decoded['type'], 'hello');
      expect(decoded['token'], 'sample-test-token');
      expect(decoded['app_version'], '0.1.0');
      expect(decoded['protocol_version'], '0.4');
    });

    test('WelcomeMessage parses buttons without theme (v0.2 backward-compat)',
        () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.1.0',
        'protocol_version': '0.2',
        'extra_future_field': 123,
        'buttons': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'browser',
            'label': '瀏覽器',
            'icon': '🌐',
            'color': '#2563EB',
            'ignored_field': true,
          },
          <String, Object?>{
            'id': 'downloads',
            'label': '下載資料夾',
            'icon': '📁',
            'color': '#D97706',
          },
          // Malformed button entry without id should be skipped safely.
          <String, Object?>{
            'label': 'Broken',
          },
        ],
      });

      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<WelcomeMessage>());
      final welcome = parsed! as WelcomeMessage;
      expect(welcome.ok, isTrue);
      expect(welcome.serverVersion, '0.1.0');
      expect(welcome.protocolVersion, '0.2');
      expect(welcome.theme, isNull);
      expect(welcome.buttons, hasLength(2));
      expect(welcome.buttons[0].id, 'browser');
      expect(welcome.buttons[0].label, '瀏覽器');
      expect(welcome.buttons[0].icon, '🌐');
      expect(welcome.buttons[0].color, '#2563EB');
    });

    test('WelcomeMessage parses optional v0.3 theme object', () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.2.0',
        'protocol_version': '0.3',
        'buttons': const <Object?>[],
        'theme': <String, Object?>{
          'style': 'dark_glass',
          'accent': '#A855F7',
        },
      });

      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<WelcomeMessage>());
      final welcome = parsed! as WelcomeMessage;
      expect(welcome.protocolVersion, '0.3');
      expect(
        welcome.theme,
        const ConsoleThemeConfig(style: 'dark_glass', accent: '#A855F7'),
      );
      expect(welcome.toJson()['theme'], <String, Object?>{
        'style': 'dark_glass',
        'accent': '#A855F7',
      });
    });

    test('ButtonsUpdatedMessage parses with and without theme', () {
      final withThemeRaw = jsonEncode(<String, Object?>{
        'type': 'buttons_updated',
        'buttons': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'editor',
            'label': 'VS Code',
            'icon': '💻',
            'color': '#007ACC',
          },
        ],
        'theme': <String, Object?>{
          'style': 'dark_glass',
          'accent': '#10B981',
        },
      });

      final parsedWithTheme = ProtocolParser.parse(withThemeRaw);
      expect(parsedWithTheme, isA<ButtonsUpdatedMessage>());
      final updatedWithTheme = parsedWithTheme! as ButtonsUpdatedMessage;
      expect(updatedWithTheme.buttons, hasLength(1));
      expect(updatedWithTheme.buttons.first.id, 'editor');
      expect(
        updatedWithTheme.theme,
        const ConsoleThemeConfig(style: 'dark_glass', accent: '#10B981'),
      );

      final withoutThemeRaw = jsonEncode(<String, Object?>{
        'type': 'buttons_updated',
        'buttons': const <Object?>[],
      });
      final parsedWithoutTheme = ProtocolParser.parse(withoutThemeRaw);
      expect(parsedWithoutTheme, isA<ButtonsUpdatedMessage>());
      final updatedWithoutTheme = parsedWithoutTheme! as ButtonsUpdatedMessage;
      expect(updatedWithoutTheme.buttons, isEmpty);
      expect(updatedWithoutTheme.theme, isNull);
      expect(updatedWithoutTheme.toJson().containsKey('theme'), isFalse);

      // Missing/invalid buttons list returns null safely.
      expect(ProtocolParser.parse('{"type":"buttons_updated"}'), isNull);
      expect(
        ProtocolParser.parse('{"type":"buttons_updated","buttons":"invalid"}'),
        isNull,
      );
    });

    test('ConsoleThemeConfig defaults, equality, and safe fallbacks', () {
      expect(ConsoleThemeConfig.defaults.style, 'dark_glass');
      expect(ConsoleThemeConfig.defaults.accent, '#38BDF8');

      // Unknown / empty / missing style -> dark_glass; invalid accent -> #38BDF8.
      final fallbackFromUnknown =
          ConsoleThemeConfig.fromJson(const <String, Object?>{
        'style': 'neon_future_v9',
        'accent': 'not-hex',
      });
      expect(fallbackFromUnknown, ConsoleThemeConfig.defaults);

      final fallbackFromEmpty =
          ConsoleThemeConfig.fromJson(const <String, Object?>{
        'style': '   ',
        'accent': '',
      });
      expect(fallbackFromEmpty, ConsoleThemeConfig.defaults);
      expect(ConsoleThemeConfig.fromJson(null), ConsoleThemeConfig.defaults);

      // Value equality is case-insensitive on hex accent.
      const lower = ConsoleThemeConfig(style: 'dark_glass', accent: '#38bdf8');
      const upper = ConsoleThemeConfig(style: 'dark_glass', accent: '#38BDF8');
      expect(lower, equals(upper));
      expect(lower.hashCode, equals(upper.hashCode));
    });

    test('ActionMessage and ActionResultMessage round-trip with error_code', () {
      const action = ActionMessage(
        requestId: 'req-001',
        actionId: 'browser',
      );
      final parsedAction = ProtocolParser.parse(action.toJsonString());
      expect(parsedAction, isA<ActionMessage>());
      final actionMsg = parsedAction! as ActionMessage;
      expect(actionMsg.requestId, 'req-001');
      expect(actionMsg.actionId, 'browser');

      const failureResult = ActionResultMessage(
        requestId: 'req-001',
        actionId: 'unknown',
        ok: false,
        message: 'Unknown action_id: unknown',
        errorCode: ProtocolErrorCode.unknownAction,
      );
      final parsedResult = ProtocolParser.parse(failureResult.toJsonString());
      expect(parsedResult, isA<ActionResultMessage>());
      final result = parsedResult! as ActionResultMessage;
      expect(result.requestId, 'req-001');
      expect(result.actionId, 'unknown');
      expect(result.ok, isFalse);
      expect(result.errorCode, 'UNKNOWN_ACTION');
      expect(result.message, 'Unknown action_id: unknown');
    });

    test('ActionResultMessage omits error_code when null', () {
      const success = ActionResultMessage(
        requestId: 'req-002',
        actionId: 'browser',
        ok: true,
        message: 'Launched 瀏覽器',
      );
      final json = success.toJson();
      expect(json.containsKey('error_code'), isFalse);
      expect(json['ok'], isTrue);
    });

    test('PingMessage and PongMessage parse integer timestamps', () {
      const ping = PingMessage(timestamp: 1735452000000);
      final parsedPing = ProtocolParser.parse(ping.toJsonString());
      expect(parsedPing, isA<PingMessage>());
      expect((parsedPing! as PingMessage).timestamp, 1735452000000);

      const pong = PongMessage(timestamp: 1735452000000);
      final parsedPong = ProtocolParser.parse(pong.toJsonString());
      expect(parsedPong, isA<PongMessage>());
      expect((parsedPong! as PongMessage).timestamp, 1735452000000);
    });

    test('SystemMetrics parses v0.4 payload with GPU and temperatures', () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'metrics',
        'timestamp': 1735452000000,
        'cpu_percent': 24.5,
        'memory_percent': 58.2,
        'memory_used_bytes': 9998696448,
        'memory_total_bytes': 17179869184,
        'net_upload_bps': 125000,
        'net_download_bps': 1480000.5,
        'uptime_seconds': 86420,
        'gpu': <String, Object?>{
          'name': 'NVIDIA GeForce RTX 4070',
          'utilization_percent': 18.0,
          'vram_used_bytes': 2147483648,
          'vram_total_bytes': 8589934592,
          'temperature_c': 46.0,
        },
        'temperatures': <String, Object?>{
          'cpu_c': 52.0,
          'gpu_c': 46.0,
        },
      });

      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<SystemMetrics>());
      final metrics = parsed! as SystemMetrics;
      expect(metrics.timestamp, 1735452000000);
      expect(metrics.cpuPercent, 24.5);
      expect(metrics.memoryPercent, 58.2);
      expect(metrics.memoryUsedBytes, 9998696448);
      expect(metrics.memoryTotalBytes, 17179869184);
      expect(metrics.netUploadBps, 125000.0);
      expect(metrics.netDownloadBps, 1480000.5);
      expect(metrics.uptimeSeconds, 86420);
      expect(metrics.gpu, isNotNull);
      expect(metrics.gpu!.name, 'NVIDIA GeForce RTX 4070');
      expect(metrics.gpu!.utilizationPercent, 18.0);
      expect(metrics.gpu!.vramUsedBytes, 2147483648);
      expect(metrics.gpu!.vramTotalBytes, 8589934592);
      expect(metrics.gpu!.temperatureC, 46.0);
      expect(metrics.temperatures, isNotNull);
      expect(metrics.temperatures!.cpuC, 52.0);
      expect(metrics.effectiveGpuTemperatureC, 46.0);

      // Round-trip equality.
      final reparsed = ProtocolParser.parse(metrics.toJsonString());
      expect(reparsed, equals(metrics));
    });

    test('SystemMetrics handles absent GPU/temperatures and malformed payloads',
        () {
      final noGpuRaw = jsonEncode(<String, Object?>{
        'type': 'metrics',
        'cpu_percent': 12,
        'memory_percent': 40.0,
        'memory_used_bytes': 4294967296,
        'memory_total_bytes': 17179869184,
        'net_upload_bps': 0,
        'net_download_bps': 512,
        'uptime_seconds': 3600,
        'gpu': null,
      });

      final parsed = ProtocolParser.parse(noGpuRaw);
      expect(parsed, isA<SystemMetrics>());
      final metrics = parsed! as SystemMetrics;
      expect(metrics.timestamp, 0);
      expect(metrics.gpu, isNull);
      expect(metrics.temperatures, isNull);
      expect(metrics.effectiveGpuTemperatureC, isNull);

      // Malformed required metrics fields return null safely.
      expect(
        ProtocolParser.parse('{"type":"metrics","cpu_percent":"bad"}'),
        isNull,
      );
      expect(
        ProtocolParser.parse('{"type":"metrics","cpu_percent":10}'),
        isNull,
      );
    });

    test('AiSessionsMessage parses v0.4 payload with & without quota safely',
        () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'ai_sessions',
        'timestamp': 1735539600000,
        'sessions': <Map<String, Object?>>[
          <String, Object?>{
            'agent': 'codex',
            'workspace': 'phone-desktop-control',
            'state': 'working',
            'last_activity_at': '2026-12-30T06:15:00Z',
            'source': 'orca',
            'quota': <String, Object?>{
              'used_percent': 14.0,
              'window_minutes': 43200,
              'resets_at': 1738131300,
            },
          },
          <String, Object?>{
            'agent': 'antigravity',
            'workspace': 'desk-console',
            'state': 'waiting',
            'last_activity_at': 1735539000000,
            'source': 'orca',
          },
          <String, Object?>{
            'agent': 'claude',
            'workspace': 'docs',
            'state': 'unexpected_state',
            'source': 'claude_local',
            'quota': <String, Object?>{'used_percent': 'bad'},
          },
          // Malformed entry missing workspace should be skipped safely.
          <String, Object?>{
            'agent': 'broken',
          },
        ],
        'note':
            'Read-only local state; quota shown where locally cached (may lag until next turn).',
      });

      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<AiSessionsMessage>());
      final msg = parsed! as AiSessionsMessage;
      expect(msg.timestamp, 1735539600000);
      expect(msg.note, contains('Read-only local state'));
      expect(msg.sessions, hasLength(3));

      expect(msg.sessions[0].agent, 'codex');
      expect(msg.sessions[0].workspace, 'phone-desktop-control');
      expect(msg.sessions[0].state, 'working');
      expect(
        msg.sessions[0].lastActivityAt,
        DateTime.utc(2026, 12, 30, 6, 15, 0),
      );
      expect(
        msg.sessions[0].quota,
        const AiSessionQuota(
          usedPercent: 14.0,
          windowMinutes: 43200,
          resetsAt: 1738131300,
        ),
      );

      expect(msg.sessions[1].agent, 'antigravity');
      expect(msg.sessions[1].state, 'waiting');
      expect(msg.sessions[1].quota, isNull);
      expect(msg.sessions[1].lastActivityAt, isNotNull);

      expect(msg.sessions[2].agent, 'claude');
      expect(msg.sessions[2].state, 'unknown');
      expect(msg.sessions[2].quota, isNull);

      // Missing/invalid sessions list returns null safely.
      expect(ProtocolParser.parse('{"type":"ai_sessions"}'), isNull);
      expect(
        ProtocolParser.parse('{"type":"ai_sessions","sessions":"bad"}'),
        isNull,
      );
    });

    test('ProtocolParser handles unknown future message types safely', () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'future_widget_v99',
        'payload': 'ok',
      });
      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<UnknownProtocolMessage>());
      expect((parsed! as UnknownProtocolMessage).type, 'future_widget_v99');
    });

    test('ProtocolParser returns null on malformed payloads', () {
      expect(ProtocolParser.parse(null), isNull);
      expect(ProtocolParser.parse(42), isNull);
      expect(ProtocolParser.parse(''), isNull);
      expect(ProtocolParser.parse('{not-valid-json'), isNull);
      expect(ProtocolParser.parse('[]'), isNull);
      expect(ProtocolParser.parse('{}'), isNull);
      expect(ProtocolParser.parse('{"type":"welcome"}'), isNull);
      expect(ProtocolParser.parse('{"type":"ping","timestamp":"bad"}'), isNull);
      expect(ProtocolParser.parse('{"type":"action_result","ok":"yes"}'), isNull);
    });
  });

  group('ConnectionConfig validation', () {
    test('builds valid wsUri and masks token in toString', () {
      const config = ConnectionConfig(
        host: ' 192.168.1.50 ',
        port: 8765,
        token: 'secret-token',
      );
      expect(config.isValid, isTrue);
      expect(config.wsUri.toString(), 'ws://192.168.1.50:8765/ws');
      expect(config.toString(), isNot(contains('secret-token')));
    });

    test('rejects invalid host, port, and empty token', () {
      expect(ConnectionConfig.validateHost(''), isNotNull);
      expect(ConnectionConfig.validateHost('ws://192.168.1.50'), isNotNull);
      expect(ConnectionConfig.validateHost('192.168.1.50/ws'), isNotNull);
      expect(ConnectionConfig.validatePortText('0'), isNotNull);
      expect(ConnectionConfig.validatePortText('70000'), isNotNull);
      expect(ConnectionConfig.validatePortText('abc'), isNotNull);
      expect(ConnectionConfig.validateToken('   '), isNotNull);
    });
  });

  group('ColorUtils', () {
    test('parses #RGB, #RRGGBB, and #AARRGGBB safely', () {
      expect(ColorUtils.parseHexColor('#2563EB'), const Color(0xFF2563EB));
      expect(ColorUtils.parseHexColor('2563eb'), const Color(0xFF2563EB));
      expect(ColorUtils.parseHexColor('#0F8'), const Color(0xFF00FF88));
      expect(ColorUtils.parseHexColor('#802563EB'), const Color(0x802563EB));
    });

    test('returns fallback on malformed hex strings', () {
      const fallback = Color(0xFF123456);
      expect(ColorUtils.parseHexColor(null, fallback: fallback), fallback);
      expect(ColorUtils.parseHexColor('', fallback: fallback), fallback);
      expect(ColorUtils.parseHexColor('#ZZZZZZ', fallback: fallback), fallback);
      expect(ColorUtils.parseHexColor('#12345', fallback: fallback), fallback);
    });

    test('computes readable contrast foreground and alpha factor', () {
      expect(ColorUtils.contrastForeground(const Color(0xFF171A21)), Colors.white);
      expect(
        ColorUtils.contrastForeground(const Color(0xFFF8FAFC)),
        const Color(0xFF0F172A),
      );
      expect(
        ColorUtils.withAlphaFactor(const Color(0xFFFFFFFF), 0.5),
        const Color(0x80FFFFFF),
      );
    });
  });

  group('FormatUtils and BatteryStatus', () {
    test('formats memory GB, transfer rates, uptime, and Chinese date/time', () {
      expect(
        FormatUtils.formatGigabytesPair(9998696448, 17179869184),
        '9.3 / 16.0 GB',
      );
      expect(FormatUtils.formatTransferRate(512), '512 B/s');
      expect(FormatUtils.formatTransferRate(125000), '122.1 KB/s');
      expect(FormatUtils.formatTransferRate(1480000), '1.41 MB/s');
      expect(FormatUtils.formatUptime(15735), '04:22:15');
      expect(FormatUtils.formatUptime(86400 + 15735), '1天 04:22:15');

      final sampleDate = DateTime(2026, 12, 30, 9, 5, 7);
      expect(FormatUtils.formatClockHm(sampleDate), '09:05');
      expect(FormatUtils.formatClockSeconds(sampleDate), ':07');
      expect(FormatUtils.formatChineseDate(sampleDate), '2026年12月30日 星期三');

      final refNow = DateTime.utc(2026, 12, 30, 6, 20, 0);
      expect(FormatUtils.formatRelativeTime(null, now: refNow), '');
      expect(
        FormatUtils.formatRelativeTime(
          DateTime.utc(2026, 12, 30, 6, 19, 30),
          now: refNow,
        ),
        '剛剛',
      );
      expect(
        FormatUtils.formatRelativeTime(
          DateTime.utc(2026, 12, 30, 6, 17, 0),
          now: refNow,
        ),
        '3分鐘前',
      );
      expect(
        FormatUtils.formatRelativeTime(
          DateTime.utc(2026, 12, 30, 4, 10, 0),
          now: refNow,
        ),
        '2小時前',
      );
      expect(
        FormatUtils.formatRelativeTime(
          DateTime.utc(2026, 12, 29, 6, 0, 0),
          now: refNow,
        ),
        '1天前',
      );
    });

    test('parses BatteryStatus channel maps safely', () {
      final charging = BatteryStatus.fromChannelMap(const <Object?, Object?>{
        'level': 78,
        'isCharging': true,
        'status': 'charging',
      });
      expect(charging.level, 78);
      expect(charging.isCharging, isTrue);
      expect(charging.state, BatteryChargingState.charging);
      expect(charging.statusLabel, '充電中 ⚡');

      final unknown = BatteryStatus.fromChannelMap(const <Object?, Object?>{
        'level': -1,
        'isCharging': false,
        'status': 'unknown',
      });
      expect(unknown.level, isNull);
      expect(unknown.state, BatteryChargingState.unknown);
      expect(unknown.statusLabel, '未知');
    });
  });
}
