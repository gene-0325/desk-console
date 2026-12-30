import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Phone charging states reported by Android native `getBatteryStatus`.
enum BatteryChargingState {
  charging,
  full,
  discharging,
  unknown,
}

/// Immutable phone battery telemetry snapshot.
@immutable
class BatteryStatus {
  const BatteryStatus({
    required this.level,
    required this.isCharging,
    required this.state,
  });

  static const BatteryStatus unknown = BatteryStatus(
    level: null,
    isCharging: false,
    state: BatteryChargingState.unknown,
  );

  /// Battery percentage (`0..100`), or `null` when unavailable.
  final int? level;
  final bool isCharging;
  final BatteryChargingState state;

  String get statusLabel => switch (state) {
        BatteryChargingState.charging => '充電中 ⚡',
        BatteryChargingState.full => '已充飽',
        BatteryChargingState.discharging => '使用電池',
        BatteryChargingState.unknown => '未知',
      };

  factory BatteryStatus.fromChannelMap(Map<Object?, Object?>? raw) {
    if (raw == null) {
      return unknown;
    }
    final rawLevel = raw['level'];
    int? parsedLevel;
    if (rawLevel is int && rawLevel >= 0 && rawLevel <= 100) {
      parsedLevel = rawLevel;
    } else if (rawLevel is num && rawLevel >= 0 && rawLevel <= 100) {
      parsedLevel = rawLevel.round();
    }

    final isCharging = raw['isCharging'] == true;
    final rawStatus = raw['status'] is String
        ? (raw['status']! as String).trim().toLowerCase()
        : '';

    final state = switch (rawStatus) {
      'charging' => BatteryChargingState.charging,
      'full' => BatteryChargingState.full,
      'discharging' => BatteryChargingState.discharging,
      _ => isCharging
          ? BatteryChargingState.charging
          : BatteryChargingState.unknown,
    };

    return BatteryStatus(
      level: parsedLevel,
      isCharging: isCharging,
      state: state,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is BatteryStatus &&
        other.level == level &&
        other.isCharging == isCharging &&
        other.state == state;
  }

  @override
  int get hashCode => Object.hash(level, isCharging, state);

  @override
  String toString() =>
      'BatteryStatus(level: $level, isCharging: $isCharging, state: $state)';
}

/// Centralized controller for device-level console behaviors:
/// - Landscape orientation lock
/// - Immersive sticky fullscreen (hiding system status & navigation bars)
/// - Foreground screen wakelock
/// - Phone battery status query (`getBatteryStatus`)
/// - Window-level Night Dim brightness (`setNightDim`)
/// - Optional native Android `MethodChannel` bridge (`desk_console/device_control`)
///
/// Keeping all system-level calls here ensures UI widgets stay platform-agnostic
/// and tests never fail on missing native plugins.
class DeviceControlService {
  DeviceControlService({
    MethodChannel? channel,
    Future<void> Function()? enableWakelock,
    Future<void> Function()? disableWakelock,
    Future<BatteryStatus> Function()? batteryStatusProvider,
    Future<void> Function(bool enabled)? onSetNightDim,
  })  : _channel = channel ?? const MethodChannel(channelName),
        _enableWakelock = enableWakelock ?? WakelockPlus.enable,
        _disableWakelock = disableWakelock ?? WakelockPlus.disable,
        _batteryStatusProvider = batteryStatusProvider,
        _onSetNightDim = onSetNightDim;

  static const String channelName = 'desk_console/device_control';

  final MethodChannel _channel;
  final Future<void> Function() _enableWakelock;
  final Future<void> Function() _disableWakelock;
  final Future<BatteryStatus> Function()? _batteryStatusProvider;
  final Future<void> Function(bool enabled)? _onSetNightDim;

  bool _nightDimEnabled = false;

  /// Applies full desk-console mode: landscape lock, immersive sticky bars,
  /// foreground wakelock, and current night-dim brightness preference.
  Future<void> applyConsoleMode() async {
    await lockLandscape();
    await setImmersiveMode(enabled: true);
    await setKeepScreenOn(enabled: true);
    await _invokeNative('enterConsoleMode');
    if (_nightDimEnabled) {
      await setNightDim(true);
    }
  }

  /// Re-applies immersive fullscreen, wakelock, and night dim after resume.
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

  /// Sets window-level screen brightness for Night Dim mode (`0.08f` when
  /// enabled, system default when disabled) via the native channel.
  Future<void> setNightDim(bool enabled) async {
    _nightDimEnabled = enabled;
    if (_onSetNightDim != null) {
      await _runSafely(() => _onSetNightDim(enabled));
      return;
    }
    await _invokeNative(
      'setNightDim',
      <String, Object?>{'enabled': enabled},
    );
  }

  /// Queries the device's current battery percentage and charging state.
  /// Returns [BatteryStatus.unknown] safely if unsupported or in tests.
  Future<BatteryStatus> getBatteryStatus() async {
    if (_batteryStatusProvider != null) {
      try {
        return await _batteryStatusProvider();
      } catch (_) {
        return BatteryStatus.unknown;
      }
    }
    try {
      final result = await _channel
          .invokeMapMethod<Object?, Object?>('getBatteryStatus');
      return BatteryStatus.fromChannelMap(result);
    } on MissingPluginException {
      return BatteryStatus.unknown;
    } on PlatformException {
      return BatteryStatus.unknown;
    }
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
