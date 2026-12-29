import 'package:flutter_test/flutter_test.dart';

import 'package:desk_console/services/action_throttle.dart';
import 'package:desk_console/services/reconnect_policy.dart';

void main() {
  group('ReconnectPolicy', () {
    test('follows 1s -> 2s -> 4s -> 8s -> 16s -> 30s cap progression', () {
      const policy = ReconnectPolicy();

      expect(policy.delayForAttempt(0), const Duration(seconds: 1));
      expect(policy.delayForAttempt(1), const Duration(seconds: 2));
      expect(policy.delayForAttempt(2), const Duration(seconds: 4));
      expect(policy.delayForAttempt(3), const Duration(seconds: 8));
      expect(policy.delayForAttempt(4), const Duration(seconds: 16));
      expect(policy.delayForAttempt(5), const Duration(seconds: 30));
      expect(policy.delayForAttempt(6), const Duration(seconds: 30));
      expect(policy.delayForAttempt(100), const Duration(seconds: 30));
    });

    test('clamps negative attempt values to initialDelay', () {
      const policy = ReconnectPolicy(
        initialDelay: Duration(seconds: 2),
        maxDelay: Duration(seconds: 10),
      );
      expect(policy.delayForAttempt(-3), const Duration(seconds: 2));
      expect(policy.delayForAttempt(2), const Duration(seconds: 8));
      expect(policy.delayForAttempt(3), const Duration(seconds: 10));
    });
  });

  group('ActionThrottle', () {
    test('blocks duplicate taps for the same button within 1 second', () {
      var currentTime = DateTime(2026, 12, 29, 12, 0, 0);
      final throttle = ActionThrottle(
        cooldown: const Duration(seconds: 1),
        now: () => currentTime,
      );

      expect(throttle.tryAcquire('browser'), isTrue);
      expect(throttle.isThrottled('browser'), isTrue);
      expect(throttle.tryAcquire('browser'), isFalse);

      currentTime = currentTime.add(const Duration(milliseconds: 999));
      expect(throttle.tryAcquire('browser'), isFalse);
      expect(
        throttle.remainingCooldown('browser'),
        const Duration(milliseconds: 1),
      );

      currentTime = currentTime.add(const Duration(milliseconds: 1));
      expect(throttle.isThrottled('browser'), isFalse);
      expect(throttle.remainingCooldown('browser'), Duration.zero);
      expect(throttle.tryAcquire('browser'), isTrue);
    });

    test('tracks cooldowns independently per action_id', () {
      final currentTime = DateTime(2026, 12, 29, 12, 0, 0);
      final throttle = ActionThrottle(now: () => currentTime);

      expect(throttle.tryAcquire('browser'), isTrue);
      expect(throttle.tryAcquire('downloads'), isTrue);
      expect(throttle.tryAcquire('browser'), isFalse);

      throttle.reset('browser');
      expect(throttle.tryAcquire('browser'), isTrue);
      expect(throttle.tryAcquire('downloads'), isFalse);

      throttle.reset();
      expect(throttle.tryAcquire('downloads'), isTrue);
    });
  });
}
