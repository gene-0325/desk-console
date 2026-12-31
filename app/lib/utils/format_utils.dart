/// Pure formatting helpers for M2 telemetry and M3 local clock/date display
/// (zero third-party package dependencies).
abstract final class FormatUtils {
  static const double _bytesPerKb = 1024.0;
  static const double _bytesPerMb = 1024.0 * 1024.0;
  static const double _bytesPerGb = 1024.0 * 1024.0 * 1024.0;

  static const List<String> _chineseWeekdays = <String>[
    '星期一',
    '星期二',
    '星期三',
    '星期四',
    '星期五',
    '星期六',
    '星期日',
  ];

  /// Formats memory/VRAM usage in GB, e.g. `9.3 / 16.0 GB`.
  static String formatGigabytesPair(int usedBytes, int totalBytes) {
    final usedGb = (usedBytes < 0 ? 0 : usedBytes) / _bytesPerGb;
    final totalGb = (totalBytes < 0 ? 0 : totalBytes) / _bytesPerGb;
    return '${usedGb.toStringAsFixed(1)} / ${totalGb.toStringAsFixed(1)} GB';
  }

  /// Auto-formats a byte transfer rate into `B/s`, `KB/s`, `MB/s`, or `GB/s`.
  static String formatTransferRate(double bytesPerSecond) {
    final safe = bytesPerSecond.isFinite && bytesPerSecond > 0
        ? bytesPerSecond
        : 0.0;
    if (safe >= _bytesPerGb) {
      return '${(safe / _bytesPerGb).toStringAsFixed(2)} GB/s';
    }
    if (safe >= _bytesPerMb) {
      return '${(safe / _bytesPerMb).toStringAsFixed(2)} MB/s';
    }
    if (safe >= _bytesPerKb) {
      return '${(safe / _bytesPerKb).toStringAsFixed(1)} KB/s';
    }
    return '${safe.round()} B/s';
  }

  /// Formats system uptime seconds as `1天 04:22:15` or `04:22:15`.
  static String formatUptime(int totalSeconds) {
    final safe = totalSeconds < 0 ? 0 : totalSeconds;
    final days = safe ~/ 86400;
    final hours = (safe % 86400) ~/ 3600;
    final minutes = (safe % 3600) ~/ 60;
    final seconds = safe % 60;

    final hh = _twoDigits(hours);
    final mm = _twoDigits(minutes);
    final ss = _twoDigits(seconds);
    if (days > 0) {
      return '$days天 $hh:$mm:$ss';
    }
    return '$hh:$mm:$ss';
  }

  /// Formats local time as `HH:mm`.
  static String formatClockHm(DateTime dt) {
    return '${_twoDigits(dt.hour)}:${_twoDigits(dt.minute)}';
  }

  /// Formats local seconds as `:ss`.
  static String formatClockSeconds(DateTime dt) {
    return ':${_twoDigits(dt.second)}';
  }

  /// Converts [dt] to local time and formats as `HH:mm:ss`.
  static String formatLocalTimeHms(DateTime dt) {
    final local = dt.toLocal();
    return '${_twoDigits(local.hour)}:${_twoDigits(local.minute)}:${_twoDigits(local.second)}';
  }

  /// Formats an ISO-8601 UTC quota [resetTime] as a Traditional Chinese
  /// countdown relative to [now]:
  /// - `4天 6小時後重置` / `4天後重置`
  /// - `4小時 7分後重置` / `4小時後重置`
  /// - `12分後重置`
  /// - `即將重置` when expired or less than 1 minute remains
  ///
  /// Returns empty string when [resetTime] is null.
  static String formatResetCountdown(
    DateTime? resetTime, {
    DateTime? now,
  }) {
    if (resetTime == null) {
      return '';
    }
    final reference = (now ?? DateTime.now()).toUtc();
    final diff = resetTime.toUtc().difference(reference);
    if (diff.isNegative || diff.inMinutes <= 0) {
      return '即將重置';
    }
    final days = diff.inDays;
    final hours = diff.inHours % 24;
    final minutes = diff.inMinutes % 60;
    if (days > 0) {
      return hours > 0 ? '$days天 $hours小時後重置' : '$days天後重置';
    }
    if (hours > 0) {
      return minutes > 0 ? '$hours小時 $minutes分後重置' : '$hours小時後重置';
    }
    return '$minutes分後重置';
  }

  /// Formats a Traditional Chinese date and weekday, e.g. `2026年12月30日 星期三`.
  static String formatChineseDate(DateTime dt) {
    final weekdayIndex = (dt.weekday - 1).clamp(0, 6);
    final weekday = _chineseWeekdays[weekdayIndex];
    return '${dt.year}年${dt.month}月${dt.day}日 $weekday';
  }

  /// Formats a relative activity timestamp in Traditional Chinese:
  /// `剛剛`, `3分鐘前`, `2小時前`, `1天前`. Returns empty string when null.
  static String formatRelativeTime(
    DateTime? timestamp, {
    DateTime? now,
  }) {
    if (timestamp == null) {
      return '';
    }
    final reference = (now ?? DateTime.now()).toUtc();
    final diff = reference.difference(timestamp.toUtc());
    if (diff.isNegative || diff.inSeconds < 60) {
      return '剛剛';
    }
    if (diff.inMinutes < 60) {
      return '${diff.inMinutes}分鐘前';
    }
    if (diff.inHours < 24) {
      return '${diff.inHours}小時前';
    }
    return '${diff.inDays}天前';
  }

  static String _twoDigits(int value) => value.toString().padLeft(2, '0');
}
