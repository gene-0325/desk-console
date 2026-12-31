import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/agy_usage_card.dart';
import 'package:desk_console/ui/widgets/ai_sessions_card.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/ui/widgets/sparkline_chart.dart';
import 'package:desk_console/utils/color_utils.dart';
import 'package:desk_console/utils/format_utils.dart';

/// Page 2 (M2): Real-time PC system telemetry dashboard styled with zero-blur
/// Dark Glassmorphism (`dark_glass`).
///
/// Displays CPU (% + bar + 60s sparkline), Memory (% + bar + used/total GB),
/// System Uptime, Network (live down/up rates + 60s dual-color sparkline),
/// and an optional GPU card that renders ONLY when `metrics.gpu != null`.
class MetricsPage extends StatelessWidget {
  const MetricsPage({
    super.key,
    required this.controller,
    required this.accentColor,
    this.onOpenSettings,
    this.nowProvider,
    this.agyCountdownRefreshInterval = const Duration(seconds: 30),
  });

  final DeskConsoleController controller;
  final Color accentColor;
  final VoidCallback? onOpenSettings;
  final DateTime Function()? nowProvider;
  final Duration agyCountdownRefreshInterval;

  /// Agents whose unreadable process-detection cards are replaced by
  /// [AgyUsageCard] in Protocol v0.5 (Codex remains in [AiSessionsCard]).
  static const Set<String> _replacedProcessAgents = <String>{
    'claude',
    'antigravity',
  };

  static const Color _cpuColor = Color(0xFF38BDF8);
  static const Color _memoryColor = Color(0xFF818CF8);
  static const Color _netDownColor = Color(0xFF22D3EE);
  static const Color _netUpColor = Color(0xFFC084FC);
  static const Color _gpuColor = Color(0xFF10B981);

  List<AiSessionInfo> _visibleAiSessions() {
    return controller.aiSessions
        .where(
          (AiSessionInfo s) =>
              !_replacedProcessAgents.contains(s.agent.trim().toLowerCase()),
        )
        .toList(growable: false);
  }

  Widget _buildAgyUsageCard(AgyUsageMessage usage) {
    return AgyUsageCard(
      usage: usage,
      accentColor: accentColor,
      isRefreshing: controller.isAgyUsageRefreshing,
      cooldownRemainingSeconds: controller.agyCooldownRemainingSeconds,
      canRefresh: controller.isConnected,
      refreshErrorMessage: controller.agyRefreshErrorMessage,
      onRefresh: controller.refreshAgyUsage,
      nowProvider: nowProvider,
      countdownRefreshInterval: agyCountdownRefreshInterval,
    );
  }

  @override
  Widget build(BuildContext context) {
    final metrics = controller.latestMetrics;
    final aiSessions = _visibleAiSessions();
    final agyUsage = controller.agyUsage;
    final hasAiSessions = aiSessions.isNotEmpty;
    final hasAgyUsage = agyUsage != null;

    if (metrics == null) {
      if (!hasAiSessions && !hasAgyUsage) {
        return _buildWaitingState();
      }
      if (!hasAgyUsage) {
        return Column(
          children: <Widget>[
            Expanded(child: _buildWaitingState()),
            const SizedBox(height: 8),
            AiSessionsCard(
              sessions: aiSessions,
              accentColor: accentColor,
              note: controller.aiSessionsNote,
              nowProvider: nowProvider,
            ),
          ],
        );
      }
      return SingleChildScrollView(
        key: const Key('metrics_scroll_view'),
        physics: const BouncingScrollPhysics(),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            if (!controller.isConnected) ...<Widget>[
              _buildDisconnectedBanner(),
              const SizedBox(height: 8),
            ],
            _buildAgyUsageCard(agyUsage),
            if (hasAiSessions) ...<Widget>[
              const SizedBox(height: 8),
              AiSessionsCard(
                sessions: aiSessions,
                accentColor: accentColor,
                note: controller.aiSessionsNote,
                nowProvider: nowProvider,
              ),
            ],
            const SizedBox(height: 8),
            _buildWaitingState(),
          ],
        ),
      );
    }

    final isStale = !controller.isConnected;
    final hasGpu = metrics.gpu != null;
    final compact = hasAiSessions || hasAgyUsage;
    final cardPadding = compact ? 10.0 : 14.0;
    final rowGap = compact ? 8.0 : 10.0;

    if (!hasAgyUsage) {
      return Column(
        children: <Widget>[
          if (isStale) ...<Widget>[
            _buildDisconnectedBanner(),
            SizedBox(height: rowGap),
          ],
          Expanded(
            flex: 5,
            child: Row(
              children: <Widget>[
                Expanded(
                  child: _buildCpuCard(
                    metrics,
                    cardPadding: cardPadding,
                    compact: compact,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: _buildMemoryCard(
                    metrics,
                    cardPadding: cardPadding,
                    compact: compact,
                  ),
                ),
              ],
            ),
          ),
          SizedBox(height: rowGap),
          Expanded(
            flex: 5,
            child: Row(
              children: <Widget>[
                Expanded(
                  flex: hasGpu ? 6 : 1,
                  child: _buildNetworkCard(
                    metrics,
                    cardPadding: cardPadding,
                    compact: compact,
                  ),
                ),
                if (hasGpu) ...<Widget>[
                  const SizedBox(width: 10),
                  Expanded(
                    flex: 5,
                    child: _buildGpuCard(
                      metrics,
                      metrics.gpu!,
                      cardPadding: cardPadding,
                      compact: compact,
                    ),
                  ),
                ],
              ],
            ),
          ),
          if (hasAiSessions) ...<Widget>[
            SizedBox(height: rowGap),
            AiSessionsCard(
              sessions: aiSessions,
              accentColor: accentColor,
              note: controller.aiSessionsNote,
              nowProvider: nowProvider,
            ),
          ],
        ],
      );
    }

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final metricRowHeight =
            (constraints.maxHeight * 0.25).clamp(136.0, 162.0);

        return SingleChildScrollView(
          key: const Key('metrics_scroll_view'),
          physics: const BouncingScrollPhysics(),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              if (isStale) ...<Widget>[
                _buildDisconnectedBanner(),
                SizedBox(height: rowGap),
              ],
              SizedBox(
                height: metricRowHeight,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      child: _buildCpuCard(
                        metrics,
                        cardPadding: cardPadding,
                        compact: true,
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _buildMemoryCard(
                        metrics,
                        cardPadding: cardPadding,
                        compact: true,
                      ),
                    ),
                  ],
                ),
              ),
              SizedBox(height: rowGap),
              SizedBox(
                height: metricRowHeight,
                child: Row(
                  children: <Widget>[
                    Expanded(
                      flex: hasGpu ? 6 : 1,
                      child: _buildNetworkCard(
                        metrics,
                        cardPadding: cardPadding,
                        compact: true,
                      ),
                    ),
                    if (hasGpu) ...<Widget>[
                      const SizedBox(width: 10),
                      Expanded(
                        flex: 5,
                        child: _buildGpuCard(
                          metrics,
                          metrics.gpu!,
                          cardPadding: cardPadding,
                          compact: true,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              SizedBox(height: rowGap),
              _buildAgyUsageCard(agyUsage),
              if (hasAiSessions) ...<Widget>[
                SizedBox(height: rowGap),
                AiSessionsCard(
                  sessions: aiSessions,
                  accentColor: accentColor,
                  note: controller.aiSessionsNote,
                  nowProvider: nowProvider,
                ),
              ],
            ],
          ),
        );
      },
    );
  }

  Widget _buildDisconnectedBanner() {
    final isReconnecting =
        controller.connectionState == ConsoleConnectionState.reconnecting ||
            controller.connectionState == ConsoleConnectionState.connecting;
    final tint = isReconnecting
        ? DarkGlassPalette.warningGlow
        : DarkGlassPalette.failureGlow;
    final label = isReconnecting
        ? '電腦端重連中，暫顯示最後一筆數據'
        : '目前未連線，暫顯示最後一筆數據';

    return Container(
      key: const Key('metrics_stale_banner'),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: ColorUtils.withAlphaFactor(tint, 0.14),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(tint, 0.45),
        ),
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Icon(
            isReconnecting ? Icons.sync : Icons.wifi_off,
            size: 15,
            color: tint,
          ),
          const SizedBox(width: 6),
          Flexible(
            child: Text(
              label,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: tint,
                fontSize: 12,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildCpuCard(
    SystemMetrics metrics, {
    required double cardPadding,
    required bool compact,
  }) {
    final cpuColor = _thresholdColor(metrics.cpuPercent, _cpuColor);
    final cpuTemp = metrics.temperatures?.cpuC;

    return Container(
      key: const Key('metrics_cpu_card'),
      padding: EdgeInsets.all(cardPadding),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: cpuColor,
        borderRadius: 18,
        tintStrength: 0.08,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.memory_rounded, size: 16, color: cpuColor),
              const SizedBox(width: 6),
              const Text(
                'CPU',
                style: TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              if (cpuTemp != null) ...<Widget>[
                _buildPillBadge(
                  '${cpuTemp.round()}°C',
                  color: DarkGlassPalette.warningGlow,
                ),
                const SizedBox(width: 8),
              ],
              Text(
                '${metrics.cpuPercent.toStringAsFixed(1)}%',
                key: const Key('metrics_cpu_value'),
                style: TextStyle(
                  color: const Color(0xFFF8FAFC),
                  fontSize: compact ? 22 : 26,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 5 : 8),
          _buildGlowingProgressBar(
            fraction: metrics.cpuPercent / 100.0,
            color: cpuColor,
            height: compact ? 6 : 8,
          ),
          SizedBox(height: compact ? 5 : 8),
          Expanded(
            child: SparklineChart(
              key: const Key('metrics_cpu_sparkline'),
              maxValue: 100.0,
              series: <SparklineSeries>[
                SparklineSeries(
                  values: controller.cpuHistory,
                  color: cpuColor,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildMemoryCard(
    SystemMetrics metrics, {
    required double cardPadding,
    required bool compact,
  }) {
    final memColor = _thresholdColor(metrics.memoryPercent, _memoryColor);
    final memoryPair = FormatUtils.formatGigabytesPair(
      metrics.memoryUsedBytes,
      metrics.memoryTotalBytes,
    );
    final uptimeText = FormatUtils.formatUptime(metrics.uptimeSeconds);

    return Container(
      key: const Key('metrics_memory_card'),
      padding: EdgeInsets.all(cardPadding),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: memColor,
        borderRadius: 18,
        tintStrength: 0.08,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.sd_storage_outlined, size: 16, color: memColor),
              const SizedBox(width: 6),
              const Text(
                '記憶體',
                style: TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Text(
                '${metrics.memoryPercent.toStringAsFixed(1)}%',
                key: const Key('metrics_memory_value'),
                style: TextStyle(
                  color: const Color(0xFFF8FAFC),
                  fontSize: compact ? 22 : 26,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 5 : 8),
          _buildGlowingProgressBar(
            fraction: metrics.memoryPercent / 100.0,
            color: memColor,
            height: compact ? 6 : 8,
          ),
          SizedBox(height: compact ? 6 : 10),
          Expanded(
            child: Column(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: <Widget>[
                Row(
                  children: <Widget>[
                    Text(
                      '已用 / 總量',
                      style: TextStyle(
                        color: ColorUtils.withAlphaFactor(Colors.white, 0.56),
                        fontSize: compact ? 11.5 : 12,
                      ),
                    ),
                    const Spacer(),
                    Flexible(
                      child: Text(
                        memoryPair,
                        key: const Key('metrics_memory_detail'),
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: const Color(0xFFE2E8F0),
                          fontSize: compact ? 13.5 : 15,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  ],
                ),
                Container(
                  padding: EdgeInsets.symmetric(
                    horizontal: 10,
                    vertical: compact ? 4 : 7,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(12),
                    color: ColorUtils.withAlphaFactor(Colors.white, 0.04),
                    border: Border.all(
                      color: ColorUtils.withAlphaFactor(Colors.white, 0.08),
                    ),
                  ),
                  child: Row(
                    children: <Widget>[
                      Icon(
                        Icons.schedule_rounded,
                        size: 14,
                        color: accentColor,
                      ),
                      const SizedBox(width: 6),
                      Text(
                        '運行時間',
                        style: TextStyle(
                          color: ColorUtils.withAlphaFactor(Colors.white, 0.62),
                          fontSize: compact ? 11.5 : 12,
                        ),
                      ),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          uptimeText,
                          key: const Key('metrics_uptime_value'),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            color: const Color(0xFFF8FAFC),
                            fontSize: compact ? 12.5 : 13.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildNetworkCard(
    SystemMetrics metrics, {
    required double cardPadding,
    required bool compact,
  }) {
    final downText = FormatUtils.formatTransferRate(metrics.netDownloadBps);
    final upText = FormatUtils.formatTransferRate(metrics.netUploadBps);

    return Container(
      key: const Key('metrics_network_card'),
      padding: EdgeInsets.all(cardPadding),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: _netDownColor,
        borderRadius: 18,
        tintStrength: 0.07,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              const Icon(
                Icons.swap_vert_rounded,
                size: 16,
                color: _netDownColor,
              ),
              const SizedBox(width: 6),
              const Text(
                '網路',
                style: TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: <Widget>[
                    _buildRateStat(
                      key: const Key('metrics_net_down_value'),
                      prefix: '↓',
                      value: downText,
                      color: _netDownColor,
                      compact: compact,
                    ),
                    const SizedBox(width: 10),
                    _buildRateStat(
                      key: const Key('metrics_net_up_value'),
                      prefix: '↑',
                      value: upText,
                      color: _netUpColor,
                      compact: compact,
                    ),
                  ],
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 5 : 8),
          Expanded(
            child: SparklineChart(
              key: const Key('metrics_network_sparkline'),
              minAutoCeiling: 1024.0,
              series: <SparklineSeries>[
                SparklineSeries(
                  values: controller.netDownHistory,
                  color: _netDownColor,
                ),
                SparklineSeries(
                  values: controller.netUpHistory,
                  color: _netUpColor,
                  fillArea: false,
                  strokeWidth: 1.8,
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGpuCard(
    SystemMetrics metrics,
    GpuMetrics gpu, {
    required double cardPadding,
    required bool compact,
  }) {
    final gpuColor = _thresholdColor(gpu.utilizationPercent, _gpuColor);
    final vramPair = FormatUtils.formatGigabytesPair(
      gpu.vramUsedBytes,
      gpu.vramTotalBytes,
    );
    final vramPercent = gpu.vramTotalBytes > 0
        ? (gpu.vramUsedBytes / gpu.vramTotalBytes).clamp(0.0, 1.0)
        : 0.0;
    final gpuTemp = metrics.effectiveGpuTemperatureC;

    return Container(
      key: const Key('metrics_gpu_card'),
      padding: EdgeInsets.all(cardPadding),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: gpuColor,
        borderRadius: 18,
        tintStrength: 0.08,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.developer_board_rounded, size: 16, color: gpuColor),
              const SizedBox(width: 6),
              Expanded(
                child: Text(
                  gpu.name ?? 'GPU',
                  key: const Key('metrics_gpu_name'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFCBD5E1),
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              if (gpuTemp != null) ...<Widget>[
                const SizedBox(width: 6),
                _buildPillBadge(
                  '${gpuTemp.round()}°C',
                  key: const Key('metrics_gpu_temp'),
                  color: gpuTemp >= 80
                      ? DarkGlassPalette.failureGlow
                      : DarkGlassPalette.warningGlow,
                ),
              ],
            ],
          ),
          SizedBox(height: compact ? 4 : 8),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                '${gpu.utilizationPercent.toStringAsFixed(1)}%',
                key: const Key('metrics_gpu_value'),
                style: TextStyle(
                  color: const Color(0xFFF8FAFC),
                  fontSize: compact ? 22 : 26,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
              ),
              const Spacer(),
              Text(
                'GPU 使用率',
                style: TextStyle(
                  color: ColorUtils.withAlphaFactor(Colors.white, 0.54),
                  fontSize: 11.5,
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 4 : 8),
          _buildGlowingProgressBar(
            fraction: gpu.utilizationPercent / 100.0,
            color: gpuColor,
            height: compact ? 6 : 8,
          ),
          const Spacer(),
          Row(
            children: <Widget>[
              Text(
                'VRAM',
                style: TextStyle(
                  color: ColorUtils.withAlphaFactor(Colors.white, 0.58),
                  fontSize: compact ? 11.5 : 12,
                ),
              ),
              const Spacer(),
              Flexible(
                child: Text(
                  vramPair,
                  key: const Key('metrics_gpu_vram'),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: const Color(0xFFE2E8F0),
                    fontSize: compact ? 12.5 : 13.5,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
            ],
          ),
          SizedBox(height: compact ? 4 : 6),
          _buildGlowingProgressBar(
            fraction: vramPercent,
            color: accentColor,
            height: compact ? 5 : 6,
          ),
        ],
      ),
    );
  }

  Widget _buildRateStat({
    required Key key,
    required String prefix,
    required String value,
    required Color color,
    required bool compact,
  }) {
    return Flexible(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Text(
            prefix,
            style: TextStyle(
              color: color,
              fontSize: compact ? 13 : 14,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(width: 3),
          Flexible(
            child: Text(
              value,
              key: key,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: const Color(0xFFF8FAFC),
                fontSize: compact ? 13.5 : 15,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildGlowingProgressBar({
    required double fraction,
    required Color color,
    double height = 8,
  }) {
    final clamped = fraction.isFinite ? fraction.clamp(0.0, 1.0) : 0.0;
    return ClipRRect(
      borderRadius: BorderRadius.circular(height),
      child: Container(
        height: height,
        color: ColorUtils.withAlphaFactor(Colors.white, 0.08),
        child: Align(
          alignment: Alignment.centerLeft,
          child: FractionallySizedBox(
            widthFactor: clamped,
            child: Container(
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(height),
                gradient: LinearGradient(
                  colors: <Color>[
                    ColorUtils.withAlphaFactor(color, 0.78),
                    color,
                  ],
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: ColorUtils.withAlphaFactor(color, 0.45),
                    blurRadius: 8,
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildPillBadge(
    String text, {
    Key? key,
    required Color color,
  }) {
    return Container(
      key: key,
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(999),
        color: ColorUtils.withAlphaFactor(color, 0.16),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(color, 0.55),
        ),
      ),
      child: Text(
        text,
        style: TextStyle(
          color: color,
          fontSize: 11.5,
          fontWeight: FontWeight.w700,
        ),
      ),
    );
  }

  Widget _buildWaitingState() {
    final state = controller.connectionState;
    final bool isConnecting = state == ConsoleConnectionState.connecting ||
        state == ConsoleConnectionState.reconnecting;
    final bool isConnected = state == ConsoleConnectionState.connected;

    final Color iconColor;
    final IconData icon;
    final String title;
    final String description;

    if (!controller.hasConfig) {
      iconColor = accentColor;
      icon = Icons.monitor_heart_outlined;
      title = '尚未連線至電腦端';
      description = '完成連線設定後，這裡會每秒顯示 CPU、記憶體、網路流量與 GPU 即時監測數據。';
    } else if (state == ConsoleConnectionState.authFailed) {
      iconColor = DarkGlassPalette.failureGlow;
      icon = Icons.lock_outline;
      title = '驗證失敗，無法接收數據';
      description = controller.authErrorMessage ?? '請至設定頁更新配對 Token 後重新連線。';
    } else if (isConnected) {
      iconColor = accentColor;
      icon = Icons.monitor_heart_outlined;
      title = '等待電腦端傳送系統數據...';
      description = '已連線至 ${controller.config!.displayEndpoint}，等待第一筆即時監測數據。';
    } else if (isConnecting) {
      iconColor = DarkGlassPalette.warningGlow;
      icon = Icons.wifi_tethering;
      title = '正在連線／重連中...';
      description = controller.nextReconnectDelay != null
          ? '無法連線至 ${controller.config!.displayEndpoint}，將於 ${controller.nextReconnectDelay!.inSeconds} 秒後自動重試。'
          : '正在連線至 ${controller.config!.displayEndpoint}...';
    } else {
      iconColor = DarkGlassPalette.failureGlow;
      icon = Icons.wifi_off;
      title = '未連線';
      description = '請確認電腦端 pc-agent 已啟動且位於相同區網。';
    }

    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 460),
          child: Container(
            key: const Key('metrics_waiting_panel'),
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
            decoration: DarkGlassPalette.cardDecoration(
              accentColor: iconColor,
              borderRadius: 20,
              tintStrength: 0.10,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 52,
                  height: 52,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ColorUtils.withAlphaFactor(iconColor, 0.14),
                    border: Border.all(
                      color: ColorUtils.withAlphaFactor(iconColor, 0.42),
                    ),
                  ),
                  child: Center(
                    child: (isConnected || isConnecting)
                        ? SizedBox(
                            width: 24,
                            height: 24,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.6,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(iconColor),
                            ),
                          )
                        : Icon(icon, size: 26, color: iconColor),
                  ),
                ),
                const SizedBox(height: 12),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 17,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  description,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: ColorUtils.withAlphaFactor(Colors.white, 0.72),
                    fontSize: 13,
                    height: 1.4,
                  ),
                ),
                if (onOpenSettings != null && !isConnected) ...<Widget>[
                  const SizedBox(height: 14),
                  OutlinedButton.icon(
                    onPressed: onOpenSettings,
                    icon: const Icon(Icons.settings),
                    label: const Text('前往設定'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _thresholdColor(double percent, Color baseColor) {
    if (percent >= 90) {
      return DarkGlassPalette.failureGlow;
    }
    if (percent >= 75) {
      return DarkGlassPalette.warningGlow;
    }
    return baseColor;
  }
}
