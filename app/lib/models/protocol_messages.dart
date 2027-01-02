import 'dart:convert';

import 'package:flutter/foundation.dart';

import 'package:desk_console/utils/approval_completeness.dart';
import 'package:desk_console/utils/approval_hash.dart';

/// Protocol constants aligned with `shared/protocol.md` (Protocol v0.9).
abstract final class ProtocolConstants {
  static const String appVersion = '0.1.0';
  static const String protocolVersion = '0.9';
  static const int closeCodeNormal = 1000;
  static const int closeCodeUnauthorized = 4001;
}

/// Standard `approval_result.outcome` and `approval_resolved.outcome` values
/// from `shared/protocol.md` §13.4 (Protocol v0.9).
abstract final class ApprovalOutcome {
  static const String denyRequested = 'deny_requested';
  static const String allowRequested = 'allow_requested';
  static const String denied = 'denied';
  static const String allowed = 'allowed';
  static const String expired = 'expired';
  static const String alreadyResolved = 'already_resolved';
  static const String allowDisabled = 'allow_disabled';
  static const String invalidHash = 'invalid_hash';
  static const String deliveryFailed = 'delivery_failed';
  static const String unknownRef = 'unknown_ref';

  /// Returns `false` only for intermediate two-phase states (`deny_requested`
  /// and `allow_requested`); all other known and unknown outcomes are treated
  /// as terminal (fail-closed).
  static bool isTerminalOutcome(String outcome) =>
      outcome != denyRequested && outcome != allowRequested;

  /// Returns `true` for failure outcomes (`delivery_failed`, `invalid_hash`,
  /// `allow_disabled`, `unknown_ref`) and any unknown outcome outside
  /// `allowed` / `denied` / `expired` / `already_resolved` / `deny_requested` /
  /// `allow_requested` (fail-closed).
  static bool isFailureOutcome(String outcome) {
    return switch (outcome) {
      allowed ||
      denied ||
      expired ||
      alreadyResolved ||
      denyRequested ||
      allowRequested =>
        false,
      _ => true,
    };
  }
}

/// Standard `action_result.error_code` and `agy_usage_refresh_result.error_code`
/// values from `shared/protocol.md`.
abstract final class ProtocolErrorCode {
  static const String unknownAction = 'UNKNOWN_ACTION';
  static const String invalidMessage = 'INVALID_MESSAGE';
  static const String executionFailed = 'EXECUTION_FAILED';
  static const String invalidTarget = 'INVALID_TARGET';
  static const String unauthorized = 'UNAUTHORIZED';
  static const String cooldown = 'COOLDOWN';
  static const String refreshFailed = 'REFRESH_FAILED';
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

/// Single quota bucket inside an `agy_usage` group (Protocol v0.5, §12.2).
///
/// Generic by design: never hardcodes bucket IDs or window names.
@immutable
class AgyUsageBucket {
  const AgyUsageBucket({
    required this.id,
    required this.name,
    this.window = '',
    required this.remainingFraction,
    required this.remainingPercent,
    this.resetTime,
    this.description,
  });

  final String id;
  final String name;
  final String window;
  final double remainingFraction;
  final int remainingPercent;
  final DateTime? resetTime;
  final String? description;

  /// True when quota is full (`>= 1.0`) and no reset timer has started.
  bool get isFullUnused => remainingFraction >= 1.0 && resetTime == null;

  static AgyUsageBucket? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final id = _asNonEmptyString(raw['id'])?.trim();
    final rawName = _asString(raw['name'])?.trim();
    if (id == null || id.isEmpty || rawName == null) {
      return null;
    }
    final name = rawName.isNotEmpty ? rawName : id;

    final rawFraction = _asDouble(raw['remaining_fraction']);
    if (rawFraction == null) {
      return null;
    }
    final clampedFraction = rawFraction.clamp(0.0, 1.0).toDouble();

    final rawPercentDouble = _asDouble(raw['remaining_percent']);
    final remainingPercent = rawPercentDouble != null
        ? rawPercentDouble.round().clamp(0, 100)
        : (clampedFraction * 100).round();

    final window = _asString(raw['window'])?.trim() ?? '';
    final resetTime = _parseDateTimeUtc(raw['reset_time']);
    final rawDescription = _asString(raw['description'])?.trim();
    final description =
        (rawDescription != null && rawDescription.isNotEmpty)
            ? rawDescription
            : null;

    return AgyUsageBucket(
      id: id,
      name: name,
      window: window,
      remainingFraction: clampedFraction,
      remainingPercent: remainingPercent,
      resetTime: resetTime,
      description: description,
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'id': id,
        'name': name,
        'window': window,
        'remaining_fraction': remainingFraction,
        'remaining_percent': remainingPercent,
        'reset_time': resetTime?.toUtc().toIso8601String(),
        'description': description,
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgyUsageBucket &&
        other.id == id &&
        other.name == name &&
        other.window == window &&
        other.remainingFraction == remainingFraction &&
        other.remainingPercent == remainingPercent &&
        other.resetTime == resetTime &&
        other.description == description;
  }

  @override
  int get hashCode => Object.hash(
        id,
        name,
        window,
        remainingFraction,
        remainingPercent,
        resetTime,
        description,
      );

  @override
  String toString() =>
      'AgyUsageBucket(id: $id, name: $name, window: $window, '
      'remainingPercent: $remainingPercent%, resetTime: $resetTime)';
}

/// Model quota group inside `agy_usage` (Protocol v0.5, §12.2).
///
/// Generic by design: never hardcodes group names.
@immutable
class AgyUsageGroup {
  const AgyUsageGroup({
    required this.name,
    this.description,
    required this.buckets,
  });

  final String name;
  final String? description;
  final List<AgyUsageBucket> buckets;

  static AgyUsageGroup? tryFromJson(Object? raw) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final name = _asNonEmptyString(raw['name'])?.trim();
    if (name == null || name.isEmpty) {
      return null;
    }
    final rawBuckets = raw['buckets'];
    if (rawBuckets is! List) {
      return null;
    }
    final parsedBuckets = <AgyUsageBucket>[];
    for (final item in rawBuckets) {
      final bucket = AgyUsageBucket.tryFromJson(item);
      if (bucket != null) {
        parsedBuckets.add(bucket);
      }
    }
    final rawDescription = _asString(raw['description'])?.trim();
    final description =
        (rawDescription != null && rawDescription.isNotEmpty)
            ? rawDescription
            : null;

    return AgyUsageGroup(
      name: name,
      description: description,
      buckets: List<AgyUsageBucket>.unmodifiable(parsedBuckets),
    );
  }

  Map<String, Object?> toJson() => <String, Object?>{
        'name': name,
        if (description != null) 'description': description,
        'buckets': buckets
            .map((AgyUsageBucket b) => b.toJson())
            .toList(growable: false),
      };

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgyUsageGroup &&
        other.name == name &&
        other.description == description &&
        listEquals(other.buckets, buckets);
  }

  @override
  int get hashCode => Object.hash(name, description, Object.hashAll(buckets));

  @override
  String toString() =>
      'AgyUsageGroup(name: $name, buckets: ${buckets.length})';
}

/// Server -> Client Antigravity quota snapshot (`type: "agy_usage"`, v0.5 §12.2).
@immutable
class AgyUsageMessage extends ProtocolMessage {
  const AgyUsageMessage({
    required this.ok,
    this.fetchedAt,
    required this.stale,
    this.error,
    this.cooldownRemainingSeconds = 0,
    required this.groups,
  });

  final bool ok;
  final DateTime? fetchedAt;
  final bool stale;
  final String? error;
  final int cooldownRemainingSeconds;
  final List<AgyUsageGroup> groups;

  @override
  String get type => 'agy_usage';

  AgyUsageMessage copyWith({
    bool? ok,
    DateTime? fetchedAt,
    bool clearFetchedAt = false,
    bool? stale,
    String? error,
    bool clearError = false,
    int? cooldownRemainingSeconds,
    List<AgyUsageGroup>? groups,
  }) {
    return AgyUsageMessage(
      ok: ok ?? this.ok,
      fetchedAt: clearFetchedAt ? null : (fetchedAt ?? this.fetchedAt),
      stale: stale ?? this.stale,
      error: clearError ? null : (error ?? this.error),
      cooldownRemainingSeconds:
          cooldownRemainingSeconds ?? this.cooldownRemainingSeconds,
      groups: groups != null
          ? List<AgyUsageGroup>.unmodifiable(groups)
          : this.groups,
    );
  }

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'ok': ok,
        'fetched_at': fetchedAt?.toUtc().toIso8601String(),
        'stale': stale,
        'error': error,
        'cooldown_remaining_seconds': cooldownRemainingSeconds,
        'groups': groups
            .map((AgyUsageGroup g) => g.toJson())
            .toList(growable: false),
      };

  static AgyUsageMessage? tryFromJson(Map<String, Object?> json) {
    final ok = json['ok'];
    if (ok is! bool) {
      return null;
    }

    final rawGroups = json['groups'];
    final parsedGroups = <AgyUsageGroup>[];
    if (rawGroups is List) {
      for (final item in rawGroups) {
        final group = AgyUsageGroup.tryFromJson(item);
        if (group != null) {
          parsedGroups.add(group);
        }
      }
    } else if (rawGroups != null) {
      return null;
    }

    final stale = json['stale'] is bool ? json['stale']! as bool : false;
    final fetchedAt = _parseDateTimeUtc(json['fetched_at']);
    final rawError = _asString(json['error'])?.trim();
    final error = (rawError != null && rawError.isNotEmpty) ? rawError : null;
    final rawCooldown = _asInt(json['cooldown_remaining_seconds']) ?? 0;
    final cooldownRemainingSeconds = rawCooldown < 0 ? 0 : rawCooldown;

    return AgyUsageMessage(
      ok: ok,
      fetchedAt: fetchedAt,
      stale: stale,
      error: error,
      cooldownRemainingSeconds: cooldownRemainingSeconds,
      groups: List<AgyUsageGroup>.unmodifiable(parsedGroups),
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgyUsageMessage &&
        other.ok == ok &&
        other.fetchedAt == fetchedAt &&
        other.stale == stale &&
        other.error == error &&
        other.cooldownRemainingSeconds == cooldownRemainingSeconds &&
        listEquals(other.groups, groups);
  }

  @override
  int get hashCode => Object.hash(
        ok,
        fetchedAt,
        stale,
        error,
        cooldownRemainingSeconds,
        Object.hashAll(groups),
      );

  @override
  String toString() =>
      'AgyUsageMessage(ok: $ok, stale: $stale, fetchedAt: $fetchedAt, '
      'cooldown: $cooldownRemainingSeconds, groups: ${groups.length})';
}

/// Client -> Server manual Antigravity quota refresh request
/// (`type: "refresh_agy_usage"`, v0.5 §12.3).
@immutable
class RefreshAgyUsageMessage extends ProtocolMessage {
  const RefreshAgyUsageMessage({
    required this.requestId,
  });

  final String requestId;

  @override
  String get type => 'refresh_agy_usage';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        if (requestId.isNotEmpty) 'request_id': requestId,
      };

  static RefreshAgyUsageMessage tryFromJson(Map<String, Object?> json) {
    final requestId = _asString(json['request_id']) ?? '';
    return RefreshAgyUsageMessage(requestId: requestId);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is RefreshAgyUsageMessage && other.requestId == requestId;
  }

  @override
  int get hashCode => requestId.hashCode;
}

/// Server -> Client manual Antigravity quota refresh acknowledgement
/// (`type: "agy_usage_refresh_result"`, v0.5 §12.4).
@immutable
class AgyUsageRefreshResultMessage extends ProtocolMessage {
  const AgyUsageRefreshResultMessage({
    required this.requestId,
    required this.ok,
    required this.cooldownRemainingSeconds,
    required this.message,
    this.errorCode,
  });

  final String requestId;
  final bool ok;
  final String? errorCode;
  final int cooldownRemainingSeconds;
  final String message;

  @override
  String get type => 'agy_usage_refresh_result';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'request_id': requestId,
        'ok': ok,
        if (errorCode != null) 'error_code': errorCode,
        'cooldown_remaining_seconds': cooldownRemainingSeconds,
        'message': message,
      };

  static AgyUsageRefreshResultMessage? tryFromJson(Map<String, Object?> json) {
    final ok = json['ok'];
    if (ok is! bool) {
      return null;
    }
    final requestId = _asString(json['request_id']) ?? '';
    final rawErrorCode = _asString(json['error_code'])?.trim();
    final errorCode = (rawErrorCode != null && rawErrorCode.isNotEmpty)
        ? rawErrorCode
        : null;
    final rawCooldown = _asInt(json['cooldown_remaining_seconds']) ?? 0;
    final cooldownRemainingSeconds = rawCooldown < 0 ? 0 : rawCooldown;
    final message = _asString(json['message']) ?? '';

    return AgyUsageRefreshResultMessage(
      requestId: requestId,
      ok: ok,
      errorCode: errorCode,
      cooldownRemainingSeconds: cooldownRemainingSeconds,
      message: message,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is AgyUsageRefreshResultMessage &&
        other.requestId == requestId &&
        other.ok == ok &&
        other.errorCode == errorCode &&
        other.cooldownRemainingSeconds == cooldownRemainingSeconds &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(
        requestId,
        ok,
        errorCode,
        cooldownRemainingSeconds,
        message,
      );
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

/// Display-only metadata for a quick-launch button or button folder received
/// via `welcome` or `buttons_updated` (Protocol v0.7).
@immutable
class ConsoleButton {
  const ConsoleButton({
    required this.id,
    this.kind = kindAction,
    required this.label,
    required this.icon,
    this.iconImage,
    required this.color,
    this.children = const <ConsoleButton>[],
  });

  static const String kindAction = 'action';
  static const String kindFolder = 'folder';
  static const int maxFolderChildren = 11;

  /// Strict Protocol v0.7 filename pattern (`shared/protocol.md` §4.4 & §9.6).
  static final RegExp iconImagePattern =
      RegExp(r'^icon_[a-f0-9]{16}\.(png|jpg|webp)$');

  final String id;
  final String kind;
  final String label;
  final String icon;
  final String? iconImage;
  final String color;
  final List<ConsoleButton> children;

  bool get isFolder => kind == kindFolder;
  bool get isAction => !isFolder;

  /// Returns the validated `icon_image` filename, or `null` if unset/invalid.
  String? get validIconImage => normalizeIconImage(iconImage);

  /// Normalizes and defensively validates an optional `icon_image` filename.
  ///
  /// Empty/whitespace strings, non-strings, path traversal attempts (`../`),
  /// slashes, or unexpected extensions are normalized to `null`.
  static String? normalizeIconImage(Object? raw) {
    if (raw is! String) {
      return null;
    }
    final trimmed = raw.trim();
    if (trimmed.isEmpty || !iconImagePattern.hasMatch(trimmed)) {
      return null;
    }
    return trimmed;
  }

  static ConsoleButton? tryFromJson(
    Object? raw, {
    bool allowFolder = true,
  }) {
    if (raw is! Map<Object?, Object?>) {
      return null;
    }
    final id = _asNonEmptyString(raw['id']);
    final label = _asString(raw['label']);
    if (id == null || id.trim().isEmpty || label == null) {
      return null;
    }

    final rawKind = _asString(raw['kind'])?.trim().toLowerCase();
    final String kind;
    if (rawKind == null || rawKind.isEmpty || rawKind == kindAction) {
      kind = kindAction;
    } else if (rawKind == kindFolder) {
      if (!allowFolder) {
        // Strictly enforce 1-level folder depth: filter out nested folders.
        return null;
      }
      kind = kindFolder;
    } else {
      // Forward-compatibility: ignore unrecognized future button kinds safely.
      return null;
    }

    final icon = _asString(raw['icon']) ?? '';
    final iconImage = normalizeIconImage(raw['icon_image']);
    final color = _asString(raw['color']) ?? '#2563EB';
    final children = kind == kindFolder
        ? _parseButtonList(raw['children'], allowFolder: false)
        : const <ConsoleButton>[];

    return ConsoleButton(
      id: id,
      kind: kind,
      label: label,
      icon: icon,
      iconImage: iconImage,
      color: color,
      children: children,
    );
  }

  Map<String, Object?> toJson() {
    final safeIconImage = validIconImage;
    return <String, Object?>{
      'id': id,
      'kind': kind,
      'label': label,
      'icon': icon,
      if (safeIconImage != null) 'icon_image': safeIconImage,
      'color': color,
      if (isFolder)
        'children': children
            .where((ConsoleButton child) => !child.isFolder)
            .map((ConsoleButton child) => child.toJson())
            .toList(growable: false),
    };
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ConsoleButton &&
        other.id == id &&
        other.kind == kind &&
        other.label == label &&
        other.icon == icon &&
        other.iconImage == iconImage &&
        other.color == color &&
        listEquals(other.children, children);
  }

  @override
  int get hashCode => Object.hash(
        id,
        kind,
        label,
        icon,
        iconImage,
        color,
        Object.hashAll(children),
      );

  @override
  String toString() =>
      'ConsoleButton(id: $id, kind: $kind, label: $label, icon: $icon, '
      '${iconImage != null ? 'iconImage: $iconImage, ' : ''}'
      'color: $color${isFolder ? ', children: ${children.length}' : ''})';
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
    this.pendingApprovalRefs,
  });

  final bool ok;
  final String serverVersion;
  final String protocolVersion;
  final List<ConsoleButton> buttons;
  final ConsoleThemeConfig? theme;
  final String? message;

  /// Active approval refs (`pending` or `deny_requested`) reported by v0.8+
  /// servers for reconnect reconciliation, or `null` when omitted by older
  /// servers.
  final List<String>? pendingApprovalRefs;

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
        if (pendingApprovalRefs != null)
          'pending_approval_refs': pendingApprovalRefs,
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

    List<String>? pendingApprovalRefs;
    final rawPendingRefs = json['pending_approval_refs'];
    if (rawPendingRefs is List) {
      final parsedRefs = <String>[];
      for (final item in rawPendingRefs) {
        if (item is String) {
          final trimmed = item.trim();
          if (trimmed.isNotEmpty) {
            parsedRefs.add(trimmed);
          }
        }
      }
      pendingApprovalRefs = List<String>.unmodifiable(parsedRefs);
    }

    return WelcomeMessage(
      ok: ok,
      serverVersion: serverVersion,
      protocolVersion: protocolVersion,
      buttons: _parseButtonList(json['buttons']),
      theme: theme,
      message: message,
      pendingApprovalRefs: pendingApprovalRefs,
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

/// Server -> Client AI approval notification (`type: "approval_request"`,
/// Protocol v0.9 §13.4).
///
/// Independently verifies `content_sha256` (§13.3) AND client-side fail-closed
/// completeness (Plan B2) on receipt. If hash verification fails, [hashValid]
/// is `false` and the UI MUST lock all action buttons immediately. If either
/// server or client completeness fails, [effectiveContentComplete] is `false`
/// and [canAllow] is forced `false`.
@immutable
class ApprovalRequestMessage extends ProtocolMessage {
  ApprovalRequestMessage({
    required this.approvalRef,
    required this.source,
    required this.agent,
    required this.sessionLabel,
    required this.kind,
    required this.title,
    required this.fullContent,
    required this.contentComplete,
    required this.contentSha256,
    required List<String> allowedActions,
    required this.createdAt,
    required this.expiresAt,
    required this.serverNow,
    DateTime? receivedAt,
  })  : allowedActions = List<String>.unmodifiable(allowedActions),
        receivedAt = receivedAt ?? DateTime.now(),
        computedContentSha256 = ApprovalHash.computeContentSha256(
          source: source,
          agent: agent,
          sessionLabel: sessionLabel,
          kind: kind,
          title: title,
          fullContent: fullContent,
        ),
        hashValid = ApprovalHash.verifyContentSha256(
          receivedSha256: contentSha256,
          source: source,
          agent: agent,
          sessionLabel: sessionLabel,
          kind: kind,
          title: title,
          fullContent: fullContent,
        ),
        localCompletenessResult = ApprovalCompleteness.evaluate(
          kind: kind,
          title: title,
          fullContent: fullContent,
        );

  final String approvalRef;
  final String source;
  final String agent;
  final String sessionLabel;
  final String kind;
  final String title;
  final String fullContent;
  final bool contentComplete;
  final String contentSha256;
  final List<String> allowedActions;
  final DateTime createdAt;
  final DateTime expiresAt;
  final DateTime serverNow;

  /// Local clock timestamp captured when this message arrived, used to compute
  /// clock-skew-resistant countdowns anchored to `expiresAt - serverNow`.
  final DateTime receivedAt;

  /// Locally recomputed canonical SHA-256 hex digest per §13.3.
  final String computedContentSha256;

  /// `true` iff [contentSha256] is a valid 64-char lowercase hex string AND
  /// exactly matches [computedContentSha256].
  final bool hashValid;

  /// Result of independent client-side fail-closed completeness verification.
  final ApprovalCompletenessResult localCompletenessResult;

  /// `true` iff independent mobile completeness verification passed.
  bool get localCompletenessOk => localCompletenessResult.isComplete;

  /// Optional reason code when [localCompletenessOk] is `false`.
  String? get localCompletenessFailureReason => localCompletenessResult.reason;

  /// Dual-end fail-closed completeness: both server AND client must agree.
  bool get effectiveContentComplete => contentComplete && localCompletenessOk;

  /// `true` iff [kind] is eligible for remote Allow (`command` or `file_edit`).
  bool get isAllowEligibleKind => ApprovalCompleteness.isAllowEligibleKind(kind);

  /// `true` iff the server included `"allow"` in [allowedActions].
  bool get serverAllowsAction =>
      allowedActions.contains(ApprovalDecisionMessage.decisionAllow);

  /// Client-side Allow eligibility enforcing dual-end consistency:
  /// server permits `"allow"`, kind is `command`/`file_edit`, both server and
  /// client agree content is complete, and canonical SHA-256 verification passed.
  bool get canAllow => ApprovalCompleteness.canAllow(
        allowedActions: allowedActions,
        kind: kind,
        serverContentComplete: contentComplete,
        localCompletenessOk: localCompletenessOk,
        hashValid: hashValid,
      );

  /// Server-relative TTL remaining at the instant the message was pushed
  /// (`expiresAt - serverNow`, clamped to `>= Duration.zero`).
  Duration get initialTtl {
    final diff = expiresAt.difference(serverNow);
    return diff.isNegative ? Duration.zero : diff;
  }

  /// Total lifetime for progress bar scaling (`expiresAt - createdAt`,
  /// falling back to [initialTtl] if non-positive).
  Duration get totalTtl {
    final diff = expiresAt.difference(createdAt);
    return diff > Duration.zero ? diff : initialTtl;
  }

  /// Computes clock-skew-resistant remaining time at local [now] by deducting
  /// elapsed local time since [receivedAt] from [initialTtl].
  Duration remainingAt(DateTime now) {
    final elapsed = now.difference(receivedAt);
    final effectiveElapsed = elapsed.isNegative ? Duration.zero : elapsed;
    final remaining = initialTtl - effectiveElapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  @override
  String get type => 'approval_request';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'approval_ref': approvalRef,
        'source': source,
        'agent': agent,
        'session_label': sessionLabel,
        'kind': kind,
        'title': title,
        'full_content': fullContent,
        'content_complete': contentComplete,
        'content_sha256': contentSha256,
        'allowed_actions': allowedActions,
        'created_at': createdAt.toUtc().toIso8601String(),
        'expires_at': expiresAt.toUtc().toIso8601String(),
        'server_now': serverNow.toUtc().toIso8601String(),
      };

  static ApprovalRequestMessage? tryFromJson(
    Map<String, Object?> json, {
    DateTime? receivedAt,
  }) {
    final approvalRef = _asNonEmptyString(json['approval_ref'])?.trim();
    if (approvalRef == null || approvalRef.isEmpty) {
      return null;
    }

    // All 6 canonical hash fields must be strings (empty string "" is valid).
    final source = _asString(json['source']);
    final agent = _asString(json['agent']);
    final sessionLabel = _asString(json['session_label']);
    final kind = _asString(json['kind']);
    final title = _asString(json['title']);
    final fullContent = _asString(json['full_content']);
    if (source == null ||
        agent == null ||
        sessionLabel == null ||
        kind == null ||
        title == null ||
        fullContent == null) {
      return null;
    }

    final createdAt = _parseDateTimeUtc(json['created_at']);
    final expiresAt = _parseDateTimeUtc(json['expires_at']);
    final serverNow = _parseDateTimeUtc(json['server_now']);
    if (createdAt == null || expiresAt == null || serverNow == null) {
      return null;
    }

    // Fail-closed: if `content_complete` is omitted or non-bool, treat as incomplete.
    final contentComplete =
        json['content_complete'] is bool ? json['content_complete']! as bool : false;

    // Never drop an approval_request due to malformed/missing content_sha256;
    // parse it with hashValid == false so UI immediately locks & alerts user.
    final contentSha256 = _asString(json['content_sha256']) ?? '';

    final rawActions = json['allowed_actions'];
    final allowedActions = <String>[];
    if (rawActions is List) {
      for (final item in rawActions) {
        if (item is String && item.trim().isNotEmpty) {
          allowedActions.add(item.trim().toLowerCase());
        }
      }
    }

    return ApprovalRequestMessage(
      approvalRef: approvalRef,
      source: source,
      agent: agent,
      sessionLabel: sessionLabel,
      kind: kind,
      title: title,
      fullContent: fullContent,
      contentComplete: contentComplete,
      contentSha256: contentSha256,
      allowedActions: allowedActions,
      createdAt: createdAt,
      expiresAt: expiresAt,
      serverNow: serverNow,
      receivedAt: receivedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalRequestMessage &&
        other.approvalRef == approvalRef &&
        other.source == source &&
        other.agent == agent &&
        other.sessionLabel == sessionLabel &&
        other.kind == kind &&
        other.title == title &&
        other.fullContent == fullContent &&
        other.contentComplete == contentComplete &&
        other.contentSha256 == contentSha256 &&
        listEquals(other.allowedActions, allowedActions) &&
        other.createdAt == createdAt &&
        other.expiresAt == expiresAt &&
        other.serverNow == serverNow &&
        other.receivedAt == receivedAt &&
        other.hashValid == hashValid;
  }

  @override
  int get hashCode => Object.hash(
        approvalRef,
        source,
        agent,
        sessionLabel,
        kind,
        title,
        fullContent,
        contentComplete,
        contentSha256,
        Object.hashAll(allowedActions),
        createdAt,
        expiresAt,
        serverNow,
        receivedAt,
        hashValid,
      );
}

/// Client -> Server notification sent once when an approval card becomes the
/// active foreground overlay (`type: "approval_displayed"`, Protocol v0.8).
///
/// Allows the PC backend to anchor the approval's full TTL countdown from the
/// instant the user actually sees it rather than deducting queue wait time.
@immutable
class ApprovalDisplayedMessage extends ProtocolMessage {
  const ApprovalDisplayedMessage({
    required this.approvalRef,
  });

  final String approvalRef;

  @override
  String get type => 'approval_displayed';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'approval_ref': approvalRef,
      };

  static ApprovalDisplayedMessage? tryFromJson(Map<String, Object?> json) {
    final approvalRef = _asNonEmptyString(json['approval_ref']);
    if (approvalRef == null) {
      return null;
    }
    return ApprovalDisplayedMessage(approvalRef: approvalRef);
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalDisplayedMessage &&
        other.approvalRef == approvalRef;
  }

  @override
  int get hashCode => approvalRef.hashCode;
}

/// Client -> Server approval decision (`type: "approval_decision"`,
/// Protocol v0.9 §13.4).
///
/// Strictly whitelists [decision] to `"deny"` or `"allow"`; any other value
/// throws an [ArgumentError].
@immutable
class ApprovalDecisionMessage extends ProtocolMessage {
  ApprovalDecisionMessage({
    required this.requestId,
    required this.approvalRef,
    required this.contentSha256,
    this.decision = decisionDeny,
    String? reason,
  }) : reason = reason ??
            (decision == decisionAllow
                ? defaultAllowReason
                : defaultDenyReason) {
    if (!validDecisions.contains(decision)) {
      throw ArgumentError.value(
        decision,
        'decision',
        'Decision must be either "$decisionDeny" or "$decisionAllow".',
      );
    }
  }

  static const String decisionDeny = 'deny';
  static const String decisionAllow = 'allow';
  static const Set<String> validDecisions = <String>{
    decisionDeny,
    decisionAllow,
  };
  static const String defaultReason = 'Denied from desk-console';
  static const String defaultDenyReason = defaultReason;
  static const String defaultAllowReason = 'Allowed from desk-console';

  final String requestId;
  final String approvalRef;
  final String contentSha256;
  final String decision;
  final String reason;

  @override
  String get type => 'approval_decision';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'request_id': requestId,
        'approval_ref': approvalRef,
        'decision': decision,
        'content_sha256': contentSha256,
        'reason': reason,
      };

  static ApprovalDecisionMessage? tryFromJson(Map<String, Object?> json) {
    final requestId = _asNonEmptyString(json['request_id']);
    final approvalRef = _asNonEmptyString(json['approval_ref']);
    final decision = _asString(json['decision']);
    final contentSha256 = _asString(json['content_sha256']);
    if (requestId == null ||
        approvalRef == null ||
        decision == null ||
        !validDecisions.contains(decision) ||
        contentSha256 == null) {
      return null;
    }
    final defaultForDecision = decision == decisionAllow
        ? defaultAllowReason
        : defaultDenyReason;
    final reason = _asString(json['reason']) ?? defaultForDecision;
    return ApprovalDecisionMessage(
      requestId: requestId,
      approvalRef: approvalRef,
      contentSha256: contentSha256,
      decision: decision,
      reason: reason,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalDecisionMessage &&
        other.requestId == requestId &&
        other.approvalRef == approvalRef &&
        other.decision == decision &&
        other.contentSha256 == contentSha256 &&
        other.reason == reason;
  }

  @override
  int get hashCode =>
      Object.hash(requestId, approvalRef, decision, contentSha256, reason);
}

/// Server -> Client acknowledgement for an `approval_decision`
/// (`type: "approval_result"`, Protocol v0.8 §13.4).
@immutable
class ApprovalResultMessage extends ProtocolMessage {
  const ApprovalResultMessage({
    required this.requestId,
    required this.approvalRef,
    required this.ok,
    required this.outcome,
    required this.message,
  });

  final String requestId;
  final String approvalRef;
  final bool ok;
  final String outcome;
  final String message;

  @override
  String get type => 'approval_result';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'request_id': requestId,
        'approval_ref': approvalRef,
        'ok': ok,
        'outcome': outcome,
        'message': message,
      };

  static ApprovalResultMessage? tryFromJson(Map<String, Object?> json) {
    final ok = json['ok'];
    if (ok is! bool) {
      return null;
    }
    final approvalRef = _asNonEmptyString(json['approval_ref'])?.trim();
    final outcome = _asNonEmptyString(json['outcome'])?.trim();
    if (approvalRef == null ||
        approvalRef.isEmpty ||
        outcome == null ||
        outcome.isEmpty) {
      return null;
    }
    final requestId = _asString(json['request_id']) ?? '';
    final message = _asString(json['message']) ?? '';

    return ApprovalResultMessage(
      requestId: requestId,
      approvalRef: approvalRef,
      ok: ok,
      outcome: outcome,
      message: message,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalResultMessage &&
        other.requestId == requestId &&
        other.approvalRef == approvalRef &&
        other.ok == ok &&
        other.outcome == outcome &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(requestId, approvalRef, ok, outcome, message);
}

/// Server -> Client broadcast when an approval request reaches a terminal state
/// (`type: "approval_resolved"`, Protocol v0.8 §13.4).
@immutable
class ApprovalResolvedMessage extends ProtocolMessage {
  const ApprovalResolvedMessage({
    required this.approvalRef,
    required this.outcome,
    required this.message,
    this.resolvedAt,
  });

  final String approvalRef;
  final String outcome;
  final DateTime? resolvedAt;
  final String message;

  @override
  String get type => 'approval_resolved';

  @override
  Map<String, Object?> toJson() => <String, Object?>{
        'type': type,
        'approval_ref': approvalRef,
        'outcome': outcome,
        if (resolvedAt != null)
          'resolved_at': resolvedAt!.toUtc().toIso8601String(),
        'message': message,
      };

  static ApprovalResolvedMessage? tryFromJson(Map<String, Object?> json) {
    final approvalRef = _asNonEmptyString(json['approval_ref'])?.trim();
    final outcome = _asNonEmptyString(json['outcome'])?.trim();
    if (approvalRef == null ||
        approvalRef.isEmpty ||
        outcome == null ||
        outcome.isEmpty) {
      return null;
    }
    final resolvedAt = _parseDateTimeUtc(json['resolved_at']);
    final message = _asString(json['message']) ?? '';

    return ApprovalResolvedMessage(
      approvalRef: approvalRef,
      outcome: outcome,
      resolvedAt: resolvedAt,
      message: message,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalResolvedMessage &&
        other.approvalRef == approvalRef &&
        other.outcome == outcome &&
        other.resolvedAt == resolvedAt &&
        other.message == message;
  }

  @override
  int get hashCode => Object.hash(approvalRef, outcome, resolvedAt, message);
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
  ///
  /// Optional [now] supplies the local receipt timestamp for clock-skew-resistant
  /// `approval_request` countdowns (defaults to [DateTime.now]).
  static ProtocolMessage? parse(
    Object? raw, {
    DateTime Function()? now,
  }) {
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
      'agy_usage' => AgyUsageMessage.tryFromJson(map),
      'refresh_agy_usage' => RefreshAgyUsageMessage.tryFromJson(map),
      'agy_usage_refresh_result' =>
        AgyUsageRefreshResultMessage.tryFromJson(map),
      'approval_request' => ApprovalRequestMessage.tryFromJson(
          map,
          receivedAt: (now ?? DateTime.now)(),
        ),
      'approval_displayed' => ApprovalDisplayedMessage.tryFromJson(map),
      'approval_decision' => ApprovalDecisionMessage.tryFromJson(map),
      'approval_result' => ApprovalResultMessage.tryFromJson(map),
      'approval_resolved' => ApprovalResolvedMessage.tryFromJson(map),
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

List<ConsoleButton> _parseButtonList(
  Object? rawButtons, {
  bool allowFolder = true,
}) {
  final parsedButtons = <ConsoleButton>[];
  if (rawButtons is List) {
    for (final item in rawButtons) {
      final button = ConsoleButton.tryFromJson(
        item,
        allowFolder: allowFolder,
      );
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
