import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/app.dart';
import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/approval_overlay.dart';
import 'package:desk_console/utils/approval_hash.dart';

import 'test_helpers.dart';

void _setLandscapeViewport(
  WidgetTester tester, {
  Size size = const Size(1280, 720),
}) {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

Map<String, Object?> _buildApprovalPayload({
  String approvalRef = '7f3d2b908c1a4f129a3b1234567890ab',
  String source = 'orca_worker',
  String agent = 'antigravity',
  String sessionLabel = 'desk-console',
  String kind = 'command',
  String title = 'Run test: echo',
  String fullContent = 'echo "hello:世界"\nline2',
  bool contentComplete = true,
  String? overrideSha256,
  List<String> allowedActions = const <String>['deny'],
  DateTime? serverNow,
  Duration ttl = const Duration(seconds: 60),
}) {
  final nowUtc = (serverNow ?? DateTime.utc(2026, 12, 31, 12, 0, 0)).toUtc();
  final expiresUtc = nowUtc.add(ttl);
  final sha256 = overrideSha256 ??
      ApprovalHash.computeContentSha256(
        source: source,
        agent: agent,
        sessionLabel: sessionLabel,
        kind: kind,
        title: title,
        fullContent: fullContent,
      );

  return <String, Object?>{
    'type': 'approval_request',
    'approval_ref': approvalRef,
    'source': source,
    'agent': agent,
    'session_label': sessionLabel,
    'kind': kind,
    'title': title,
    'full_content': fullContent,
    'content_complete': contentComplete,
    'content_sha256': sha256,
    'allowed_actions': allowedActions,
    'created_at': nowUtc.toIso8601String(),
    'expires_at': expiresUtc.toIso8601String(),
    'server_now': nowUtc.toIso8601String(),
  };
}

void main() {
  const sampleConfig = ConnectionConfig(
    host: '192.168.1.100',
    port: 8765,
    token: 'demo-token',
  );

  group('ApprovalOverlay Stage A widget tests', () {
    testWidgets(
        'pops full-screen overlay, scrolls long command, shows zero Allow button, suspends night-dim, and stays open on outside tap',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      final nightDimCalls = <bool>[];
      late FakeWebSocketChannel channel;

      final deviceControl = DeviceControlService(
        enableWakelock: () async {},
        disableWakelock: () async {},
        onSetNightDim: (bool enabled) async => nightDimCalls.add(enabled),
      );
      final storage = InMemorySettingsStorage(
        initialConfig: sampleConfig,
        nightDimEnabled: true,
      );
      final controller = DeskConsoleController(
        settingsStorage: storage,
        deviceControlService: deviceControl,
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      final longLines = List<String>.generate(
        40,
        (int i) =>
            'line_${i.toString().padLeft(2, '0')}: adb shell am start -n com.example.desk_console/.MainActivity --es payload "${'X' * 120}"',
      ).join('\n');

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            deviceControlService: deviceControl,
            clockNow: () => fakeNow,
            autoInitialize: false,
          ),
        );

        await controller.initialize();
        await tester.pump();

        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.8.0',
          'protocol_version': '0.8',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        // Before approval_request: night dim overlay is active (0.38 opacity).
        final dimBefore = tester.widget<AnimatedOpacity>(
          find.byKey(const Key('night_dim_overlay')),
        );
        expect(dimBefore.opacity, DeskConsoleApp.nightDimOverlayOpacity);
        expect(find.byType(ApprovalOverlay), findsNothing);

        // Push a long multi-line + wide command approval_request.
        channel.serverSend(
          _buildApprovalPayload(
            title: 'Execute long shell pipeline',
            fullContent: longLines,
            serverNow: fakeNow,
          ),
        );
        await tester.pump();

        // Full-screen overlay appears, night dim overlay is immediately suspended (0.0).
        expect(find.byType(ApprovalOverlay), findsOneWidget);
        expect(find.byKey(const Key('approval_overlay_root')), findsOneWidget);
        final dimDuring = tester.widget<AnimatedOpacity>(
          find.byKey(const Key('night_dim_overlay')),
        );
        expect(dimDuring.opacity, 0.0);
        expect(nightDimCalls.last, isFalse);

        // ZERO BackdropFilter anywhere in the tree.
        expect(find.byType(BackdropFilter), findsNothing);

        // ZERO Allow button anywhere in Stage A UI.
        expect(find.textContaining('Allow'), findsNothing);
        expect(find.widgetWithText(FilledButton, '允許'), findsNothing);
        expect(find.widgetWithText(OutlinedButton, '允許'), findsNothing);
        expect(
          find.text('階段 A 僅支援通知與拒絕；如需允許請於電腦端操作'),
          findsOneWidget,
        );
        expect(find.byKey(const Key('approval_deny_button')), findsOneWidget);

        // Metadata & full content rendered.
        expect(find.text('antigravity'), findsOneWidget);
        expect(find.text('desk-console'), findsOneWidget);
        expect(find.text('command'), findsOneWidget);
        expect(find.text('Execute long shell pipeline'), findsOneWidget);
        expect(find.text(longLines), findsOneWidget);

        // Bidirectional scroll views exist and scroll smoothly without overflow.
        final vScroll = tester.widget<SingleChildScrollView>(
          find.byKey(const Key('approval_content_vertical_scroll')),
        );
        final hScroll = tester.widget<SingleChildScrollView>(
          find.byKey(const Key('approval_content_horizontal_scroll')),
        );
        expect(vScroll.controller!.position.maxScrollExtent, greaterThan(0));
        expect(hScroll.controller!.position.maxScrollExtent, greaterThan(0));

        await tester.drag(
          find.byKey(const Key('approval_content_vertical_scroll')),
          const Offset(0, -150),
        );
        await tester.pump();
        expect(vScroll.controller!.offset, greaterThan(0));

        // Tapping outside the card on the barrier MUST NOT dismiss the overlay.
        await tester.tapAt(const Offset(4, 4));
        await tester.pump();
        expect(find.byKey(const Key('approval_overlay_root')), findsOneWidget);

        // Dismissing after resolution restores night dim overlay back to 0.38.
        channel.serverSend(<String, Object?>{
          'type': 'approval_resolved',
          'approval_ref': '7f3d2b908c1a4f129a3b1234567890ab',
          'outcome': ApprovalOutcome.alreadyResolved,
          'resolved_at': fakeNow.toIso8601String(),
          'message': 'Handled on PC',
        });
        await tester.pump();
        await tester.tap(find.byKey(const Key('approval_dismiss_button')));
        await tester.pump();

        expect(find.byKey(const Key('approval_overlay_root')), findsNothing);
        final dimAfter = tester.widget<AnimatedOpacity>(
          find.byKey(const Key('night_dim_overlay')),
        );
        expect(dimAfter.opacity, DeskConsoleApp.nightDimOverlayOpacity);
        expect(nightDimCalls.last, isTrue);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'tapping Deny sends approval_decision with matching content_sha256 and locks after approval_result',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'deny-req-${++reqSeq}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      final payload = _buildApprovalPayload(serverNow: fakeNow);
      final expectedSha = payload['content_sha256']! as String;

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            clockNow: () => fakeNow,
            autoInitialize: false,
          ),
        );
        await controller.initialize();
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.8.0',
          'protocol_version': '0.8',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        channel.serverSend(payload);
        await tester.pump();

        // Tap Deny once -> sends approval_decision (decision: "deny").
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();

        expect(find.text('傳送中...'), findsOneWidget);
        final decisionFrames = channel.sentJsonMessages
            .where((Map<String, Object?> m) => m['type'] == 'approval_decision')
            .toList();
        expect(decisionFrames, hasLength(1));
        expect(decisionFrames.first, <String, Object?>{
          'type': 'approval_decision',
          'request_id': 'deny-req-1',
          'approval_ref': '7f3d2b908c1a4f129a3b1234567890ab',
          'decision': 'deny',
          'content_sha256': expectedSha,
          'reason': ApprovalDecisionMessage.defaultReason,
        });

        // Double-tap while sending must NOT send a second frame.
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        expect(
          channel.sentJsonMessages
              .where(
                (Map<String, Object?> m) => m['type'] == 'approval_decision',
              )
              .length,
          1,
        );

        // Server acknowledges denied -> button locks & dismiss button appears.
        channel.serverSend(<String, Object?>{
          'type': 'approval_result',
          'request_id': 'deny-req-1',
          'approval_ref': '7f3d2b908c1a4f129a3b1234567890ab',
          'ok': true,
          'outcome': ApprovalOutcome.denied,
          'message': 'Deny decision recorded and forwarded',
        });
        await tester.pump();

        expect(find.text('已拒絕此請求'), findsOneWidget);
        final denyBtn = tester.widget<FilledButton>(
          find.byKey(const Key('approval_deny_button')),
        );
        expect(denyBtn.onPressed, isNull);
        expect(
          find.byKey(const Key('approval_dismiss_button')),
          findsOneWidget,
        );

        // Dismiss closes card locally without sending any frame.
        final sentBeforeDismiss = channel.sentJsonMessages.length;
        await tester.tap(find.byKey(const Key('approval_dismiss_button')));
        await tester.pump();
        expect(find.byKey(const Key('approval_overlay_root')), findsNothing);
        expect(channel.sentJsonMessages.length, sentBeforeDismiss);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'tampered content_sha256 (hashValid == false) immediately shows red alert, disables Deny, and permits only safe dismiss',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(800, 450));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            clockNow: () => fakeNow,
            autoInitialize: false,
          ),
        );
        await controller.initialize();
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.8.0',
          'protocol_version': '0.8',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        // Deliver tampered hash & incomplete content simultaneously at 800x450.
        channel.serverSend(
          _buildApprovalPayload(
            overrideSha256: '0' * 64,
            contentComplete: false,
            serverNow: fakeNow,
          ),
        );
        await tester.pump();

        expect(
          find.byKey(const Key('approval_hash_invalid_banner')),
          findsOneWidget,
        );
        expect(
          find.text('內容雜湊驗證失敗，已鎖定操作，請直接於電腦端確認'),
          findsOneWidget,
        );
        expect(
          find.text('內容不完整，請特別留意並以電腦端為準'),
          findsOneWidget,
        );

        // Deny button MUST be disabled and tapping it sends nothing.
        final denyBtn = tester.widget<FilledButton>(
          find.byKey(const Key('approval_deny_button')),
        );
        expect(denyBtn.onPressed, isNull);
        final sentBefore = channel.sentJsonMessages.length;
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        expect(channel.sentJsonMessages.length, sentBefore);

        // Safe dismiss button is available and closes card without sending WS frames.
        expect(find.text('關閉通知（留由電腦處理）'), findsOneWidget);
        await tester.tap(find.byKey(const Key('approval_dismiss_button')));
        await tester.pump();
        expect(find.byKey(const Key('approval_overlay_root')), findsNothing);
        expect(channel.sentJsonMessages.length, sentBefore);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'countdown <= 3s locks Deny early and 60s expiry prevents submission',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            clockNow: () => fakeNow,
            autoInitialize: false,
          ),
        );
        await controller.initialize();
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.8.0',
          'protocol_version': '0.8',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        channel.serverSend(_buildApprovalPayload(serverNow: fakeNow));
        await tester.pump();

        // Initially 60s remaining -> Deny enabled.
        expect(find.text('剩餘 60s'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('approval_deny_button')),
              )
              .onPressed,
          isNotNull,
        );

        // Advance to 57s elapsed -> 3s remaining -> Deny locked early.
        fakeNow = fakeNow.add(const Duration(seconds: 57));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('剩餘 3s'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('approval_deny_button')),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.byKey(const Key('approval_dismiss_button')),
          findsOneWidget,
        );

        // Advance past 60s -> expired & still cannot submit.
        fakeNow = fakeNow.add(const Duration(seconds: 3));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('已逾時'), findsOneWidget);
        expect(find.text('已逾時失效，請於電腦處理'), findsOneWidget);

        final sentBefore = channel.sentJsonMessages.length;
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        expect(channel.sentJsonMessages.length, sentBefore);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'disconnect locks Deny with fail-closed banner, queue badge shows 1 / 2, and 800x450 has zero RenderFlex overflow or BackdropFilter',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(800, 450));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            clockNow: () => fakeNow,
            autoInitialize: false,
          ),
        );
        await controller.initialize();
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.8.0',
          'protocol_version': '0.8',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        // Push 2 distinct approval requests to verify queue badge (1 / 2).
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-001',
            title: 'First request',
            contentComplete: false,
            serverNow: fakeNow,
          ),
        );
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-002',
            title: 'Second request',
            serverNow: fakeNow,
          ),
        );
        await tester.pump();

        expect(find.text('1 / 2'), findsOneWidget);
        expect(find.text('First request'), findsOneWidget);
        expect(find.byType(BackdropFilter), findsNothing);

        // Simulate WebSocket disconnect -> fail-closed banner & locked Deny.
        await channel.serverClose(code: 1006, reason: 'Lost Wi-Fi');
        await tester.pump();

        expect(
          find.byKey(const Key('approval_disconnected_banner')),
          findsOneWidget,
        );
        expect(find.text('連線中斷，此請求不會被允許'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('approval_deny_button')),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.byKey(const Key('approval_dismiss_button')),
          findsOneWidget,
        );
        expect(tester.takeException(), isNull);

        // Dismiss first card -> advances to second card (no queue badge when 1 left).
        await tester.tap(find.byKey(const Key('approval_dismiss_button')));
        await tester.pump();
        expect(find.text('Second request'), findsOneWidget);
        expect(find.byKey(const Key('approval_queue_badge')), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        '5s send timeout transitions to unknown-result banner without showing success',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      try {
        await tester.pumpWidget(
          DeskConsoleApp(
            controller: controller,
            clockNow: () => fakeNow,
            autoInitialize: false,
          ),
        );
        await controller.initialize();
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'welcome',
          'ok': true,
          'server_version': '0.8.0',
          'protocol_version': '0.8',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        channel.serverSend(_buildApprovalPayload(serverNow: fakeNow));
        await tester.pump();

        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        expect(find.text('傳送中...'), findsOneWidget);

        // No approval_result arrives within 5 seconds -> unknown result banner.
        await tester.pump(const Duration(seconds: 5));
        expect(find.text('結果不明，請至電腦確認'), findsOneWidget);
        expect(find.text('已拒絕此請求'), findsNothing);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('approval_deny_button')),
              )
              .onPressed,
          isNull,
        );
        expect(
          find.byKey(const Key('approval_dismiss_button')),
          findsOneWidget,
        );
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });
  });
}
