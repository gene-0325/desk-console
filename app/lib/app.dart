import 'package:material_ui/material_ui.dart';

import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/icon_cache_service.dart';
import 'package:desk_console/services/settings_storage.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/console_screen.dart';
import 'package:desk_console/ui/widgets/approval_overlay.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Root Flutter widget for Desk Console (M0–M3 / Protocol v0.4).
///
/// Manages lifecycle resume hooks (`WidgetsBindingObserver`) so landscape lock,
/// immersive sticky fullscreen, wakelock, and night dim mode are re-applied on
/// foreground resume, and renders a zero-blur top-level Night Dim veil over
/// all routes when enabled.
class DeskConsoleApp extends StatefulWidget {
  const DeskConsoleApp({
    super.key,
    this.controller,
    this.deviceControlService,
    this.iconCacheService,
    this.settingsStorage,
    this.clockNow,
    this.autoInitialize = true,
  });

  final DeskConsoleController? controller;
  final DeviceControlService? deviceControlService;
  final IconCacheService? iconCacheService;
  final SettingsStorage? settingsStorage;
  final DateTime Function()? clockNow;
  final bool autoInitialize;

  static const double nightDimOverlayOpacity = 0.38;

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
        deviceControlService: _deviceControl,
        iconCacheService: widget.iconCacheService,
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
          builder: (BuildContext context, Widget? child) {
            return Stack(
              fit: StackFit.expand,
              children: <Widget>[
                if (child != null) child,
                IgnorePointer(
                  child: AnimatedOpacity(
                    key: const Key('night_dim_overlay'),
                    opacity: _controller.effectiveNightDimEnabled
                        ? DeskConsoleApp.nightDimOverlayOpacity
                        : 0.0,
                    duration: const Duration(milliseconds: 220),
                    curve: Curves.easeOut,
                    child: const ColoredBox(color: Colors.black),
                  ),
                ),
                if (_controller.hasActiveApproval)
                  Positioned.fill(
                    child: ApprovalOverlay(
                      controller: _controller,
                      accentColor: accentColor,
                      nowProvider: widget.clockNow,
                    ),
                  ),
              ],
            );
          },
          home: ConsoleScreen(
            controller: _controller,
            deviceControlService: _deviceControl,
            iconCacheService: widget.iconCacheService,
            clockNow: widget.clockNow,
            showApprovalOverlay: false,
          ),
        );
      },
    );
  }
}
