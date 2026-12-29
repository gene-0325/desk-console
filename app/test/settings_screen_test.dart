import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/settings_screen.dart';

import 'test_helpers.dart';

void _setCompactLandscapeViewport(WidgetTester tester) {
  tester.view.physicalSize = const Size(960, 460);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
}

void main() {
  group('SettingsScreen widget tests', () {
    testWidgets('validates host, port range, and token before saving',
        (WidgetTester tester) async {
      _setCompactLandscapeViewport(tester);

      final storage = InMemorySettingsStorage();
      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) => FakeWebSocketChannel(),
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: SettingsScreen(controller: controller),
          ),
        );

        // Submit empty host & token -> validation errors block save.
        await tester.tap(find.byKey(const Key('settings_save_button')));
        await tester.pump();
        expect(storage.saveCount, 0);
        expect(find.text('請輸入電腦區網 IP 或主機名稱'), findsOneWidget);
        expect(find.text('請輸入配對 Token'), findsOneWidget);

        // Enter invalid host with scheme & out-of-range port.
        await tester.enterText(
          find.byKey(const Key('settings_host_field')),
          'ws://192.168.1.10',
        );
        await tester.enterText(
          find.byKey(const Key('settings_port_field')),
          '70000',
        );
        await tester.enterText(
          find.byKey(const Key('settings_token_field')),
          'valid-token',
        );
        await tester.tap(find.byKey(const Key('settings_save_button')));
        await tester.pump();

        expect(storage.saveCount, 0);
        expect(find.textContaining('不要包含 ws://'), findsOneWidget);
        expect(find.textContaining('1 至 65535'), findsOneWidget);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets('toggles token masking visibility', (WidgetTester tester) async {
      _setCompactLandscapeViewport(tester);

      final storage = InMemorySettingsStorage();
      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri _) => FakeWebSocketChannel(),
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: SettingsScreen(controller: controller),
          ),
        );

        EditableText tokenEditable() => tester.widget<EditableText>(
              find.descendant(
                of: find.byKey(const Key('settings_token_field')),
                matching: find.byType(EditableText),
              ),
            );

        expect(tokenEditable().obscureText, isTrue);

        await tester.tap(
          find.byKey(const Key('settings_token_visibility_toggle')),
        );
        await tester.pump();
        expect(tokenEditable().obscureText, isFalse);

        await tester.tap(
          find.byKey(const Key('settings_token_visibility_toggle')),
        );
        await tester.pump();
        expect(tokenEditable().obscureText, isTrue);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });

    testWidgets(
        'persists valid IP, port, and token, reconnects immediately, and pops route',
        (WidgetTester tester) async {
      _setCompactLandscapeViewport(tester);

      final connectedUris = <Uri>[];
      final storage = InMemorySettingsStorage();
      final controller = DeskConsoleController(
        settingsStorage: storage,
        channelFactory: (Uri uri) {
          connectedUris.add(uri);
          return FakeWebSocketChannel();
        },
      );

      try {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData.dark(useMaterial3: true),
            home: Builder(
              builder: (BuildContext context) {
                return Scaffold(
                  body: Center(
                    child: ElevatedButton(
                      key: const Key('push_settings'),
                      onPressed: () {
                        Navigator.of(context).push<bool>(
                          MaterialPageRoute<bool>(
                            builder: (_) =>
                                SettingsScreen(controller: controller),
                          ),
                        );
                      },
                      child: const Text('Open'),
                    ),
                  ),
                );
              },
            ),
          ),
        );

        await tester.tap(find.byKey(const Key('push_settings')));
        await tester.pumpAndSettle();
        expect(find.byType(SettingsScreen), findsOneWidget);

        await tester.enterText(
          find.byKey(const Key('settings_host_field')),
          '192.168.1.42',
        );
        await tester.enterText(
          find.byKey(const Key('settings_port_field')),
          '9001',
        );
        await tester.enterText(
          find.byKey(const Key('settings_token_field')),
          'my-lan-token',
        );

        await tester.tap(find.byKey(const Key('settings_save_button')));
        await tester.pumpAndSettle();

        // Route popped back to host screen.
        expect(find.byType(SettingsScreen), findsNothing);
        expect(storage.saveCount, 1);
        expect(
          storage.storedConfig,
          const ConnectionConfig(
            host: '192.168.1.42',
            port: 9001,
            token: 'my-lan-token',
          ),
        );
        expect(connectedUris, <Uri>[Uri.parse('ws://192.168.1.42:9001/ws')]);
      } finally {
        await tester.pumpWidget(const SizedBox.shrink());
        controller.dispose();
      }
    });
  });
}
