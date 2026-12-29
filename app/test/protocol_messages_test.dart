import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/utils/color_utils.dart';

void main() {
  group('ProtocolMessages encoding and decoding', () {
    test('HelloMessage encodes expected v0.3 JSON fields', () {
      const hello = HelloMessage(token: 'sample-test-token');
      final decoded = jsonDecode(hello.toJsonString()) as Map<String, dynamic>;

      expect(decoded['type'], 'hello');
      expect(decoded['token'], 'sample-test-token');
      expect(decoded['app_version'], '0.1.0');
      expect(decoded['protocol_version'], '0.3');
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

    test('ProtocolParser handles unknown future message types safely', () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'metrics',
        'cpu_percent': 25.0,
      });
      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<UnknownProtocolMessage>());
      expect((parsed! as UnknownProtocolMessage).type, 'metrics');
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
}
