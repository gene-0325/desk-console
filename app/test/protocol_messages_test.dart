import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/utils/approval_hash.dart';
import 'package:desk_console/utils/color_utils.dart';
import 'package:desk_console/utils/format_utils.dart';

void main() {
  group('ProtocolMessages encoding and decoding', () {
    test('HelloMessage encodes expected v0.9 JSON fields', () {
      const hello = HelloMessage(token: 'sample-test-token');
      final decoded = jsonDecode(hello.toJsonString()) as Map<String, dynamic>;

      expect(decoded['type'], 'hello');
      expect(decoded['token'], 'sample-test-token');
      expect(decoded['app_version'], '0.1.0');
      expect(decoded['protocol_version'], '0.9');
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
      expect(welcome.buttons[0].kind, ConsoleButton.kindAction);
      expect(welcome.buttons[0].isFolder, isFalse);
      expect(welcome.buttons[0].isAction, isTrue);
      expect(welcome.buttons[0].children, isEmpty);
      expect(welcome.buttons[0].label, '瀏覽器');
      expect(welcome.buttons[0].icon, '🌐');
      expect(welcome.buttons[0].color, '#2563EB');
    });

    test(
        'WelcomeMessage and ButtonsUpdatedMessage parse v0.6 folders, children, backward-compat omitted kind, and filter nested folders',
        () {
      final welcomeRaw = jsonEncode(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.6.0',
        'protocol_version': '0.6',
        'buttons': <Map<String, Object?>>[
          // Legacy action button with omitted kind -> defaults to "action".
          <String, Object?>{
            'id': 'browser',
            'label': '瀏覽器',
            'icon': '🌐',
            'color': '#2563EB',
            // Extraneous children on an action button must be ignored.
            'children': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'should_be_ignored',
                'label': 'Ignored',
                'icon': '❌',
                'color': '#EF4444',
              },
            ],
          },
          // v0.6 folder with valid children and a disallowed nested folder.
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
              // Omitted kind inside children defaults to action.
              <String, Object?>{
                'id': 'terminal',
                'label': '終端機',
                'icon': '⌨️',
                'color': '#10B981',
              },
              // Disallowed 2nd-level nested folder must be filtered out defensively.
              <String, Object?>{
                'id': 'nested_folder',
                'kind': 'folder',
                'label': '巢狀資料夾',
                'icon': '📂',
                'color': '#F59E0B',
                'children': <Map<String, Object?>>[
                  <String, Object?>{
                    'id': 'deep_child',
                    'kind': 'action',
                    'label': 'Deep',
                    'icon': '🔎',
                    'color': '#6366F1',
                  },
                ],
              },
            ],
          },
          // Unknown future kind should be safely ignored.
          <String, Object?>{
            'id': 'future_slider',
            'kind': 'slider',
            'label': 'Volume',
            'icon': '🔊',
            'color': '#8B5CF6',
          },
        ],
      });

      final parsedWelcome = ProtocolParser.parse(welcomeRaw);
      expect(parsedWelcome, isA<WelcomeMessage>());
      final welcome = parsedWelcome! as WelcomeMessage;
      expect(welcome.protocolVersion, '0.6');
      expect(welcome.buttons, hasLength(2));

      final actionBtn = welcome.buttons[0];
      expect(actionBtn.id, 'browser');
      expect(actionBtn.kind, ConsoleButton.kindAction);
      expect(actionBtn.isFolder, isFalse);
      expect(actionBtn.children, isEmpty);
      expect(actionBtn.toJson().containsKey('children'), isFalse);

      final folderBtn = welcome.buttons[1];
      expect(folderBtn.id, 'folder_work');
      expect(folderBtn.kind, ConsoleButton.kindFolder);
      expect(folderBtn.isFolder, isTrue);
      expect(folderBtn.isAction, isFalse);
      expect(folderBtn.label, '工作工具');
      expect(folderBtn.icon, '📁');
      expect(folderBtn.color, '#0F766E');
      // Nested folder was filtered out; only the 2 valid action children remain.
      expect(folderBtn.children, hasLength(2));
      expect(folderBtn.children[0].id, 'editor');
      expect(folderBtn.children[0].isFolder, isFalse);
      expect(folderBtn.children[1].id, 'terminal');
      expect(folderBtn.children[1].kind, ConsoleButton.kindAction);
      expect(
        folderBtn.children.any((ConsoleButton c) => c.id == 'nested_folder'),
        isFalse,
      );

      // Round-trip serialization preserves folder kind and children.
      final reparsedWelcome = ProtocolParser.parse(welcome.toJsonString());
      expect(reparsedWelcome, isA<WelcomeMessage>());
      expect(
        (reparsedWelcome! as WelcomeMessage).buttons,
        equals(welcome.buttons),
      );

      // buttons_updated parses folders and filters nested folders identically.
      final updatedRaw = jsonEncode(<String, Object?>{
        'type': 'buttons_updated',
        'buttons': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'folder_games',
            'kind': 'folder',
            'label': '遊戲',
            'icon': '🎮',
            'color': '#7C3AED',
            'children': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'steam',
                'kind': 'action',
                'label': 'Steam',
                'icon': '🕹️',
                'color': '#171A21',
              },
              <String, Object?>{
                'id': 'illegal_sub_folder',
                'kind': 'folder',
                'label': 'Illegal',
                'icon': '🚫',
                'color': '#EF4444',
                'children': const <Object?>[],
              },
            ],
          },
        ],
      });

      final parsedUpdated = ProtocolParser.parse(updatedRaw);
      expect(parsedUpdated, isA<ButtonsUpdatedMessage>());
      final updated = parsedUpdated! as ButtonsUpdatedMessage;
      expect(updated.buttons, hasLength(1));
      expect(updated.buttons.first.isFolder, isTrue);
      expect(updated.buttons.first.children, hasLength(1));
      expect(updated.buttons.first.children.first.id, 'steam');
    });

    test(
        'Protocol v0.7 parses icon_image on top-level actions, folders, and folder children and normalizes invalid filenames to null',
        () {
      const validPng = 'icon_0123456789abcdef.png';
      const validJpg = 'icon_fedcba9876543210.jpg';
      const validWebp = 'icon_a1b2c3d4e5f60789.webp';

      final welcomeRaw = jsonEncode(<String, Object?>{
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
            'icon_image': validPng,
            'color': '#2563EB',
          },
          <String, Object?>{
            'id': 'folder_work',
            'kind': 'folder',
            'label': '工作工具',
            'icon': '📁',
            'icon_image': validJpg,
            'color': '#0F766E',
            'children': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'editor',
                'kind': 'action',
                'label': 'VS Code',
                'icon': '💻',
                'icon_image': validWebp,
                'color': '#007ACC',
              },
              <String, Object?>{
                'id': 'child_empty',
                'kind': 'action',
                'label': '空白圖示',
                'icon': '⌨️',
                'icon_image': '   ',
                'color': '#10B981',
              },
              <String, Object?>{
                'id': 'child_traversal',
                'kind': 'action',
                'label': '路徑遍歷',
                'icon': '🛡️',
                'icon_image': '../secret.png',
                'color': '#EF4444',
              },
            ],
          },
          <String, Object?>{
            'id': 'omitted_icon',
            'kind': 'action',
            'label': '未設定圖片',
            'icon': '⚡',
            'color': '#F59E0B',
          },
          <String, Object?>{
            'id': 'bad_ext',
            'kind': 'action',
            'label': '錯誤副檔名',
            'icon': '🚫',
            'icon_image': 'icon_0123456789abcdef.gif',
            'color': '#64748B',
          },
        ],
      });

      final parsedWelcome = ProtocolParser.parse(welcomeRaw);
      expect(parsedWelcome, isA<WelcomeMessage>());
      final welcome = parsedWelcome! as WelcomeMessage;
      expect(welcome.protocolVersion, '0.7');
      expect(welcome.buttons, hasLength(4));

      // Top-level action button preserves valid png icon_image.
      expect(welcome.buttons[0].iconImage, validPng);
      expect(welcome.buttons[0].validIconImage, validPng);

      // Folder button preserves valid jpg icon_image and child webp icon_image.
      final folder = welcome.buttons[1];
      expect(folder.isFolder, isTrue);
      expect(folder.iconImage, validJpg);
      expect(folder.children, hasLength(3));
      expect(folder.children[0].iconImage, validWebp);
      expect(folder.children[1].iconImage, isNull);
      expect(folder.children[2].iconImage, isNull);

      // Omitted and invalid extension normalize to null.
      expect(welcome.buttons[2].iconImage, isNull);
      expect(welcome.buttons[2].toJson().containsKey('icon_image'), isFalse);
      expect(welcome.buttons[3].iconImage, isNull);

      // Exhaustive defensive normalization checks.
      expect(ConsoleButton.normalizeIconImage(null), isNull);
      expect(ConsoleButton.normalizeIconImage(''), isNull);
      expect(ConsoleButton.normalizeIconImage('   '), isNull);
      expect(ConsoleButton.normalizeIconImage(12345), isNull);
      expect(ConsoleButton.normalizeIconImage('../secret.png'), isNull);
      expect(
        ConsoleButton.normalizeIconImage('..\\icon_0123456789abcdef.png'),
        isNull,
      );
      expect(
        ConsoleButton.normalizeIconImage('icons/icon_0123456789abcdef.png'),
        isNull,
      );
      expect(ConsoleButton.normalizeIconImage('icon_123.gif'), isNull);
      expect(ConsoleButton.normalizeIconImage('icon_123.png'), isNull);
      expect(
        ConsoleButton.normalizeIconImage('icon_0123456789ABCDEF.png'),
        isNull,
      );
      expect(
        ConsoleButton.normalizeIconImage('icon_0123456789abcdef.svg'),
        isNull,
      );
      expect(
        ConsoleButton.normalizeIconImage('  $validPng  '),
        validPng,
      );

      // Round-trip serialization preserves valid icon_image across top-level, folder, and children.
      final reparsedWelcome =
          ProtocolParser.parse(welcome.toJsonString())! as WelcomeMessage;
      expect(reparsedWelcome.buttons, equals(welcome.buttons));
      expect(reparsedWelcome.buttons[0].iconImage, validPng);
      expect(reparsedWelcome.buttons[1].iconImage, validJpg);
      expect(reparsedWelcome.buttons[1].children[0].iconImage, validWebp);

      // buttons_updated preserves icon_image on top-level actions, folders, and children.
      final updatedRaw = jsonEncode(<String, Object?>{
        'type': 'buttons_updated',
        'buttons': <Map<String, Object?>>[
          <String, Object?>{
            'id': 'browser',
            'kind': 'action',
            'label': '瀏覽器',
            'icon': '🌐',
            'icon_image': validWebp,
            'color': '#2563EB',
          },
          <String, Object?>{
            'id': 'folder_work',
            'kind': 'folder',
            'label': '工作工具',
            'icon': '📁',
            'icon_image': validPng,
            'color': '#0F766E',
            'children': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'editor',
                'kind': 'action',
                'label': 'VS Code',
                'icon': '💻',
                'icon_image': validJpg,
                'color': '#007ACC',
              },
            ],
          },
        ],
      });
      final updated =
          ProtocolParser.parse(updatedRaw)! as ButtonsUpdatedMessage;
      expect(updated.buttons[0].iconImage, validWebp);
      expect(updated.buttons[1].iconImage, validPng);
      expect(updated.buttons[1].children[0].iconImage, validJpg);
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

    test(
        'AgyUsageMessage parses v0.5 payload with full-quota omitted fields, clamping/rounding, and unknown groups/buckets',
        () {
      final raw = jsonEncode(<String, Object?>{
        'type': 'agy_usage',
        'ok': true,
        'fetched_at': '2026-12-31T10:42:35Z',
        'stale': false,
        'error': null,
        'cooldown_remaining_seconds': 0,
        'groups': <Map<String, Object?>>[
          <String, Object?>{
            'name': 'Gemini Models',
            'description': 'Models within this group: Gemini Neon',
            'buckets': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'gemini-weekly',
                'name': 'Weekly Limit Remaining',
                'window': 'weekly',
                'remaining_fraction': 0.5649263,
                'remaining_percent': 56,
                'reset_time': '2027-01-04T17:21:43Z',
                'description': 'You have used some of your weekly limit.',
              },
              // Full quota: remaining_fraction = 1, omitted reset_time & description.
              <String, Object?>{
                'id': '3p-5h',
                'name': 'Five Hour Limit Remaining',
                'window': '5h',
                'remaining_fraction': 1,
                'remaining_percent': 100,
              },
            ],
          },
          // Unknown future group & unknown bucket IDs with out-of-range/omitted percent.
          <String, Object?>{
            'name': 'Future Lab Models',
            'buckets': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'future-burst-90d',
                'name': 'Burst Pool',
                'window': '90d',
                'remaining_fraction': 1.42,
              },
              <String, Object?>{
                'id': 'future-negative',
                'name': 'Negative Clamp Test',
                'remaining_fraction': -0.25,
              },
              <String, Object?>{
                'id': 'future-round-omitted',
                'name': 'Omitted Percent Test',
                'remaining_fraction': 0.566,
              },
              // Malformed bucket missing id should be skipped safely.
              <String, Object?>{
                'name': 'Broken Bucket',
                'remaining_fraction': 0.5,
              },
            ],
          },
        ],
      });

      final parsed = ProtocolParser.parse(raw);
      expect(parsed, isA<AgyUsageMessage>());
      final usage = parsed! as AgyUsageMessage;
      expect(usage.ok, isTrue);
      expect(usage.stale, isFalse);
      expect(usage.error, isNull);
      expect(usage.cooldownRemainingSeconds, 0);
      expect(usage.fetchedAt, DateTime.utc(2026, 12, 31, 10, 42, 35));
      expect(usage.groups, hasLength(2));

      final geminiGroup = usage.groups[0];
      expect(geminiGroup.name, 'Gemini Models');
      expect(geminiGroup.description, contains('Gemini Neon'));
      expect(geminiGroup.buckets, hasLength(2));
      expect(geminiGroup.buckets[0].remainingFraction, closeTo(0.5649263, 1e-6));
      expect(geminiGroup.buckets[0].remainingPercent, 56);
      expect(geminiGroup.buckets[0].isFullUnused, isFalse);
      expect(
        geminiGroup.buckets[0].resetTime,
        DateTime.utc(2027, 1, 4, 17, 21, 43),
      );

      final fullBucket = geminiGroup.buckets[1];
      expect(fullBucket.remainingFraction, 1.0);
      expect(fullBucket.remainingPercent, 100);
      expect(fullBucket.resetTime, isNull);
      expect(fullBucket.description, isNull);
      expect(fullBucket.isFullUnused, isTrue);

      final unknownGroup = usage.groups[1];
      expect(unknownGroup.name, 'Future Lab Models');
      expect(unknownGroup.description, isNull);
      expect(unknownGroup.buckets, hasLength(3));
      expect(unknownGroup.buckets[0].id, 'future-burst-90d');
      expect(unknownGroup.buckets[0].remainingFraction, 1.0);
      expect(unknownGroup.buckets[0].remainingPercent, 100);
      expect(unknownGroup.buckets[0].isFullUnused, isTrue);
      expect(unknownGroup.buckets[1].remainingFraction, 0.0);
      expect(unknownGroup.buckets[1].remainingPercent, 0);
      expect(unknownGroup.buckets[2].remainingFraction, closeTo(0.566, 1e-6));
      expect(unknownGroup.buckets[2].remainingPercent, 57);

      // Round-trip equality.
      final reparsed = ProtocolParser.parse(usage.toJsonString());
      expect(reparsed, equals(usage));
    });

    test('AgyUsageMessage parses stale error and empty error payloads safely',
        () {
      final staleRaw = jsonEncode(<String, Object?>{
        'type': 'agy_usage',
        'ok': false,
        'fetched_at': '2026-12-31T10:39:35Z',
        'stale': true,
        'error': 'agy CLI timed out after 10s',
        'cooldown_remaining_seconds': 28,
        'groups': <Map<String, Object?>>[
          <String, Object?>{
            'name': 'Cached Group',
            'buckets': <Map<String, Object?>>[
              <String, Object?>{
                'id': 'cached-bucket',
                'name': 'Cached Bucket',
                'remaining_fraction': 0.5,
                'remaining_percent': 50,
              },
            ],
          },
        ],
      });

      final parsedStale = ProtocolParser.parse(staleRaw)! as AgyUsageMessage;
      expect(parsedStale.ok, isFalse);
      expect(parsedStale.stale, isTrue);
      expect(parsedStale.error, 'agy CLI timed out after 10s');
      expect(parsedStale.cooldownRemainingSeconds, 28);
      expect(parsedStale.groups, hasLength(1));

      final emptyErrorRaw = jsonEncode(<String, Object?>{
        'type': 'agy_usage',
        'ok': false,
        'fetched_at': null,
        'stale': false,
        'error': 'agy CLI not found',
        'groups': const <Object?>[],
      });
      final parsedEmpty = ProtocolParser.parse(emptyErrorRaw)! as AgyUsageMessage;
      expect(parsedEmpty.ok, isFalse);
      expect(parsedEmpty.stale, isFalse);
      expect(parsedEmpty.fetchedAt, isNull);
      expect(parsedEmpty.groups, isEmpty);

      // Malformed payloads return null safely.
      expect(ProtocolParser.parse('{"type":"agy_usage"}'), isNull);
      expect(
        ProtocolParser.parse('{"type":"agy_usage","ok":true,"groups":"bad"}'),
        isNull,
      );
    });

    test(
        'RefreshAgyUsageMessage and AgyUsageRefreshResultMessage round-trip cleanly',
        () {
      const req = RefreshAgyUsageMessage(requestId: 'refresh-req-1');
      final decodedReq = jsonDecode(req.toJsonString()) as Map<String, dynamic>;
      expect(decodedReq['type'], 'refresh_agy_usage');
      expect(decodedReq['request_id'], 'refresh-req-1');
      expect(ProtocolParser.parse(req.toJsonString()), equals(req));

      final okResultRaw = jsonEncode(<String, Object?>{
        'type': 'agy_usage_refresh_result',
        'request_id': 'refresh-req-1',
        'ok': true,
        'cooldown_remaining_seconds': 30,
        'message': 'Usage refreshed',
      });
      final okResult =
          ProtocolParser.parse(okResultRaw)! as AgyUsageRefreshResultMessage;
      expect(okResult.requestId, 'refresh-req-1');
      expect(okResult.ok, isTrue);
      expect(okResult.errorCode, isNull);
      expect(okResult.cooldownRemainingSeconds, 30);
      expect(okResult.message, 'Usage refreshed');

      final cooldownRaw = jsonEncode(<String, Object?>{
        'type': 'agy_usage_refresh_result',
        'request_id': 'refresh-req-2',
        'ok': false,
        'error_code': ProtocolErrorCode.cooldown,
        'cooldown_remaining_seconds': 24,
        'message': 'Please wait 24s before refreshing again',
      });
      final cooldownResult =
          ProtocolParser.parse(cooldownRaw)! as AgyUsageRefreshResultMessage;
      expect(cooldownResult.ok, isFalse);
      expect(cooldownResult.errorCode, 'COOLDOWN');
      expect(cooldownResult.cooldownRemainingSeconds, 24);
      expect(
        ProtocolParser.parse(cooldownResult.toJsonString()),
        equals(cooldownResult),
      );

      expect(
        ProtocolParser.parse('{"type":"agy_usage_refresh_result"}'),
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
    test('builds valid wsUri, iconUri, and masks token in toString', () {
      const config = ConnectionConfig(
        host: ' 192.168.1.50 ',
        port: 8765,
        token: 'secret-token',
      );
      expect(config.isValid, isTrue);
      expect(config.wsUri.toString(), 'ws://192.168.1.50:8765/ws');
      expect(
        config.iconUri('icon_0123456789abcdef.png').toString(),
        'http://192.168.1.50:8765/icons/icon_0123456789abcdef.png',
      );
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

      // Reset countdown formatting (days+hours, exact days, hours+minutes, minutes, expired).
      final baseUtc = DateTime.utc(2026, 12, 31, 10, 42, 0);
      expect(FormatUtils.formatResetCountdown(null, now: baseUtc), '');
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.add(const Duration(days: 4, hours: 6, minutes: 39)),
          now: baseUtc,
        ),
        '4天 6小時後重置',
      );
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.add(const Duration(days: 3)),
          now: baseUtc,
        ),
        '3天後重置',
      );
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.add(const Duration(hours: 4, minutes: 7, seconds: 20)),
          now: baseUtc,
        ),
        '4小時 7分後重置',
      );
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.add(const Duration(hours: 2)),
          now: baseUtc,
        ),
        '2小時後重置',
      );
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.add(const Duration(minutes: 12, seconds: 15)),
          now: baseUtc,
        ),
        '12分後重置',
      );
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.add(const Duration(seconds: 30)),
          now: baseUtc,
        ),
        '即將重置',
      );
      expect(
        FormatUtils.formatResetCountdown(
          baseUtc.subtract(const Duration(minutes: 5)),
          now: baseUtc,
        ),
        '即將重置',
      );

      // Local HH:mm:ss conversion.
      final localExpected = baseUtc.toLocal();
      final expectedHms =
          '${localExpected.hour.toString().padLeft(2, '0')}:'
          '${localExpected.minute.toString().padLeft(2, '0')}:'
          '${localExpected.second.toString().padLeft(2, '0')}';
      expect(FormatUtils.formatLocalTimeHms(baseUtc), expectedHms);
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

  group('Protocol v0.8 approval messages (§13)', () {
    const crossLangDigest =
        '16229871c2e372109fafb220179abd7ddc9a7512bf5bc365d3e255f07c3b43d1';

    test(
        'parses approval_request with valid canonical hash and clock-skew-resistant remaining time',
        () {
      // Simulate phone clock 3 hours ahead of server clock.
      final localReceiptTime = DateTime.utc(2026, 12, 31, 15, 0, 0);
      final raw = jsonEncode(<String, Object?>{
        'type': 'approval_request',
        'approval_ref': '7f3d2b908c1a4f129a3b1234567890ab',
        'source': 'orca_worker',
        'agent': 'antigravity',
        'session_label': 'desk-console',
        'kind': 'command',
        'title': 'Run test: echo',
        'full_content': 'echo "hello:世界"\nline2',
        'content_complete': true,
        'content_sha256': crossLangDigest,
        'allowed_actions': <String>['deny'],
        'created_at': '2026-12-31T12:00:00Z',
        'expires_at': '2026-12-31T12:01:00Z',
        'server_now': '2026-12-31T12:00:10Z',
      });

      final parsed = ProtocolParser.parse(raw, now: () => localReceiptTime);
      expect(parsed, isA<ApprovalRequestMessage>());
      final msg = parsed! as ApprovalRequestMessage;
      expect(msg.approvalRef, '7f3d2b908c1a4f129a3b1234567890ab');
      expect(msg.source, 'orca_worker');
      expect(msg.agent, 'antigravity');
      expect(msg.sessionLabel, 'desk-console');
      expect(msg.kind, 'command');
      expect(msg.title, 'Run test: echo');
      expect(msg.fullContent, 'echo "hello:世界"\nline2');
      expect(msg.contentComplete, isTrue);
      expect(msg.contentSha256, crossLangDigest);
      expect(msg.computedContentSha256, crossLangDigest);
      expect(msg.hashValid, isTrue);
      expect(msg.allowedActions, <String>['deny']);

      // Server had 50s left (expires_at - server_now); phone clock drift does not break it.
      expect(msg.initialTtl, const Duration(seconds: 50));
      expect(msg.totalTtl, const Duration(seconds: 60));
      expect(
        msg.remainingAt(localReceiptTime),
        const Duration(seconds: 50),
      );
      expect(
        msg.remainingAt(localReceiptTime.add(const Duration(seconds: 20))),
        const Duration(seconds: 30),
      );
      expect(
        msg.remainingAt(localReceiptTime.add(const Duration(seconds: 65))),
        Duration.zero,
      );
    });

    test(
        'parses approval_request with tampered or malformed content_sha256 as hashValid == false',
        () {
      final tamperedContentRaw = jsonEncode(<String, Object?>{
        'type': 'approval_request',
        'approval_ref': 'ref-tampered',
        'source': 'orca_worker',
        'agent': 'antigravity',
        'session_label': 'desk-console',
        'kind': 'command',
        'title': 'Run test: echo',
        'full_content': 'rm -rf /',
        'content_complete': true,
        'content_sha256': crossLangDigest,
        'allowed_actions': <String>['deny'],
        'created_at': '2026-12-31T12:00:00Z',
        'expires_at': '2026-12-31T12:01:00Z',
        'server_now': '2026-12-31T12:00:00Z',
      });
      final parsedTampered = ProtocolParser.parse(tamperedContentRaw);
      expect(parsedTampered, isA<ApprovalRequestMessage>());
      expect((parsedTampered! as ApprovalRequestMessage).hashValid, isFalse);

      // Uppercase or malformed hex also fails verification without dropping message.
      final uppercaseHashRaw = jsonEncode(<String, Object?>{
        'type': 'approval_request',
        'approval_ref': 'ref-upper',
        'source': 'orca_worker',
        'agent': 'antigravity',
        'session_label': 'desk-console',
        'kind': 'command',
        'title': 'Run test: echo',
        'full_content': 'echo "hello:世界"\nline2',
        'content_complete': true,
        'content_sha256': crossLangDigest.toUpperCase(),
        'allowed_actions': <String>['deny'],
        'created_at': '2026-12-31T12:00:00Z',
        'expires_at': '2026-12-31T12:01:00Z',
        'server_now': '2026-12-31T12:00:00Z',
      });
      final parsedUpper = ProtocolParser.parse(uppercaseHashRaw);
      expect(parsedUpper, isA<ApprovalRequestMessage>());
      expect((parsedUpper! as ApprovalRequestMessage).hashValid, isFalse);
    });

    test(
        'ApprovalDecisionMessage whitelists deny and allow only and rejects invalid values',
        () {
      final denyDecision = ApprovalDecisionMessage(
        requestId: 'req-deny-01',
        approvalRef: 'ref-001',
        contentSha256: crossLangDigest,
      );
      final decodedDeny =
          jsonDecode(denyDecision.toJsonString()) as Map<String, Object?>;
      expect(decodedDeny, <String, Object?>{
        'type': 'approval_decision',
        'request_id': 'req-deny-01',
        'approval_ref': 'ref-001',
        'decision': 'deny',
        'content_sha256': crossLangDigest,
        'reason': 'Denied from desk-console',
      });
      expect(
        ProtocolParser.parse(denyDecision.toJsonString()),
        equals(denyDecision),
      );

      final allowDecision = ApprovalDecisionMessage(
        requestId: 'req-allow-01',
        approvalRef: 'ref-001',
        contentSha256: crossLangDigest,
        decision: ApprovalDecisionMessage.decisionAllow,
      );
      final decodedAllow =
          jsonDecode(allowDecision.toJsonString()) as Map<String, Object?>;
      expect(decodedAllow, <String, Object?>{
        'type': 'approval_decision',
        'request_id': 'req-allow-01',
        'approval_ref': 'ref-001',
        'decision': 'allow',
        'content_sha256': crossLangDigest,
        'reason': 'Allowed from desk-console',
      });
      expect(
        ProtocolParser.parse(allowDecision.toJsonString()),
        equals(allowDecision),
      );

      // Invalid decision values MUST throw ArgumentError.
      expect(
        () => ApprovalDecisionMessage(
          requestId: 'req-bad-01',
          approvalRef: 'ref-001',
          contentSha256: crossLangDigest,
          decision: 'approve',
        ),
        throwsArgumentError,
      );
      expect(
        () => ApprovalDecisionMessage(
          requestId: 'req-bad-02',
          approvalRef: 'ref-001',
          contentSha256: crossLangDigest,
          decision: '',
        ),
        throwsArgumentError,
      );

      // Parser rejects non-whitelisted decision payloads.
      final invalidRaw = jsonEncode(<String, Object?>{
        'type': 'approval_decision',
        'request_id': 'req-bad-03',
        'approval_ref': 'ref-001',
        'decision': 'approve',
        'content_sha256': crossLangDigest,
        'reason': 'nope',
      });
      expect(ProtocolParser.parse(invalidRaw), isNull);
    });

    test('parses approval_result and approval_resolved messages accurately', () {
      final resultRaw = jsonEncode(<String, Object?>{
        'type': 'approval_result',
        'request_id': 'req-deny-01',
        'approval_ref': 'ref-001',
        'ok': true,
        'outcome': ApprovalOutcome.denied,
        'message': 'Deny decision recorded and forwarded',
      });
      final parsedResult = ProtocolParser.parse(resultRaw);
      expect(parsedResult, isA<ApprovalResultMessage>());
      final result = parsedResult! as ApprovalResultMessage;
      expect(result.requestId, 'req-deny-01');
      expect(result.approvalRef, 'ref-001');
      expect(result.ok, isTrue);
      expect(result.outcome, ApprovalOutcome.denied);
      expect(result.message, 'Deny decision recorded and forwarded');
      expect(ProtocolParser.parse(result.toJsonString()), equals(result));

      final resolvedRaw = jsonEncode(<String, Object?>{
        'type': 'approval_resolved',
        'approval_ref': 'ref-001',
        'outcome': ApprovalOutcome.expired,
        'resolved_at': '2026-12-31T12:01:00Z',
        'message': 'Approval request expired; handle on PC',
      });
      final parsedResolved = ProtocolParser.parse(resolvedRaw);
      expect(parsedResolved, isA<ApprovalResolvedMessage>());
      final resolved = parsedResolved! as ApprovalResolvedMessage;
      expect(resolved.approvalRef, 'ref-001');
      expect(resolved.outcome, ApprovalOutcome.expired);
      expect(resolved.resolvedAt, DateTime.utc(2026, 12, 31, 12, 1, 0));
      expect(resolved.message, 'Approval request expired; handle on PC');
      expect(ProtocolParser.parse(resolved.toJsonString()), equals(resolved));

      // Verify ApprovalHash is wired identically via model.
      expect(
        ApprovalHash.isValidSha256Hex(crossLangDigest),
        isTrue,
      );
    });

    test(
        'ApprovalOutcome helpers classify deny_requested, allow_requested, allowed, terminal, and failure outcomes fail-closed',
        () {
      expect(ApprovalOutcome.denyRequested, 'deny_requested');
      expect(ApprovalOutcome.allowRequested, 'allow_requested');
      expect(ApprovalOutcome.allowed, 'allowed');

      // isTerminalOutcome: only deny_requested and allow_requested are non-terminal.
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.denyRequested),
        isFalse,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.allowRequested),
        isFalse,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.allowed),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.denied),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.expired),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.alreadyResolved),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.deliveryFailed),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.invalidHash),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.allowDisabled),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome(ApprovalOutcome.unknownRef),
        isTrue,
      );
      expect(
        ApprovalOutcome.isTerminalOutcome('future_unknown_outcome'),
        isTrue,
      );
      expect(ApprovalOutcome.isTerminalOutcome(''), isTrue);

      // isFailureOutcome: failures & unknown -> true; allowed/denied/expired/already_resolved/deny_requested/allow_requested -> false.
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.deliveryFailed),
        isTrue,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.invalidHash),
        isTrue,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.allowDisabled),
        isTrue,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.unknownRef),
        isTrue,
      );
      expect(
        ApprovalOutcome.isFailureOutcome('something_unknown'),
        isTrue,
      );
      expect(ApprovalOutcome.isFailureOutcome(''), isTrue);

      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.allowed),
        isFalse,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.denied),
        isFalse,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.expired),
        isFalse,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.alreadyResolved),
        isFalse,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.denyRequested),
        isFalse,
      );
      expect(
        ApprovalOutcome.isFailureOutcome(ApprovalOutcome.allowRequested),
        isFalse,
      );
    });

    test(
        'ApprovalRequestMessage enforces dual-end effectiveContentComplete and canAllow independently',
        () {
      const truncatedDiff = '@@ -1,5 +1,5 @@\n-only_one\n+only_one\n';
      final truncatedSha = ApprovalHash.computeContentSha256(
        source: 'orca_worker',
        agent: 'antigravity',
        sessionLabel: 'desk-console',
        kind: 'file_edit',
        title: 'Truncated diff with server content_complete=true',
        fullContent: truncatedDiff,
      );
      final rawTruncated = jsonEncode(<String, Object?>{
        'type': 'approval_request',
        'approval_ref': 'ref-trunc',
        'source': 'orca_worker',
        'agent': 'antigravity',
        'session_label': 'desk-console',
        'kind': 'file_edit',
        'title': 'Truncated diff with server content_complete=true',
        'full_content': truncatedDiff,
        'content_complete': true,
        'content_sha256': truncatedSha,
        'allowed_actions': <String>['allow', 'deny'],
        'created_at': '2026-12-31T12:00:00Z',
        'expires_at': '2026-12-31T12:01:00Z',
        'server_now': '2026-12-31T12:00:00Z',
      });
      final parsedTrunc =
          ProtocolParser.parse(rawTruncated)! as ApprovalRequestMessage;
      expect(parsedTrunc.hashValid, isTrue);
      expect(parsedTrunc.contentComplete, isTrue);
      expect(parsedTrunc.localCompletenessOk, isFalse);
      expect(parsedTrunc.effectiveContentComplete, isFalse);
      expect(parsedTrunc.canAllow, isFalse);

      // Valid small file_edit with allow+deny grants canAllow == true.
      const validDiff = '@@ -1,2 +1,2 @@\n keep\n-old\n+new\n';
      final validSha = ApprovalHash.computeContentSha256(
        source: 'orca_worker',
        agent: 'antigravity',
        sessionLabel: 'desk-console',
        kind: 'file_edit',
        title: 'Small valid edit',
        fullContent: validDiff,
      );
      final rawValid = jsonEncode(<String, Object?>{
        'type': 'approval_request',
        'approval_ref': 'ref-valid-edit',
        'source': 'orca_worker',
        'agent': 'antigravity',
        'session_label': 'desk-console',
        'kind': 'file_edit',
        'title': 'Small valid edit',
        'full_content': validDiff,
        'content_complete': true,
        'content_sha256': validSha,
        'allowed_actions': <String>['allow', 'deny'],
        'created_at': '2026-12-31T12:00:00Z',
        'expires_at': '2026-12-31T12:01:00Z',
        'server_now': '2026-12-31T12:00:00Z',
      });
      final parsedValid =
          ProtocolParser.parse(rawValid)! as ApprovalRequestMessage;
      expect(parsedValid.hashValid, isTrue);
      expect(parsedValid.localCompletenessOk, isTrue);
      expect(parsedValid.effectiveContentComplete, isTrue);
      expect(parsedValid.canAllow, isTrue);
    });

    test(
        'WelcomeMessage parses optional pending_approval_refs with backward compatibility',
        () {
      // Missing field -> null (legacy v0.2-v0.7 server).
      final legacyRaw = jsonEncode(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.7.0',
        'protocol_version': '0.7',
        'buttons': const <Object?>[],
      });
      final legacy = ProtocolParser.parse(legacyRaw)! as WelcomeMessage;
      expect(legacy.pendingApprovalRefs, isNull);
      expect(legacy.toJson().containsKey('pending_approval_refs'), isFalse);

      // Empty list -> non-null empty list (v0.8+ server with 0 active approvals).
      final emptyRaw = jsonEncode(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': const <Object?>[],
        'pending_approval_refs': const <String>[],
      });
      final empty = ProtocolParser.parse(emptyRaw)! as WelcomeMessage;
      expect(empty.pendingApprovalRefs, isNotNull);
      expect(empty.pendingApprovalRefs, isEmpty);
      expect(empty.toJson()['pending_approval_refs'], isEmpty);

      // Populated list trims strings and ignores empty/non-string entries.
      final activeRaw = jsonEncode(<String, Object?>{
        'type': 'welcome',
        'ok': true,
        'server_version': '0.8.0',
        'protocol_version': '0.8',
        'buttons': const <Object?>[],
        'pending_approval_refs': <Object?>[
          ' ref-aaa ',
          '',
          '   ',
          42,
          'ref-bbb',
        ],
      });
      final active = ProtocolParser.parse(activeRaw)! as WelcomeMessage;
      expect(active.pendingApprovalRefs, <String>['ref-aaa', 'ref-bbb']);
      final reparsed =
          ProtocolParser.parse(active.toJsonString())! as WelcomeMessage;
      expect(reparsed.pendingApprovalRefs, <String>['ref-aaa', 'ref-bbb']);
    });

    test(
        'ApprovalDisplayedMessage encodes and parses exact v0.8 JSON payload',
        () {
      const msg = ApprovalDisplayedMessage(approvalRef: 'ref-display-01');
      final decoded = jsonDecode(msg.toJsonString()) as Map<String, dynamic>;
      expect(decoded, <String, Object?>{
        'type': 'approval_displayed',
        'approval_ref': 'ref-display-01',
      });

      final parsed = ProtocolParser.parse(msg.toJsonString());
      expect(parsed, isA<ApprovalDisplayedMessage>());
      expect(parsed, equals(msg));

      // Missing or empty approval_ref returns null safely.
      expect(ProtocolParser.parse('{"type":"approval_displayed"}'), isNull);
      expect(
        ProtocolParser.parse(
          '{"type":"approval_displayed","approval_ref":""}',
        ),
        isNull,
      );
    });
  });
}
