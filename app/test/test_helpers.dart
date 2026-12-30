import 'dart:async';
import 'dart:convert';

import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/services/settings_storage.dart';

/// In-memory [SettingsStorage] test double without platform plugin dependencies.
class InMemorySettingsStorage implements SettingsStorage {
  InMemorySettingsStorage({
    ConnectionConfig? initialConfig,
    this.nightDimEnabled = false,
    this.saveError,
    this.loadError,
  }) : storedConfig = initialConfig;

  ConnectionConfig? storedConfig;
  bool nightDimEnabled;
  Object? saveError;
  Object? loadError;
  int loadCount = 0;
  int saveCount = 0;
  int loadNightDimCount = 0;
  int saveNightDimCount = 0;
  int clearCount = 0;

  @override
  Future<ConnectionConfig?> load() async {
    loadCount += 1;
    if (loadError != null) {
      throw loadError!;
    }
    return storedConfig;
  }

  @override
  Future<void> save(ConnectionConfig config) async {
    saveCount += 1;
    if (saveError != null) {
      throw saveError!;
    }
    storedConfig = config;
  }

  @override
  Future<bool> loadNightDimEnabled() async {
    loadNightDimCount += 1;
    return nightDimEnabled;
  }

  @override
  Future<void> saveNightDimEnabled(bool enabled) async {
    saveNightDimCount += 1;
    nightDimEnabled = enabled;
  }

  @override
  Future<void> clear() async {
    clearCount += 1;
    storedConfig = null;
    nightDimEnabled = false;
  }
}

/// Fake [WebSocketSink] capturing all outgoing frames sent by the client.
class FakeWebSocketSink implements WebSocketSink {
  final List<Object?> sentMessages = <Object?>[];
  final Completer<void> _doneCompleter = Completer<void>();

  bool isClosed = false;
  int? closedWithCode;
  String? closedWithReason;
  void Function(Object? data)? onAdd;

  @override
  void add(dynamic data) {
    if (isClosed) {
      throw StateError('Cannot add to closed FakeWebSocketSink');
    }
    sentMessages.add(data);
    onAdd?.call(data);
  }

  @override
  void addError(Object error, [StackTrace? stackTrace]) {}

  @override
  Future<void> addStream(Stream<dynamic> stream) async {
    await for (final item in stream) {
      add(item);
    }
  }

  @override
  Future<void> close([int? closeCode, String? closeReason]) async {
    if (!isClosed) {
      isClosed = true;
      closedWithCode = closeCode;
      closedWithReason = closeReason;
      if (!_doneCompleter.isCompleted) {
        _doneCompleter.complete();
      }
    }
  }

  @override
  Future<void> get done => _doneCompleter.future;

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

/// Fake [WebSocketChannel] for deterministic unit and widget tests.
class FakeWebSocketChannel implements WebSocketChannel {
  FakeWebSocketChannel({
    this.readyError,
    this.initialCloseCode,
    this.initialCloseReason,
  })  : _closeCode = initialCloseCode,
        _closeReason = initialCloseReason;

  final Object? readyError;
  final int? initialCloseCode;
  final String? initialCloseReason;

  final StreamController<dynamic> _incoming = StreamController<dynamic>();
  final FakeWebSocketSink fakeSink = FakeWebSocketSink();

  int? _closeCode;
  String? _closeReason;

  @override
  Future<void> get ready => readyError != null
      ? Future<void>.error(readyError!)
      : Future<void>.value();

  @override
  Stream<dynamic> get stream => _incoming.stream;

  @override
  WebSocketSink get sink => fakeSink;

  @override
  String? get protocol => null;

  @override
  int? get closeCode => _closeCode;

  @override
  String? get closeReason => _closeReason;

  /// Decoded outgoing JSON text messages sent by the client.
  List<Map<String, Object?>> get sentJsonMessages {
    final result = <Map<String, Object?>>[];
    for (final raw in fakeSink.sentMessages) {
      if (raw is String) {
        final decoded = jsonDecode(raw);
        if (decoded is Map<Object?, Object?>) {
          result.add(
            decoded.map(
              (Object? key, Object? value) => MapEntry(key.toString(), value),
            ),
          );
        }
      }
    }
    return result;
  }

  /// Simulates a JSON frame arriving from `pc-agent`.
  void serverSend(Map<String, Object?> payload) {
    if (!_incoming.isClosed) {
      _incoming.add(jsonEncode(payload));
    }
  }

  /// Simulates a raw frame arriving from `pc-agent` (e.g. malformed text).
  void serverSendRaw(Object? raw) {
    if (!_incoming.isClosed) {
      _incoming.add(raw);
    }
  }

  /// Simulates a server-initiated WebSocket close with optional [code] & [reason].
  Future<void> serverClose({int? code, String? reason}) async {
    _closeCode = code;
    _closeReason = reason;
    if (!_incoming.isClosed) {
      await _incoming.close();
    }
  }

  /// Simulates a stream transport error.
  void serverError(Object error) {
    if (!_incoming.isClosed) {
      _incoming.addError(error);
    }
  }

  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}
