import 'dart:convert';

import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/app.dart';
import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/approval_overlay.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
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

        // Long (>2000 chars) deny-only request keeps Allow button locked ('內容截斷已鎖定').
        expect(find.byKey(const Key('approval_allow_button')), findsOneWidget);
        expect(find.text('內容截斷已鎖定'), findsOneWidget);
        expect(find.byKey(const Key('approval_deny_button')), findsOneWidget);

        // Metadata & full content rendered (prominent COMMAND badge & enlarged title).
        expect(find.text('antigravity'), findsOneWidget);
        expect(find.text('desk-console'), findsOneWidget);
        expect(find.text('COMMAND'), findsOneWidget);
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

        // already_resolved locks immediately and auto-dismisses at 600ms, restoring night dim.
        channel.serverSend(<String, Object?>{
          'type': 'approval_resolved',
          'approval_ref': '7f3d2b908c1a4f129a3b1234567890ab',
          'outcome': ApprovalOutcome.alreadyResolved,
          'resolved_at': fakeNow.toIso8601String(),
          'message': 'Handled on PC',
        });
        await tester.pump();
        expect(find.text('此請求已在電腦端處理'), findsOneWidget);
        expect(
          tester
              .widget<FilledButton>(
                find.byKey(const Key('approval_deny_button')),
              )
              .onPressed,
          isNull,
        );

        // Still visible at 599ms; auto-dismissed at 600ms.
        await tester.pump(const Duration(milliseconds: 599));
        expect(find.byKey(const Key('approval_overlay_root')), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1));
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
          find.text('內容不完整或已被截斷，已鎖定允許操作，請於電腦端確認'),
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

    testWidgets(
        'renders forwarding banner, waiting button label, dismiss button, and transitions to green denied or red delivery_failed with zero overflow at 800x450 and 1280x720',
        (WidgetTester tester) async {
      for (final size in const <Size>[Size(800, 450), Size(1280, 720)]) {
        _setLandscapeViewport(tester, size: size);

        var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
        var reqSeq = 0;
        late FakeWebSocketChannel channel;
        final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
        final controller = DeskConsoleController(
          settingsStorage: storage,
          requestIdGenerator: () => 'ui-fwd-${++reqSeq}',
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
            'pending_approval_refs': const <String>[],
          });
          await tester.pump();

          // 1. Two-phase forwarding -> green denied.
          channel.serverSend(
            _buildApprovalPayload(
              approvalRef: 'ref-ui-ok',
              contentComplete: false,
              serverNow: fakeNow,
            ),
          );
          await tester.pump();

          await tester.tap(find.byKey(const Key('approval_deny_button')));
          await tester.pump();
          expect(find.text('傳送中...'), findsOneWidget);

          channel.serverSend(<String, Object?>{
            'type': 'approval_result',
            'request_id': 'ui-fwd-1',
            'approval_ref': 'ref-ui-ok',
            'ok': true,
            'outcome': ApprovalOutcome.denyRequested,
            'message': 'Forwarded to PC',
          });
          await tester.pump();

          expect(find.text('已送出，等待電腦端執行拒絕…'), findsOneWidget);
          expect(find.text('等待電腦端執行…'), findsOneWidget);
          expect(find.byKey(const Key('approval_dismiss_button')), findsOneWidget);
          expect(
            tester
                .widget<FilledButton>(
                  find.byKey(const Key('approval_deny_button')),
                )
                .onPressed,
            isNull,
          );
          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);

          // Countdown continues ticking while forwarding (never freezes).
          fakeNow = fakeNow.add(const Duration(seconds: 5));
          await tester.pump(const Duration(seconds: 1));
          expect(find.text('剩餘 55s'), findsOneWidget);

          // Final denied arrives -> green banner.
          channel.serverSend(<String, Object?>{
            'type': 'approval_resolved',
            'approval_ref': 'ref-ui-ok',
            'outcome': ApprovalOutcome.denied,
            'resolved_at': fakeNow.toIso8601String(),
            'message': 'Denied on PC',
          });
          await tester.pump();
          expect(find.text('已拒絕此請求'), findsOneWidget);
          final deniedBannerIcon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const Key('approval_status_banner')),
              matching: find.byType(Icon),
            ),
          );
          expect(deniedBannerIcon.color, DarkGlassPalette.successGlow);
          await tester.tap(find.byKey(const Key('approval_dismiss_button')));
          await tester.pump();

          // 2. Forwarding -> delivery_failed renders RED failureGlow banner and never auto-dismisses.
          channel.serverSend(
            _buildApprovalPayload(
              approvalRef: 'ref-ui-fail',
              serverNow: fakeNow,
            ),
          );
          await tester.pump();
          await tester.tap(find.byKey(const Key('approval_deny_button')));
          await tester.pump();
          channel.serverSend(<String, Object?>{
            'type': 'approval_result',
            'request_id': 'ui-fwd-2',
            'approval_ref': 'ref-ui-fail',
            'ok': true,
            'outcome': ApprovalOutcome.denyRequested,
            'message': 'Forwarded',
          });
          await tester.pump();
          channel.serverSend(<String, Object?>{
            'type': 'approval_resolved',
            'approval_ref': 'ref-ui-fail',
            'outcome': ApprovalOutcome.deliveryFailed,
            'resolved_at': fakeNow.toIso8601String(),
            'message': 'CLI error',
          });
          await tester.pump();

          expect(
            find.text('未能替你拒絕，請直接於電腦端處理（不會自動允許）'),
            findsOneWidget,
          );
          final failBannerIcon = tester.widget<Icon>(
            find.descendant(
              of: find.byKey(const Key('approval_status_banner')),
              matching: find.byType(Icon),
            ),
          );
          expect(failBannerIcon.color, DarkGlassPalette.failureGlow);
          expect(failBannerIcon.icon, Icons.error_outline_rounded);

          // Failure banner remains visible at 1999ms and auto-dismisses at 2000ms.
          await tester.pump(const Duration(milliseconds: 1999));
          expect(find.byKey(const Key('approval_overlay_root')), findsOneWidget);
          await tester.pump(const Duration(milliseconds: 1));
          await tester.pump();
          expect(find.byKey(const Key('approval_overlay_root')), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
        }
      }
    });

    testWidgets(
        'default 60s forwarding timeout (not 45s) and ok:false unknown outcome show red failureGlow alert banners and auto-dismiss at 2.0s',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(800, 450));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'ui-err-${++reqSeq}',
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

        // 1. Default 60s forwarding timeout: at 45s and 59s still forwarding; at 60s -> red timeout banner.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-fwd-timeout',
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'approval_result',
          'request_id': 'ui-err-1',
          'approval_ref': 'ref-fwd-timeout',
          'ok': true,
          'outcome': ApprovalOutcome.denyRequested,
          'message': 'Forwarded',
        });
        await tester.pump();

        await tester.pump(const Duration(seconds: 45));
        expect(find.text('已送出，等待電腦端執行拒絕…'), findsOneWidget);
        expect(find.text('電腦端回應逾時，請直接於電腦端確認'), findsNothing);

        await tester.pump(const Duration(seconds: 14));
        expect(find.text('已送出，等待電腦端執行拒絕…'), findsOneWidget);
        expect(find.text('電腦端回應逾時，請直接於電腦端確認'), findsNothing);

        await tester.pump(const Duration(seconds: 1));
        expect(find.text('電腦端回應逾時，請直接於電腦端確認'), findsOneWidget);
        final timeoutIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('approval_status_banner')),
            matching: find.byType(Icon),
          ),
        );
        expect(timeoutIcon.color, DarkGlassPalette.failureGlow);
        await tester.tap(find.byKey(const Key('approval_dismiss_button')));
        await tester.pump();

        // 2. ok: false with unknown outcome -> red banner, never green.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-ok-false',
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'approval_result',
          'request_id': 'ui-err-2',
          'approval_ref': 'ref-ok-false',
          'ok': false,
          'outcome': 'something_unknown',
          'message': 'bridge error',
        });
        await tester.pump();

        expect(find.textContaining('未能替你拒絕'), findsOneWidget);
        expect(find.text('已拒絕此請求'), findsNothing);
        final errIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('approval_status_banner')),
            matching: find.byType(Icon),
          ),
        );
        expect(errIcon.color, DarkGlassPalette.failureGlow);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'forwarding past original expiresAt never shows expired or negative countdown and settles cleanly on late denied',
        (WidgetTester tester) async {
      for (final size in const <Size>[Size(800, 450), Size(1280, 720)]) {
        _setLandscapeViewport(tester, size: size);

        var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
        var reqSeq = 0;
        late FakeWebSocketChannel channel;
        final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
        final controller = DeskConsoleController(
          settingsStorage: storage,
          requestIdGenerator: () => 'ui-grace-${++reqSeq}',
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

          channel.serverSend(
            _buildApprovalPayload(
              approvalRef: 'ref-grace',
              serverNow: fakeNow,
              ttl: const Duration(seconds: 60),
            ),
          );
          await tester.pump();

          // Tap Deny at T=55s (5s remaining) and receive Phase 1 ack.
          fakeNow = fakeNow.add(const Duration(seconds: 55));
          await tester.pump(const Duration(seconds: 1));
          expect(find.text('剩餘 5s'), findsOneWidget);

          await tester.tap(find.byKey(const Key('approval_deny_button')));
          await tester.pump();
          channel.serverSend(<String, Object?>{
            'type': 'approval_result',
            'request_id': 'ui-grace-1',
            'approval_ref': 'ref-grace',
            'ok': true,
            'outcome': ApprovalOutcome.denyRequested,
            'message': 'Forwarded to PC',
          });
          await tester.pump();

          // Advance past original 60s expiresAt (T=70s, 15s into forwarding).
          fakeNow = fakeNow.add(const Duration(seconds: 15));
          await tester.pump(const Duration(seconds: 15));

          // Never displays expired or negative seconds; stays forwarding with indeterminate bar.
          final countdownText = tester
              .widget<Text>(find.byKey(const Key('approval_countdown_text')))
              .data;
          expect(countdownText, '等待執行…');
          expect(countdownText, isNot(contains('-')));
          expect(find.text('已逾時'), findsNothing);
          expect(find.text('已逾時失效，請於電腦處理'), findsNothing);
          expect(find.text('已送出，等待電腦端執行拒絕…'), findsOneWidget);
          final progressBar = tester.widget<LinearProgressIndicator>(
            find.byKey(const Key('approval_countdown_bar')),
          );
          expect(progressBar.value, isNull);
          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);

          // Late approval_resolved(denied) arrives at T=75s -> green denied, never expired.
          fakeNow = fakeNow.add(const Duration(seconds: 5));
          channel.serverSend(<String, Object?>{
            'type': 'approval_resolved',
            'approval_ref': 'ref-grace',
            'outcome': ApprovalOutcome.denied,
            'resolved_at': fakeNow.toIso8601String(),
            'message': 'Denied on PC',
          });
          await tester.pump();

          expect(find.text('已拒絕此請求'), findsOneWidget);
          expect(find.text('已拒絕'), findsOneWidget);
          expect(find.text('已逾時'), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
        }
      }
    });

    testWidgets(
        'multi-approval queue shows 1 / 2 badge, removes queued already_resolved silently, auto-dismisses denied (1.5s) & expired (3.0s), and resets promoted card to full 60s TTL with approval_displayed',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      var fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'ui-q-${++reqSeq}',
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

        // Enqueue 3 approvals: ref-1 (active), ref-bg-done (queued), ref-2 (queued).
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-1',
            title: 'Command One',
            serverNow: fakeNow,
            ttl: const Duration(seconds: 60),
          ),
        );
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-bg-done',
            title: 'Handled In Queue',
            serverNow: fakeNow,
            ttl: const Duration(seconds: 60),
          ),
        );
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-2',
            title: 'Command Two',
            serverNow: fakeNow,
            ttl: const Duration(seconds: 60),
          ),
        );
        await tester.pump();

        expect(find.text('1 / 3'), findsOneWidget);
        expect(find.text('Command One'), findsOneWidget);
        expect(find.text('剩餘 60s'), findsOneWidget);

        // Queued item ref-bg-done resolved on PC -> removed directly; badge updates to 1 / 2.
        channel.serverSend(<String, Object?>{
          'type': 'approval_resolved',
          'approval_ref': 'ref-bg-done',
          'outcome': ApprovalOutcome.alreadyResolved,
          'resolved_at': fakeNow.toIso8601String(),
          'message': 'Done on PC',
        });
        await tester.pump();
        expect(find.text('1 / 2'), findsOneWidget);
        expect(find.text('Handled In Queue'), findsNothing);

        // Advance 40s on Command One -> 20s left.
        fakeNow = fakeNow.add(const Duration(seconds: 40));
        await tester.pump(const Duration(seconds: 40));
        expect(find.text('剩餘 20s'), findsOneWidget);

        // Tap Deny on Command One -> receive denied -> auto-dismisses at 1.5s and shows Command Two.
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        channel.serverSend(<String, Object?>{
          'type': 'approval_result',
          'request_id': 'ui-q-1',
          'approval_ref': 'ref-1',
          'ok': true,
          'outcome': ApprovalOutcome.denied,
          'message': 'Denied',
        });
        await tester.pump();
        expect(find.text('已拒絕此請求'), findsOneWidget);

        fakeNow = fakeNow.add(const Duration(milliseconds: 1499));
        await tester.pump(const Duration(milliseconds: 1499));
        expect(find.text('Command One'), findsOneWidget);

        fakeNow = fakeNow.add(const Duration(milliseconds: 1));
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();

        // Command Two is immediately displayed with full 60s TTL (NOT 20s!) and no queue badge.
        expect(find.text('Command Two'), findsOneWidget);
        expect(find.byKey(const Key('approval_queue_badge')), findsNothing);
        expect(find.text('剩餘 60s'), findsOneWidget);
        expect(
          channel.sentJsonMessages.where(
            (Map<String, Object?> m) =>
                m['type'] == 'approval_displayed' &&
                m['approval_ref'] == 'ref-2',
          ),
          hasLength(1),
        );

        // Let Command Two expire after 60s -> amber warning banner -> auto-dismisses at 3.0s.
        fakeNow = fakeNow.add(const Duration(seconds: 60));
        await tester.pump(const Duration(seconds: 1));
        expect(find.text('已逾時失效，請於電腦處理'), findsOneWidget);
        final expIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('approval_status_banner')),
            matching: find.byType(Icon),
          ),
        );
        expect(expIcon.color, DarkGlassPalette.warningGlow);

        await tester.pump(const Duration(milliseconds: 2999));
        expect(find.byKey(const Key('approval_overlay_root')), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(find.byKey(const Key('approval_overlay_root')), findsNothing);
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'Phase B: scroll-to-bottom gate locks Allow on long content, unlocks at bottom, resets on next card, and auto-unlocks short content',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'scroll-req-${++reqSeq}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      final longCommand = List<String>.generate(
        36,
        (int i) => 'echo "step_${i.toString().padLeft(2, '0')}"',
      ).join('\n');
      const shortCommand = 'echo "short"';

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
          'server_version': '0.9.0',
          'protocol_version': '0.9',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        // Enqueue 1: long scrollable command, 2: another long command, 3: short command.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-long-1',
            title: 'Long Command 1',
            fullContent: longCommand,
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-long-2',
            title: 'Long Command 2',
            fullContent: longCommand,
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-short-3',
            title: 'Short Command 3',
            fullContent: shortCommand,
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.pump();

        // Before scrolling to bottom: scroll hint visible, Allow locked.
        expect(find.byKey(const Key('approval_scroll_hint')), findsOneWidget);
        expect(find.text('請捲動內容至底端以解鎖允許'), findsOneWidget);
        expect(find.text('請先捲到底'), findsOneWidget);

        // Attempting 1.5s hold before scrolling MUST NOT send approval_decision.
        final blockedGesture = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('approval_allow_button'))),
        );
        await tester.pump(const Duration(milliseconds: 1600));
        await blockedGesture.up();
        await tester.pump();
        expect(
          channel.sentJsonMessages
              .where((Map<String, Object?> m) => m['type'] == 'approval_decision'),
          isEmpty,
        );

        // Scroll to the very bottom -> unlocks Allow & hides scroll hint.
        final vScroll = tester.widget<SingleChildScrollView>(
          find.byKey(const Key('approval_content_vertical_scroll')),
        );
        vScroll.controller!.jumpTo(vScroll.controller!.position.maxScrollExtent);
        await tester.pump();
        expect(find.byKey(const Key('approval_scroll_hint')), findsNothing);
        expect(find.text('長按 1.5 秒允許（Allow）'), findsOneWidget);

        // Switch to card 2 (ref-long-2) -> scroll resets to 0 and re-locks Allow!
        controller.dismissApproval('ref-long-1');
        await tester.pump();
        await tester.pump();
        expect(find.text('Long Command 2'), findsOneWidget);
        expect(vScroll.controller!.offset, 0.0);
        expect(find.byKey(const Key('approval_scroll_hint')), findsOneWidget);
        expect(find.text('請先捲到底'), findsOneWidget);

        // Switch to card 3 (short command) -> auto-unlocks without scrolling.
        controller.dismissApproval('ref-long-2');
        await tester.pump();
        await tester.pump();
        expect(find.text('Short Command 3'), findsOneWidget);
        expect(find.byKey(const Key('approval_scroll_hint')), findsNothing);
        expect(find.text('長按 1.5 秒允許（Allow）'), findsOneWidget);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'Phase B: hold < 1.5s cancels without sending; full 1.5s hold sends allow -> allow_requested -> allowed (green, 1.5s auto-dismiss)',
        (WidgetTester tester) async {
      _setLandscapeViewport(tester, size: const Size(1280, 720));

      final fakeNow = DateTime.utc(2026, 12, 31, 12, 0, 0);
      var reqSeq = 0;
      late FakeWebSocketChannel channel;
      final storage = InMemorySettingsStorage(initialConfig: sampleConfig);
      final controller = DeskConsoleController(
        settingsStorage: storage,
        requestIdGenerator: () => 'hold-req-${++reqSeq}',
        now: () => fakeNow,
        channelFactory: (Uri _) {
          channel = FakeWebSocketChannel();
          return channel;
        },
      );

      const smallDiff = '@@ -1,2 +1,2 @@\n keep\n-old\n+new\n';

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
          'server_version': '0.9.0',
          'protocol_version': '0.9',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-small-edit',
            kind: 'file_edit',
            title: 'Update config line',
            fullContent: smallDiff,
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.pump();

        expect(find.text('FILE EDIT'), findsOneWidget);
        expect(find.text('長按 1.5 秒允許（Allow）'), findsOneWidget);

        // 1. Hold for 1000ms (< 1500ms) then release -> MUST NOT send.
        final shortHold = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('approval_allow_button'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1000));
        expect(
          find.byKey(const Key('approval_allow_hold_progress')),
          findsOneWidget,
        );
        expect(find.textContaining('持續按住允許中'), findsOneWidget);
        await shortHold.up();
        await tester.pump();

        expect(
          find.byKey(const Key('approval_allow_hold_progress')),
          findsNothing,
        );
        expect(
          channel.sentJsonMessages
              .where((Map<String, Object?> m) => m['type'] == 'approval_decision'),
          isEmpty,
        );

        // 2. Hold for full 1500ms -> still unsent at 1499ms, sends allow at exact 1500ms.
        final fullHold = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('approval_allow_button'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1499));
        expect(
          channel.sentJsonMessages
              .where((Map<String, Object?> m) => m['type'] == 'approval_decision'),
          isEmpty,
        );
        await tester.pump(const Duration(milliseconds: 1));
        await fullHold.up();
        await tester.pump();

        final decisions = channel.sentJsonMessages
            .where((Map<String, Object?> m) => m['type'] == 'approval_decision')
            .toList();
        expect(decisions, hasLength(1));
        expect(decisions.first['decision'], 'allow');
        expect(decisions.first['approval_ref'], 'ref-small-edit');
        expect(decisions.first['reason'], 'Allowed from desk-console');

        // 3. allow_requested -> forwarding state.
        channel.serverSend(<String, Object?>{
          'type': 'approval_result',
          'request_id': 'hold-req-1',
          'approval_ref': 'ref-small-edit',
          'ok': true,
          'outcome': ApprovalOutcome.allowRequested,
          'message': 'Forwarded allow',
        });
        await tester.pump();
        expect(find.text('已送出，等待電腦端執行允許…'), findsOneWidget);

        // 4. allowed -> green success banner & auto-dismiss at 1.5s.
        channel.serverSend(<String, Object?>{
          'type': 'approval_resolved',
          'approval_ref': 'ref-small-edit',
          'outcome': ApprovalOutcome.allowed,
          'resolved_at': fakeNow.toIso8601String(),
          'message': 'Allowed on PC',
        });
        await tester.pump();
        expect(find.text('已允許此請求'), findsWidgets);
        final allowedIcon = tester.widget<Icon>(
          find.descendant(
            of: find.byKey(const Key('approval_status_banner')),
            matching: find.byType(Icon),
          ),
        );
        expect(allowedIcon.color, DarkGlassPalette.successGlow);

        await tester.pump(const Duration(milliseconds: 1499));
        expect(find.byKey(const Key('approval_overlay_root')), findsOneWidget);
        await tester.pump(const Duration(milliseconds: 1));
        await tester.pump();
        expect(find.byKey(const Key('approval_overlay_root')), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'Phase B: truncated large diff with server content_complete=true is intercepted on mobile, locks Allow with warning banner, keeps Deny working',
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

      final truncatedDiff = '@@ -1,40 +1,40 @@\n${'a' * 1990}\u2026';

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
          'server_version': '0.9.0',
          'protocol_version': '0.9',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        // Server erroneously marks content_complete=true and includes 'allow'.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-trunc-diff',
            kind: 'file_edit',
            title: 'Truncated large diff',
            fullContent: truncatedDiff,
            contentComplete: true,
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.pump();

        // Mobile verifier intercepts -> red incomplete banner & locked Allow.
        expect(
          find.byKey(const Key('approval_incomplete_banner')),
          findsOneWidget,
        );
        expect(
          find.text('內容不完整或已被截斷，已鎖定允許操作，請於電腦端確認'),
          findsOneWidget,
        );
        expect(find.text('內容截斷已鎖定'), findsOneWidget);

        // Holding Allow button for 2s MUST NOT send anything.
        final hold = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('approval_allow_button'))),
        );
        await tester.pump(const Duration(milliseconds: 2000));
        await hold.up();
        await tester.pump();
        expect(
          channel.sentJsonMessages
              .where((Map<String, Object?> m) => m['type'] == 'approval_decision'),
          isEmpty,
        );

        // Deny still works normally!
        await tester.tap(find.byKey(const Key('approval_deny_button')));
        await tester.pump();
        final decisions = channel.sentJsonMessages
            .where((Map<String, Object?> m) => m['type'] == 'approval_decision')
            .toList();
        expect(decisions, hasLength(1));
        expect(decisions.first['decision'], 'deny');
        expect(find.byType(BackdropFilter), findsNothing);
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'Phase B: disconnect, <= 3s lock, and hashValid==false abort active 1.5s hold without sending',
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
          'server_version': '0.9.0',
          'protocol_version': '0.9',
          'buttons': const <Object?>[],
        });
        await tester.pump();

        // 1. Mid-hold <= 3s expiry aborts hold cleanly.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-abort-3s',
            fullContent: 'echo hi',
            allowedActions: const <String>['allow', 'deny'],
            ttl: const Duration(seconds: 4),
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.pump();

        final hold1 = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('approval_allow_button'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 500));
        // Advance clock so remaining drops to 3s -> ticker fires & aborts hold.
        fakeNow = fakeNow.add(const Duration(seconds: 1));
        await tester.pump(const Duration(seconds: 1));
        await tester.pump(const Duration(milliseconds: 500));
        await hold1.up();
        await tester.pump();
        expect(find.text('餘 3 秒內已鎖定'), findsOneWidget);
        expect(
          channel.sentJsonMessages
              .where((Map<String, Object?> m) => m['type'] == 'approval_decision'),
          isEmpty,
        );
        controller.dismissApproval('ref-abort-3s');
        await tester.pump();

        // 2. Tampered hash locks Allow immediately.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-abort-hash',
            fullContent: 'echo hi',
            overrideSha256: '0' * 64,
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.pump();
        expect(find.text('雜湊失敗已鎖定'), findsOneWidget);
        controller.dismissApproval('ref-abort-hash');
        await tester.pump();

        // 3. Mid-hold disconnect aborts hold cleanly.
        channel.serverSend(
          _buildApprovalPayload(
            approvalRef: 'ref-abort-disc',
            fullContent: 'echo hi',
            allowedActions: const <String>['allow', 'deny'],
            serverNow: fakeNow,
          ),
        );
        await tester.pump();
        await tester.pump();
        final hold2 = await tester.startGesture(
          tester.getCenter(find.byKey(const Key('approval_allow_button'))),
        );
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 700));
        await channel.serverClose(code: 1006, reason: 'Drop mid-hold');
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 1000));
        await hold2.up();
        await tester.pump();
        expect(find.text('已斷線鎖定'), findsOneWidget);
        expect(
          channel.sentJsonMessages
              .where((Map<String, Object?> m) => m['type'] == 'approval_decision'),
          isEmpty,
        );
        expect(tester.takeException(), isNull);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'Phase B: breathing border glow, enlarged title (20px), 15s/10s countdown color alerts, zero BackdropFilter & zero overflow at 800x450 and 1280x720',
        (WidgetTester tester) async {
      for (final size in const <Size>[Size(800, 450), Size(1280, 720)]) {
        _setLandscapeViewport(tester, size: size);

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
            'server_version': '0.9.0',
            'protocol_version': '0.9',
            'buttons': const <Object?>[],
          });
          await tester.pump();

          channel.serverSend(
            _buildApprovalPayload(
              approvalRef: 'ref-visual',
              title: 'Run long deployment command with prominent heading',
              fullContent: 'echo "visual check"',
              allowedActions: const <String>['allow', 'deny'],
              ttl: const Duration(seconds: 60),
              serverNow: fakeNow,
            ),
          );
          await tester.pump();
          await tester.pump();

          // Enlarged title (fontSize == 20, bold).
          final titleWidget = tester.widget<Text>(
            find.byKey(const Key('approval_title_text')),
          );
          expect(titleWidget.style?.fontSize, 20);
          expect(titleWidget.style?.fontWeight, FontWeight.w800);

          // > 15s countdown color is cyan (#38BDF8).
          final cdCyan = tester.widget<Text>(
            find.byKey(const Key('approval_countdown_text')),
          );
          expect(cdCyan.style?.color, ApprovalOverlay.cyanAlertColor);

          // Breathing border animation mutates BoxDecoration border width across frames.
          final cardStart = tester.widget<Container>(
            find.byKey(const Key('approval_overlay_card')),
          );
          final borderWidthStart =
              ((cardStart.decoration! as BoxDecoration).border! as Border)
                  .top
                  .width;
          await tester.pump(const Duration(milliseconds: 700));
          final cardMid = tester.widget<Container>(
            find.byKey(const Key('approval_overlay_card')),
          );
          final borderWidthMid =
              ((cardMid.decoration! as BoxDecoration).border! as Border)
                  .top
                  .width;
          expect(borderWidthMid, isNot(equals(borderWidthStart)));

          // 11-15s remaining -> amber (#F59E0B).
          fakeNow = fakeNow.add(const Duration(seconds: 46)); // 14s left
          await tester.pump(const Duration(seconds: 1));
          final cdAmber = tester.widget<Text>(
            find.byKey(const Key('approval_countdown_text')),
          );
          expect(cdAmber.style?.color, ApprovalOverlay.amberAlertColor);

          // <= 10s remaining -> red (#EF4444).
          fakeNow = fakeNow.add(const Duration(seconds: 5)); // 9s left
          await tester.pump(const Duration(seconds: 1));
          final cdRed = tester.widget<Text>(
            find.byKey(const Key('approval_countdown_text')),
          );
          expect(cdRed.style?.color, ApprovalOverlay.redAlertColor);
          expect(cdRed.style?.fontWeight, FontWeight.w800);

          expect(find.byType(BackdropFilter), findsNothing);
          expect(tester.takeException(), isNull);
        } finally {
          await tester.pumpWidget(const SizedBox.shrink());
          controller.dispose();
        }
      }
    });
  });
}
