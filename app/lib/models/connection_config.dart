import 'package:flutter/foundation.dart';

/// Immutable LAN connection configuration for the PC agent WebSocket endpoint.
@immutable
class ConnectionConfig {
  const ConnectionConfig({
    required this.host,
    this.port = defaultPort,
    required this.token,
  });

  static const int defaultPort = 8765;
  static const int minPort = 1;
  static const int maxPort = 65535;
  static const String wsPath = '/ws';
  static const String iconsPathPrefix = '/icons';

  final String host;
  final int port;
  final String token;

  String get normalizedHost => host.trim();
  String get normalizedToken => token.trim();

  bool get isValid =>
      validateHost(host) == null &&
      validatePort(port) == null &&
      validateToken(token) == null;

  /// Builds the `ws://<host>:<port>/ws` URI safely.
  /// Throws a [FormatException] if [host] or [port] is invalid.
  Uri get wsUri {
    final hostError = validateHost(host);
    if (hostError != null) {
      throw FormatException(hostError);
    }
    final portError = validatePort(port);
    if (portError != null) {
      throw FormatException(portError);
    }
    return Uri(
      scheme: 'ws',
      host: normalizedHost,
      port: port,
      path: wsPath,
    );
  }

  /// Builds the same-origin `http://<host>:<port>/icons/<filename>` URI safely.
  /// Throws a [FormatException] if [host] or [port] is invalid.
  Uri iconUri(String filename) {
    final hostError = validateHost(host);
    if (hostError != null) {
      throw FormatException(hostError);
    }
    final portError = validatePort(port);
    if (portError != null) {
      throw FormatException(portError);
    }
    return Uri(
      scheme: 'http',
      host: normalizedHost,
      port: port,
      path: '$iconsPathPrefix/$filename',
    );
  }

  /// Display-safe endpoint summary (never exposes [token]).
  String get displayEndpoint => '$normalizedHost:$port';

  ConnectionConfig copyWith({
    String? host,
    int? port,
    String? token,
  }) {
    return ConnectionConfig(
      host: host ?? this.host,
      port: port ?? this.port,
      token: token ?? this.token,
    );
  }

  /// Validates an IPv4/IPv6 address or hostname (without scheme or path).
  static String? validateHost(String? rawHost) {
    final value = rawHost?.trim() ?? '';
    if (value.isEmpty) {
      return '請輸入電腦區網 IP 或主機名稱';
    }
    if (value.contains('://') ||
        value.contains('/') ||
        value.contains('?') ||
        value.contains('#') ||
        RegExp(r'\s').hasMatch(value)) {
      return '請只輸入 IP 或主機名稱，不要包含 ws://、路徑或空白';
    }
    if (value.contains(':') &&
        !value.contains('::') &&
        value.split(':').length == 2) {
      return '請將連接埠填寫在 Port 欄位，不要寫在 IP 欄位中';
    }
    try {
      final uri = Uri(scheme: 'ws', host: value, port: defaultPort, path: wsPath);
      if (uri.host.isEmpty) {
        return '無效的主機名稱或 IP 格式';
      }
    } on FormatException {
      return '無效的主機名稱或 IP 格式';
    }
    return null;
  }

  /// Validates a port number string from user input.
  static String? validatePortText(String? rawPort) {
    final value = rawPort?.trim() ?? '';
    if (value.isEmpty) {
      return '請輸入連接埠（預設 $defaultPort）';
    }
    final parsed = int.tryParse(value);
    if (parsed == null) {
      return '連接埠必須是整數';
    }
    return validatePort(parsed);
  }

  /// Validates a numeric TCP port range (`1..65535`).
  static String? validatePort(int port) {
    if (port < minPort || port > maxPort) {
      return '連接埠範圍須介於 $minPort 至 $maxPort';
    }
    return null;
  }

  /// Validates the pairing token.
  static String? validateToken(String? rawToken) {
    final value = rawToken?.trim() ?? '';
    if (value.isEmpty) {
      return '請輸入配對 Token';
    }
    return null;
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ConnectionConfig &&
        other.normalizedHost == normalizedHost &&
        other.port == port &&
        other.normalizedToken == normalizedToken;
  }

  @override
  int get hashCode => Object.hash(normalizedHost, port, normalizedToken);

  @override
  String toString() =>
      'ConnectionConfig(host: $normalizedHost, port: $port, token: [REDACTED])';
}
