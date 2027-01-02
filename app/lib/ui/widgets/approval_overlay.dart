import 'package:flutter/scheduler.dart';
import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Full-screen Phase B (Plan B2) AI approval overlay (`Protocol v0.9`).
///
/// Security & layout invariants:
/// - Opaque dark barrier with ZERO `BackdropFilter` and ZERO new dependencies.
/// - Tapping outside never dismisses the overlay or leaks gestures underneath.
/// - Deny remains single-tap (fastest brake).
/// - Allow requires: dual-end completeness (`effectiveContentComplete`),
///   `hashValid`, `allowed_actions` containing `"allow"`, eligible kind
///   (`command` / `file_edit`), connected state, `remaining > 3s`, scrolling
///   the content to the bottom (`hasScrolledToBottom`), and holding the Allow
///   button continuously for 1.5 seconds (1500ms).
/// - Breathing border glow, enlarged title, and 15s/10s countdown color alerts
///   with zero `RenderFlex` overflow across `800×450`–`1280×720` landscape.
class ApprovalOverlay extends StatefulWidget {
  const ApprovalOverlay({
    super.key,
    required this.controller,
    required this.accentColor,
    this.nowProvider,
  });

  static const Duration holdToAllowDuration = Duration(milliseconds: 1500);
  static const Duration breatheCycleDuration = Duration(milliseconds: 1400);
  static const double scrollBottomTolerancePx = 8.0;

  static const Color cyanAlertColor = Color(0xFF38BDF8);
  static const Color amberAlertColor = Color(0xFFF59E0B);
  static const Color redAlertColor = Color(0xFFEF4444);

  final DeskConsoleController controller;
  final Color accentColor;
  final DateTime Function()? nowProvider;

  @override
  State<ApprovalOverlay> createState() => _ApprovalOverlayState();
}

class _ApprovalOverlayState extends State<ApprovalOverlay>
    with TickerProviderStateMixin {
  final ScrollController _verticalScrollController = ScrollController();
  final ScrollController _horizontalScrollController = ScrollController();

  late final AnimationController _breatheController;
  late final AnimationController _holdController;

  String? _lastRenderedApprovalRef;
  bool _hasScrolledToBottom = false;
  bool _suppressScrollListener = false;
  bool _scrollEvalScheduled = false;
  bool _isHoldingAllow = false;
  bool _canAllowNowLatest = false;
  String? _activeApprovalRefLatest;

  @override
  void initState() {
    super.initState();
    _breatheController = AnimationController(
      vsync: this,
      duration: ApprovalOverlay.breatheCycleDuration,
    )..repeat(reverse: true);
    _holdController = AnimationController(
      vsync: this,
      duration: ApprovalOverlay.holdToAllowDuration,
    );
    _holdController.addListener(_onHoldValueChanged);
    _holdController.addStatusListener(_onHoldStatusChanged);
    _verticalScrollController.addListener(_handleVerticalScrollChanged);
    _schedulePostFrameScrollEvaluation();
  }

  @override
  void dispose() {
    _verticalScrollController.removeListener(_handleVerticalScrollChanged);
    _holdController.removeListener(_onHoldValueChanged);
    _holdController.removeStatusListener(_onHoldStatusChanged);
    _verticalScrollController.dispose();
    _horizontalScrollController.dispose();
    _breatheController.dispose();
    _holdController.dispose();
    super.dispose();
  }

  void _resetForApprovalChange(String approvalRef) {
    if (_lastRenderedApprovalRef == approvalRef) {
      return;
    }
    _lastRenderedApprovalRef = approvalRef;
    _hasScrolledToBottom = false;
    _stopHoldWithoutSetState();
    _suppressScrollListener = true;
    if (_verticalScrollController.hasClients) {
      _verticalScrollController.jumpTo(0);
    }
    if (_horizontalScrollController.hasClients) {
      _horizontalScrollController.jumpTo(0);
    }
    _suppressScrollListener = false;
    _schedulePostFrameScrollEvaluation();
  }

  void _schedulePostFrameScrollEvaluation() {
    if (_scrollEvalScheduled) {
      return;
    }
    _scrollEvalScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scrollEvalScheduled = false;
      if (!mounted) {
        return;
      }
      _evaluateScrollGateFromController();
    });
  }

  void _handleVerticalScrollChanged() {
    if (_suppressScrollListener || !mounted) {
      return;
    }
    _evaluateScrollGateFromController();
  }

  void _evaluateScrollGateFromController() {
    if (!_verticalScrollController.hasClients) {
      return;
    }
    final position = _verticalScrollController.position;
    if (!position.hasContentDimensions) {
      return;
    }
    _handleScrollMetrics(position);
  }

  void _handleScrollMetrics(ScrollMetrics metrics) {
    if (!mounted || _suppressScrollListener || !metrics.hasContentDimensions) {
      return;
    }
    if (metrics.axis != Axis.vertical) {
      return;
    }
    final maxExtent = metrics.maxScrollExtent;
    final atBottom = maxExtent <= 0.0 ||
        metrics.pixels >= (maxExtent - ApprovalOverlay.scrollBottomTolerancePx);
    if (atBottom && !_hasScrolledToBottom) {
      final phase = SchedulerBinding.instance.schedulerPhase;
      if (phase == SchedulerPhase.persistentCallbacks ||
          phase == SchedulerPhase.midFrameMicrotasks) {
        _schedulePostFrameScrollEvaluation();
      } else {
        setState(() {
          _hasScrolledToBottom = true;
        });
      }
    }
  }

  void _startHoldToAllow() {
    if (!mounted || !_canAllowNowLatest || _isHoldingAllow) {
      return;
    }
    setState(() {
      _isHoldingAllow = true;
    });
    _holdController.forward(from: 0.0);
  }

  void _cancelHoldToAllow() {
    if (!_isHoldingAllow &&
        !_holdController.isAnimating &&
        _holdController.value == 0.0) {
      return;
    }
    _holdController.stop();
    _holdController.reset();
    if (_isHoldingAllow) {
      _isHoldingAllow = false;
      if (mounted) {
        setState(() {});
      }
    }
  }

  void _stopHoldWithoutSetState() {
    _holdController.stop();
    _holdController.reset();
    _isHoldingAllow = false;
  }

  void _onHoldValueChanged() {
    if (_isHoldingAllow && _holdController.value >= 1.0) {
      _completeHoldToAllow();
    }
  }

  void _onHoldStatusChanged(AnimationStatus status) {
    if (status == AnimationStatus.completed) {
      _completeHoldToAllow();
    }
  }

  void _completeHoldToAllow() {
    if (!_isHoldingAllow) {
      return;
    }
    final targetRef = _activeApprovalRefLatest;
    _isHoldingAllow = false;
    _holdController.stop();
    _holdController.reset();

    if (targetRef != null && mounted) {
      // Re-verify all Allow preconditions at the exact instant 1500ms completes.
      final active = widget.controller.activeApproval;
      final now = (widget.nowProvider ?? widget.controller.currentNow)();
      final liveCanAllow = active != null &&
          active.approvalRef == targetRef &&
          _hasScrolledToBottom &&
          active.canAllowNow(
            isConnected: widget.controller.isConnected,
            now: now,
          );
      if (liveCanAllow) {
        widget.controller.allowApproval(targetRef);
      }
      setState(() {});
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
          _activeApprovalRefLatest = null;
          _canAllowNowLatest = false;
          _hasScrolledToBottom = false;
          _stopHoldWithoutSetState();
          return const SizedBox.shrink();
        }

        final item = queue.first;
        _resetForApprovalChange(item.approvalRef);

        final now = (widget.nowProvider ?? widget.controller.currentNow)();
        final isConnected = widget.controller.isConnected;
        final request = item.request;
        final remaining = item.remainingAt(now);
        final remainingSeconds = item.remainingSecondsAt(now);
        final totalTtlMs = request.totalTtl.inMilliseconds;
        final isExpired = item.isExpiredAt(now);
        final isNearExpiryLocked = item.isNearExpiryLockedAt(now);
        final isRedCountdown = !item.isForwarding &&
            !item.isResolved &&
            remaining <= ApprovalQueueItem.warningThreshold;
        final isAmberCountdown = !item.isForwarding &&
            !item.isResolved &&
            !isRedCountdown &&
            remaining <= ApprovalQueueItem.amberWarningThreshold;
        final isForwardingGrace = item.isForwarding && remainingSeconds <= 0;
        final progress = (totalTtlMs > 0 && !isExpired)
            ? (remaining.inMilliseconds / totalTtlMs).clamp(0.0, 1.0)
            : 0.0;

        final canDeny = item.canDeny(isConnected: isConnected, now: now);
        final canAllowWithoutScroll = item.canAllowNow(
          isConnected: isConnected,
          now: now,
        );
        final canAllowNow = canAllowWithoutScroll && _hasScrolledToBottom;
        final canDismiss = item.canDismiss(isConnected: isConnected, now: now);

        _activeApprovalRefLatest = item.approvalRef;
        _canAllowNowLatest = canAllowNow;
        if (_isHoldingAllow && !canAllowNow) {
          _stopHoldWithoutSetState();
        }

        final isFailureTerminal = item.isUnknownResult ||
            (item.isResolved &&
                item.outcome != null &&
                ApprovalOutcome.isFailureOutcome(item.outcome!));
        final isDeniedTerminal =
            item.isResolved && item.outcome == ApprovalOutcome.denied;
        final isAllowedTerminal =
            item.isResolved && item.outcome == ApprovalOutcome.allowed;
        final isSuccessTerminal = isDeniedTerminal || isAllowedTerminal;

        final countdownColor = !item.hashValid || isFailureTerminal
            ? ApprovalOverlay.redAlertColor
            : isSuccessTerminal
                ? DarkGlassPalette.successGlow
                : item.isForwarding
                    ? ApprovalOverlay.cyanAlertColor
                    : (isExpired || isRedCountdown)
                        ? ApprovalOverlay.redAlertColor
                        : isAmberCountdown
                            ? ApprovalOverlay.amberAlertColor
                            : ApprovalOverlay.cyanAlertColor;

        final borderGlowColor = isSuccessTerminal
            ? DarkGlassPalette.successGlow
            : (!item.hashValid ||
                    !item.effectiveContentComplete ||
                    !isConnected ||
                    isFailureTerminal ||
                    isExpired ||
                    isRedCountdown)
                ? ApprovalOverlay.redAlertColor
                : isAmberCountdown
                    ? ApprovalOverlay.amberAlertColor
                    : ApprovalOverlay.cyanAlertColor;

        final String countdownLabel;
        if (isForwardingGrace) {
          countdownLabel = '等待執行…';
        } else if (isAllowedTerminal && remainingSeconds <= 0) {
          countdownLabel = '已允許';
        } else if (isDeniedTerminal && remainingSeconds <= 0) {
          countdownLabel = '已拒絕';
        } else if (item.isResolved &&
            item.outcome == ApprovalOutcome.alreadyResolved &&
            remainingSeconds <= 0) {
          countdownLabel = '已處理';
        } else if (item.isUnknownResult && remainingSeconds <= 0) {
          countdownLabel = '結果不明';
        } else if (isFailureTerminal && remainingSeconds <= 0) {
          countdownLabel =
              item.pendingDecision == ApprovalDecisionMessage.decisionAllow
                  ? '未能允許'
                  : '未能拒絕';
        } else if (isExpired) {
          countdownLabel = '已逾時';
        } else {
          countdownLabel = '剩餘 ${remainingSeconds}s';
        }

        final showScrollHint = canAllowWithoutScroll && !_hasScrolledToBottom;

        return KeyedSubtree(
          key: const Key('approval_overlay_root'),
          child: Listener(
            key: const Key('approval_overlay_barrier'),
            behavior: HitTestBehavior.opaque,
            onPointerDown: (_) {
              // Opaque barrier absorbs outside touches and never dismisses overlay
              // or leaks tap/long-press gestures to widgets underneath.
            },
            child: Material(
              color: const Color(0xF5050914),
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                  child: AnimatedBuilder(
                    animation: _breatheController,
                    builder: (BuildContext context, Widget? child) {
                      final pulse =
                          item.isResolved ? 0.45 : _breatheController.value;
                      return Container(
                        key: const Key('approval_overlay_card'),
                        padding: const EdgeInsets.fromLTRB(14, 10, 14, 10),
                        decoration: _buildBreathingCardDecoration(
                          glowColor: borderGlowColor,
                          pulse: pulse,
                        ),
                        child: child,
                      );
                    },
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: <Widget>[
                        _buildTopInfoBar(
                          item: item,
                          queueLength: queue.length,
                          countdownLabel: countdownLabel,
                          progress: isForwardingGrace ? null : progress,
                          countdownColor: countdownColor,
                          isUrgentCountdown: isRedCountdown || isExpired,
                        ),
                        const SizedBox(height: 6),
                        ..._buildAlertBanners(
                          item: item,
                          isConnected: isConnected,
                          isExpired: isExpired,
                          isNearExpiryLocked: isNearExpiryLocked,
                        ),
                        Expanded(
                          child: _buildContentBox(
                            request: request,
                            accentColor: borderGlowColor,
                            showScrollHint: showScrollHint,
                          ),
                        ),
                        const SizedBox(height: 8),
                        _buildBottomActionBar(
                          item: item,
                          isConnected: isConnected,
                          isExpired: isExpired,
                          isNearExpiryLocked: isNearExpiryLocked,
                          canDeny: canDeny,
                          canAllowNow: canAllowNow,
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

  BoxDecoration _buildBreathingCardDecoration({
    required Color glowColor,
    required double pulse,
  }) {
    final topColor = Color.alphaBlend(
      ColorUtils.withAlphaFactor(Colors.white, 0.08),
      Color.alphaBlend(
        ColorUtils.withAlphaFactor(glowColor, 0.10 + 0.05 * pulse),
        ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceElevated, 0.88),
      ),
    );
    final bottomColor =
        ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceBase, 0.84);
    final borderColor = ColorUtils.withAlphaFactor(
      glowColor,
      0.48 + 0.47 * pulse,
    );

    return BoxDecoration(
      borderRadius: BorderRadius.circular(18),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[topColor, bottomColor],
      ),
      border: Border.all(
        color: borderColor,
        width: 1.6 + 1.4 * pulse,
      ),
      boxShadow: <BoxShadow>[
        BoxShadow(
          color: ColorUtils.withAlphaFactor(Colors.black, 0.48),
          blurRadius: 16,
          offset: const Offset(0, 6),
        ),
        BoxShadow(
          color: ColorUtils.withAlphaFactor(glowColor, 0.14 + 0.28 * pulse),
          blurRadius: 12.0 + 14.0 * pulse,
          spreadRadius: 0.5 + 2.0 * pulse,
        ),
      ],
    );
  }

  Widget _buildTopInfoBar({
    required ApprovalQueueItem item,
    required int queueLength,
    required String countdownLabel,
    required double? progress,
    required Color countdownColor,
    required bool isUrgentCountdown,
  }) {
    final request = item.request;
    final kindLabel = _kindBadgeLabel(request.kind);
    final kindColor = _kindBadgeColor(request.kind);

    return Row(
      key: const Key('approval_top_bar'),
      children: <Widget>[
        Icon(
          Icons.gpp_maybe_rounded,
          size: 20,
          color: countdownColor,
        ),
        const SizedBox(width: 6),
        _buildMetaChip(
          key: const Key('approval_kind_badge'),
          label: kindLabel,
          color: kindColor,
          prominent: true,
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
        if (queueLength > 1) ...<Widget>[
          const SizedBox(width: 6),
          _buildMetaChip(
            key: const Key('approval_queue_badge'),
            label: '1 / $queueLength',
            color: ApprovalOverlay.amberAlertColor,
            prominent: true,
          ),
        ],
        const SizedBox(width: 10),
        SizedBox(
          width: 132,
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
                  fontSize: isUrgentCountdown ? 14.0 : 13.0,
                  fontWeight:
                      isUrgentCountdown ? FontWeight.w800 : FontWeight.w700,
                ),
              ),
              const SizedBox(height: 4),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: SizedBox(
                  height: 7,
                  child: LinearProgressIndicator(
                    key: const Key('approval_countdown_bar'),
                    value: progress,
                    backgroundColor:
                        ColorUtils.withAlphaFactor(Colors.white, 0.14),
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
    bool prominent = false,
  }) {
    return Container(
      key: key,
      padding: EdgeInsets.symmetric(
        horizontal: prominent ? 9 : 8,
        vertical: prominent ? 3.5 : 3,
      ),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: ColorUtils.withAlphaFactor(
          color,
          prominent ? 0.28 : (subtle ? 0.12 : 0.18),
        ),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(
            color,
            prominent ? 0.85 : (subtle ? 0.28 : 0.55),
          ),
          width: prominent ? 1.2 : 1.0,
        ),
      ),
      child: Text(
        label,
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: TextStyle(
          color: subtle ? const Color(0xFFE2E8F0) : Colors.white,
          fontSize: prominent ? 11.5 : 11.5,
          fontWeight: prominent ? FontWeight.w800 : FontWeight.w600,
          letterSpacing: prominent ? 0.4 : 0.0,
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

    if (!item.effectiveContentComplete) {
      banners.add(
        _buildBanner(
          key: const Key('approval_incomplete_banner'),
          icon: Icons.warning_amber_rounded,
          color: ApprovalOverlay.redAlertColor,
          text: '內容不完整或已被截斷，已鎖定允許操作，請於電腦端確認',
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
      spaced.add(const SizedBox(height: 5));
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
      final isAllow =
          item.pendingDecision == ApprovalDecisionMessage.decisionAllow ||
              item.outcome == ApprovalOutcome.allowRequested;
      return _BannerData(
        icon: Icons.hourglass_top_rounded,
        color: widget.accentColor,
        text: item.statusMessage ??
            (isAllow ? '已送出，等待電腦端執行允許…' : '已送出，等待電腦端執行拒絕…'),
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
      if (outcome == ApprovalOutcome.allowed) {
        return _BannerData(
          icon: Icons.check_circle_rounded,
          color: DarkGlassPalette.successGlow,
          text: item.statusMessage ?? '已允許此請求',
        );
      }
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
        text: item.statusMessage ??
            (item.pendingDecision == ApprovalDecisionMessage.decisionAllow
                ? '未能替你允許，請直接於電腦端處理'
                : '未能替你拒絕，請直接於電腦端處理（不會自動允許）'),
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
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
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
                height: 1.22,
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
    required bool showScrollHint,
  }) {
    return Container(
      key: const Key('approval_content_area'),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: const Color(0xFF070D1A),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(accentColor, 0.34),
          width: 1,
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 7),
            decoration: BoxDecoration(
              color: ColorUtils.withAlphaFactor(Colors.white, 0.05),
              border: Border(
                bottom: BorderSide(
                  color: ColorUtils.withAlphaFactor(Colors.white, 0.12),
                ),
              ),
            ),
            child: Text(
              request.title,
              key: const Key('approval_title_text'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: const TextStyle(
                color: Colors.white,
                fontSize: 20,
                fontWeight: FontWeight.w800,
                height: 1.2,
              ),
            ),
          ),
          Expanded(
            child: LayoutBuilder(
              builder: (BuildContext context, BoxConstraints constraints) {
                return NotificationListener<ScrollMetricsNotification>(
                  onNotification: (ScrollMetricsNotification notification) {
                    _handleScrollMetrics(notification.metrics);
                    return false;
                  },
                  child: NotificationListener<ScrollNotification>(
                    onNotification: (ScrollNotification notification) {
                      if (notification.metrics.axis == Axis.vertical) {
                        _handleScrollMetrics(notification.metrics);
                      }
                      return false;
                    },
                    child: SingleChildScrollView(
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
                    ),
                  ),
                );
              },
            ),
          ),
          if (showScrollHint)
            Container(
              key: const Key('approval_scroll_hint'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                color: ColorUtils.withAlphaFactor(
                  ApprovalOverlay.amberAlertColor,
                  0.16,
                ),
                border: Border(
                  top: BorderSide(
                    color: ColorUtils.withAlphaFactor(
                      ApprovalOverlay.amberAlertColor,
                      0.45,
                    ),
                  ),
                ),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: <Widget>[
                  Icon(
                    Icons.keyboard_double_arrow_down_rounded,
                    size: 16,
                    color: ApprovalOverlay.amberAlertColor,
                  ),
                  SizedBox(width: 6),
                  Flexible(
                    child: Text(
                      '請捲動內容至底端以解鎖允許',
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: TextStyle(
                        color: Color(0xFFFDE68A),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildBottomActionBar({
    required ApprovalQueueItem item,
    required bool isConnected,
    required bool isExpired,
    required bool isNearExpiryLocked,
    required bool canDeny,
    required bool canAllowNow,
    required bool canDismiss,
  }) {
    final isDenySending = item.isSending &&
        item.pendingDecision != ApprovalDecisionMessage.decisionAllow;
    final isDenyForwarding = item.isForwarding &&
        item.pendingDecision != ApprovalDecisionMessage.decisionAllow;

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
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(12),
            ),
          ),
          icon: (isDenySending || isDenyForwarding)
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
            isDenySending
                ? '傳送中...'
                : (isDenyForwarding ? '等待電腦端執行…' : '拒絕（Deny）'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              fontSize: 13.5,
              fontWeight: FontWeight.w700,
            ),
          ),
        ),
        const SizedBox(width: 10),
        Expanded(
          child: _buildHoldToAllowButton(
            item: item,
            isConnected: isConnected,
            isExpired: isExpired,
            isNearExpiryLocked: isNearExpiryLocked,
            canAllowNow: canAllowNow,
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
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 12),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
            icon: const Icon(Icons.close_rounded, size: 17),
            label: const Text(
              '關閉通知（留由電腦處理）',
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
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

  Widget _buildHoldToAllowButton({
    required ApprovalQueueItem item,
    required bool isConnected,
    required bool isExpired,
    required bool isNearExpiryLocked,
    required bool canAllowNow,
  }) {
    final isAllowSending = item.isSending &&
        item.pendingDecision == ApprovalDecisionMessage.decisionAllow;
    final isAllowForwarding = item.isForwarding &&
        item.pendingDecision == ApprovalDecisionMessage.decisionAllow;
    final isAllowedDone =
        item.isResolved && item.outcome == ApprovalOutcome.allowed;

    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: canAllowNow ? (_) => _startHoldToAllow() : null,
      onPointerUp: (_) => _cancelHoldToAllow(),
      onPointerCancel: (_) => _cancelHoldToAllow(),
      child: GestureDetector(
        key: const Key('approval_allow_button'),
        behavior: HitTestBehavior.opaque,
        onTapDown: canAllowNow ? (_) => _startHoldToAllow() : null,
        onTapUp: (_) => _cancelHoldToAllow(),
        onTapCancel: _cancelHoldToAllow,
        child: AnimatedBuilder(
        animation: _holdController,
        builder: (BuildContext context, Widget? _) {
          final holdProgress = canAllowNow ? _holdController.value : 0.0;
          final remainingHoldSec =
              (ApprovalOverlay.holdToAllowDuration.inMilliseconds *
                      (1.0 - holdProgress)) /
                  1000.0;

          final String label;
          final IconData? leadingIcon;
          final bool showSpinner = isAllowSending || isAllowForwarding;

          if (isAllowSending) {
            label = '傳送允許中...';
            leadingIcon = null;
          } else if (isAllowForwarding) {
            label = '等待電腦端執行允許…';
            leadingIcon = null;
          } else if (isAllowedDone) {
            label = '已允許此請求';
            leadingIcon = Icons.check_circle_rounded;
          } else if (canAllowNow) {
            if (_isHoldingAllow) {
              label =
                  '持續按住允許中… ${remainingHoldSec.clamp(0.0, 1.5).toStringAsFixed(1)}s';
              leadingIcon = Icons.touch_app_rounded;
            } else {
              label = '長按 1.5 秒允許（Allow）';
              leadingIcon = Icons.check_circle_outline_rounded;
            }
          } else {
            label = _allowLockedReasonLabel(
              item: item,
              isConnected: isConnected,
              isExpired: isExpired,
              isNearExpiryLocked: isNearExpiryLocked,
            );
            leadingIcon = Icons.lock_outline_rounded;
          }

          final Color baseColor = isAllowedDone
              ? DarkGlassPalette.successGlow
              : (canAllowNow
                  ? DarkGlassPalette.successGlow
                  : const Color(0xFF475569));

          final Color bgColor = canAllowNow
              ? ColorUtils.withAlphaFactor(baseColor, 0.22)
              : isAllowedDone
                  ? ColorUtils.withAlphaFactor(baseColor, 0.28)
                  : ColorUtils.withAlphaFactor(baseColor, 0.20);

          final Color borderColor = canAllowNow
              ? ColorUtils.withAlphaFactor(
                  baseColor,
                  _isHoldingAllow ? 0.95 : 0.72,
                )
              : ColorUtils.withAlphaFactor(baseColor, 0.40);

          final Color fgColor = (canAllowNow || isAllowedDone || showSpinner)
              ? Colors.white
              : ColorUtils.withAlphaFactor(Colors.white, 0.58);

          return ClipRRect(
            borderRadius: BorderRadius.circular(12),
            child: Container(
              height: 44,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(12),
                color: bgColor,
                border: Border.all(
                  color: borderColor,
                  width: _isHoldingAllow ? 1.8 : 1.2,
                ),
              ),
              child: Stack(
                fit: StackFit.expand,
                children: <Widget>[
                  if (holdProgress > 0.0)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FractionallySizedBox(
                        key: const Key('approval_allow_hold_progress'),
                        widthFactor: holdProgress.clamp(0.0, 1.0),
                        heightFactor: 1.0,
                        child: ColoredBox(
                          color: ColorUtils.withAlphaFactor(
                            DarkGlassPalette.successGlow,
                            0.68,
                          ),
                        ),
                      ),
                    ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 12),
                    child: Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: <Widget>[
                        if (showSpinner)
                          const SizedBox(
                            width: 16,
                            height: 16,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.2,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(Colors.white),
                            ),
                          )
                        else if (leadingIcon != null)
                          Icon(leadingIcon, size: 18, color: fgColor),
                        const SizedBox(width: 8),
                        Flexible(
                          child: Text(
                            label,
                            key: const Key('approval_allow_button_label'),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              color: fgColor,
                              fontSize: 13.5,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
      ),
    );
  }

  String _allowLockedReasonLabel({
    required ApprovalQueueItem item,
    required bool isConnected,
    required bool isExpired,
    required bool isNearExpiryLocked,
  }) {
    if (!item.hashValid) {
      return '雜湊失敗已鎖定';
    }
    if (!isConnected) {
      return '已斷線鎖定';
    }
    if (item.isResolved || item.isUnknownResult || isExpired) {
      return '操作已鎖定';
    }
    if (item.isSending || item.isForwarding) {
      return '處理中已鎖定';
    }
    if (!item.effectiveContentComplete) {
      return '內容截斷已鎖定';
    }
    if (!item.request.isAllowEligibleKind) {
      return '此類型禁止允許';
    }
    if (!item.request.serverAllowsAction) {
      return '僅限電腦端允許';
    }
    if (isNearExpiryLocked) {
      return '餘 3 秒內已鎖定';
    }
    if (!_hasScrolledToBottom) {
      return '請先捲到底';
    }
    return '操作已鎖定';
  }

  String _kindBadgeLabel(String kind) {
    return switch (kind.trim().toLowerCase()) {
      'command' => 'COMMAND',
      'file_edit' => 'FILE EDIT',
      'other' => 'OTHER',
      final String other when other.isNotEmpty => other.toUpperCase(),
      _ => 'OTHER',
    };
  }

  Color _kindBadgeColor(String kind) {
    return switch (kind.trim().toLowerCase()) {
      'command' => ApprovalOverlay.cyanAlertColor,
      'file_edit' => const Color(0xFF818CF8),
      _ => const Color(0xFF94A3B8),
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
