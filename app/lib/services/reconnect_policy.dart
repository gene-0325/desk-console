/// Pure exponential backoff calculator for WebSocket auto-reconnect.
///
/// Default schedule: 1s -> 2s -> 4s -> 8s -> 16s -> 30s -> 30s...
class ReconnectPolicy {
  const ReconnectPolicy({
    this.initialDelay = const Duration(seconds: 1),
    this.maxDelay = const Duration(seconds: 30),
  });

  final Duration initialDelay;
  final Duration maxDelay;

  /// Returns the reconnect delay for a zero-based [attempt] index.
  ///
  /// Attempt `0` yields [initialDelay], attempt `1` yields `2 * initialDelay`,
  /// and so on, capped at [maxDelay].
  Duration delayForAttempt(int attempt) {
    final safeInitialMs =
        initialDelay.inMilliseconds > 0 ? initialDelay.inMilliseconds : 1000;
    final safeMaxMs = maxDelay.inMilliseconds >= safeInitialMs
        ? maxDelay.inMilliseconds
        : safeInitialMs;

    if (attempt <= 0) {
      return Duration(milliseconds: safeInitialMs);
    }
    // Cap shift exponent to avoid integer overflow on long outages.
    final clampedShift = attempt > 16 ? 16 : attempt;
    final multiplier = 1 << clampedShift;
    final computedMs = safeInitialMs * multiplier;
    if (computedMs >= safeMaxMs || computedMs <= 0) {
      return Duration(milliseconds: safeMaxMs);
    }
    return Duration(milliseconds: computedMs);
  }
}
