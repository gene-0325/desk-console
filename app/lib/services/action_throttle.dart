/// Clock function signature for deterministic testing.
typedef Clock = DateTime Function();

/// Per-button cooldown guard preventing accidental rapid duplicate triggers.
///
/// Defaults to a 1-second cooldown per `action_id` per spec section 5.2.
class ActionThrottle {
  ActionThrottle({
    this.cooldown = const Duration(seconds: 1),
    Clock? now,
  }) : _now = now ?? DateTime.now;

  final Duration cooldown;
  final Clock _now;
  final Map<String, DateTime> _lastTriggeredAt = <String, DateTime>{};

  /// Attempts to acquire permission to trigger [actionId].
  ///
  /// Returns `true` and records the trigger timestamp when outside the cooldown
  /// window; returns `false` when still within [cooldown].
  bool tryAcquire(String actionId) {
    final current = _now();
    final previous = _lastTriggeredAt[actionId];
    if (previous != null && current.difference(previous) < cooldown) {
      return false;
    }
    _lastTriggeredAt[actionId] = current;
    return true;
  }

  /// Returns `true` if [actionId] is currently in its cooldown window.
  bool isThrottled(String actionId) {
    final previous = _lastTriggeredAt[actionId];
    if (previous == null) {
      return false;
    }
    return _now().difference(previous) < cooldown;
  }

  /// Returns the remaining cooldown duration for [actionId], or [Duration.zero].
  Duration remainingCooldown(String actionId) {
    final previous = _lastTriggeredAt[actionId];
    if (previous == null) {
      return Duration.zero;
    }
    final elapsed = _now().difference(previous);
    if (elapsed >= cooldown) {
      return Duration.zero;
    }
    return cooldown - elapsed;
  }

  /// Clears recorded cooldown state for [actionId], or for all buttons if null.
  void reset([String? actionId]) {
    if (actionId == null) {
      _lastTriggeredAt.clear();
    } else {
      _lastTriggeredAt.remove(actionId);
    }
  }
}
