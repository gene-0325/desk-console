import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Centralized controller for device-level console behaviors:
/// - Landscape orientation lock
/// - Immersive sticky fullscreen (hiding system status & navigation bars)
/// - Foreground screen wakelock
/// - Optional native Android `MethodChannel` bridge (`desk_console/device_control`)
///
/// Keeping all system-level calls here ensures UI widgets stay platform-agnostic
/// and tests never fail on missing native plugins.
class DeviceControlService {
  DeviceControlService({
    MethodChannel? channel,
    Future<void> Function()? enableWakelock,
    Future<void> Function()? disableWakelock,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _enableWakelock = enableWakelock ?? WakelockPlus.enable,
        _disableWakelock = disableWakelock ?? WakelockPlus.disable;

  static const String channelName = 'desk_console/device_control';

  final MethodChannel _channel;
  final Future<void> Function() _enableWakelock;
  final Future<void> Function() _disableWakelock;

  /// Applies full desk-console mode: landscape lock, immersive sticky bars,
  /// and foreground wakelock (plus native channel call when registered).
  Future<void> applyConsoleMode() async {
    await lockLandscape();
    await setImmersiveMode(enabled: true);
    await setKeepScreenOn(enabled: true);
    await _invokeNative('enterConsoleMode');
  }

  /// Re-applies immersive fullscreen and wakelock after returning to foreground.
  Future<void> onAppResumed() async {
    await applyConsoleMode();
  }

  /// Releases wakelock and restores standard system UI if needed.
  Future<void> releaseConsoleMode() async {
    await setKeepScreenOn(enabled: false);
    await setImmersiveMode(enabled: false);
  }

  Future<void> lockLandscape() async {
    await _runSafely(
      () => SystemChrome.setPreferredOrientations(const <DeviceOrientation>[
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]),
    );
    await _invokeNative('lockLandscape');
  }

  Future<void> setImmersiveMode({required bool enabled}) async {
    await _runSafely(
      () => SystemChrome.setEnabledSystemUIMode(
        enabled ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      ),
    );
    await _invokeNative(
      'setImmersiveMode',
      <String, Object?>{'enabled': enabled},
    );
  }

  Future<void> setKeepScreenOn({required bool enabled}) async {
    await _runSafely(() => enabled ? _enableWakelock() : _disableWakelock());
    await _invokeNative(
      'setKeepScreenOn',
      <String, Object?>{'enabled': enabled},
    );
  }

  Future<void> _invokeNative(
    String method, [
    Map<String, Object?>? arguments,
  ]) async {
    try {
      await _channel.invokeMethod<void>(method, arguments);
    } on MissingPluginException {
      // Safe fallback when running on platforms/tests without native bridge.
    } on PlatformException {
      // Do not crash UI if the platform declines a system UI hint.
    }
  }

  Future<void> _runSafely(Future<void> Function() action) async {
    try {
      await action();
    } on MissingPluginException {
      // Safe fallback in unit/widget tests or unsupported platforms.
    } on PlatformException {
      // Ignore non-fatal platform channel errors.
    }
  }
}
