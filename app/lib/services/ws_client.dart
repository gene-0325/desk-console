import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:uuid/uuid.dart';
import 'package:web_socket_channel/status.dart' as ws_status;
import 'package:web_socket_channel/web_socket_channel.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/action_throttle.dart';
import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/icon_cache_service.dart';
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

/// Lifecycle state of an active Stage A approval notification card.
enum ApprovalItemStatus {
  pending,
  sending,
  forwarding,
  resolved,
  unknownResult,
}

/// Immutable queue item representing an active Protocol v0.9 `approval_request`
/// and its client-side hash/completeness verification, countdown, and two-phase
/// allow/deny state.
@immutable
class ApprovalQueueItem {
  const ApprovalQueueItem({
    required this.request,
    this.status = ApprovalItemStatus.pending,
    this.pendingRequestId,
    this.pendingDecision,
    this.outcome,
    this.statusMessage,
    this.resolvedAt,
    this.expiredLocally = false,
    this.initialTtl,
    this.displayedAt,
  });

  static const Duration amberWarningThreshold = Duration(seconds: 15);
  static const Duration warningThreshold = Duration(seconds: 10);
  static const Duration denyLockThreshold = Duration(seconds: 3);

  final ApprovalRequestMessage request;
  final ApprovalItemStatus status;
  final String? pendingRequestId;
  final String? pendingDecision;
  final String? outcome;
  final String? statusMessage;
  final DateTime? resolvedAt;
  final bool expiredLocally;
  final Duration? initialTtl;
  final DateTime? displayedAt;

  String get approvalRef => request.approvalRef;
  bool get hashValid => request.hashValid;
  bool get localCompletenessOk => request.localCompletenessOk;
  String? get localCompletenessFailureReason =>
      request.localCompletenessFailureReason;
  bool get effectiveContentComplete => request.effectiveContentComplete;
  bool get canAllow => request.canAllow;
  bool get isPending => status == ApprovalItemStatus.pending;
  bool get isSending => status == ApprovalItemStatus.sending;
  bool get isForwarding => status == ApprovalItemStatus.forwarding;
  bool get isResolved => status == ApprovalItemStatus.resolved;
  bool get isUnknownResult => status == ApprovalItemStatus.unknownResult;

  /// Full initial TTL preserved when the item entered the queue
  /// (`expiresAt - serverNow`, clamped to `>= Duration.zero`).
  Duration get effectiveInitialTtl {
    final ttl = initialTtl ?? request.initialTtl;
    return ttl.isNegative ? Duration.zero : ttl;
  }

  /// Remaining time at local [now]. While queued (`displayedAt == null`),
  /// returns the full preserved [effectiveInitialTtl] without deducting queue
  /// wait time; once displayed at index 0, counts down from [displayedAt].
  Duration remainingAt(DateTime now) {
    final ttl = effectiveInitialTtl;
    final anchor = displayedAt;
    if (anchor == null) {
      return ttl;
    }
    final elapsed = now.difference(anchor);
    final effectiveElapsed = elapsed.isNegative ? Duration.zero : elapsed;
    final remaining = ttl - effectiveElapsed;
    return remaining.isNegative ? Duration.zero : remaining;
  }

  int remainingSecondsAt(DateTime now) {
    final ms = remainingAt(now).inMilliseconds;
    if (ms <= 0) {
      return 0;
    }
    return (ms + 999) ~/ 1000;
  }

  bool isExpiredAt(DateTime now) {
    if (status == ApprovalItemStatus.forwarding) {
      return false;
    }
    if (status == ApprovalItemStatus.resolved) {
      return outcome == ApprovalOutcome.expired || expiredLocally;
    }
    if (displayedAt == null) {
      return expiredLocally || outcome == ApprovalOutcome.expired;
    }
    return expiredLocally ||
        outcome == ApprovalOutcome.expired ||
        remainingAt(now) <= Duration.zero;
  }

  bool isNearExpiryLockedAt(DateTime now) {
    if (status == ApprovalItemStatus.forwarding || displayedAt == null) {
      return false;
    }
    return remainingAt(now) <= denyLockThreshold;
  }

  /// Deny button is enabled ONLY when connected, hash verification passed,
  /// item is pending, not expired, strictly > 3s remaining, and server permits
  /// `"deny"`.
  bool canDeny({
    required bool isConnected,
    required DateTime now,
  }) {
    if (!isConnected || !hashValid || status != ApprovalItemStatus.pending) {
      return false;
    }
    if (isExpiredAt(now) || isNearExpiryLockedAt(now)) {
      return false;
    }
    return request.allowedActions.contains(ApprovalDecisionMessage.decisionDeny);
  }

  /// Phase B (Plan B2) remote Allow is enabled ONLY when connected, hash
  /// verification passed, dual-end completeness & kind eligibility ([canAllow])
  /// passed, item is pending, not expired, and strictly > 3s remaining.
  bool canAllowNow({
    required bool isConnected,
    required DateTime now,
  }) {
    if (!isConnected ||
        !hashValid ||
        !canAllow ||
        status != ApprovalItemStatus.pending) {
      return false;
    }
    if (isExpiredAt(now) || isNearExpiryLockedAt(now)) {
      return false;
    }
    return true;
  }

  /// Safe local dismiss is shown whenever the card is locked (forwarding,
  /// expired, <= 3s lock, allowed, denied, already_resolved, delivery_failed,
  /// disconnected, timeout/unknown, or hashValid == false) and not currently
  /// awaiting the initial 5s send ack.
  bool canDismiss({
    required bool isConnected,
    required DateTime now,
  }) {
    return !isSending &&
        !canDeny(isConnected: isConnected, now: now) &&
        !canAllowNow(isConnected: isConnected, now: now);
  }

  ApprovalQueueItem copyWith({
    ApprovalRequestMessage? request,
    ApprovalItemStatus? status,
    String? pendingRequestId,
    bool clearPendingRequestId = false,
    String? pendingDecision,
    bool clearPendingDecision = false,
    String? outcome,
    bool clearOutcome = false,
    String? statusMessage,
    bool clearStatusMessage = false,
    DateTime? resolvedAt,
    bool? expiredLocally,
    Duration? initialTtl,
    DateTime? displayedAt,
  }) {
    return ApprovalQueueItem(
      request: request ?? this.request,
      status: status ?? this.status,
      pendingRequestId: clearPendingRequestId
          ? null
          : (pendingRequestId ?? this.pendingRequestId),
      pendingDecision: clearPendingDecision
          ? null
          : (pendingDecision ?? this.pendingDecision),
      outcome: clearOutcome ? null : (outcome ?? this.outcome),
      statusMessage: clearStatusMessage
          ? null
          : (statusMessage ?? this.statusMessage),
      resolvedAt: resolvedAt ?? this.resolvedAt,
      expiredLocally: expiredLocally ?? this.expiredLocally,
      initialTtl: initialTtl ?? this.initialTtl,
      displayedAt: displayedAt ?? this.displayedAt,
    );
  }

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is ApprovalQueueItem &&
        other.request == request &&
        other.status == status &&
        other.pendingRequestId == pendingRequestId &&
        other.pendingDecision == pendingDecision &&
        other.outcome == outcome &&
        other.statusMessage == statusMessage &&
        other.resolvedAt == resolvedAt &&
        other.expiredLocally == expiredLocally &&
        other.initialTtl == initialTtl &&
        other.displayedAt == displayedAt;
  }

  @override
  int get hashCode => Object.hash(
        request,
        status,
        pendingRequestId,
        pendingDecision,
        outcome,
        statusMessage,
        resolvedAt,
        expiredLocally,
        initialTtl,
        displayedAt,
      );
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
/// failure handling, M1 quick-launch action dispatch + feedback, and
/// Protocol v0.8 Stage A approval notifications (deny-only, fail-closed).
class DeskConsoleController extends ChangeNotifier {
  DeskConsoleController({
    required SettingsStorage settingsStorage,
    DeviceControlService? deviceControlService,
    IconCacheService? iconCacheService,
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
    this.agyRefreshTimeout = const Duration(seconds: 12),
    this.agyCooldownTickInterval = const Duration(seconds: 1),
    this.approvalDecisionTimeout = const Duration(seconds: 5),
    this.approvalForwardTimeout = const Duration(seconds: 60),
    this.approvalDeniedAutoDismissDelay =
        const Duration(milliseconds: 1500),
    this.approvalAlreadyResolvedAutoDismissDelay =
        const Duration(milliseconds: 600),
    this.approvalFailureAutoDismissDelay =
        const Duration(milliseconds: 2000),
    this.approvalExpiredAutoDismissDelay =
        const Duration(milliseconds: 3000),
    this.approvalTickInterval = const Duration(seconds: 1),
  })  : _settingsStorage = settingsStorage,
        _deviceControlService = deviceControlService,
        _iconCacheService = iconCacheService ?? IconCacheService(),
        _channelFactory = channelFactory ?? WebSocketChannel.connect,
        _reconnectPolicy = reconnectPolicy,
        _actionThrottle = actionThrottle ?? ActionThrottle(now: now),
        _requestIdGenerator = requestIdGenerator ?? _defaultUuid.v4,
        _now = now ?? DateTime.now;

  static const Uuid _defaultUuid = Uuid();
  static const int maxMetricsHistoryLength = 60;
  static const int defaultAgyRefreshCooldownSeconds = 30;

  final SettingsStorage _settingsStorage;
  final DeviceControlService? _deviceControlService;
  final IconCacheService _iconCacheService;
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
  final Duration agyRefreshTimeout;
  final Duration agyCooldownTickInterval;
  final Duration approvalDecisionTimeout;
  final Duration approvalForwardTimeout;
  final Duration approvalDeniedAutoDismissDelay;
  final Duration approvalAlreadyResolvedAutoDismissDelay;
  final Duration approvalFailureAutoDismissDelay;
  final Duration approvalExpiredAutoDismissDelay;
  final Duration approvalTickInterval;

  final StreamController<ActionFeedbackEvent> _feedbackController =
      StreamController<ActionFeedbackEvent>.broadcast();

  final Map<String, _PendingAction> _pendingActions = <String, _PendingAction>{};
  final Map<String, ActionButtonVisualState> _buttonStates =
      <String, ActionButtonVisualState>{};
  final Map<String, Timer> _buttonFeedbackResetTimers = <String, Timer>{};
  final List<ApprovalQueueItem> _approvalQueue = <ApprovalQueueItem>[];
  final Set<String> _displayedApprovalRefs = <String>{};
  final Map<String, Timer> _approvalDecisionTimers = <String, Timer>{};
  final Map<String, Timer> _approvalForwardTimers = <String, Timer>{};
  final Map<String, Timer> _approvalAutoDismissTimers = <String, Timer>{};
  Timer? _approvalTickTimer;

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
  AgyUsageMessage? _agyUsage;
  bool _agyUsageRefreshing = false;
  String? _pendingAgyRefreshRequestId;
  Timer? _agyRefreshTimeoutTimer;
  int _agyCooldownRemainingSeconds = 0;
  Timer? _agyCooldownTimer;
  String? _agyRefreshErrorMessage;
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

  /// Dual-layer cache service for Protocol v0.7 custom button icon images.
  IconCacheService get iconCacheService => _iconCacheService;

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
  AgyUsageMessage? get agyUsage => _agyUsage;
  bool get isAgyUsageRefreshing => _agyUsageRefreshing;
  int get agyCooldownRemainingSeconds => _agyCooldownRemainingSeconds;
  bool get isAgyRefreshOnCooldown => _agyCooldownRemainingSeconds > 0;
  String? get agyRefreshErrorMessage => _agyRefreshErrorMessage;
  bool get nightDimEnabled => _nightDimEnabled;

  /// Night dim overlay is suspended whenever an active approval overlay is
  /// displayed so approval content remains crisp and legible (§13.7).
  bool get effectiveNightDimEnabled => _nightDimEnabled && !hasActiveApproval;

  /// Ordered active Stage A approval queue (deduplicated by `approvalRef`).
  List<ApprovalQueueItem> get approvalQueue =>
      List<ApprovalQueueItem>.unmodifiable(_approvalQueue);

  /// Head approval request currently displayed in the full-screen overlay.
  ApprovalQueueItem? get activeApproval =>
      _approvalQueue.isNotEmpty ? _approvalQueue.first : null;

  bool get hasActiveApproval => _approvalQueue.isNotEmpty;

  /// Current local clock reading (injectable for deterministic tests).
  DateTime currentNow() => _now();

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
    await _deviceControlService?.setNightDim(enabled && !hasActiveApproval);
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
      _agyUsage = null;
      _agyRefreshErrorMessage = null;
      _cancelPendingAgyRefresh();
      _syncAgyCooldown(0);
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
    _cancelPendingAgyRefresh();
    _handleApprovalsOnDisconnect();
    await _closeActiveSocket();
    _connectionState = ConsoleConnectionState.disconnected;
    _nextReconnectDelay = null;
    _notifySafely();
  }

  /// Sends a deny `approval_decision` for [approvalRef].
  ///
  /// Strictly enforces client-side preconditions: connected, `hashValid == true`,
  /// pending status, not expired, and remaining time > 3s. Transitions item to
  /// `sending` (preventing double-tap) and starts a 5s unknown-outcome timeout.
  ///
  /// Returns `true` if the deny decision frame was transmitted over WebSocket.
  bool denyApproval(
    String approvalRef, {
    String reason = ApprovalDecisionMessage.defaultDenyReason,
  }) {
    if (_disposed) {
      return false;
    }
    if (!isConnected || _channel == null) {
      return false;
    }

    final index = _indexOfApproval(approvalRef);
    if (index < 0) {
      return false;
    }
    final item = _approvalQueue[index];
    final now = _now();
    if (!item.canDeny(isConnected: isConnected, now: now)) {
      return false;
    }

    final requestId = _requestIdGenerator();
    _approvalQueue[index] = item.copyWith(
      status: ApprovalItemStatus.sending,
      pendingRequestId: requestId,
      pendingDecision: ApprovalDecisionMessage.decisionDeny,
      statusMessage: '正在傳送拒絕決定...',
    );

    _approvalDecisionTimers.remove(approvalRef)?.cancel();
    _approvalForwardTimers.remove(approvalRef)?.cancel();
    _approvalDecisionTimers[approvalRef] = Timer(approvalDecisionTimeout, () {
      _handleApprovalDecisionTimeout(approvalRef, requestId);
    });
    _syncApprovalTicker();
    _notifySafely();

    final sent = _sendProtocolMessage(
      ApprovalDecisionMessage(
        requestId: requestId,
        approvalRef: approvalRef,
        contentSha256: item.request.contentSha256,
        decision: ApprovalDecisionMessage.decisionDeny,
        reason: reason,
      ),
    );
    if (!sent) {
      _approvalDecisionTimers.remove(approvalRef)?.cancel();
      final currentIdx = _indexOfApproval(approvalRef);
      if (currentIdx >= 0) {
        _approvalQueue[currentIdx] = _approvalQueue[currentIdx].copyWith(
          status: ApprovalItemStatus.unknownResult,
          clearPendingRequestId: true,
          clearOutcome: true,
          statusMessage: '結果不明，請至電腦確認',
        );
        if (currentIdx == 0) {
          _scheduleApprovalAutoDismiss(
            approvalRef,
            approvalFailureAutoDismissDelay,
          );
        }
      }
      _syncApprovalTicker();
      _notifySafely();
      return false;
    }

    return true;
  }

  /// Sends a Phase B (Plan B2) conditional remote allow `approval_decision`
  /// for [approvalRef].
  ///
  /// Strictly enforces client-side preconditions: connected, pending status,
  /// `hashValid == true`, `canAllow == true` (`allowedActions.contains('allow')`,
  /// `effectiveContentComplete`, kind in `{command, file_edit}`), not expired,
  /// and strictly > 3s remaining.
  ///
  /// Returns `true` if the allow decision frame was transmitted over WebSocket.
  bool allowApproval(
    String approvalRef, {
    String reason = ApprovalDecisionMessage.defaultAllowReason,
  }) {
    if (_disposed) {
      return false;
    }
    if (!isConnected || _channel == null) {
      return false;
    }

    final index = _indexOfApproval(approvalRef);
    if (index < 0) {
      return false;
    }
    final item = _approvalQueue[index];
    final now = _now();
    if (!item.canAllowNow(isConnected: isConnected, now: now)) {
      return false;
    }

    final requestId = _requestIdGenerator();
    _approvalQueue[index] = item.copyWith(
      status: ApprovalItemStatus.sending,
      pendingRequestId: requestId,
      pendingDecision: ApprovalDecisionMessage.decisionAllow,
      statusMessage: '正在傳送允許決定...',
    );

    _approvalDecisionTimers.remove(approvalRef)?.cancel();
    _approvalForwardTimers.remove(approvalRef)?.cancel();
    _approvalDecisionTimers[approvalRef] = Timer(approvalDecisionTimeout, () {
      _handleApprovalDecisionTimeout(approvalRef, requestId);
    });
    _syncApprovalTicker();
    _notifySafely();

    final sent = _sendProtocolMessage(
      ApprovalDecisionMessage(
        requestId: requestId,
        approvalRef: approvalRef,
        contentSha256: item.request.contentSha256,
        decision: ApprovalDecisionMessage.decisionAllow,
        reason: reason,
      ),
    );
    if (!sent) {
      _approvalDecisionTimers.remove(approvalRef)?.cancel();
      final currentIdx = _indexOfApproval(approvalRef);
      if (currentIdx >= 0) {
        _approvalQueue[currentIdx] = _approvalQueue[currentIdx].copyWith(
          status: ApprovalItemStatus.unknownResult,
          clearPendingRequestId: true,
          clearOutcome: true,
          statusMessage: '結果不明，請至電腦確認',
        );
        if (currentIdx == 0) {
          _scheduleApprovalAutoDismiss(
            approvalRef,
            approvalFailureAutoDismissDelay,
          );
        }
      }
      _syncApprovalTicker();
      _notifySafely();
      return false;
    }

    return true;
  }

  /// Safely dismisses [approvalRef] from the local queue without ever sending
  /// any approval/allow message to the server.
  bool dismissApproval(String approvalRef) {
    if (_disposed) {
      return false;
    }
    final index = _indexOfApproval(approvalRef);
    if (index < 0) {
      return false;
    }
    final wasActive = _approvalQueue.isNotEmpty;
    _approvalQueue.removeAt(index);
    _approvalDecisionTimers.remove(approvalRef)?.cancel();
    _approvalForwardTimers.remove(approvalRef)?.cancel();
    _approvalAutoDismissTimers.remove(approvalRef)?.cancel();
    _displayedApprovalRefs.remove(approvalRef);
    _activateHeadApprovalIfNeeded();
    _syncApprovalTicker();
    _syncNativeNightDimForApprovalChange(wasActive: wasActive);
    _notifySafely();
    return true;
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

    if (_buttons.any(
      (ConsoleButton b) => b.id == actionId && b.isFolder,
    )) {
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

  /// Sends a Protocol v0.5 `refresh_agy_usage` request to bypass the server
  /// 3-minute cache if connected, not already refreshing, and not on cooldown.
  ///
  /// Returns `true` if the request was sent over WebSocket, `false` otherwise.
  bool refreshAgyUsage() {
    if (_disposed) {
      return false;
    }
    if (_connectionState != ConsoleConnectionState.connected ||
        _channel == null) {
      _agyRefreshErrorMessage = '尚未連線至電腦端，無法重新整理額度';
      _notifySafely();
      return false;
    }
    if (_agyUsageRefreshing || _agyCooldownRemainingSeconds > 0) {
      return false;
    }

    final requestId = _requestIdGenerator();
    _agyUsageRefreshing = true;
    _pendingAgyRefreshRequestId = requestId;
    _agyRefreshErrorMessage = null;
    _agyRefreshTimeoutTimer?.cancel();
    _agyRefreshTimeoutTimer = Timer(agyRefreshTimeout, () {
      _handleAgyRefreshTimeout(requestId);
    });
    _notifySafely();

    final sent = _sendProtocolMessage(
      RefreshAgyUsageMessage(requestId: requestId),
    );
    if (!sent) {
      _cancelPendingAgyRefresh();
      _agyRefreshErrorMessage = '傳送重整請求失敗，連線已中斷';
      _notifySafely();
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
    _cancelPendingAgyRefresh();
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

    final parsed = ProtocolParser.parse(raw, now: _now);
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
      case AgyUsageMessage():
        _handleAgyUsage(parsed);
      case AgyUsageRefreshResultMessage():
        _handleAgyUsageRefreshResult(parsed);
      case ApprovalRequestMessage():
        _handleApprovalRequest(parsed);
      case ApprovalResultMessage():
        _handleApprovalResult(parsed);
      case ApprovalResolvedMessage():
        _handleApprovalResolved(parsed);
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
      case RefreshAgyUsageMessage():
      case ApprovalDisplayedMessage():
      case ApprovalDecisionMessage():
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
    _reconcileApprovalsOnWelcome(message.pendingApprovalRefs);
    _connectionState = ConsoleConnectionState.connected;
    _activateHeadApprovalIfNeeded();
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

  /// Applies a Protocol v0.5 `agy_usage` push in place, defensively preserving
  /// cached groups/fetchedAt when `stale: true` arrives without groups, and
  /// synchronizing any active server cooldown.
  void _handleAgyUsage(AgyUsageMessage message) {
    final previous = _agyUsage;
    if (!message.ok &&
        message.stale &&
        message.groups.isEmpty &&
        previous != null &&
        previous.groups.isNotEmpty) {
      _agyUsage = message.copyWith(
        groups: previous.groups,
        fetchedAt: message.fetchedAt ?? previous.fetchedAt,
      );
    } else {
      _agyUsage = message;
    }

    if (message.ok) {
      _agyRefreshErrorMessage = null;
    }
    if (message.cooldownRemainingSeconds > 0) {
      _syncAgyCooldown(message.cooldownRemainingSeconds);
    }
    _notifySafely();
  }

  /// Handles `agy_usage_refresh_result` acknowledgement from the server,
  /// clearing the in-flight indicator, syncing cooldown, and surfacing any
  /// refresh/cooldown error message.
  void _handleAgyUsageRefreshResult(AgyUsageRefreshResultMessage result) {
    final matchesPending = _pendingAgyRefreshRequestId == null ||
        result.requestId.isEmpty ||
        result.requestId == _pendingAgyRefreshRequestId;
    if (matchesPending) {
      _cancelPendingAgyRefresh();
    }

    if (result.cooldownRemainingSeconds > 0) {
      _syncAgyCooldown(result.cooldownRemainingSeconds);
    } else if (result.ok) {
      _syncAgyCooldown(defaultAgyRefreshCooldownSeconds);
    } else {
      _syncAgyCooldown(0);
    }

    if (result.ok) {
      _agyRefreshErrorMessage = null;
    } else {
      final trimmed = result.message.trim();
      if (trimmed.isNotEmpty) {
        _agyRefreshErrorMessage = trimmed;
      } else if (result.errorCode == ProtocolErrorCode.cooldown) {
        _agyRefreshErrorMessage = '重新整理冷卻中，請稍後再試';
      } else {
        _agyRefreshErrorMessage = '重新整理 Antigravity 額度失敗';
      }
    }

    _notifySafely();
  }

  void _handleAgyRefreshTimeout(String requestId) {
    if (_disposed || _pendingAgyRefreshRequestId != requestId) {
      return;
    }
    _cancelPendingAgyRefresh();
    _agyRefreshErrorMessage = '重新整理額度逾時，電腦端未回應';
    _notifySafely();
  }

  void _syncAgyCooldown(int seconds) {
    final clamped = seconds < 0 ? 0 : seconds;
    _agyCooldownTimer?.cancel();
    _agyCooldownTimer = null;

    _agyCooldownRemainingSeconds = clamped;
    if (clamped == 0) {
      return;
    }

    _agyCooldownTimer = Timer.periodic(agyCooldownTickInterval, (_) {
      if (_disposed) {
        _agyCooldownTimer?.cancel();
        _agyCooldownTimer = null;
        return;
      }
      if (_agyCooldownRemainingSeconds <= 1) {
        _agyCooldownRemainingSeconds = 0;
        _agyCooldownTimer?.cancel();
        _agyCooldownTimer = null;
      } else {
        _agyCooldownRemainingSeconds -= 1;
      }
      _notifySafely();
    });
  }

  void _cancelPendingAgyRefresh() {
    _agyRefreshTimeoutTimer?.cancel();
    _agyRefreshTimeoutTimer = null;
    _pendingAgyRefreshRequestId = null;
    _agyUsageRefreshing = false;
  }

  void _pruneStaleButtonState(List<ConsoleButton> activeButtons) {
    final validIds = <String>{};
    for (final button in activeButtons) {
      if (button.isFolder) {
        for (final child in button.children) {
          if (!child.isFolder) {
            validIds.add(child.id);
          }
        }
      } else {
        validIds.add(button.id);
      }
    }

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
    _cancelPendingAgyRefresh();
    _handleApprovalsOnDisconnect();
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
    _cancelPendingAgyRefresh();
    _handleApprovalsOnDisconnect();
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

  int _indexOfApproval(String approvalRef) {
    for (var i = 0; i < _approvalQueue.length; i++) {
      if (_approvalQueue[i].approvalRef == approvalRef) {
        return i;
      }
    }
    return -1;
  }

  void _handleApprovalRequest(ApprovalRequestMessage message) {
    // Deduplicate by approvalRef to avoid duplicate cards on re-broadcast.
    if (_indexOfApproval(message.approvalRef) >= 0) {
      return;
    }

    final wasActive = _approvalQueue.isNotEmpty;
    final item = ApprovalQueueItem(
      request: message,
      status: ApprovalItemStatus.pending,
      initialTtl: message.initialTtl,
    );

    _approvalQueue.add(item);
    _activateHeadApprovalIfNeeded();
    _syncApprovalTicker();
    _syncNativeNightDimForApprovalChange(wasActive: wasActive);
    _notifySafely();
  }

  /// Promotes the current head (index 0) approval item into the active
  /// foreground state: anchors its countdown to `now + initialTtl` on first
  /// display (so queued items never lose TTL while waiting) and sends
  /// `approval_displayed` over WebSocket at most once per `approval_ref`.
  void _activateHeadApprovalIfNeeded() {
    if (_disposed || _approvalQueue.isEmpty) {
      return;
    }
    var head = _approvalQueue.first;
    final now = _now();
    if (head.displayedAt == null) {
      final alreadyExpired = head.effectiveInitialTtl <= Duration.zero;
      if (head.isPending && alreadyExpired && head.hashValid) {
        head = head.copyWith(
          status: ApprovalItemStatus.resolved,
          outcome: ApprovalOutcome.expired,
          statusMessage: '已逾時失效，請於電腦處理',
          resolvedAt: now.toUtc(),
          expiredLocally: true,
          displayedAt: now,
        );
        _approvalQueue[0] = head;
        _scheduleApprovalAutoDismiss(
          head.approvalRef,
          approvalExpiredAutoDismissDelay,
        );
      } else {
        head = head.copyWith(displayedAt: now);
        _approvalQueue[0] = head;
        if (head.isResolved) {
          final delay = _autoDismissDelayForOutcome(head.outcome);
          if (delay != null) {
            _scheduleApprovalAutoDismiss(head.approvalRef, delay);
          }
        }
      }
    }

    if (isConnected &&
        !head.isResolved &&
        !_displayedApprovalRefs.contains(head.approvalRef)) {
      final sent = _sendProtocolMessage(
        ApprovalDisplayedMessage(approvalRef: head.approvalRef),
      );
      if (sent) {
        _displayedApprovalRefs.add(head.approvalRef);
      }
    }
  }

  void _reconcileApprovalsOnWelcome(List<String>? pendingApprovalRefs) {
    if (pendingApprovalRefs == null || _approvalQueue.isEmpty) {
      return;
    }
    final activeRefs = pendingApprovalRefs.toSet();
    final nowUtc = _now().toUtc();
    for (var i = 0; i < _approvalQueue.length; i++) {
      final item = _approvalQueue[i];
      if (_isCountdownActiveStatus(item.status) &&
          !activeRefs.contains(item.approvalRef)) {
        _approvalDecisionTimers.remove(item.approvalRef)?.cancel();
        _approvalForwardTimers.remove(item.approvalRef)?.cancel();
        _approvalQueue[i] = item.copyWith(
          status: ApprovalItemStatus.resolved,
          clearPendingRequestId: true,
          outcome: ApprovalOutcome.alreadyResolved,
          statusMessage: '斷線期間狀態已變更，請至電腦確認',
          resolvedAt: nowUtc,
        );
      }
    }
    _syncApprovalTicker();
  }

  void _handleApprovalResult(ApprovalResultMessage result) {
    var index = _indexOfApproval(result.approvalRef);
    if (index < 0 && result.requestId.isNotEmpty) {
      for (var i = 0; i < _approvalQueue.length; i++) {
        if (_approvalQueue[i].pendingRequestId == result.requestId) {
          index = i;
          break;
        }
      }
    }
    if (index < 0) {
      return;
    }

    final item = _approvalQueue[index];
    final ref = item.approvalRef;
    _approvalDecisionTimers.remove(ref)?.cancel();
    _approvalForwardTimers.remove(ref)?.cancel();

    final now = _now();
    // Phase 1 ack: backend accepted deny or allow and forwarded to PC
    // coordinator (extending server-side grace to 60s).
    // Never expire locally against the pre-extension expiresAt once accepted.
    if (result.ok &&
        (result.outcome == ApprovalOutcome.denyRequested ||
            result.outcome == ApprovalOutcome.allowRequested)) {
      if (item.isResolved && !item.expiredLocally) {
        return;
      }
      final isAllowPhase = result.outcome == ApprovalOutcome.allowRequested;
      _approvalAutoDismissTimers.remove(ref)?.cancel();
      _approvalQueue[index] = item.copyWith(
        status: ApprovalItemStatus.forwarding,
        clearPendingRequestId: true,
        pendingDecision: isAllowPhase
            ? ApprovalDecisionMessage.decisionAllow
            : ApprovalDecisionMessage.decisionDeny,
        outcome: result.outcome,
        statusMessage: isAllowPhase
            ? '已送出，等待電腦端執行允許…'
            : '已送出，等待電腦端執行拒絕…',
        expiredLocally: false,
      );
      _approvalForwardTimers[ref] = Timer(approvalForwardTimeout, () {
        _handleApprovalForwardTimeout(ref);
      });
      _syncApprovalTicker();
      _notifySafely();
      return;
    }

    // Fail-closed: if ok == false, NEVER enter forwarding or display success
    // even if outcome is unexpected or malformed.
    final effectiveOutcome = !result.ok &&
            (result.outcome == ApprovalOutcome.denied ||
                result.outcome == ApprovalOutcome.denyRequested ||
                result.outcome == ApprovalOutcome.allowed ||
                result.outcome == ApprovalOutcome.allowRequested)
        ? ApprovalOutcome.deliveryFailed
        : result.outcome;

    // Queued item (index >= 1) already handled on PC -> remove directly without
    // displaying or scheduling a timer.
    if (index >= 1 && effectiveOutcome == ApprovalOutcome.alreadyResolved) {
      _removeQueuedApprovalAt(index);
      return;
    }

    _approvalQueue[index] = item.copyWith(
      status: ApprovalItemStatus.resolved,
      clearPendingRequestId: true,
      outcome: effectiveOutcome,
      statusMessage: _resolveApprovalStatusMessage(
        outcome: effectiveOutcome,
        rawMessage: result.message,
        ok: result.ok,
        pendingDecision: item.pendingDecision,
      ),
      resolvedAt: now.toUtc(),
      expiredLocally: effectiveOutcome == ApprovalOutcome.expired
          ? true
          : item.expiredLocally,
    );
    if (index == 0) {
      final delay = _autoDismissDelayForOutcome(effectiveOutcome);
      if (delay != null) {
        _scheduleApprovalAutoDismiss(ref, delay);
      }
    }
    _syncApprovalTicker();
    _notifySafely();
  }

  void _handleApprovalResolved(ApprovalResolvedMessage message) {
    final index = _indexOfApproval(message.approvalRef);
    if (index < 0) {
      return;
    }
    if (!ApprovalOutcome.isTerminalOutcome(message.outcome)) {
      return;
    }

    // Queued item (index >= 1) already handled on PC -> remove directly without
    // ever surfacing it on the overlay or opening a timer.
    if (index >= 1 && message.outcome == ApprovalOutcome.alreadyResolved) {
      _removeQueuedApprovalAt(index);
      return;
    }

    final item = _approvalQueue[index];
    final ref = item.approvalRef;
    _approvalDecisionTimers.remove(ref)?.cancel();
    _approvalForwardTimers.remove(ref)?.cancel();

    _approvalQueue[index] = item.copyWith(
      status: ApprovalItemStatus.resolved,
      clearPendingRequestId: true,
      outcome: message.outcome,
      statusMessage: _resolveApprovalStatusMessage(
        outcome: message.outcome,
        rawMessage: message.message,
        pendingDecision: item.pendingDecision,
      ),
      resolvedAt: message.resolvedAt ?? _now().toUtc(),
      expiredLocally: message.outcome == ApprovalOutcome.expired
          ? true
          : item.expiredLocally,
    );
    if (index == 0) {
      final delay = _autoDismissDelayForOutcome(message.outcome);
      if (delay != null) {
        _scheduleApprovalAutoDismiss(ref, delay);
      }
    }
    _syncApprovalTicker();
    _notifySafely();
  }

  void _removeQueuedApprovalAt(int index) {
    final ref = _approvalQueue[index].approvalRef;
    _approvalQueue.removeAt(index);
    _approvalDecisionTimers.remove(ref)?.cancel();
    _approvalForwardTimers.remove(ref)?.cancel();
    _approvalAutoDismissTimers.remove(ref)?.cancel();
    _displayedApprovalRefs.remove(ref);
    _syncApprovalTicker();
    _notifySafely();
  }

  Duration? _autoDismissDelayForOutcome(String? outcome) {
    if (outcome == null || !ApprovalOutcome.isTerminalOutcome(outcome)) {
      return null;
    }
    return switch (outcome) {
      ApprovalOutcome.allowed ||
      ApprovalOutcome.denied =>
        approvalDeniedAutoDismissDelay,
      ApprovalOutcome.alreadyResolved =>
        approvalAlreadyResolvedAutoDismissDelay,
      ApprovalOutcome.expired => approvalExpiredAutoDismissDelay,
      _ => approvalFailureAutoDismissDelay,
    };
  }

  void _scheduleApprovalAutoDismiss(String approvalRef, Duration delay) {
    _approvalAutoDismissTimers.remove(approvalRef)?.cancel();
    if (_disposed) {
      return;
    }
    _approvalAutoDismissTimers[approvalRef] = Timer(delay, () {
      _approvalAutoDismissTimers.remove(approvalRef);
      if (_disposed) {
        return;
      }
      dismissApproval(approvalRef);
    });
  }

  void _handleApprovalDecisionTimeout(String approvalRef, String requestId) {
    _approvalDecisionTimers.remove(approvalRef);
    if (_disposed) {
      return;
    }
    final index = _indexOfApproval(approvalRef);
    if (index < 0) {
      return;
    }
    final item = _approvalQueue[index];
    if (item.status != ApprovalItemStatus.sending ||
        item.pendingRequestId != requestId) {
      return;
    }

    _approvalQueue[index] = item.copyWith(
      status: ApprovalItemStatus.unknownResult,
      clearPendingRequestId: true,
      clearOutcome: true,
      statusMessage: '結果不明，請至電腦確認',
    );
    if (index == 0) {
      _scheduleApprovalAutoDismiss(
        approvalRef,
        approvalFailureAutoDismissDelay,
      );
    }
    _syncApprovalTicker();
    _notifySafely();
  }

  void _handleApprovalForwardTimeout(String approvalRef) {
    _approvalForwardTimers.remove(approvalRef);
    if (_disposed) {
      return;
    }
    final index = _indexOfApproval(approvalRef);
    if (index < 0) {
      return;
    }
    final item = _approvalQueue[index];
    if (item.status != ApprovalItemStatus.forwarding) {
      return;
    }

    _approvalQueue[index] = item.copyWith(
      status: ApprovalItemStatus.unknownResult,
      clearPendingRequestId: true,
      clearOutcome: true,
      statusMessage: '電腦端回應逾時，請直接於電腦端確認',
    );
    if (index == 0) {
      _scheduleApprovalAutoDismiss(
        approvalRef,
        approvalFailureAutoDismissDelay,
      );
    }
    _syncApprovalTicker();
    _notifySafely();
  }

  /// Fail-closed disconnect protection: keep approval cards visible, cancel
  /// in-flight decision/forward timers, and transition any in-flight `sending`
  /// or `forwarding` card into `unknownResult` (never show success).
  void _handleApprovalsOnDisconnect() {
    if (_approvalDecisionTimers.isNotEmpty) {
      for (final timer in _approvalDecisionTimers.values) {
        timer.cancel();
      }
      _approvalDecisionTimers.clear();
    }
    if (_approvalForwardTimers.isNotEmpty) {
      for (final timer in _approvalForwardTimers.values) {
        timer.cancel();
      }
      _approvalForwardTimers.clear();
    }
    for (var i = 0; i < _approvalQueue.length; i++) {
      final item = _approvalQueue[i];
      if (item.status == ApprovalItemStatus.sending ||
          item.status == ApprovalItemStatus.forwarding) {
        _approvalQueue[i] = item.copyWith(
          status: ApprovalItemStatus.unknownResult,
          clearPendingRequestId: true,
          clearOutcome: true,
          statusMessage: '連線中斷，結果不明，請直接於電腦端確認',
        );
      }
    }
    _syncApprovalTicker();
  }

  bool _isExpiryTrackedStatus(ApprovalItemStatus status) =>
      status == ApprovalItemStatus.pending ||
      status == ApprovalItemStatus.sending;

  bool _isCountdownActiveStatus(ApprovalItemStatus status) =>
      _isExpiryTrackedStatus(status) ||
      status == ApprovalItemStatus.forwarding;

  void _syncApprovalTicker() {
    final head = _approvalQueue.isNotEmpty ? _approvalQueue.first : null;
    final needsTicker = !_disposed &&
        head != null &&
        _isCountdownActiveStatus(head.status) &&
        !head.expiredLocally;
    if (!needsTicker) {
      _approvalTickTimer?.cancel();
      _approvalTickTimer = null;
      return;
    }
    _approvalTickTimer ??= Timer.periodic(
      approvalTickInterval,
      (_) => _onApprovalTick(),
    );
  }

  void _onApprovalTick() {
    if (_disposed) {
      _approvalTickTimer?.cancel();
      _approvalTickTimer = null;
      return;
    }
    if (_approvalQueue.isEmpty) {
      _syncApprovalTicker();
      return;
    }
    final now = _now();
    final head = _approvalQueue.first;
    // Only the foreground (index 0) item counts down; queued items (index >= 1)
    // preserve their full initial TTL until promoted to index 0.
    // Only `pending` and `sending` expire locally against `expiresAt`;
    // `forwarding` is governed by `approvalForwardTimeout` (60s),
    // server `approval_resolved`, or disconnect.
    if (_isExpiryTrackedStatus(head.status) &&
        !head.expiredLocally &&
        head.remainingAt(now) <= Duration.zero) {
      final ref = head.approvalRef;
      _approvalDecisionTimers.remove(ref)?.cancel();
      _approvalForwardTimers.remove(ref)?.cancel();
      _approvalQueue[0] = head.copyWith(
        status: head.hashValid
            ? ApprovalItemStatus.resolved
            : ApprovalItemStatus.pending,
        clearPendingRequestId: true,
        outcome: head.hashValid ? ApprovalOutcome.expired : head.outcome,
        statusMessage:
            head.hashValid ? '已逾時失效，請於電腦處理' : head.statusMessage,
        resolvedAt: head.hashValid ? now.toUtc() : head.resolvedAt,
        expiredLocally: true,
      );
      if (head.hashValid) {
        _scheduleApprovalAutoDismiss(ref, approvalExpiredAutoDismissDelay);
      }
    }
    _syncApprovalTicker();
    _notifySafely();
  }

  void _syncNativeNightDimForApprovalChange({required bool wasActive}) {
    final isActive = _approvalQueue.isNotEmpty;
    if (wasActive == isActive || !_nightDimEnabled) {
      return;
    }
    // Suspend native brightness dimming while approval overlay is visible,
    // and restore it once the last approval card is dismissed.
    _deviceControlService?.setNightDim(!isActive);
  }

  void _cancelAllApprovalTimers() {
    _approvalTickTimer?.cancel();
    _approvalTickTimer = null;
    for (final timer in _approvalDecisionTimers.values) {
      timer.cancel();
    }
    _approvalDecisionTimers.clear();
    for (final timer in _approvalForwardTimers.values) {
      timer.cancel();
    }
    _approvalForwardTimers.clear();
    for (final timer in _approvalAutoDismissTimers.values) {
      timer.cancel();
    }
    _approvalAutoDismissTimers.clear();
    _displayedApprovalRefs.clear();
  }

  String _resolveApprovalStatusMessage({
    required String outcome,
    required String rawMessage,
    bool ok = true,
    String? pendingDecision,
  }) {
    final trimmed = rawMessage.trim();
    final isAllowAction =
        pendingDecision == ApprovalDecisionMessage.decisionAllow;
    return switch (outcome) {
      ApprovalOutcome.allowRequested => '已送出，等待電腦端執行允許…',
      ApprovalOutcome.denyRequested => '已送出，等待電腦端執行拒絕…',
      ApprovalOutcome.allowed => '已允許此請求',
      ApprovalOutcome.denied => '已拒絕此請求',
      ApprovalOutcome.expired => '已逾時失效，請於電腦處理',
      ApprovalOutcome.alreadyResolved => '此請求已在電腦端處理',
      ApprovalOutcome.allowDisabled => isAllowAction
          ? '此請求不允許遠端允許，請直接於電腦端處理'
          : '階段 A 停用允許操作，未能替你拒絕，請直接於電腦端處理（不會自動允許）',
      ApprovalOutcome.invalidHash => isAllowAction
          ? '內容雜湊驗證失敗，未能替你允許，請直接於電腦端處理'
          : '內容雜湊驗證失敗，未能替你拒絕，請直接於電腦端處理（不會自動允許）',
      ApprovalOutcome.deliveryFailed => isAllowAction
          ? '未能替你允許，請直接於電腦端處理'
          : '未能替你拒絕，請直接於電腦端處理（不會自動允許）',
      ApprovalOutcome.unknownRef => isAllowAction
          ? '找不到對應的批核請求，未能替你允許，請直接於電腦端處理'
          : '找不到對應的批核請求，未能替你拒絕，請直接於電腦端處理（不會自動允許）',
      _ => (!ok || ApprovalOutcome.isFailureOutcome(outcome))
          ? (isAllowAction
              ? (trimmed.isNotEmpty
                  ? '未能替你允許（$trimmed），請直接於電腦端處理'
                  : '未能替你允許，請直接於電腦端處理')
              : (trimmed.isNotEmpty
                  ? '未能替你拒絕（$trimmed），請直接於電腦端處理（不會自動允許）'
                  : '未能替你拒絕，請直接於電腦端處理（不會自動允許）'))
          : (trimmed.isNotEmpty ? trimmed : '此請求已結束，請於電腦確認'),
    };
  }

  @override
  void dispose() {
    _disposed = true;
    _connectionGeneration += 1;
    _cancelReconnectTimer();
    _cancelSessionTimers();
    _failPendingActions(emitFeedback: false);
    _cancelPendingAgyRefresh();
    _cancelAllApprovalTimers();
    _agyCooldownTimer?.cancel();
    _agyCooldownTimer = null;
    _clearAllButtonStates();
    _closeActiveSocket();
    _feedbackController.close();
    super.dispose();
  }
}
