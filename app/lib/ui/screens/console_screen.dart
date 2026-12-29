import 'dart:async';

import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/screens/settings_screen.dart';
import 'package:desk_console/ui/widgets/action_button_tile.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Main M0 + M1 + M1.5 landscape console screen styled with zero-blur Dark
/// Glassmorphism (`dark_glass`), featuring a floating frosted status bar,
/// long-press & button access to Settings, and a live-synced 4×3 (12-slot) grid.
class ConsoleScreen extends StatefulWidget {
  const ConsoleScreen({
    super.key,
    required this.controller,
  });

  final DeskConsoleController controller;

  static const Color connectedColor = Color(0xFF22C55E);
  static const Color connectingColor = Color(0xFFF59E0B);
  static const Color disconnectedColor = Color(0xFFEF4444);

  @override
  State<ConsoleScreen> createState() => _ConsoleScreenState();
}

class _ConsoleScreenState extends State<ConsoleScreen> {
  static const int _gridColumns = 4;
  static const int _gridRows = 3;
  static const int _gridSlotCount = _gridColumns * _gridRows;
  static const double _gridSpacing = 10;

  StreamSubscription<ActionFeedbackEvent>? _feedbackSub;

  @override
  void initState() {
    super.initState();
    _subscribeFeedback();
  }

  @override
  void didUpdateWidget(covariant ConsoleScreen oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) {
      _feedbackSub?.cancel();
      _subscribeFeedback();
    }
  }

  void _subscribeFeedback() {
    _feedbackSub = widget.controller.feedbackEvents.listen(_showFeedbackSnack);
  }

  void _showFeedbackSnack(ActionFeedbackEvent event) {
    if (!mounted) {
      return;
    }
    final messenger = ScaffoldMessenger.maybeOf(context);
    if (messenger == null) {
      return;
    }
    final accent = event.ok
        ? DarkGlassPalette.successGlow
        : DarkGlassPalette.failureGlow;
    messenger
      ..hideCurrentSnackBar()
      ..showSnackBar(
        SnackBar(
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 2),
          elevation: 0,
          backgroundColor: Color.alphaBlend(
            ColorUtils.withAlphaFactor(accent, 0.22),
            ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceElevated, 0.94),
          ),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(14),
            side: BorderSide(
              color: ColorUtils.withAlphaFactor(accent, 0.72),
            ),
          ),
          content: Row(
            children: <Widget>[
              Icon(
                event.ok ? Icons.check_circle_outline : Icons.error_outline,
                color: accent,
                size: 18,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  event.message,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
        ),
      );
  }

  Future<void> _openSettings() async {
    await Navigator.of(context).push<bool>(
      MaterialPageRoute<bool>(
        builder: (BuildContext context) => SettingsScreen(
          controller: widget.controller,
        ),
      ),
    );
  }

  @override
  void dispose() {
    _feedbackSub?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      key: const Key('console_long_press_detector'),
      behavior: HitTestBehavior.translucent,
      onLongPress: _openSettings,
      child: AnimatedBuilder(
        animation: widget.controller,
        builder: (BuildContext context, Widget? _) {
          final accentColor = ColorUtils.parseHexColor(
            widget.controller.theme.accent,
            fallback: DarkGlassPalette.defaultAccent,
          );

          return Scaffold(
            backgroundColor: DarkGlassPalette.bgTopLeft,
            body: DarkGlassBackground(
              key: const Key('dark_glass_background'),
              accentColor: accentColor,
              child: SafeArea(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                  child: Column(
                    children: <Widget>[
                      _buildStatusBar(context, accentColor),
                      const SizedBox(height: 10),
                      Expanded(
                        child: _buildMainContent(context, accentColor),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          );
        },
      ),
    );
  }

  Widget _buildStatusBar(BuildContext context, Color accentColor) {
    final controller = widget.controller;
    final state = controller.connectionState;
    final statusColor = _statusDotColor(state);
    final statusLabel = _statusText(controller);
    final endpoint = controller.config?.displayEndpoint;
    final showRetry = controller.hasConfig &&
        (state == ConsoleConnectionState.authFailed ||
            state == ConsoleConnectionState.disconnected);

    return Container(
      key: const Key('console_status_bar'),
      height: 42,
      padding: const EdgeInsets.symmetric(horizontal: 14),
      decoration: DarkGlassPalette.cardDecoration(
        accentColor: accentColor,
        borderRadius: 999,
        tintStrength: 0.06,
      ),
      child: Row(
        children: <Widget>[
          Container(
            key: const Key('connection_status_dot'),
            width: 10,
            height: 10,
            decoration: BoxDecoration(
              color: statusColor,
              shape: BoxShape.circle,
              boxShadow: <BoxShadow>[
                BoxShadow(
                  color: ColorUtils.withAlphaFactor(statusColor, 0.72),
                  blurRadius: 8,
                  spreadRadius: 1,
                ),
              ],
            ),
          ),
          const SizedBox(width: 8),
          Text(
            statusLabel,
            key: const Key('connection_status_text'),
            style: const TextStyle(
              color: Color(0xFFF8FAFC),
              fontSize: 13,
              fontWeight: FontWeight.w600,
              letterSpacing: 0.2,
            ),
          ),
          if (endpoint != null && endpoint.isNotEmpty) ...<Widget>[
            const SizedBox(width: 10),
            Expanded(
              child: Text(
                endpoint,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(
                  color: ColorUtils.withAlphaFactor(Colors.white, 0.56),
                  fontSize: 12,
                ),
              ),
            ),
          ] else
            const Spacer(),
          if (showRetry)
            IconButton(
              key: const Key('retry_connection_button'),
              icon: const Icon(Icons.refresh, size: 19),
              color: ColorUtils.withAlphaFactor(Colors.white, 0.85),
              tooltip: '重新連線',
              visualDensity: VisualDensity.compact,
              padding: EdgeInsets.zero,
              constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
              onPressed: controller.retryNow,
            ),
          IconButton(
            key: const Key('open_settings_button'),
            icon: const Icon(Icons.settings, size: 19),
            color: ColorUtils.withAlphaFactor(Colors.white, 0.85),
            tooltip: '設定',
            visualDensity: VisualDensity.compact,
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 34, minHeight: 34),
            onPressed: _openSettings,
          ),
        ],
      ),
    );
  }

  Widget _buildMainContent(BuildContext context, Color accentColor) {
    final controller = widget.controller;

    if (!controller.hasConfig) {
      return _buildMessagePanel(
        accentColor: accentColor,
        icon: Icons.lan_outlined,
        iconColor: accentColor,
        title: '尚未設定電腦端連線',
        description: '請點選「前往設定」或長按畫面任意處，輸入電腦區網 IP、連接埠與配對 Token。',
        actions: <Widget>[
          FilledButton.icon(
            key: const Key('empty_open_settings_button'),
            onPressed: _openSettings,
            icon: const Icon(Icons.settings),
            label: const Text('前往設定'),
          ),
        ],
      );
    }

    if (controller.connectionState == ConsoleConnectionState.authFailed) {
      return _buildMessagePanel(
        accentColor: ConsoleScreen.disconnectedColor,
        icon: Icons.lock_outline,
        iconColor: ConsoleScreen.disconnectedColor,
        title: '配對 Token 驗證失敗',
        description: controller.authErrorMessage ??
            '電腦端拒絕了目前的配對 Token（4001）。已停止自動重連，請至設定頁更新 Token 後再連線。',
        actions: <Widget>[
          FilledButton.icon(
            key: const Key('auth_failed_settings_button'),
            onPressed: _openSettings,
            icon: const Icon(Icons.key),
            label: const Text('修正 Token'),
          ),
          OutlinedButton.icon(
            key: const Key('auth_failed_retry_button'),
            onPressed: controller.retryNow,
            icon: const Icon(Icons.refresh),
            label: const Text('重新嘗試'),
          ),
        ],
      );
    }

    final buttons = controller.buttons;
    if (buttons.isEmpty) {
      if (controller.isConnected) {
        return _buildMessagePanel(
          accentColor: accentColor,
          icon: Icons.grid_view_outlined,
          iconColor: accentColor,
          title: '尚未設定快速啟動按鈕',
          description: '已連上電腦端，但按鈕清單為空。請透過電腦端編輯器或 config.yaml 新增按鈕。',
          actions: <Widget>[
            OutlinedButton.icon(
              onPressed: controller.retryNow,
              icon: const Icon(Icons.refresh),
              label: const Text('重新載入'),
            ),
          ],
        );
      }

      final isRetrying =
          controller.connectionState == ConsoleConnectionState.connecting ||
              controller.connectionState == ConsoleConnectionState.reconnecting;
      final subtitle = controller.nextReconnectDelay != null
          ? '無法連線至 ${controller.config!.displayEndpoint}，將於 ${controller.nextReconnectDelay!.inSeconds} 秒後自動重試。'
          : '正在連線至 ${controller.config!.displayEndpoint}...';

      return _buildMessagePanel(
        accentColor: ConsoleScreen.connectingColor,
        icon: Icons.wifi_tethering,
        iconColor: ConsoleScreen.connectingColor,
        showSpinner: isRetrying,
        title: isRetrying ? '正在連線至電腦端' : '目前未連線',
        description: subtitle,
        actions: <Widget>[
          OutlinedButton.icon(
            onPressed: _openSettings,
            icon: const Icon(Icons.settings),
            label: const Text('檢查連線設定'),
          ),
        ],
      );
    }

    return _buildButtonGrid(
      buttons,
      enabled: controller.isConnected,
      accentColor: accentColor,
    );
  }

  Widget _buildButtonGrid(
    List<ConsoleButton> buttons, {
    required bool enabled,
    required Color accentColor,
  }) {
    final itemCount =
        buttons.length <= _gridSlotCount ? _gridSlotCount : buttons.length;
    final scrollable = buttons.length > _gridSlotCount;

    return LayoutBuilder(
      builder: (BuildContext context, BoxConstraints constraints) {
        final rawTileWidth =
            (constraints.maxWidth - _gridSpacing * (_gridColumns - 1)) /
                _gridColumns;
        final rawTileHeight =
            (constraints.maxHeight - _gridSpacing * (_gridRows - 1)) /
                _gridRows;
        final tileWidth = rawTileWidth > 1 ? rawTileWidth : 1.0;
        final tileHeight = rawTileHeight > 1 ? rawTileHeight : 1.0;
        final aspectRatio = tileWidth / tileHeight;

        return GridView.builder(
          key: const Key('console_button_grid'),
          padding: EdgeInsets.zero,
          physics: scrollable
              ? const BouncingScrollPhysics()
              : const NeverScrollableScrollPhysics(),
          gridDelegate: SliverGridDelegateWithFixedCrossAxisCount(
            crossAxisCount: _gridColumns,
            crossAxisSpacing: _gridSpacing,
            mainAxisSpacing: _gridSpacing,
            childAspectRatio: aspectRatio,
          ),
          itemCount: itemCount,
          itemBuilder: (BuildContext context, int index) {
            if (index >= buttons.length) {
              return _buildEmptySlot(index, accentColor);
            }
            final button = buttons[index];
            return ActionButtonTile(
              key: Key('action_tile_${button.id}'),
              button: button,
              visualState: widget.controller.buttonStateFor(button.id),
              enabled: enabled,
              accentColor: accentColor,
              onTap: () => widget.controller.triggerAction(button.id),
            );
          },
        );
      },
    );
  }

  Widget _buildEmptySlot(int index, Color accentColor) {
    return Container(
      key: Key('empty_slot_$index'),
      decoration: DarkGlassPalette.emptySlotDecoration(
        accentColor: accentColor,
      ),
    );
  }

  Widget _buildMessagePanel({
    required Color accentColor,
    required IconData icon,
    required Color iconColor,
    required String title,
    required String description,
    required List<Widget> actions,
    bool showSpinner = false,
  }) {
    return Center(
      child: SingleChildScrollView(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 480),
          child: Container(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 22),
            decoration: DarkGlassPalette.cardDecoration(
              accentColor: accentColor,
              borderRadius: 20,
              tintStrength: 0.10,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                Container(
                  width: 54,
                  height: 54,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: ColorUtils.withAlphaFactor(iconColor, 0.14),
                    border: Border.all(
                      color: ColorUtils.withAlphaFactor(iconColor, 0.42),
                    ),
                  ),
                  child: Center(
                    child: showSpinner
                        ? SizedBox(
                            width: 26,
                            height: 26,
                            child: CircularProgressIndicator(
                              strokeWidth: 2.8,
                              valueColor:
                                  AlwaysStoppedAnimation<Color>(iconColor),
                            ),
                          )
                        : Icon(icon, size: 28, color: iconColor),
                  ),
                ),
                const SizedBox(height: 14),
                Text(
                  title,
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Color(0xFFF8FAFC),
                    fontSize: 18,
                    fontWeight: FontWeight.w700,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  description,
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: ColorUtils.withAlphaFactor(Colors.white, 0.74),
                    fontSize: 13,
                    height: 1.45,
                  ),
                ),
                if (actions.isNotEmpty) ...<Widget>[
                  const SizedBox(height: 18),
                  Wrap(
                    alignment: WrapAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: actions,
                  ),
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  Color _statusDotColor(ConsoleConnectionState state) {
    return switch (state) {
      ConsoleConnectionState.connected => ConsoleScreen.connectedColor,
      ConsoleConnectionState.connecting ||
      ConsoleConnectionState.reconnecting =>
        ConsoleScreen.connectingColor,
      ConsoleConnectionState.disconnected ||
      ConsoleConnectionState.authFailed =>
        ConsoleScreen.disconnectedColor,
    };
  }

  String _statusText(DeskConsoleController controller) {
    return switch (controller.connectionState) {
      ConsoleConnectionState.connected => '已連線',
      ConsoleConnectionState.connecting => '連線中...',
      ConsoleConnectionState.reconnecting =>
        controller.nextReconnectDelay != null
            ? '重連中（${controller.nextReconnectDelay!.inSeconds}s）'
            : '重連中...',
      ConsoleConnectionState.disconnected => '未連線',
      ConsoleConnectionState.authFailed => '驗證失敗',
    };
  }
}
