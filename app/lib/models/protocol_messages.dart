import 'dart:convert';

import 'package:flutter/foundation.dart';

/// Protocol constants aligned with `shared/protocol.md` (Protocol v0.3).
abstract final class ProtocolConstants {
  static const String appVersion = '0.1.0';
  static const String protocolVersion = '0.3';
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
/// (Protocol v0.3, section 3).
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

/// Base class for all typed protocol messages exchanged over WebSocket JSON.
@immutable
sealed class ProtocolMessage {
  const ProtocolMessage();

  String get type;

  Map<String, Object?> toJson();

  String toJsonString() => jsonEncode(toJson());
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

/// Forward-compatibility container for unrecognized message types (e.g. M2 `metrics`).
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
