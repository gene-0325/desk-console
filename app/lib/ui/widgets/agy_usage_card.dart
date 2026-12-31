import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';
import 'package:desk_console/utils/format_utils.dart';

/// Dark-glass card displaying Antigravity model quota groups and buckets
/// received via Protocol v0.5 (`agy_usage` / `refresh_agy_usage`).
///
/// Renders dynamically from whatever `groups` and `buckets` the server pushes
/// (never hardcoding group names or bucket IDs), updates `reset_time`
/// countdowns with a properly managed periodic timer, preserves stale cached
/// data on failure, and uses zero `BackdropFilter` blur passes.
class AgyUsageCard extends StatefulWidget {
  const AgyUsageCard({
    super.key,
    required this.usage,
    required this.accentColor,
    this.isRefreshing = false,
    this.cooldownRemainingSeconds = 0,
    this.canRefresh = true,
    this.refreshErrorMessage,
    this.onRefresh,
    this.nowProvider,
    this.countdownRefreshInterval = const Duration(seconds: 30),
  });

  final AgyUsageMessage usage;
  final Color accentColor;
  final bool isRefreshing;
  final int cooldownRemainingSeconds;
  final bool canRefresh;
  final String? refreshErrorMessage;
  final VoidCallback? onRefresh;
  final DateTime Function()? nowProvider;
  final Duration countdownRefreshInterval;

  @override
  State<AgyUsageCard> createState() => _AgyUsageCardState();
}

class _AgyUsageCardState extends State<AgyUsageCard> {
  Timer? _countdownTimer;

  DateTime _currentTime() => (widget.nowProvider ?? DateTime.now)();

  bool _hasActiveResetTimes(AgyUsageMessage usage) {
    for (final group in usage.groups) {
      for (final bucket in group.buckets) {
        if (bucket.resetTime != null) {
          return true;
        }
      }
    }
    return false;
  }

  void _syncCountdownTimer() {
    final needsTimer = _hasActiveResetTimes(widget.usage);
    if (!needsTimer) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
      return;
    }
    if (_countdownTimer != null) {
      return;
    }
    _countdownTimer = Timer.periodic(widget.countdownRefreshInterval, (_) {
      if (!mounted) {
        _countdownTimer?.cancel();
        _countdownTimer = null;
        return;
      }
      setState(() {});
    });
  }

  @override
  void initState() {
    super.initState();
    _syncCountdownTimer();
  }

  @override
  void didUpdateWidget(covariant AgyUsageCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.countdownRefreshInterval != widget.countdownRefreshInterval) {
      _countdownTimer?.cancel();
      _countdownTimer = null;
    }
    _syncCountdownTimer();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    _countdownTimer = null;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final usage = widget.usage;
    final now = _currentTime();
    final effectiveError = _resolveErrorMessage(usage);
    final isStaleError = !usage.ok && usage.stale;
    final cardAccent = !usage.ok
        ? (usage.stale
            ? DarkGlassPalette.warningGlow
            : DarkGlassPalette.failureGlow)
        : widget.accentColor;

    return Container(
      key: const Key('agy_usage_card'),
      padding: const EdgeInsets.all(12),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: cardAccent,
        borderRadius: 18,
        tintStrength: 0.08,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          _buildHeader(usage, isStaleError: isStaleError),
          if (effectiveError != null && usage.groups.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            _buildErrorBanner(
              effectiveError,
              isWarning: isStaleError || usage.ok,
            ),
          ],
          const SizedBox(height: 8),
          if (!usage.ok && usage.groups.isEmpty)
            _buildEmptyErrorState(
              effectiveError ?? '無法取得 Antigravity 額度資料',
            )
          else if (usage.groups.isEmpty)
            _buildEmptyNotice()
          else
            _buildGroupsGrid(usage.groups, now),
        ],
      ),
    );
  }

  String? _resolveErrorMessage(AgyUsageMessage usage) {
    if (!usage.ok && usage.error != null && usage.error!.trim().isNotEmpty) {
      return usage.error!.trim();
    }
    final refreshErr = widget.refreshErrorMessage?.trim();
    if (refreshErr != null && refreshErr.isNotEmpty) {
      return refreshErr;
    }
    if (!usage.ok) {
      return '無法取得 Antigravity 額度資料';
    }
    return null;
  }

  Widget _buildHeader(
    AgyUsageMessage usage, {
    required bool isStaleError,
  }) {
    final fetchedAt = usage.fetchedAt;
    final updatedLabel = fetchedAt != null
        ? '更新於 ${FormatUtils.formatLocalTimeHms(fetchedAt)}'
        : null;

    return Row(
      children: <Widget>[
        Expanded(
          child: Row(
            children: <Widget>[
              Icon(
                Icons.auto_awesome_rounded,
                size: 16,
                color: widget.accentColor,
              ),
              const SizedBox(width: 6),
              const Text(
                'Antigravity 額度',
                style: TextStyle(
                  color: Color(0xFFE2E8F0),
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
              if (updatedLabel != null) ...<Widget>[
                const SizedBox(width: 8),
                Flexible(
                  child: Text(
                    updatedLabel,
                    key: const Key('agy_usage_fetched_at'),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isStaleError
                          ? DarkGlassPalette.warningGlow
                          : ColorUtils.withAlphaFactor(Colors.white, 0.54),
                      fontSize: 11,
                      fontWeight:
                          isStaleError ? FontWeight.w600 : FontWeight.w500,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ),
              ],
              if (isStaleError) ...<Widget>[
                const SizedBox(width: 6),
                Container(
                  key: const Key('agy_usage_stale_badge'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 6,
                    vertical: 2,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: ColorUtils.withAlphaFactor(
                      DarkGlassPalette.warningGlow,
                      0.16,
                    ),
                    border: Border.all(
                      color: ColorUtils.withAlphaFactor(
                        DarkGlassPalette.warningGlow,
                        0.52,
                      ),
                    ),
                  ),
                  child: const Text(
                    '舊資料',
                    style: TextStyle(
                      color: DarkGlassPalette.warningGlow,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(width: 8),
        _buildRefreshButton(
          key: const Key('agy_usage_refresh_button'),
          idleLabel: '重整',
        ),
      ],
    );
  }

  Widget _buildRefreshButton({
    required Key key,
    required String idleLabel,
  }) {
    final isCoolingDown = widget.cooldownRemainingSeconds > 0;
    final isEnabled = widget.canRefresh &&
        !widget.isRefreshing &&
        !isCoolingDown &&
        widget.onRefresh != null;

    final foregroundColor = isEnabled
        ? widget.accentColor
        : ColorUtils.withAlphaFactor(Colors.white, 0.45);
    final borderColor = isEnabled
        ? ColorUtils.withAlphaFactor(widget.accentColor, 0.55)
        : ColorUtils.withAlphaFactor(Colors.white, 0.16);
    final backgroundColor = isEnabled
        ? ColorUtils.withAlphaFactor(widget.accentColor, 0.14)
        : ColorUtils.withAlphaFactor(Colors.white, 0.04);

    final Widget iconWidget;
    final Widget labelWidget;
    if (widget.isRefreshing) {
      iconWidget = SizedBox(
        key: const Key('agy_usage_refresh_loading'),
        width: 12,
        height: 12,
        child: CircularProgressIndicator(
          strokeWidth: 2.0,
          valueColor: AlwaysStoppedAnimation<Color>(widget.accentColor),
        ),
      );
      labelWidget = const Text('更新中');
    } else if (isCoolingDown) {
      iconWidget = Icon(
        Icons.hourglass_bottom_rounded,
        size: 13,
        color: foregroundColor,
      );
      labelWidget = Text(
        '${widget.cooldownRemainingSeconds}s',
        key: const Key('agy_usage_cooldown_text'),
        style: const TextStyle(
          fontFeatures: <FontFeature>[FontFeature.tabularFigures()],
        ),
      );
    } else {
      iconWidget = Icon(
        Icons.refresh_rounded,
        size: 14,
        color: foregroundColor,
      );
      labelWidget = Text(idleLabel);
    }

    return OutlinedButton(
      key: key,
      onPressed: isEnabled ? widget.onRefresh : null,
      style: OutlinedButton.styleFrom(
        foregroundColor: foregroundColor,
        disabledForegroundColor: foregroundColor,
        backgroundColor: backgroundColor,
        disabledBackgroundColor: backgroundColor,
        side: BorderSide(color: borderColor),
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
        minimumSize: const Size(0, 28),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        visualDensity: VisualDensity.compact,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(999),
        ),
        textStyle: const TextStyle(
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          iconWidget,
          const SizedBox(width: 5),
          labelWidget,
        ],
      ),
    );
  }

  Widget _buildErrorBanner(
    String message, {
    required bool isWarning,
  }) {
    final tint = isWarning
        ? DarkGlassPalette.warningGlow
        : DarkGlassPalette.failureGlow;
    return Container(
      key: const Key('agy_usage_error_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: ColorUtils.withAlphaFactor(tint, 0.13),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(tint, 0.42),
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(
            isWarning ? Icons.warning_amber_rounded : Icons.error_outline,
            size: 15,
            color: tint,
          ),
          const SizedBox(width: 6),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: tint,
                fontSize: 11.5,
                fontWeight: FontWeight.w600,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyErrorState(String message) {
    return Container(
      key: const Key('agy_usage_empty_error'),
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: ColorUtils.withAlphaFactor(DarkGlassPalette.failureGlow, 0.10),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(DarkGlassPalette.failureGlow, 0.35),
        ),
      ),
      child: Row(
        children: <Widget>[
          const Icon(
            Icons.error_outline_rounded,
            size: 20,
            color: DarkGlassPalette.failureGlow,
          ),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              message,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ColorUtils.withAlphaFactor(Colors.white, 0.85),
                fontSize: 12.5,
                height: 1.3,
              ),
            ),
          ),
          const SizedBox(width: 10),
          _buildRefreshButton(
            key: const Key('agy_usage_retry_button'),
            idleLabel: '重試',
          ),
        ],
      ),
    );
  }

  Widget _buildEmptyNotice() {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: ColorUtils.withAlphaFactor(Colors.white, 0.04),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(Colors.white, 0.08),
        ),
      ),
      child: Text(
        '目前尚無額度群組資料',
        style: TextStyle(
          color: ColorUtils.withAlphaFactor(Colors.white, 0.60),
          fontSize: 12,
        ),
      ),
    );
  }

  Widget _buildGroupsGrid(List<AgyUsageGroup> groups, DateTime now) {
    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final useTwoColumns = constraints.maxWidth >= 560 && groups.length >= 2;
        if (!useTwoColumns) {
          return Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              for (var i = 0; i < groups.length; i++) ...<Widget>[
                if (i > 0) const SizedBox(height: 8),
                _buildGroupCard(groups[i], i, now),
              ],
            ],
          );
        }

        final rows = <Widget>[];
        for (var i = 0; i < groups.length; i += 2) {
          if (i > 0) {
            rows.add(const SizedBox(height: 8));
          }
          final hasSecond = i + 1 < groups.length;
          rows.add(
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: <Widget>[
                Expanded(
                  child: _buildGroupCard(groups[i], i, now),
                ),
                if (hasSecond) ...<Widget>[
                  const SizedBox(width: 8),
                  Expanded(
                    child: _buildGroupCard(groups[i + 1], i + 1, now),
                  ),
                ],
              ],
            ),
          );
        }

        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: rows,
        );
      },
    );
  }

  Widget _buildGroupCard(
    AgyUsageGroup group,
    int groupIndex,
    DateTime now,
  ) {
    return Container(
      key: Key('agy_usage_group_$groupIndex'),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 8),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: ColorUtils.withAlphaFactor(DarkGlassPalette.bgTopLeft, 0.52),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(Colors.white, 0.10),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            group.name,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFFF8FAFC),
              fontSize: 12.5,
              fontWeight: FontWeight.w700,
              height: 1.2,
            ),
          ),
          if (group.description != null &&
              group.description!.isNotEmpty) ...<Widget>[
            const SizedBox(height: 2),
            Text(
              group.description!,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: ColorUtils.withAlphaFactor(Colors.white, 0.52),
                fontSize: 10.5,
                height: 1.2,
              ),
            ),
          ],
          if (group.buckets.isNotEmpty) ...<Widget>[
            const SizedBox(height: 8),
            for (var b = 0; b < group.buckets.length; b++) ...<Widget>[
              if (b > 0) const SizedBox(height: 8),
              _buildBucketRow(group.buckets[b], now),
            ],
          ],
        ],
      ),
    );
  }

  Widget _buildBucketRow(AgyUsageBucket bucket, DateTime now) {
    final barColor = _quotaColor(bucket.remainingFraction);
    final statusText = _bucketStatusText(bucket, now);

    return Column(
      key: Key('agy_usage_bucket_${bucket.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          children: <Widget>[
            Expanded(
              child: Row(
                children: <Widget>[
                  Flexible(
                    child: Text(
                      bucket.name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: const TextStyle(
                        color: Color(0xFFCBD5E1),
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                  if (bucket.window.isNotEmpty) ...<Widget>[
                    const SizedBox(width: 5),
                    Container(
                      padding: const EdgeInsets.symmetric(
                        horizontal: 5,
                        vertical: 1,
                      ),
                      decoration: BoxDecoration(
                        borderRadius: BorderRadius.circular(999),
                        color: ColorUtils.withAlphaFactor(Colors.white, 0.08),
                        border: Border.all(
                          color: ColorUtils.withAlphaFactor(Colors.white, 0.14),
                        ),
                      ),
                      child: Text(
                        bucket.window,
                        style: TextStyle(
                          color: ColorUtils.withAlphaFactor(Colors.white, 0.68),
                          fontSize: 9.5,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
            const SizedBox(width: 8),
            Text(
              '${bucket.remainingPercent}%',
              key: Key('agy_usage_bucket_percent_${bucket.id}'),
              style: TextStyle(
                color: barColor,
                fontSize: 12.5,
                fontWeight: FontWeight.w700,
                fontFeatures: const <FontFeature>[
                  FontFeature.tabularFigures(),
                ],
              ),
            ),
          ],
        ),
        const SizedBox(height: 4),
        ClipRRect(
          borderRadius: BorderRadius.circular(6),
          child: Container(
            height: 6,
            color: ColorUtils.withAlphaFactor(Colors.white, 0.08),
            child: Align(
              alignment: Alignment.centerLeft,
              child: FractionallySizedBox(
                widthFactor: bucket.remainingFraction.clamp(0.0, 1.0),
                child: Container(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(6),
                    gradient: LinearGradient(
                      colors: <Color>[
                        ColorUtils.withAlphaFactor(barColor, 0.78),
                        barColor,
                      ],
                    ),
                    boxShadow: <BoxShadow>[
                      BoxShadow(
                        color: ColorUtils.withAlphaFactor(barColor, 0.42),
                        blurRadius: 6,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
        if (statusText.isNotEmpty) ...<Widget>[
          const SizedBox(height: 3),
          Text(
            statusText,
            key: Key('agy_usage_bucket_reset_${bucket.id}'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: bucket.isFullUnused
                  ? DarkGlassPalette.successGlow
                  : ColorUtils.withAlphaFactor(Colors.white, 0.56),
              fontSize: 10.5,
              height: 1.2,
            ),
          ),
        ],
      ],
    );
  }

  String _bucketStatusText(AgyUsageBucket bucket, DateTime now) {
    if (bucket.isFullUnused) {
      return '尚未使用／滿額';
    }
    if (bucket.resetTime != null) {
      return FormatUtils.formatResetCountdown(bucket.resetTime, now: now);
    }
    if (bucket.description != null && bucket.description!.isNotEmpty) {
      return bucket.description!;
    }
    return '';
  }

  Color _quotaColor(double remainingFraction) {
    if (remainingFraction <= 0.15) {
      return DarkGlassPalette.failureGlow;
    }
    if (remainingFraction <= 0.35) {
      return DarkGlassPalette.warningGlow;
    }
    if (remainingFraction >= 0.70) {
      return DarkGlassPalette.successGlow;
    }
    return widget.accentColor;
  }
}
