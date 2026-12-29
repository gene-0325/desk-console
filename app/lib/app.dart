import 'package:material_ui/material_ui.dart';

import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/settings_storage.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/console_screen.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Root Flutter widget for Desk Console (M0 + M1 + M1.5).
///
/// Manages lifecycle resume hooks (`WidgetsBindingObserver`) so landscape lock,
/// immersive sticky fullscreen, and wakelock are re-applied whenever the app
/// returns to the foreground, and keeps the dark-glass accent theme synced.
class DeskConsoleApp extends StatefulWidget {
  const DeskConsoleApp({
    super.key,
    this.controller,
    this.deviceControlService,
    this.settingsStorage,
    this.autoInitialize = true,
  });

  final DeskConsoleController? controller;
  final DeviceControlService? deviceControlService;
  final SettingsStorage? settingsStorage;
  final bool autoInitialize;

  @override
  State<DeskConsoleApp> createState() => _DeskConsoleAppState();
}

class _DeskConsoleAppState extends State<DeskConsoleApp>
    with WidgetsBindingObserver {
  late final DeviceControlService _deviceControl;
  late final DeskConsoleController _controller;
  late final bool _ownsController;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);

    _deviceControl = widget.deviceControlService ?? DeviceControlService();
    if (widget.controller != null) {
      _controller = widget.controller!;
      _ownsController = false;
    } else {
      _controller = DeskConsoleController(
        settingsStorage: widget.settingsStorage ?? DeviceSettingsStorage(),
      );
      _ownsController = true;
    }

    _deviceControl.applyConsoleMode();
    if (widget.autoInitialize && !_controller.isInitialized) {
      _controller.initialize();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      _deviceControl.onAppResumed();
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_ownsController) {
      _controller.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _controller,
      builder: (BuildContext context, Widget? _) {
        final accentColor = ColorUtils.parseHexColor(
          _controller.theme.accent,
          fallback: DarkGlassPalette.defaultAccent,
        );
        final colorScheme = ColorScheme.fromSeed(
          seedColor: accentColor,
          brightness: Brightness.dark,
        );

        return MaterialApp(
          title: 'Desk Console',
          debugShowCheckedModeBanner: false,
          theme: ThemeData(
            useMaterial3: true,
            brightness: Brightness.dark,
            colorScheme: colorScheme,
            scaffoldBackgroundColor: DarkGlassPalette.bgTopLeft,
            inputDecorationTheme: InputDecorationTheme(
              filled: true,
              fillColor: ColorUtils.withAlphaFactor(
                DarkGlassPalette.surfaceBase,
                0.76,
              ),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          home: ConsoleScreen(controller: _controller),
        );
      },
    );
  }
}
