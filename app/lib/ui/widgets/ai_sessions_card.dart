import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';
import 'package:desk_console/utils/format_utils.dart';

/// Compact, strictly read-only dark-glass strip showing active local AI
/// agent sessions (`ai_sessions` — Protocol v0.4 Package C).
///
/// Renders zero interactive approval controls (read-only status only) and
/// uses zero `BackdropFilter` blur passes.
class AiSessionsCard extends StatelessWidget {
  const AiSessionsCard({
    super.key,
    required this.sessions,
    required this.accentColor,
    this.note,
    this.nowProvider,
  });

  final List<AiSessionInfo> sessions;
  final Color accentColor;
  final String? note;
  final DateTime Function()? nowProvider;

  static const double stripHeight = 64.0;

  static const Color _workingColor = Color(0xFF22C55E);
  static const Color _waitingColor = Color(0xFFF59E0B);
  static const Color _idleColor = Color(0xFF94A3B8);
  static const Color _unknownColor = Color(0xFF64748B);

  @override
  Widget build(BuildContext context) {
    if (sessions.isEmpty) {
      return const SizedBox.shrink();
    }

    final now = (nowProvider ?? DateTime.now)();

    return Container(
      key: const Key('ai_sessions_card'),
      height: stripHeight,
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: accentColor,
        borderRadius: 16,
        tintStrength: 0.07,
      ),
      child: Row(
        children: <Widget>[
          _buildHeader(),
          Container(
            width: 1,
            height: 32,
            margin: const EdgeInsets.symmetric(horizontal: 10),
            color: ColorUtils.withAlphaFactor(Colors.white, 0.12),
          ),
          Expanded(
            child: ListView.separated(
              key: const Key('ai_sessions_list'),
              scrollDirection: Axis.horizontal,
              physics: const BouncingScrollPhysics(),
              itemCount: sessions.length,
              separatorBuilder: (BuildContext _, int __) =>
                  const SizedBox(width: 8),
              itemBuilder: (BuildContext context, int index) {
                return _buildSessionChip(sessions[index], index, now);
              },
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildHeader() {
    return Column(
      mainAxisAlignment: MainAxisAlignment.center,
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: <Widget>[
        Row(
          mainAxisSize: MainAxisSize.min,
          children: <Widget>[
            Icon(Icons.smart_toy_outlined, size: 14, color: accentColor),
            const SizedBox(width: 4),
            const Text(
              'AI 狀態',
              style: TextStyle(
                color: Color(0xFFE2E8F0),
                fontSize: 11.5,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
        const SizedBox(height: 3),
        Text(
          '${sessions.length} 個工作階段',
          style: TextStyle(
            color: ColorUtils.withAlphaFactor(Colors.white, 0.52),
            fontSize: 10,
          ),
        ),
      ],
    );
  }

  Widget _buildSessionChip(AiSessionInfo session, int index, DateTime now) {
    final statusColor = _stateColor(session.state);
    final statusLabel = _stateLabel(session.state);
    final agentTitle = _displayAgentName(session.agent);
    final relativeTime = FormatUtils.formatRelativeTime(
      session.lastActivityAt,
      now: now,
    );
    final quota = session.quota;

    return Container(
      key: Key('ai_session_chip_$index'),
      constraints: const BoxConstraints(minWidth: 162, maxWidth: 230),
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(12),
        color: Color.alphaBlend(
          ColorUtils.withAlphaFactor(statusColor, 0.08),
          ColorUtils.withAlphaFactor(DarkGlassPalette.bgTopLeft, 0.56),
        ),
        border: Border.all(
          color: ColorUtils.withAlphaFactor(statusColor, 0.34),
        ),
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: <Widget>[
          Row(
            mainAxisSize: MainAxisSize.min,
            children: <Widget>[
              Container(
                key: Key('ai_session_dot_$index'),
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                  boxShadow: session.state == 'working' ||
                          session.state == 'waiting'
                      ? <BoxShadow>[
                          BoxShadow(
                            color: ColorUtils.withAlphaFactor(
                              statusColor,
                              0.68,
                            ),
                            blurRadius: 5,
                          ),
                        ]
                      : null,
                ),
              ),
              const SizedBox(width: 6),
              Flexible(
                child: Text(
                  agentTitle,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                    height: 1.1,
                  ),
                ),
              ),
              const SizedBox(width: 5),
              Text(
                statusLabel,
                style: TextStyle(
                  color: statusColor,
                  fontSize: 10.5,
                  fontWeight: FontWeight.w600,
                  height: 1.1,
                ),
              ),
              if (quota != null) ...<Widget>[
                const SizedBox(width: 6),
                Container(
                  key: Key('ai_session_quota_$index'),
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(999),
                    color: ColorUtils.withAlphaFactor(accentColor, 0.16),
                    border: Border.all(
                      color: ColorUtils.withAlphaFactor(accentColor, 0.45),
                    ),
                  ),
                  child: Text(
                    '額度 ${_formatQuotaPercent(quota.usedPercent)}',
                    style: TextStyle(
                      color: accentColor,
                      fontSize: 9.5,
                      fontWeight: FontWeight.w700,
                      height: 1.1,
                    ),
                  ),
                ),
              ],
            ],
          ),
          const SizedBox(height: 3),
          Row(
            children: <Widget>[
              Expanded(
                child: Text(
                  session.workspace,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color: ColorUtils.withAlphaFactor(Colors.white, 0.68),
                    fontSize: 10.5,
                    height: 1.1,
                  ),
                ),
              ),
              if (relativeTime.isNotEmpty) ...<Widget>[
                const SizedBox(width: 6),
                Text(
                  relativeTime,
                  key: Key('ai_session_time_$index'),
                  maxLines: 1,
                  style: TextStyle(
                    color: ColorUtils.withAlphaFactor(Colors.white, 0.46),
                    fontSize: 10,
                    height: 1.1,
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }

  static String _formatQuotaPercent(double usedPercent) {
    final rounded = usedPercent.roundToDouble();
    if ((usedPercent - rounded).abs() < 0.05) {
      return '${rounded.toInt()}%';
    }
    return '${usedPercent.toStringAsFixed(1)}%';
  }

  static String _displayAgentName(String raw) {
    return switch (raw.trim().toLowerCase()) {
      'antigravity' => 'Antigravity',
      'codex' => 'Codex',
      'claude' => 'Claude',
      final String other when other.isNotEmpty =>
        '${other[0].toUpperCase()}${other.substring(1)}',
      _ => 'AI',
    };
  }

  static Color _stateColor(String state) {
    return switch (state) {
      'working' => _workingColor,
      'waiting' => _waitingColor,
      'idle' => _idleColor,
      _ => _unknownColor,
    };
  }

  static String _stateLabel(String state) {
    return switch (state) {
      'working' => '執行中',
      'waiting' => '等待中',
      'idle' => '閒置',
      _ => '未知',
    };
  }
}
