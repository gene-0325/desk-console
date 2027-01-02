import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Full-screen Stage A AI approval notification & single-tap Deny-Only overlay
/// (`shared/protocol.md` §13.7, Protocol v0.8).
///
/// Security & layout invariants:
/// - Opaque dark barrier with ZERO `BackdropFilter` and ZERO new dependencies.
/// - Tapping outside never dismisses the overlay.
/// - Strictly Deny-Only: NEVER renders an Allow button and NEVER sends allow.
/// - Client-side `content_sha256` verification failure (`hashValid == false`),
///   disconnect, near-expiry (`<= 3s`), expiry, and resolved/unknown states
///   immediately lock the Deny button and offer safe local dismiss only.
/// - Bidirectional scrolling for full, untruncated monospace content with zero
///   `RenderFlex` overflow across `800×450`–`1280×720` landscape screens.
class ApprovalOverlay extends StatefulWidget {
  const ApprovalOverlay({
    super.key,
    required this.controller,
    required this.accentColor,
    this.nowProvider,
  });

  final DeskConsoleController controller;
  final Color accentColor;
  final DateTime Function()? nowProvider;

  @override
  State<ApprovalOverlay> createState() => _ApprovalOverlayState();
}

class _ApprovalOverlayState extends State<ApprovalOverlay> {
  final ScrollController _verticalScrollController = ScrollController();
  final ScrollController _horizontalScrollController = ScrollController();
  String? _lastRenderedApprovalRef;

  @override
  void dispose() {
    _verticalScrollController.dispose();
    _horizontalScrollController.dispose();
    super.dispose();
  }

  void _resetScrollIfApprovalChanged(String approvalRef) {
    if (_lastRenderedApprovalRef == approvalRef) {
      return;
    }
    _lastRenderedApprovalRef = approvalRef;
    if (_verticalScrollController.hasClients) {
      _verticalScrollController.jumpTo(0);
    }
    if (_horizontalScrollController.hasClients) {
      _horizontalScrollController.jumpTo(0);
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.controller,
      builder: (BuildContext context, Widget? _) {
        final queue = widget.controller.approvalQueue;
        if (queue.isEmpty) {
          _lastRenderedApprovalRef = null;
          return const SizedBox.shrink();
        }

        final item = queue.first;
        _resetScrollIfApprovalChanged(item.approvalRef);

        final now = (widget.nowProvider ?? widget.controller.currentNow)();
        final isConnected = widget.controller.isConnected;
        final request = item.request;
        final remaining = item.remainingAt(now);
        final remainingSeconds = item.remainingSecondsAt(now);
        final totalTtlMs = request.totalTtl.inMilliseconds;
        final isExpired = item.isExpiredAt(now);
        final isNearExpiryLocked = item.isNearExpiryLockedAt(now);
        final isWarning = !item.isForwarding &&
            !item.isResolved &&
            remaining <= ApprovalQueueItem.warningThreshold;
        final isForwardingGrace = item.isForwarding && remainingSeconds <= 0;
        final progress = (totalTtlMs > 0 && !isExpired)
            ? (remaining.inMilliseconds / totalTtlMs).clamp(0.0, 1.0)
            : 0.0;

        final canDeny = item.canDeny(isConnected: isConnected, now: now);
        final canDismiss = item.canDismiss(isConnected: isConnected, now: now);
        final isFailureTerminal = item.isUnknownResult ||
            (item.isResolved &&
                item.outcome != null &&
                ApprovalOutcome.isFailureOutcome(item.outcome!));
        final isDeniedTerminal =
            item.isResolved && item.outcome == ApprovalOutcome.denied;

        final countdownColor = !item.hashValid || isFailureTerminal
            ? DarkGlassPalette.failureGlow
            : isDeniedTerminal
                ? DarkGlassPalette.successGlow
                : item.isForwarding
                    ? widget.accentColor
                    : isExpired
                        ? DarkGlassPalette.warningGlow
                        : isNearExpiryLocked
                            ? DarkGlassPalette.failureGlow
                            : (isWarning
                                ? DarkGlassPalette.warningGlow
                                : widget.accentColor);

        final cardAccent = !item.hashValid || !isConnected || isFailureTerminal
            ? DarkGlassPalette.failureGlow
            : ((isWarning || isExpired)
                ? DarkGlassPalette.warningGlow
                : widget.accentColor);

        final String countdownLabel;
        if (isForwardingGrace) {
          countdownLabel = '等待執行…';
        } else if (isDeniedTerminal && remainingSeconds <= 0) {
          countdownLabel = '已拒絕';
        } else if (item.isResolved &&
            item.outcome == ApprovalOutcome.alreadyResolved &&
            remainingSeconds <= 0) {
          countdownLabel = '已處理';
        } else if (item.isUnknownResult && remainingSeconds <= 0) {
          countdownLabel = '結果不明';
        } else if (isFailureTerminal && remainingSeconds <= 0) {
          countdownLabel = '未能拒絕';
        } else if (isExpired) {
          countdownLabel = '已逾時';
        } else {
          countdownLabel = '剩餘 ${remainingSeconds}s';
        }

        return KeyedSubtree(
          key: const Key('approval_overlay_root'),
          child: GestureDetector(
            key: const Key('approval_overlay_barrier'),
            behavior: HitTestBehavior.opaque,
            onTap: () {
              // Intentionally non-dismissible when tapping outside the card.
            },
            onLongPress: () {
              // Consume long-press so underlying console settings gesture never fires.
            },
            child: Material(
              color: const Color(0xF5050914),
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  child: Container(
                    key: const Key('approval_overlay_card'),
                    padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                    decoration: DarkGlassPalette.cardDecoration(
                      accentColor: cardAccent,
                      borderRadius: 18,
                      borderWidth: 1.2,
                      tintStrength: 0.10,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildTopInfoBar(
                          item: item,
                          queueLength: queue.length,
                          countdownLabel: countdownLabel,
                          progress: isForwardingGrace ? null : progress,
                          countdownColor: countdownColor,
                        ),
                        const SizedBox(height: 8),
                        ..._buildAlertBanners(
                          item: item,
                          isConnected: isConnected,
                          isExpired: isExpired,
                          isNearExpiryLocked: isNearExpiryLocked,
                        ),
                        Expanded(
                          child: _buildContentBox(
                            request: request,
                            accentColor: cardAccent,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _buildBottomActionBar(
                          item: item,
                          canDeny: canDeny,
                          canDismiss: canDismiss,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        );
      },
    );
  }

  Widget _buildTopInfoBar({
    required ApprovalQueueItem item,
    required int queueLength,
    required String countdownLabel,
    required double? progress,
    required Color countdownColor,
  }) {
    final request = item.request;
    final kindLabel = _kindBadgeLabel(request.kind);

    return Row(
      key: const Key('approval_top_bar'),
      children: <Widget>[
        Icon(
          Icons.gpp_maybe_rounded,
          size: 18,
          color: countdownColor,
        ),
        const SizedBox(width: 6),
        _buildMetaChip(
          key: const Key('approval_agent_badge'),
          label: request.agent,
          color: widget.accentColor,
        ),
        const SizedBox(width: 6),
        Flexible(
          child: _buildMetaChip(
            key: const Key('approval_session_badge'),
            label: request.sessionLabel,
            color: const Color(0xFF94A3B8),
            subtle: true,
          ),
        ),
        const SizedBox(width: 6),
        _buildMetaChip(
          key: const Key('approval_kind_badge'),
          label: kindLabel,
          color: const Color(0xFF818CF8),
        ),
        if (queueLength > 1) ...<Widget>[
          const SizedBox(width: 6),
          _buildMetaChip(
            key: const Key('approval_queue_badge'),
            label: '1 / $queueLength',
            color: DarkGlassPalette.warningGlow,
          ),
        ],
        const SizedBox(width: 10),
        SizedBox(
          width: 128,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: <Widget>[
              Text(
                countdownLabel,
                key: const Key('approval_countdown_text'),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: countdownColor,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: SizedBox(
                  height: 6,
                  child: LinearProgressIndicator(
                    key: const Key('approval_countdown_bar'),
                    value: progress,
                    backgroundColor:
                        ColorUtils.withAlphaFactor(Colors.white, 0.12),
                    valueColor: AlwaysStoppedAnimation<Color>(countdownColor),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildMetaChip({
    Key? key,
    required String label,
    required Color color,
    bool subtle = false,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: ColorUtils.withAlphaFactor(color, subtle ? 0.12 : 0.18),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(color, subtle ? 0.28 : 0.55),
          width: 1,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: subtle ? const Color(0xFFE2E8F0) : Colors.white,
          fontSize: 11.5,
          fontWeight: FontWeight.w600,
        ),
      ),
    );
  }

  List<Widget> _buildAlertBanners({
    required ApprovalQueueItem item,
    required bool isConnected,
    required bool isExpired,
    required bool isNearExpiryLocked,
  }) {
    final banners = <Widget>[];

    if (!item.hashValid) {
      banners.add(
        _buildBanner(
          key: const Key('approval_hash_invalid_banner'),
          icon: Icons.dangerous_rounded,
          color: DarkGlassPalette.failureGlow,
          text: '內容雜湊驗證失敗，已鎖定操作，請直接於電腦端確認',
        ),
      );
    }

    if (!isConnected) {
      banners.add(
        _buildBanner(
          key: const Key('approval_disconnected_banner'),
          icon: Icons.wifi_off_rounded,
          color: DarkGlassPalette.failureGlow,
          text: '連線中斷，此請求不會被允許',
        ),
      );
    }

    if (!item.request.contentComplete) {
      banners.add(
        _buildBanner(
          key: const Key('approval_incomplete_banner'),
          icon: Icons.warning_amber_rounded,
          color: DarkGlassPalette.warningGlow,
          text: '內容不完整，請特別留意並以電腦端為準',
        ),
      );
    }

    if (item.hashValid) {
      final statusBanner = _buildStatusBannerData(
        item: item,
        isConnected: isConnected,
        isExpired: isExpired,
        isNearExpiryLocked: isNearExpiryLocked,
      );
      if (statusBanner != null) {
        banners.add(
          _buildBanner(
            key: const Key('approval_status_banner'),
            icon: statusBanner.icon,
            color: statusBanner.color,
            text: statusBanner.text,
          ),
        );
      }
    }

    if (banners.isEmpty) {
      return const <Widget>[];
    }

    final spaced = <Widget>[];
    for (final banner in banners) {
      spaced.add(banner);
      spaced.add(const SizedBox(height: 6));
    }
    return spaced;
  }

  _BannerData? _buildStatusBannerData({
    required ApprovalQueueItem item,
    required bool isConnected,
    required bool isExpired,
    required bool isNearExpiryLocked,
  }) {
    if (item.isForwarding) {
      return _BannerData(
        icon: Icons.hourglass_top_rounded,
        color: widget.accentColor,
        text: item.statusMessage ?? '已送出，等待電腦端執行拒絕…',
      );
    }
    if (item.isUnknownResult) {
      return _BannerData(
        icon: Icons.error_outline_rounded,
        color: DarkGlassPalette.failureGlow,
        text: item.statusMessage ?? '結果不明，請至電腦確認',
      );
    }
    if (item.isResolved) {
      final outcome = item.outcome ?? '';
      if (outcome == ApprovalOutcome.denied) {
        return _BannerData(
          icon: Icons.block_rounded,
          color: DarkGlassPalette.successGlow,
          text: item.statusMessage ?? '已拒絕此請求',
        );
      }
      if (outcome == ApprovalOutcome.alreadyResolved) {
        return _BannerData(
          icon: Icons.info_outline_rounded,
          color: DarkGlassPalette.warningGlow,
          text: item.statusMessage ?? '此請求已在電腦端處理',
        );
      }
      if (outcome == ApprovalOutcome.expired) {
        return _BannerData(
          icon: Icons.timer_off_rounded,
          color: DarkGlassPalette.warningGlow,
          text: item.statusMessage ?? '已逾時失效，請於電腦處理',
        );
      }
      return _BannerData(
        icon: Icons.error_outline_rounded,
        color: DarkGlassPalette.failureGlow,
        text: item.statusMessage ?? '未能替你拒絕，請直接於電腦端處理（不會自動允許）',
      );
    }
    if (isExpired) {
      return const _BannerData(
        icon: Icons.timer_off_rounded,
        color: DarkGlassPalette.warningGlow,
        text: '已逾時失效，請於電腦處理',
      );
    }
    if (isNearExpiryLocked && isConnected) {
      return const _BannerData(
        icon: Icons.lock_clock_rounded,
        color: DarkGlassPalette.warningGlow,
        text: '即將逾時（剩餘 <= 3 秒），已鎖定操作，請於電腦處理',
      );
    }
    return null;
  }

  Widget _buildBanner({
    required Key key,
    required IconData icon,
    required Color color,
    required String text,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(10),
        color: Color.alphaBlend(
          ColorUtils.withAlphaFactor(color, 0.22),
          ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceBase, 0.92),
        ),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(color, 0.72),
          width: 1,
        ),
      ),
      child: Row(
        children: <Widget>[
          Icon(icon, size: 16, color: color),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              text,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 12,
                fontWeight: FontWeight.w600,
                height: 1.25,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildContentBox({
    required ApprovalRequestMessage request,
    required Color accentColor,
  }) {
    return Container(
      key: const Key('approval_content_area'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: const Color(0xFF070D1A),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(accentColor, 0.28),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: ColorUtils.withAlphaFactor(Colors.white, 0.04),
              border: Border(
                bottom: BorderSide(
                  color: ColorUtils.withAlphaFactor(Colors.white, 0.10),
                ),
              ),
            ),
            child: Text(
              request.title,
              key: const Key('approval_title_text'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                fontFamily: 'monospace',
                color: Color(0xFFF8FAFC),
                fontSize: 13.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return SingleChildScrollView(
                  key: const Key('approval_content_vertical_scroll'),
                  controller: _verticalScrollController,
                  scrollDirection: Axis.vertical,
                  child: SingleChildScrollView(
                    key: const Key('approval_content_horizontal_scroll'),
                    controller: _horizontalScrollController,
                    scrollDirection: Axis.horizontal,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        minWidth: constraints.maxWidth,
                      ),
                      child: Padding(
                        padding: const EdgeInsets.all(12),
                        child: Text(
                          request.fullContent,
                          key: const Key('approval_full_content_text'),
                          softWrap: false,
                          style: const TextStyle(
                            fontFamily: 'monospace',
                            fontSize: 13,
                            height: 1.45,
                            color: Color(0xFFE2E8F0),
                          ),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBottomActionBar({
    required ApprovalQueueItem item,
    required bool canDeny,
    required bool canDismiss,
  }) {
    return Row(
      key: const Key('approval_bottom_bar'),
      children: <Widget>[
        FilledButton.icon(
          key: const Key('approval_deny_button'),
          onPressed: canDeny
              ? () => widget.controller.denyApproval(item.approvalRef)
              : null,
          style: FilledButton.styleFrom(
            backgroundColor: DarkGlassPalette.failureGlow,
            foregroundColor: Colors.white,
            disabledBackgroundColor:
                ColorUtils.withAlphaFactor(DarkGlassPalette.failureGlow, 0.22),
            disabledForegroundColor:
                ColorUtils.withAlphaFactor(Colors.white, 0.45),
            padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: (item.isSending || item.isForwarding)
              ? const SizedBox(
                  width: 16,
                  height: 16,
                  child: CircularProgressIndicator(
                    strokeWidth: 2.2,
                    valueColor: AlwaysStoppedAnimation<Color>(Colors.white),
                  ),
                )
              : const Icon(Icons.block_rounded, size: 18),
          label: Text(
            item.isSending
                ? '傳送中...'
                : (item.isForwarding ? '等待電腦端執行…' : '拒絕（Deny）'),
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            '階段 A 僅支援通知與拒絕；如需允許請於電腦端操作',
            key: const Key('approval_stage_a_notice'),
            maxLines: 2,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ColorUtils.withAlphaFactor(Colors.white, 0.72),
              fontSize: 12,
              height: 1.3,
            ),
          ),
        ),
        if (canDismiss) ...<Widget>[
          const SizedBox(width: 10),
          OutlinedButton.icon(
            key: const Key('approval_dismiss_button'),
            onPressed: () => widget.controller.dismissApproval(item.approvalRef),
            style: OutlinedButton.styleFrom(
              foregroundColor: const Color(0xFFF8FAFC),
              side: BorderSide(
                color: ColorUtils.withAlphaFactor(Colors.white, 0.36),
              ),
              padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.close_rounded, size: 17),
            label: const Text(
              '關閉通知（留由電腦處理）',
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ],
    );
  }

  String _kindBadgeLabel(String kind) {
    return switch (kind.trim().toLowerCase()) {
      'command' => 'command',
      'file_edit' => 'file_edit',
      'other' => 'other',
      final String other when other.isNotEmpty => other,
      _ => 'other',
    };
  }
}

class _BannerData {
  const _BannerData({
    required this.icon,
    required this.color,
    required this.text,
  });

  final IconData icon;
  final Color color;
  final String text;
}
