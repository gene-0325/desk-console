import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:desk_console/services/device_control_service.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';
import 'package:desk_console/utils/format_utils.dart';

/// Page 3 (M3): Oversized local digital clock, Traditional Chinese date,
/// PC connection status card, and phone battery & charging status card.
class ClockStatusPage extends StatefulWidget {
  const ClockStatusPage({
    super.key,
    required this.controller,
    required this.deviceControlService,
    required this.accentColor,
    this.nowProvider,
    this.batteryRefreshInterval = const Duration(seconds: 15),
  });

  final DeskConsoleController controller;
  final DeviceControlService deviceControlService;
  final Color accentColor;
  final DateTime Function()? nowProvider;
  final Duration batteryRefreshInterval;

  @override
  State<ClockStatusPage> createState() => _ClockStatusPageState();
}

class _ClockStatusPageState extends State<ClockStatusPage> {
  late DateTime _now;
  BatteryStatus _battery = BatteryStatus.unknown;
  Timer? _clockTimer;
  Timer? _batteryTimer;

  DateTime _currentTime() => (widget.nowProvider ?? DateTime.now)();

  @override
  void initState() {
    super.initState();
    _now = _currentTime();
    _clockTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (!mounted) {
        return;
      }
      setState(() {
        _now = _currentTime();
      });
    });

    _refreshBattery();
    _batteryTimer = Timer.periodic(widget.batteryRefreshInterval, (_) {
      _refreshBattery();
    });
  }

  @override
  void didUpdateWidget(covariant ClockStatusPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deviceControlService != widget.deviceControlService) {
      _refreshBattery();
    }
  }

  Future<void> _refreshBattery() async {
    final status = await widget.deviceControlService.getBatteryStatus();
    if (!mounted) {
      return;
    }
    if (status != _battery) {
      setState(() {
        _battery = status;
      });
    }
  }

  @override
  void dispose() {
    _clockTimer?.cancel();
    _batteryTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Row(
      children: <Widget>[
        Expanded(
          flex: 6,
          child: _buildClockCard(),
        ),
        const SizedBox(width: 10),
        Expanded(
          flex: 5,
          child: Column(
            children: <Widget>[
              Expanded(
                child: _buildPcConnectionCard(),
              ),
              const SizedBox(height: 10),
              Expanded(
                child: _buildBatteryCard(),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildClockCard() {
    final hm = FormatUtils.formatClockHm(_now);
    final sec = FormatUtils.formatClockSeconds(_now);
    final dateText = FormatUtils.formatChineseDate(_now);

    return Container(
      key: const Key('clock_main_card'),
      padding: const EdgeInsets.symmetric(horizontal: 22, vertical: 18),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: widget.accentColor,
        borderRadius: 20,
        tintStrength: 0.09,
      ),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: <Widget>[
          Flexible(
            flex: 3,
            child: FittedBox(
              fit: BoxFit.scaleDown,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.center,
                crossAxisAlignment: CrossAxisAlignment.baseline,
                textBaseline: TextBaseline.alphabetic,
                children: <Widget>[
                  Text(
                    hm,
                    key: const Key('clock_hm_text'),
                    style: const TextStyle(
                      color: Color(0xFFF8FAFC),
                      fontSize: 82,
                      fontWeight: FontWeight.w700,
                      letterSpacing: 2.0,
                      height: 1.0,
                      fontFeatures: <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                  const SizedBox(width: 4),
                  Text(
                    sec,
                    key: const Key('clock_sec_text'),
                    style: TextStyle(
                      color: widget.accentColor,
                      fontSize: 34,
                      fontWeight: FontWeight.w600,
                      height: 1.0,
                      fontFeatures: const <FontFeature>[
                        FontFeature.tabularFigures(),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 12),
          Flexible(
            child: Text(
              dateText,
              key: const Key('clock_date_text'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: TextStyle(
                color: ColorUtils.withAlphaFactor(Colors.white, 0.80),
                fontSize: 18,
                fontWeight: FontWeight.w500,
                letterSpacing: 0.5,
              ),
            ),
          ),
          if (widget.controller.nightDimEnabled) ...<Widget>[
            const SizedBox(height: 10),
            Container(
              key: const Key('clock_night_dim_pill'),
              padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(999),
                color: ColorUtils.withAlphaFactor(widget.accentColor, 0.14),
                border: Border.all(
                  color: ColorUtils.withAlphaFactor(widget.accentColor, 0.40),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: <Widget>[
                  Icon(
                    Icons.dark_mode_rounded,
                    size: 13,
                    color: widget.accentColor,
                  ),
                  const SizedBox(width: 5),
                  Text(
                    '夜間調暗已啟用',
                    style: TextStyle(
                      color: widget.accentColor,
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildPcConnectionCard() {
    final controller = widget.controller;
    final state = controller.connectionState;
    final Color statusColor = switch (state) {
      ConsoleConnectionState.connected => DarkGlassPalette.successGlow,
      ConsoleConnectionState.connecting ||
      ConsoleConnectionState.reconnecting =>
        DarkGlassPalette.warningGlow,
      ConsoleConnectionState.disconnected ||
      ConsoleConnectionState.authFailed =>
        DarkGlassPalette.failureGlow,
    };
    final String statusText = switch (state) {
      ConsoleConnectionState.connected => '已連線',
      ConsoleConnectionState.connecting => '連線中...',
      ConsoleConnectionState.reconnecting => '重連中',
      ConsoleConnectionState.disconnected => '未連線',
      ConsoleConnectionState.authFailed => '驗證失敗',
    };

    final endpoint = controller.config?.displayEndpoint ?? '尚未設定電腦位址';
    final metricsSummary = controller.latestMetrics != null
        ? 'CPU ${controller.latestMetrics!.cpuPercent.toStringAsFixed(0)}% · 記憶體 ${controller.latestMetrics!.memoryPercent.toStringAsFixed(0)}%'
        : (controller.isConnected
            ? '已載入 ${controller.buttons.length} 顆快速啟動按鈕'
            : '等待電腦端回應');

    return Container(
      key: const Key('clock_pc_status_card'),
      padding: const EdgeInsets.all(14),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: statusColor,
        borderRadius: 18,
        tintStrength: 0.08,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(Icons.computer_rounded, size: 16, color: statusColor),
              const SizedBox(width: 6),
              const Text(
                '電腦端連線',
                style: TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Container(
                width: 9,
                height: 9,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: ColorUtils.withAlphaFactor(statusColor, 0.7),
                      blurRadius: 7,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 6),
              Text(
                statusText,
                key: const Key('clock_pc_status_text'),
                style: TextStyle(
                  color: statusColor,
                  fontSize: 13,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          Text(
            endpoint,
            key: const Key('clock_pc_endpoint_text'),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: const TextStyle(
              color: Color(0xFFF8FAFC),
              fontSize: 16,
              fontWeight: FontWeight.w600,
            ),
          ),
          Text(
            metricsSummary,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: TextStyle(
              color: ColorUtils.withAlphaFactor(Colors.white, 0.64),
              fontSize: 12,
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildBatteryCard() {
    final level = _battery.level;
    final Color barColor;
    if (_battery.state == BatteryChargingState.charging ||
        _battery.state == BatteryChargingState.full) {
      barColor = DarkGlassPalette.successGlow;
    } else if (level != null && level <= 15) {
      barColor = DarkGlassPalette.failureGlow;
    } else if (level != null && level <= 30) {
      barColor = DarkGlassPalette.warningGlow;
    } else {
      barColor = widget.accentColor;
    }

    final levelText = level != null ? '$level%' : '--%';
    final fraction = level != null ? (level / 100.0).clamp(0.0, 1.0) : 0.0;

    return Container(
      key: const Key('clock_battery_card'),
      padding: const EdgeInsets.all(14),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: barColor,
        borderRadius: 18,
        tintStrength: 0.08,
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: <Widget>[
          Row(
            children: <Widget>[
              Icon(
                _battery.isCharging
                    ? Icons.battery_charging_full_rounded
                    : Icons.battery_std_rounded,
                size: 17,
                color: barColor,
              ),
              const SizedBox(width: 6),
              const Text(
                '手機電量',
                style: TextStyle(
                  color: Color(0xFFCBD5E1),
                  fontSize: 13,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const Spacer(),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 3),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(999),
                  color: ColorUtils.withAlphaFactor(barColor, 0.16),
                  border: Border.all(
                    color: ColorUtils.withAlphaFactor(barColor, 0.5),
                  ),
                ),
                child: Text(
                  _battery.statusLabel,
                  key: const Key('clock_battery_status_text'),
                  style: TextStyle(
                    color: barColor,
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.baseline,
            textBaseline: TextBaseline.alphabetic,
            children: <Widget>[
              Text(
                levelText,
                key: const Key('clock_battery_level_text'),
                style: const TextStyle(
                  color: Color(0xFFF8FAFC),
                  fontSize: 28,
                  fontWeight: FontWeight.w700,
                  height: 1.0,
                ),
              ),
              const Spacer(),
              Text(
                '建議定時供電 40–80%',
                style: TextStyle(
                  color: ColorUtils.withAlphaFactor(Colors.white, 0.45),
                  fontSize: 11,
                ),
              ),
            ],
          ),
          ClipRRect(
            borderRadius: BorderRadius.circular(8),
            child: Container(
              height: 8,
              color: ColorUtils.withAlphaFactor(Colors.white, 0.08),
              child: Align(
                alignment: Alignment.centerLeft,
                child: FractionallySizedBox(
                  widthFactor: fraction,
                  child: Container(
                    decoration: BoxDecoration(
                      borderRadius: BorderRadius.circular(8),
                      gradient: LinearGradient(
                        colors: <Color>[
                          ColorUtils.withAlphaFactor(barColor, 0.78),
                          barColor,
                        ],
                      ),
                      boxShadow: <BoxShadow>[
                        BoxShadow(
                          color: ColorUtils.withAlphaFactor(barColor, 0.45),
                          blurRadius: 8,
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
