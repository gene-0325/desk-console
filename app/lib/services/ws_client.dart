import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/status.dart' as ws_status;
import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/action_throttle.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/reconnect_policy.dart';
import 'package:desk_console/services/settings_storage.dart';

/// Factory signature for creating WebSocket channels (injectable for testing).
typedef WebSocketChannelFactory = WebSocketChannel Function(Uri uri);

/// Generator for unique `request_id` values (defaults to UUID v4).
typedef RequestIdGenerator = String Function();

/// Connection lifecycle states displayed in the console status bar.
enum ConsoleConnectionState {
  disconnected,
  connecting,
  connected,
  reconnecting,
  authFailed,
}

/// Visual feedback states for an individual quick-launch button tile.
enum ActionButtonVisualState {
  idle,
  loading,
  success,
  failure,
}

/// User-facing feedback event emitted for SnackBar / Toast display.
@immutable
class ActionFeedbackEvent {
  const ActionFeedbackEvent({
    required this.actionId,
    required this.ok,
    required this.message,
    this.errorCode,
  });

  final String actionId;
  final bool ok;
  final String message;
  final String? errorCode;
}

class _PendingAction {
  _PendingAction({
    required this.requestId,
    required this.actionId,
    required this.timeoutTimer,
  });

  final String requestId;
  final String actionId;
  final Timer timeoutTimer;
}

/// Manages WebSocket lifecycle, protocol handshake (`hello`/`welcome`),
/// heartbeat (`ping`/`pong`), exponential backoff reconnect, `4001` auth
/// failure handling, and M1 quick-launch action dispatch + feedback.
class DeskConsoleController extends ChangeNotifier {
  DeskConsoleController({
    required SettingsStorage settingsStorage,
    DeviceControlService? deviceControlService,
    WebSocketChannelFactory? channelFactory,
    ReconnectPolicy reconnectPolicy = const ReconnectPolicy(),
    ActionThrottle? actionThrottle,
    RequestIdGenerator? requestIdGenerator,
    Clock? now,
    this.pingInterval = const Duration(seconds: 15),
    this.pongTimeout = const Duration(seconds: 10),
    this.handshakeTimeout = const Duration(seconds: 10),
    this.actionTimeout = const Duration(seconds: 8),
    this.buttonFeedbackDuration = const Duration(seconds: 1),
  })  : _settingsStorage = settingsStorage,
        _deviceControlService = deviceControlService,
        _channelFactory = channelFactory ?? WebSocketChannel.connect,
        _reconnectPolicy = reconnectPolicy,
        _actionThrottle = actionThrottle ?? ActionThrottle(now: now),
        _requestIdGenerator = requestIdGenerator ?? _defaultUuid.v4,
        _now = now ?? DateTime.now;

  static const Uuid _defaultUuid = Uuid();
  static const int maxMetricsHistoryLength = 60;

  final SettingsStorage _settingsStorage;
  final DeviceControlService? _deviceControlService;
  final WebSocketChannelFactory _channelFactory;
  final ReconnectPolicy _reconnectPolicy;
  final ActionThrottle _actionThrottle;
  final RequestIdGenerator _requestIdGenerator;
  final Clock _now;

  final Duration pingInterval;
  final Duration pongTimeout;
  final Duration handshakeTimeout;
  final Duration actionTimeout;
  final Duration buttonFeedbackDuration;

  final StreamController<ActionFeedbackEvent> _feedbackController =
      StreamController<ActionFeedbackEvent>.broadcast();

  final Map<String, _PendingAction> _pendingActions = <String, _PendingAction>{};
  final Map<String, ActionButtonVisualState> _buttonStates =
      <String, ActionButtonVisualState>{};
  final Map<String, Timer> _buttonFeedbackResetTimers = <String, Timer>{};

  ConnectionConfig? _config;
  ConsoleConnectionState _connectionState = ConsoleConnectionState.disconnected;
  List<ConsoleButton> _buttons = const <ConsoleButton>[];
  ConsoleThemeConfig _theme = ConsoleThemeConfig.defaults;
  SystemMetrics? _latestMetrics;
  final List<double> _cpuHistory = <double>[];
  final List<double> _netDownHistory = <double>[];
  final List<double> _netUpHistory = <double>[];
  List<AiSessionInfo> _aiSessions = const <AiSessionInfo>[];
  String? _aiSessionsNote;
  bool _nightDimEnabled = false;
  String? _serverVersion;
  String? _authErrorMessage;
  String? _lastErrorMessage;

  WebSocketChannel? _channel;
  StreamSubscription<dynamic>? _subscription;
  Timer? _reconnectTimer;
  Timer? _handshakeTimer;
  Timer? _pingTimer;
  Timer? _pongTimeoutTimer;

  int _connectionGeneration = 0;
  int _reconnectAttempt = 0;
  Duration? _nextReconnectDelay;
  int? _awaitingPongTimestamp;
  bool _initialized = false;
  bool _manualDisconnect = false;
  bool _disposed = false;

  /// Stream of action execution feedback events for UI SnackBars/Toasts.
  Stream<ActionFeedbackEvent> get feedbackEvents => _feedbackController.stream;

  ConnectionConfig? get config => _config;
  bool get hasConfig => _config != null && _config!.isValid;
  bool get isInitialized => _initialized;
  ConsoleConnectionState get connectionState => _connectionState;
  bool get isConnected => _connectionState == ConsoleConnectionState.connected;
  List<ConsoleButton> get buttons => _buttons;
  ConsoleThemeConfig get theme => _theme;
  SystemMetrics? get latestMetrics => _latestMetrics;
  List<double> get cpuHistory => List<double>.unmodifiable(_cpuHistory);
  List<double> get netDownHistory => List<double>.unmodifiable(_netDownHistory);
  List<double> get netUpHistory => List<double>.unmodifiable(_netUpHistory);
  List<AiSessionInfo> get aiSessions =>
      List<AiSessionInfo>.unmodifiable(_aiSessions);
  String? get aiSessionsNote => _aiSessionsNote;
  bool get nightDimEnabled => _nightDimEnabled;
  String? get serverVersion => _serverVersion;
  String? get authErrorMessage => _authErrorMessage;
  String? get lastErrorMessage => _lastErrorMessage;
  int get reconnectAttempt => _reconnectAttempt;
  Duration? get nextReconnectDelay => _nextReconnectDelay;

  /// Returns the current visual state for the button with [actionId].
  ActionButtonVisualState buttonStateFor(String actionId) {
    return _buttonStates[actionId] ?? ActionButtonVisualState.idle;
  }

  /// Loads persisted settings (connection & night dim preference) and connects
  /// automatically if connection config is valid.
  Future<void> initialize() async {
    if (_disposed) {
      return;
    }
    try {
      final storedNightDim = await _settingsStorage.loadNightDimEnabled();
      if (_disposed) {
        return;
      }
      _nightDimEnabled = storedNightDim;
      if (storedNightDim) {
        await _deviceControlService?.setNightDim(true);
      }
    } catch (_) {
      // Keep default bright mode if reading night dim preference fails.
    }

    try {
      final loaded = await _settingsStorage.load();
      if (_disposed) {
        return;
      }
      _config = loaded;
      _initialized = true;
      _notifySafely();
      if (loaded != null && loaded.isValid) {
        connect();
      }
    } catch (error) {
      if (_disposed) {
        return;
      }
      _initialized = true;
      _lastErrorMessage = '讀取設定失敗：$error';
      _notifySafely();
    }
  }

  /// Toggles Night Dim mode, applies native window brightness via
  /// [DeviceControlService], and persists the preference.
  Future<void> setNightDimEnabled(
    bool enabled, {
    bool persist = true,
  }) async {
    if (_disposed) {
      return;
    }
    _nightDimEnabled = enabled;
    _notifySafely();
    await _deviceControlService?.setNightDim(enabled);
    if (persist && !_disposed) {
      await _settingsStorage.saveNightDimEnabled(enabled);
    }
  }

  /// Saves (by default) and applies a new [ConnectionConfig], then immediately
  /// reconnects with a clean retry state.
  Future<void> updateConfig(
    ConnectionConfig newConfig, {
    bool persist = true,
  }) async {
    if (_disposed) {
      return;
    }
    if (persist) {
      await _settingsStorage.save(newConfig);
      if (_disposed) {
        return;
      }
    }
    final endpointChanged = _config?.displayEndpoint != newConfig.displayEndpoint;
    _config = newConfig;
    _authErrorMessage = null;
    _lastErrorMessage = null;
    if (endpointChanged) {
      _buttons = const <ConsoleButton>[];
      _theme = ConsoleThemeConfig.defaults;
      _latestMetrics = null;
      _cpuHistory.clear();
      _netDownHistory.clear();
      _netUpHistory.clear();
      _aiSessions = const <AiSessionInfo>[];
      _aiSessionsNote = null;
      _clearAllButtonStates();
    }
    connect();
  }

  /// Initiates a fresh WebSocket connection using the current [config].
  void connect() {
    if (_disposed) {
      return;
    }
    final activeConfig = _config;
    if (activeConfig == null || !activeConfig.isValid) {
      _connectionState = ConsoleConnectionState.disconnected;
      _notifySafely();
      return;
    }

    _manualDisconnect = false;
    _authErrorMessage = null;
    _lastErrorMessage = null;
    _reconnectAttempt = 0;
    _nextReconnectDelay = null;
    _cancelReconnectTimer();
    _openConnection(isReconnect: false);
  }

  /// Manually retries connection (useful after `authFailed` or `disconnected`).
  void retryNow() {
    connect();
  }

  /// Intentionally disconnects and stops automatic reconnects.
  Future<void> disconnect() async {
    if (_disposed) {
      return;
    }
    _manualDisconnect = true;
    _connectionGeneration += 1;
    _cancelReconnectTimer();
    _cancelSessionTimers();
    _failPendingActions(emitFeedback: false);
    await _closeActiveSocket();
    _connectionState = ConsoleConnectionState.disconnected;
    _nextReconnectDelay = null;
    _notifySafely();
  }

  /// Sends an M1 `action` message for [actionId] if connected and not throttled.
  ///
  /// Returns `true` if a request was transmitted, `false` otherwise.
  bool triggerAction(String actionId) {
    if (_disposed) {
      return false;
    }
    if (_connectionState != ConsoleConnectionState.connected ||
        _channel == null) {
      _emitFeedback(
        ActionFeedbackEvent(
          actionId: actionId,
          ok: false,
          message: '尚未連線至電腦端，無法執行動作',
        ),
      );
      return false;
    }

    if (_buttonStates[actionId] == ActionButtonVisualState.loading) {
      return false;
    }

    if (!_actionThrottle.tryAcquire(actionId)) {
      return false;
    }

    final requestId = _requestIdGenerator();
    _cancelButtonResetTimer(actionId);
    _buttonStates[actionId] = ActionButtonVisualState.loading;
    _notifySafely();

    final timer = Timer(actionTimeout, () {
      _handleActionTimeout(requestId);
    });
    _pendingActions[requestId] = _PendingAction(
      requestId: requestId,
      actionId: actionId,
      timeoutTimer: timer,
    );

    final message = ActionMessage(requestId: requestId, actionId: actionId);
    final sent = _sendProtocolMessage(message);
    if (!sent) {
      timer.cancel();
      _pendingActions.remove(requestId);
      _actionThrottle.reset(actionId);
      _setTemporaryButtonFeedback(actionId, ok: false);
      _emitFeedback(
        ActionFeedbackEvent(
          actionId: actionId,
          ok: false,
          message: '傳送動作失敗，連線已中斷',
        ),
      );
      return false;
    }

    return true;
  }

  Future<void> _openConnection({required bool isReconnect}) async {
    if (_disposed || _manualDisconnect) {
      return;
    }
    final activeConfig = _config;
    if (activeConfig == null || !activeConfig.isValid) {
      return;
    }

    _connectionGeneration += 1;
    final generation = _connectionGeneration;

    _cancelReconnectTimer();
    _cancelSessionTimers();
    _failPendingActions(emitFeedback: false);
    await _closeActiveSocket();

    if (_disposed || generation != _connectionGeneration || _manualDisconnect) {
      return;
    }

    _connectionState = isReconnect
        ? ConsoleConnectionState.reconnecting
        : ConsoleConnectionState.connecting;
    _notifySafely();

    final Uri uri;
    try {
      uri = activeConfig.wsUri;
    } on FormatException catch (error) {
      _lastErrorMessage = error.message;
      _connectionState = ConsoleConnectionState.disconnected;
      _notifySafely();
      return;
    }

    final WebSocketChannel channel;
    try {
      channel = _channelFactory(uri);
    } catch (error) {
      _handleDisconnect(
        generation: generation,
        closeCode: null,
        reason: '無法建立 WebSocket 連線：$error',
      );
      return;
    }

    _channel = channel;

    try {
      await channel.ready;
    } catch (error) {
      if (_disposed || generation != _connectionGeneration) {
        await _closeChannelQuietly(channel);
        return;
      }
      final closeCode = channel.closeCode;
      await _closeChannelQuietly(channel);
      _handleDisconnect(
        generation: generation,
        closeCode: closeCode,
        reason: '連線失敗：$error',
      );
      return;
    }

    if (_disposed || generation != _connectionGeneration || _manualDisconnect) {
      await _closeChannelQuietly(channel);
      return;
    }

    _subscription = channel.stream.listen(
      (dynamic raw) => _handleRawMessage(raw, generation),
      onError: (Object error, StackTrace _) {
        _handleDisconnect(
          generation: generation,
          closeCode: channel.closeCode,
          reason: '連線錯誤：$error',
        );
      },
      onDone: () {
        _handleDisconnect(
          generation: generation,
          closeCode: channel.closeCode,
          reason: channel.closeReason,
        );
      },
      cancelOnError: true,
    );

    _handshakeTimer = Timer(handshakeTimeout, () {
      if (_disposed || generation != _connectionGeneration) {
        return;
      }
      _handleDisconnect(
        generation: generation,
        closeCode: null,
        reason: '握手驗證逾時',
      );
    });

    final sentHello = _sendProtocolMessage(
      HelloMessage(token: activeConfig.normalizedToken),
    );
    if (!sentHello) {
      _handleDisconnect(
        generation: generation,
        closeCode: null,
        reason: '無法傳送驗證訊息',
      );
    }
  }

  void _handleRawMessage(Object? raw, int generation) {
    if (_disposed || generation != _connectionGeneration) {
      return;
    }

    final parsed = ProtocolParser.parse(raw);
    if (parsed == null) {
      return;
    }

    switch (parsed) {
      case WelcomeMessage():
        _handleWelcome(parsed, generation);
      case ButtonsUpdatedMessage():
        _handleButtonsUpdated(parsed);
      case SystemMetrics():
        _handleMetrics(parsed);
      case AiSessionsMessage():
        _handleAiSessions(parsed);
      case ActionResultMessage():
        _handleActionResult(parsed);
      case PingMessage():
        _sendProtocolMessage(PongMessage(timestamp: parsed.timestamp));
      case PongMessage():
        _handlePong(parsed);
      case UnknownProtocolMessage():
        // Forward-compatibility: safely ignore unrecognized future types.
        break;
      case HelloMessage():
      case ActionMessage():
        break;
    }
  }

  void _handleWelcome(WelcomeMessage message, int generation) {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;

    if (!message.ok) {
      final errorText = (message.message != null && message.message!.isNotEmpty)
          ? message.message!
          : '配對 Token 驗證失敗，請至設定頁重新輸入。';
      _enterAuthFailed(errorText);
      return;
    }

    _reconnectAttempt = 0;
    _nextReconnectDelay = null;
    _authErrorMessage = null;
    _lastErrorMessage = null;
    _serverVersion = message.serverVersion;
    _buttons = message.buttons;
    _theme = message.theme ?? ConsoleThemeConfig.defaults;
    _pruneStaleButtonState(message.buttons);
    _connectionState = ConsoleConnectionState.connected;
    _startHeartbeat(generation);
    _notifySafely();
  }

  /// Applies an in-place M1.5 `buttons_updated` push without dropping the
  /// active WebSocket connection, heartbeat, or valid in-flight requests.
  void _handleButtonsUpdated(ButtonsUpdatedMessage message) {
    _buttons = message.buttons;
    if (message.theme != null) {
      _theme = message.theme!;
    }
    _pruneStaleButtonState(message.buttons);
    _notifySafely();
  }

  /// Updates live 1Hz telemetry and appends samples to the 60-sample rolling
  /// sparkline histories without interrupting buttons or heartbeat.
  void _handleMetrics(SystemMetrics metrics) {
    _latestMetrics = metrics;
    _appendRollingSample(
      _cpuHistory,
      metrics.cpuPercent.clamp(0.0, 100.0).toDouble(),
    );
    _appendRollingSample(
      _netDownHistory,
      metrics.netDownloadBps < 0 ? 0.0 : metrics.netDownloadBps,
    );
    _appendRollingSample(
      _netUpHistory,
      metrics.netUploadBps < 0 ? 0.0 : metrics.netUploadBps,
    );
    _notifySafely();
  }

  void _appendRollingSample(List<double> history, double value) {
    history.add(value);
    if (history.length > maxMetricsHistoryLength) {
      history.removeRange(0, history.length - maxMetricsHistoryLength);
    }
  }

  /// Applies a read-only Package C `ai_sessions` snapshot in place without
  /// disturbing buttons, metrics, or the active WebSocket session.
  void _handleAiSessions(AiSessionsMessage message) {
    _aiSessions = message.sessions;
    _aiSessionsNote = message.note;
    _notifySafely();
  }

  void _pruneStaleButtonState(List<ConsoleButton> activeButtons) {
    final validIds = activeButtons.map((ConsoleButton b) => b.id).toSet();

    final staleStateIds = _buttonStates.keys
        .where((String id) => !validIds.contains(id))
        .toList(growable: false);
    for (final staleId in staleStateIds) {
      _buttonStates.remove(staleId);
      _cancelButtonResetTimer(staleId);
      _actionThrottle.reset(staleId);
    }

    final staleTimerIds = _buttonFeedbackResetTimers.keys
        .where((String id) => !validIds.contains(id))
        .toList(growable: false);
    for (final staleId in staleTimerIds) {
      _cancelButtonResetTimer(staleId);
    }

    final staleRequestIds = _pendingActions.entries
        .where((MapEntry<String, _PendingAction> e) =>
            !validIds.contains(e.value.actionId))
        .map((MapEntry<String, _PendingAction> e) => e.key)
        .toList(growable: false);
    for (final requestId in staleRequestIds) {
      _pendingActions.remove(requestId)?.timeoutTimer.cancel();
    }
  }

  void _handleActionResult(ActionResultMessage result) {
    final pending = _pendingActions.remove(result.requestId);
    pending?.timeoutTimer.cancel();

    final resolvedActionId =
        result.actionId.isNotEmpty ? result.actionId : (pending?.actionId ?? '');
    if (resolvedActionId.isNotEmpty) {
      _setTemporaryButtonFeedback(resolvedActionId, ok: result.ok);
    }

    final displayMessage = result.message.trim().isNotEmpty
        ? result.message.trim()
        : (result.ok ? '已執行動作' : '動作執行失敗');

    _emitFeedback(
      ActionFeedbackEvent(
        actionId: resolvedActionId,
        ok: result.ok,
        message: displayMessage,
        errorCode: result.errorCode,
      ),
    );
  }

  void _handleActionTimeout(String requestId) {
    if (_disposed) {
      return;
    }
    final pending = _pendingActions.remove(requestId);
    if (pending == null) {
      return;
    }
    _setTemporaryButtonFeedback(pending.actionId, ok: false);
    _emitFeedback(
      ActionFeedbackEvent(
        actionId: pending.actionId,
        ok: false,
        message: '動作執行逾時，電腦端未回應',
      ),
    );
  }

  void _startHeartbeat(int generation) {
    _pingTimer?.cancel();
    _pongTimeoutTimer?.cancel();
    _awaitingPongTimestamp = null;

    _pingTimer = Timer.periodic(pingInterval, (_) {
      if (_disposed ||
          generation != _connectionGeneration ||
          _connectionState != ConsoleConnectionState.connected) {
        _pingTimer?.cancel();
        return;
      }
      if (_awaitingPongTimestamp != null) {
        return;
      }

      final timestamp = _now().millisecondsSinceEpoch;
      _awaitingPongTimestamp = timestamp;
      final sent = _sendProtocolMessage(PingMessage(timestamp: timestamp));
      if (!sent) {
        _handleDisconnect(
          generation: generation,
          closeCode: null,
          reason: '心跳傳送失敗',
        );
        return;
      }

      _pongTimeoutTimer?.cancel();
      _pongTimeoutTimer = Timer(pongTimeout, () {
        if (_disposed || generation != _connectionGeneration) {
          return;
        }
        _handleDisconnect(
          generation: generation,
          closeCode: null,
          reason: '心跳逾時（超過 ${pongTimeout.inSeconds} 秒未收到回應）',
        );
      });
    });
  }

  void _handlePong(PongMessage pong) {
    if (_awaitingPongTimestamp == null) {
      return;
    }
    if (pong.timestamp == _awaitingPongTimestamp || _pongTimeoutTimer != null) {
      _pongTimeoutTimer?.cancel();
      _pongTimeoutTimer = null;
      _awaitingPongTimestamp = null;
    }
  }

  void _handleDisconnect({
    required int generation,
    required int? closeCode,
    String? reason,
  }) {
    if (_disposed || generation != _connectionGeneration) {
      return;
    }

    // Advance generation immediately so duplicate stream callbacks are ignored.
    _connectionGeneration += 1;
    _cancelSessionTimers();
    _failPendingActions(emitFeedback: false);
    _closeActiveSocket();

    if (_manualDisconnect) {
      _connectionState = ConsoleConnectionState.disconnected;
      _notifySafely();
      return;
    }

    if (closeCode == ProtocolConstants.closeCodeUnauthorized) {
      _enterAuthFailed('配對 Token 驗證失敗（4001），請前往設定頁修正 Token 後重試。');
      return;
    }

    final delay = _reconnectPolicy.delayForAttempt(_reconnectAttempt);
    _reconnectAttempt += 1;
    _nextReconnectDelay = delay;
    _lastErrorMessage =
        (reason != null && reason.isNotEmpty) ? reason : '連線已中斷';
    _connectionState = ConsoleConnectionState.reconnecting;
    _notifySafely();

    _cancelReconnectTimer();
    _reconnectTimer = Timer(delay, () {
      if (_disposed || _manualDisconnect) {
        return;
      }
      _openConnection(isReconnect: true);
    });
  }

  void _enterAuthFailed(String message) {
    _connectionGeneration += 1;
    _cancelReconnectTimer();
    _cancelSessionTimers();
    _failPendingActions(emitFeedback: false);
    _closeActiveSocket();

    _authErrorMessage = message;
    _lastErrorMessage = message;
    _nextReconnectDelay = null;
    _connectionState = ConsoleConnectionState.authFailed;
    _notifySafely();
  }

  bool _sendProtocolMessage(ProtocolMessage message) {
    final channel = _channel;
    if (channel == null) {
      return false;
    }
    try {
      channel.sink.add(message.toJsonString());
      return true;
    } catch (_) {
      return false;
    }
  }

  void _setTemporaryButtonFeedback(String actionId, {required bool ok}) {
    _cancelButtonResetTimer(actionId);
    _buttonStates[actionId] =
        ok ? ActionButtonVisualState.success : ActionButtonVisualState.failure;
    _notifySafely();

    _buttonFeedbackResetTimers[actionId] = Timer(buttonFeedbackDuration, () {
      _buttonFeedbackResetTimers.remove(actionId);
      if (_disposed) {
        return;
      }
      if (_buttonStates[actionId] != ActionButtonVisualState.loading) {
        _buttonStates[actionId] = ActionButtonVisualState.idle;
        _notifySafely();
      }
    });
  }

  void _failPendingActions({required bool emitFeedback}) {
    if (_pendingActions.isEmpty) {
      return;
    }
    final pendingList = _pendingActions.values.toList(growable: false);
    _pendingActions.clear();
    for (final pending in pendingList) {
      pending.timeoutTimer.cancel();
      _buttonStates[pending.actionId] = ActionButtonVisualState.idle;
      if (emitFeedback) {
        _emitFeedback(
          ActionFeedbackEvent(
            actionId: pending.actionId,
            ok: false,
            message: '連線中斷，動作未完成',
          ),
        );
      }
    }
  }

  void _cancelButtonResetTimer(String actionId) {
    _buttonFeedbackResetTimers.remove(actionId)?.cancel();
  }

  void _clearAllButtonStates() {
    for (final timer in _buttonFeedbackResetTimers.values) {
      timer.cancel();
    }
    _buttonFeedbackResetTimers.clear();
    _buttonStates.clear();
  }

  void _cancelReconnectTimer() {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
  }

  void _cancelSessionTimers() {
    _handshakeTimer?.cancel();
    _handshakeTimer = null;
    _pingTimer?.cancel();
    _pingTimer = null;
    _pongTimeoutTimer?.cancel();
    _pongTimeoutTimer = null;
    _awaitingPongTimestamp = null;
  }

  Future<void> _closeActiveSocket() async {
    final sub = _subscription;
    _subscription = null;
    final channel = _channel;
    _channel = null;

    if (sub != null) {
      try {
        await sub.cancel();
      } catch (_) {
        // Ignore stream cancellation errors during teardown.
      }
    }
    if (channel != null) {
      await _closeChannelQuietly(channel);
    }
  }

  Future<void> _closeChannelQuietly(WebSocketChannel channel) async {
    try {
      await channel.sink.close(ws_status.normalClosure);
    } catch (_) {
      // Ignore already-closed sink errors.
    }
  }

  void _emitFeedback(ActionFeedbackEvent event) {
    if (!_disposed && !_feedbackController.isClosed) {
      _feedbackController.add(event);
    }
  }

  void _notifySafely() {
    if (!_disposed) {
      notifyListeners();
    }
  }

  @override
  void dispose() {
    _disposed = true;
    _connectionGeneration += 1;
    _cancelReconnectTimer();
    _cancelSessionTimers();
    _failPendingActions(emitFeedback: false);
    _clearAllButtonStates();
    _closeActiveSocket();
    _feedbackController.close();
    super.dispose();
  }
}
