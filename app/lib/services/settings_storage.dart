import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:desk_console/models/connection_config.dart';

/// Persistence contract for connection settings (host, port, secure token)
/// and local UI preferences (night dim mode).
abstract class SettingsStorage {
  /// Loads saved connection settings, or returns `null` if incomplete/unset.
  Future<ConnectionConfig?> load();

  /// Persists [config] (host/port in shared preferences, token in secure storage).
  Future<void> save(ConnectionConfig config);

  /// Loads whether Night Dim mode is enabled (defaults to `false`).
  Future<bool> loadNightDimEnabled();

  /// Persists whether Night Dim mode is enabled.
  Future<void> saveNightDimEnabled(bool enabled);

  /// Removes all saved connection settings and preferences.
  Future<void> clear();
}

/// Default device implementation backed by `shared_preferences` (host, port,
/// night dim preference) and `flutter_secure_storage` (pairing token).
class DeviceSettingsStorage implements SettingsStorage {
  DeviceSettingsStorage({
    FlutterSecureStorage? secureStorage,
    Future<SharedPreferences> Function()? preferencesProvider,
  })  : _secureStorage = secureStorage ?? const FlutterSecureStorage(),
        _preferencesProvider =
            preferencesProvider ?? SharedPreferences.getInstance;

  static const String hostKey = 'desk_console.host';
  static const String portKey = 'desk_console.port';
  static const String tokenKey = 'desk_console.token';
  static const String nightDimKey = 'desk_console.night_dim_enabled';

  final FlutterSecureStorage _secureStorage;
  final Future<SharedPreferences> Function() _preferencesProvider;

  @override
  Future<ConnectionConfig?> load() async {
    final prefs = await _preferencesProvider();
    final host = prefs.getString(hostKey)?.trim() ?? '';
    final storedPort = prefs.getInt(portKey);
    final port = (storedPort != null &&
            ConnectionConfig.validatePort(storedPort) == null)
        ? storedPort
        : ConnectionConfig.defaultPort;

    final token = (await _secureStorage.read(key: tokenKey))?.trim() ?? '';

    if (host.isEmpty || token.isEmpty) {
      return null;
    }

    final config = ConnectionConfig(
      host: host,
      port: port,
      token: token,
    );
    return config.isValid ? config : null;
  }

  @override
  Future<void> save(ConnectionConfig config) async {
    final prefs = await _preferencesProvider();
    await prefs.setString(hostKey, config.normalizedHost);
    await prefs.setInt(portKey, config.port);
    await _secureStorage.write(
      key: tokenKey,
      value: config.normalizedToken,
    );
  }

  @override
  Future<bool> loadNightDimEnabled() async {
    final prefs = await _preferencesProvider();
    return prefs.getBool(nightDimKey) ?? false;
  }

  @override
  Future<void> saveNightDimEnabled(bool enabled) async {
    final prefs = await _preferencesProvider();
    await prefs.setBool(nightDimKey, enabled);
  }

  @override
  Future<void> clear() async {
    final prefs = await _preferencesProvider();
    await prefs.remove(hostKey);
    await prefs.remove(portKey);
    await prefs.remove(nightDimKey);
    await _secureStorage.delete(key: tokenKey);
  }
}
