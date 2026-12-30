import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Protocol constants aligned with `shared/protocol.md` (Protocol v0.4).
abstract final class ProtocolConstants {
  static const String appVersion = '0.1.0';
  static const String protocolVersion = '0.4';
  static const int closeCodeNormal = 1000;
  static const int closeCodeUnauthorized = 4001;
}

/// Standard `action_result.error_code` values from `shared/protocol.md`.
abstract final class ProtocolErrorCode {
  static const String unknownAction = 'UNKNOWN_ACTION';
  static const String invalidMessage = 'INVALID_MESSAGE';
  static const String executionFailed = 'EXECUTION_FAILED';
  static const String invalidTarget = 'INVALID_TARGET';
  static const String unauthorized = 'UNAUTHORIZED';
}

/// Immutable console theme metadata exchanged in `welcome` and `buttons_updated`
/// (Protocol v0.3+).
@immutable
class ConsoleThemeConfig {
  const ConsoleThemeConfig({
    this.style = defaultStyle,
    this.accent = defaultAccent,
  });

  static const String defaultStyle = 'dark_glass';
  static const String defaultAccent = '#38BDF8';
  static const Set<String> supportedStyles = <String>{defaultStyle};
  static const ConsoleThemeConfig defaults = ConsoleThemeConfig();

  final String style;
  final String accent;

  /// Safely parses a `theme` JSON object, applying safe fallbacks:
  /// - unknown, empty, or missing `style` -> `"dark_glass"`
  /// - invalid, empty, or missing `accent` -> `"#38BDF8"`
  factory ConsoleThemeConfig.fromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return defaults;
    }
    return ConsoleThemeConfig(
      style: _normalizeStyle(raw['style']),
      accent: _normalizeAccent(raw['accent']),
    );
  }

  /// Parses an optional `theme` JSON field. Returns `null` when omitted or
  /// non-map so callers can preserve existing theme state on partial updates.
  static ConsoleThemeConfig? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    return ConsoleThemeConfig.fromJson(raw);
  }

  ConsoleThemeConfig copyWith({
    String? style,
    String? accent,
  }) {
    return ConsoleThemeConfig(
      style: style != null ? _normalizeStyle(style) : this.style,
      accent: accent != null ? _normalizeAccent(accent) : this.accent,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'style': style,
        'accent': accent,
      };

  static String _normalizeStyle(Object? raw) {
    if (raw is! String) {
      return defaultStyle;
    }
    final cleaned = raw.trim();
    if (cleaned.isEmpty || !supportedStyles.contains(cleaned)) {
      return defaultStyle;
    }
    return cleaned;
  }

  static String _normalizeAccent(Object? raw) {
    if (raw is! String) {
      return defaultAccent;
    }
    var cleaned = raw.trim();
    if (cleaned.startsWith('#')) {
      cleaned = cleaned.substring(1);
    }
    final validLength =
        cleaned.length == 3 || cleaned.length == 6 || cleaned.length == 8;
    if (!validLength || !RegExp(r'^[0-9a-fA-F]+$').hasMatch(cleaned)) {
      return defaultAccent;
    }
    return '#$cleaned';
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ConsoleThemeConfig &&
        other.style == style &&
        other.accent.toUpperCase() == accent.toUpperCase();
  }

  @override
  int get hashCode => Object.hash(style, accent.toUpperCase());

  @override
  String toString() => 'ConsoleThemeConfig(style: $style, accent: $accent)';
}

/// Optional GPU telemetry payload inside `metrics` (Protocol v0.4).
@immutable
class GpuMetrics {
  const GpuMetrics({
    this.name,
    required this.utilizationPercent,
    required this.vramUsedBytes,
    required this.vramTotalBytes,
    this.temperatureC,
  });

  final String? name;
  final double utilizationPercent;
  final int vramUsedBytes;
  final int vramTotalBytes;
  final double? temperatureC;

  static GpuMetrics? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final utilization = _asDouble(raw['utilization_percent']);
    final vramUsed = _asNonNegativeInt(raw['vram_used_bytes']);
    final vramTotal = _asNonNegativeInt(raw['vram_total_bytes']);
    if (utilization == null || vramUsed == null || vramTotal == null) {
      return null;
    }
    final rawName = _asString(raw['name'])?.trim();
    final name = (rawName != null && rawName.isNotEmpty) ? rawName : null;
    final temperatureC = _asDouble(raw['temperature_c']);

    return GpuMetrics(
      name: name,
      utilizationPercent: utilization.clamp(0.0, 100.0).toDouble(),
      vramUsedBytes: vramUsed,
      vramTotalBytes: vramTotal,
      temperatureC: temperatureC,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        if (name != null) 'name': name,
        'utilization_percent': utilizationPercent,
        'vram_used_bytes': vramUsedBytes,
        'vram_total_bytes': vramTotalBytes,
        if (temperatureC != null) 'temperature_c': temperatureC,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is GpuMetrics &&
        other.name == name &&
        other.utilizationPercent == utilizationPercent &&
        other.vramUsedBytes == vramUsedBytes &&
        other.vramTotalBytes == vramTotalBytes &&
        other.temperatureC == temperatureC;
  }

  @override
  int get hashCode => Object.hash(
        name,
        utilizationPercent,
        vramUsedBytes,
        vramTotalBytes,
        temperatureC,
      );

  @override
  String toString() =>
      'GpuMetrics(name: $name, util: $utilizationPercent%, '
      'vram: $vramUsedBytes/$vramTotalBytes, temp: $temperatureC)';
}

/// Optional temperature telemetry payload inside `metrics` (Protocol v0.4).
@immutable
class TemperatureMetrics {
  const TemperatureMetrics({
    this.gpuC,
    this.cpuC,
  });

  final double? gpuC;
  final double? cpuC;

  static TemperatureMetrics? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final gpuC = _asDouble(raw['gpu_c']);
    final cpuC = _asDouble(raw['cpu_c']);
    if (gpuC == null && cpuC == null) {
      return null;
    }
    return TemperatureMetrics(gpuC: gpuC, cpuC: cpuC);
  }

  Map<String, Object?> toJson() => <String, Object?>{
        if (gpuC != null) 'gpu_c': gpuC,
        if (cpuC != null) 'cpu_c': cpuC,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is TemperatureMetrics &&
        other.gpuC == gpuC &&
        other.cpuC == cpuC;
  }

  @override
  int get hashCode => Object.hash(gpuC, cpuC);

  @override
  String toString() => 'TemperatureMetrics(gpuC: $gpuC, cpuC: $cpuC)';
}

/// Optional locally cached numeric quota snapshot inside `ai_sessions`
/// (Protocol v0.4, section 11).
@immutable
class AiSessionQuota {
  const AiSessionQuota({
    required this.usedPercent,
    this.windowMinutes,
    this.resetsAt,
  });

  final double usedPercent;
  final int? windowMinutes;
  final int? resetsAt;

  static AiSessionQuota? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final used = _asDouble(raw['used_percent']);
    if (used == null || used < 0.0 || used > 100.0) {
      return null;
    }
    final windowMinutes = _asPositiveInt(raw['window_minutes']);
    final resetsAt = _asPositiveInt(raw['resets_at']);

    return AiSessionQuota(
      usedPercent: used,
      windowMinutes: windowMinutes,
      resetsAt: resetsAt,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'used_percent': usedPercent,
        if (windowMinutes != null) 'window_minutes': windowMinutes,
        if (resetsAt != null) 'resets_at': resetsAt,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AiSessionQuota &&
        other.usedPercent == usedPercent &&
        other.windowMinutes == windowMinutes &&
        other.resetsAt == resetsAt;
  }

  @override
  int get hashCode => Object.hash(usedPercent, windowMinutes, resetsAt);

  @override
  String toString() =>
      'AiSessionQuota(used: $usedPercent%, window: $windowMinutes, resetsAt: $resetsAt)';
}

/// Strictly read-only sanitized AI session summary (`ai_sessions.sessions[]`).
@immutable
class AiSessionInfo {
  const AiSessionInfo({
    required this.agent,
    required this.workspace,
    required this.state,
    required this.source,
    this.lastActivityAt,
    this.quota,
  });

  static const Set<String> allowedStates = <String>{
    'working',
    'waiting',
    'idle',
    'unknown',
  };

  final String agent;
  final String workspace;
  final String state;
  final DateTime? lastActivityAt;
  final String source;
  final AiSessionQuota? quota;

  static AiSessionInfo? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final agent = _asNonEmptyString(raw['agent'])?.trim();
    final workspace = _asNonEmptyString(raw['workspace'])?.trim();
    if (agent == null || workspace == null) {
      return null;
    }

    final rawState = _asString(raw['state'])?.trim().toLowerCase() ?? 'unknown';
    final state = allowedStates.contains(rawState) ? rawState : 'unknown';
    final source = _asNonEmptyString(raw['source'])?.trim() ?? 'unknown';
    final lastActivityAt = _parseDateTimeUtc(raw['last_activity_at']);
    final quota = AiSessionQuota.tryFromJson(raw['quota']);

    return AiSessionInfo(
      agent: agent,
      workspace: workspace,
      state: state,
      lastActivityAt: lastActivityAt,
      source: source,
      quota: quota,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'agent': agent,
        'workspace': workspace,
        'state': state,
        if (lastActivityAt != null)
          'last_activity_at': lastActivityAt!.toUtc().toIso8601String(),
        'source': source,
        if (quota != null) 'quota': quota!.toJson(),
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AiSessionInfo &&
        other.agent == agent &&
        other.workspace == workspace &&
        other.state == state &&
        other.lastActivityAt == lastActivityAt &&
        other.source == source &&
        other.quota == quota;
  }

  @override
  int get hashCode =>
      Object.hash(agent, workspace, state, lastActivityAt, source, quota);

  @override
  String toString() =>
      'AiSessionInfo(agent: $agent, workspace: $workspace, state: $state, source: $source)';
}

/// Server -> Client read-only local AI sessions status push (`type: "ai_sessions"`).
@immutable
class AiSessionsMessage extends ProtocolMessage {
  const AiSessionsMessage({
    required this.timestamp,
    required this.sessions,
    this.note,
  });

  final int timestamp;
  final List<AiSessionInfo> sessions;
  final String? note;

  @override
  String get type => 'ai_sessions';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'timestamp': timestamp,
        'sessions': sessions.map((AiSessionInfo s) => s.toJson()).toList(
              growable: false,
            ),
        if (note != null) 'note': note,
      };

  static AiSessionsMessage? tryFromJson(Map<String, Object?> json) {
    final rawSessions = json['sessions'];
    if (rawSessions is! List) {
      return null;
    }
    final parsed = <AiSessionInfo>[];
    for (final item in rawSessions) {
      final session = AiSessionInfo.tryFromJson(item);
      if (session != null) {
        parsed.add(session);
      }
    }
    final timestamp = _asInt(json['timestamp']) ?? 0;
    final rawNote = _asString(json['note'])?.trim();
    final note = (rawNote != null && rawNote.isNotEmpty) ? rawNote : null;

    return AiSessionsMessage(
      timestamp: timestamp,
      sessions: List<AiSessionInfo>.unmodifiable(parsed),
      note: note,
    );
  }
}

/// Base class for all typed protocol messages exchanged over WebSocket JSON.
@immutable
sealed class ProtocolMessage {
  const ProtocolMessage();

  String get type;

  Map<String, Object?> toJson();

  String toJsonString() => jsonEncode(toJson());
}

/// Server -> Client 1Hz PC system telemetry message (`type: "metrics"`, M2).
@immutable
class SystemMetrics extends ProtocolMessage {
  const SystemMetrics({
    required this.timestamp,
    required this.cpuPercent,
    required this.memoryPercent,
    required this.memoryUsedBytes,
    required this.memoryTotalBytes,
    required this.netUploadBps,
    required this.netDownloadBps,
    required this.uptimeSeconds,
    this.gpu,
    this.temperatures,
  });

  final int timestamp;
  final double cpuPercent;
  final double memoryPercent;
  final int memoryUsedBytes;
  final int memoryTotalBytes;
  final double netUploadBps;
  final double netDownloadBps;
  final int uptimeSeconds;
  final GpuMetrics? gpu;
  final TemperatureMetrics? temperatures;

  /// Effective GPU temperature preferring `gpu.temperature_c`, then
  /// `temperatures.gpu_c`.
  double? get effectiveGpuTemperatureC =>
      gpu?.temperatureC ?? temperatures?.gpuC;

  @override
  String get type => 'metrics';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'timestamp': timestamp,
        'cpu_percent': cpuPercent,
        'memory_percent': memoryPercent,
        'memory_used_bytes': memoryUsedBytes,
        'memory_total_bytes': memoryTotalBytes,
        'net_upload_bps': netUploadBps,
        'net_download_bps': netDownloadBps,
        'uptime_seconds': uptimeSeconds,
        if (gpu != null) 'gpu': gpu!.toJson(),
        if (temperatures != null) 'temperatures': temperatures!.toJson(),
      };

  static SystemMetrics? tryFromJson(Map<String, Object?> json) {
    final cpuPercent = _asDouble(json['cpu_percent']);
    final memoryPercent = _asDouble(json['memory_percent']);
    final memoryUsedBytes = _asNonNegativeInt(json['memory_used_bytes']);
    final memoryTotalBytes = _asNonNegativeInt(json['memory_total_bytes']);
    final netUploadBps = _asDouble(json['net_upload_bps']);
    final netDownloadBps = _asDouble(json['net_download_bps']);
    final uptimeSeconds = _asNonNegativeInt(json['uptime_seconds']);

    if (cpuPercent == null ||
        memoryPercent == null ||
        memoryUsedBytes == null ||
        memoryTotalBytes == null ||
        netUploadBps == null ||
        netDownloadBps == null ||
        uptimeSeconds == null) {
      return null;
    }

    final timestamp = _asInt(json['timestamp']) ?? 0;

    return SystemMetrics(
      timestamp: timestamp,
      cpuPercent: cpuPercent.clamp(0.0, 100.0).toDouble(),
      memoryPercent: memoryPercent.clamp(0.0, 100.0).toDouble(),
      memoryUsedBytes: memoryUsedBytes,
      memoryTotalBytes: memoryTotalBytes,
      netUploadBps: netUploadBps < 0 ? 0.0 : netUploadBps,
      netDownloadBps: netDownloadBps < 0 ? 0.0 : netDownloadBps,
      uptimeSeconds: uptimeSeconds,
      gpu: GpuMetrics.tryFromJson(json['gpu']),
      temperatures: TemperatureMetrics.tryFromJson(json['temperatures']),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is SystemMetrics &&
        other.timestamp == timestamp &&
        other.cpuPercent == cpuPercent &&
        other.memoryPercent == memoryPercent &&
        other.memoryUsedBytes == memoryUsedBytes &&
        other.memoryTotalBytes == memoryTotalBytes &&
        other.netUploadBps == netUploadBps &&
        other.netDownloadBps == netDownloadBps &&
        other.uptimeSeconds == uptimeSeconds &&
        other.gpu == gpu &&
        other.temperatures == temperatures;
  }

  @override
  int get hashCode => Object.hash(
        timestamp,
        cpuPercent,
        memoryPercent,
        memoryUsedBytes,
        memoryTotalBytes,
        netUploadBps,
        netDownloadBps,
        uptimeSeconds,
        gpu,
        temperatures,
      );
}

/// Display-only metadata for a quick-launch button received via `welcome`
/// or `buttons_updated`.
@immutable
class ConsoleButton {
  const ConsoleButton({
    required this.id,
    required this.label,
    required this.icon,
    required this.color,
  });

  final String id;
  final String label;
  final String icon;
  final String color;

  static ConsoleButton? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final id = _asNonEmptyString(raw['id']);
    final label = _asString(raw['label']);
    if (id == null || label == null) {
      return null;
    }
    final icon = _asString(raw['icon']) ?? '';
    final color = _asString(raw['color']) ?? '#2563EB';
    return ConsoleButton(
      id: id,
      label: label,
      icon: icon,
      color: color,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'label': label,
        'icon': icon,
        'color': color,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ConsoleButton &&
        other.id == id &&
        other.label == label &&
        other.icon == icon &&
        other.color == color;
  }

  @override
  int get hashCode => Object.hash(id, label, icon, color);

  @override
  String toString() =>
      'ConsoleButton(id: $id, label: $label, icon: $icon, color: $color)';
}

/// Client -> Server authentication handshake message (`type: "hello"`).
@immutable
class HelloMessage extends ProtocolMessage {
  const HelloMessage({
    required this.token,
    this.appVersion = ProtocolConstants.appVersion,
    this.protocolVersion = ProtocolConstants.protocolVersion,
  });

  final String token;
  final String appVersion;
  final String protocolVersion;

  @override
  String get type => 'hello';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'token': token,
        'app_version': appVersion,
        'protocol_version': protocolVersion,
      };

  static HelloMessage? tryFromJson(Map<String, Object?> json) {
    final token = _asString(json['token']);
    final appVersion = _asString(json['app_version']);
    if (token == null || appVersion == null) {
      return null;
    }
    final protocolVersion =
        _asString(json['protocol_version']) ?? ProtocolConstants.protocolVersion;
    return HelloMessage(
      token: token,
      appVersion: appVersion,
      protocolVersion: protocolVersion,
    );
  }
}

/// Server -> Client handshake acknowledgement (`type: "welcome"`).
@immutable
class WelcomeMessage extends ProtocolMessage {
  const WelcomeMessage({
    required this.ok,
    required this.serverVersion,
    required this.protocolVersion,
    required this.buttons,
    this.theme,
    this.message,
  });

  final bool ok;
  final String serverVersion;
  final String protocolVersion;
  final List<ConsoleButton> buttons;
  final ConsoleThemeConfig? theme;
  final String? message;

  @override
  String get type => 'welcome';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'ok': ok,
        'server_version': serverVersion,
        'protocol_version': protocolVersion,
        'buttons': buttons.map((b) => b.toJson()).toList(growable: false),
        if (theme != null) 'theme': theme!.toJson(),
        if (message != null) 'message': message,
      };

  static WelcomeMessage? tryFromJson(Map<String, Object?> json) {
    final ok = json['ok'];
    if (ok is! bool) {
      return null;
    }
    final serverVersion = _asString(json['server_version']) ?? '';
    final protocolVersion =
        _asString(json['protocol_version']) ?? ProtocolConstants.protocolVersion;
    final message = _asString(json['message']);
    final theme = ConsoleThemeConfig.tryFromJson(json['theme']);

    return WelcomeMessage(
      ok: ok,
      serverVersion: serverVersion,
      protocolVersion: protocolVersion,
      buttons: _parseButtonList(json['buttons']),
      theme: theme,
      message: message,
    );
  }
}

/// Server -> Client live button & theme sync message (`type: "buttons_updated"`).
@immutable
class ButtonsUpdatedMessage extends ProtocolMessage {
  const ButtonsUpdatedMessage({
    required this.buttons,
    this.theme,
  });

  final List<ConsoleButton> buttons;
  final ConsoleThemeConfig? theme;

  @override
  String get type => 'buttons_updated';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'buttons': buttons.map((b) => b.toJson()).toList(growable: false),
        if (theme != null) 'theme': theme!.toJson(),
      };

  static ButtonsUpdatedMessage? tryFromJson(Map<String, Object?> json) {
    final rawButtons = json['buttons'];
    if (rawButtons is! List) {
      return null;
    }
    return ButtonsUpdatedMessage(
      buttons: _parseButtonList(rawButtons),
      theme: ConsoleThemeConfig.tryFromJson(json['theme']),
    );
  }
}

/// Client -> Server quick-launch action request (`type: "action"`).
@immutable
class ActionMessage extends ProtocolMessage {
  const ActionMessage({
    required this.requestId,
    required this.actionId,
  });

  final String requestId;
  final String actionId;

  @override
  String get type => 'action';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'request_id': requestId,
        'action_id': actionId,
      };

  static ActionMessage? tryFromJson(Map<String, Object?> json) {
    final requestId = _asNonEmptyString(json['request_id']);
    final actionId = _asNonEmptyString(json['action_id']);
    if (requestId == null || actionId == null) {
      return null;
    }
    return ActionMessage(requestId: requestId, actionId: actionId);
  }
}

/// Server -> Client quick-launch action response (`type: "action_result"`).
@immutable
class ActionResultMessage extends ProtocolMessage {
  const ActionResultMessage({
    required this.requestId,
    required this.actionId,
    required this.ok,
    required this.message,
    this.errorCode,
  });

  final String requestId;
  final String actionId;
  final bool ok;
  final String message;
  final String? errorCode;

  @override
  String get type => 'action_result';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'request_id': requestId,
        'action_id': actionId,
        'ok': ok,
        'message': message,
        if (errorCode != null) 'error_code': errorCode,
      };

  static ActionResultMessage? tryFromJson(Map<String, Object?> json) {
    final ok = json['ok'];
    if (ok is! bool) {
      return null;
    }
    final requestId = _asString(json['request_id']) ?? '';
    final actionId = _asString(json['action_id']) ?? '';
    final message = _asString(json['message']) ?? '';
    final errorCode = _asString(json['error_code']);

    return ActionResultMessage(
      requestId: requestId,
      actionId: actionId,
      ok: ok,
      message: message,
      errorCode: errorCode,
    );
  }
}

/// Bidirectional heartbeat ping (`type: "ping"`).
@immutable
class PingMessage extends ProtocolMessage {
  const PingMessage({required this.timestamp});

  final int timestamp;

  @override
  String get type => 'ping';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'timestamp': timestamp,
      };

  static PingMessage? tryFromJson(Map<String, Object?> json) {
    final timestamp = _asInt(json['timestamp']);
    if (timestamp == null) {
      return null;
    }
    return PingMessage(timestamp: timestamp);
  }
}

/// Bidirectional heartbeat pong (`type: "pong"`).
@immutable
class PongMessage extends ProtocolMessage {
  const PongMessage({required this.timestamp});

  final int timestamp;

  @override
  String get type => 'pong';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'timestamp': timestamp,
      };

  static PongMessage? tryFromJson(Map<String, Object?> json) {
    final timestamp = _asInt(json['timestamp']);
    if (timestamp == null) {
      return null;
    }
    return PongMessage(timestamp: timestamp);
  }
}

/// Forward-compatibility container for unrecognized message types.
@immutable
class UnknownProtocolMessage extends ProtocolMessage {
  const UnknownProtocolMessage({
    required this.rawType,
    required this.payload,
  });

  final String rawType;
  final Map<String, Object?> payload;

  @override
  String get type => rawType;

  @override
  Map<String, Object?> toJson() => Map<String, Object?>.unmodifiable(payload);
}

/// Safe JSON parser for WebSocket text frames.
abstract final class ProtocolParser {
  /// Parses a raw WebSocket frame into a typed [ProtocolMessage].
  /// Returns `null` when the payload is non-text, invalid JSON, or missing
  /// required fields for its declared `type`.
  static ProtocolMessage? parse(Object? raw) {
    if (raw is! String || raw.trim().isEmpty) {
      return null;
    }

    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } on FormatException {
      return null;
    }

    if (decoded is! Map<Object?, Object?>) {
      return null;
    }

    final map = <String, Object?>{};
    for (final entry in decoded.entries) {
      final key = entry.key;
      if (key is String) {
        map[key] = entry.value;
      }
    }

    final type = _asNonEmptyString(map['type']);
    if (type == null) {
      return null;
    }

    return switch (type) {
      'hello' => HelloMessage.tryFromJson(map),
      'welcome' => WelcomeMessage.tryFromJson(map),
      'buttons_updated' => ButtonsUpdatedMessage.tryFromJson(map),
      'metrics' => SystemMetrics.tryFromJson(map),
      'ai_sessions' => AiSessionsMessage.tryFromJson(map),
      'action' => ActionMessage.tryFromJson(map),
      'action_result' => ActionResultMessage.tryFromJson(map),
      'ping' => PingMessage.tryFromJson(map),
      'pong' => PongMessage.tryFromJson(map),
      _ => UnknownProtocolMessage(
          rawType: type,
          payload: Map<String, Object?>.unmodifiable(map),
        ),
    };
  }
}

List<ConsoleButton> _parseButtonList(Object? rawButtons) {
  final parsedButtons = <ConsoleButton>[];
  if (rawButtons is List) {
    for (final item in rawButtons) {
      final button = ConsoleButton.tryFromJson(item);
      if (button != null) {
        parsedButtons.add(button);
      }
    }
  }
  return List<ConsoleButton>.unmodifiable(parsedButtons);
}

String? _asString(Object? value) => value is String ? value : null;

String? _asNonEmptyString(Object? value) {
  if (value is String && value.isNotEmpty) {
    return value;
  }
  return null;
}

int? _asInt(Object? value) {
  if (value is int) {
    return value;
  }
  if (value is double && value.isFinite && value == value.truncateToDouble()) {
    return value.toInt();
  }
  return null;
}

int? _asNonNegativeInt(Object? value) {
  final parsed = _asInt(value);
  if (parsed == null || parsed < 0) {
    return null;
  }
  return parsed;
}

int? _asPositiveInt(Object? value) {
  final parsed = _asInt(value);
  if (parsed == null || parsed <= 0) {
    return null;
  }
  return parsed;
}

DateTime? _parseDateTimeUtc(Object? value) {
  if (value is String) {
    final trimmed = value.trim();
    if (trimmed.isEmpty) {
      return null;
    }
    return DateTime.tryParse(trimmed)?.toUtc();
  }
  if (value is int && value > 0) {
    // Support both Unix milliseconds (>= 1e11) and Unix seconds.
    final ms = value >= 100000000000 ? value : value * 1000;
    return DateTime.fromMillisecondsSinceEpoch(ms, isUtc: true);
  }
  return null;
}

double? _asDouble(Object? value) {
  if (value is int) {
    return value.toDouble();
  }
  if (value is double && value.isFinite) {
    return value;
  }
  return null;
}
