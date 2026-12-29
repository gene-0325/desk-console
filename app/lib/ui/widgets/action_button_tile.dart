import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// A frosted dark-glass quick-launch button tile inside the 4×3 console grid.
///
/// Uses zero-blur GPU layers (translucent glass gradient, low-saturation button
/// color glow underlay, crisp luminous border, and tactile press micro-glow)
/// for smooth 60fps performance on mid-range LCD Android devices.
class ActionButtonTile extends StatefulWidget {
  const ActionButtonTile({
    super.key,
    required this.button,
    required this.visualState,
    required this.enabled,
    required this.onTap,
    this.accentColor = DarkGlassPalette.defaultAccent,
  });

  final ConsoleButton button;
  final ActionButtonVisualState visualState;
  final bool enabled;
  final VoidCallback onTap;
  final Color accentColor;

  @override
  State<ActionButtonTile> createState() => _ActionButtonTileState();
}

class _ActionButtonTileState extends State<ActionButtonTile> {
  static const Color _successAccent = DarkGlassPalette.successGlow;
  static const Color _failureAccent = DarkGlassPalette.failureGlow;

  bool _isPressed = false;

  void _setPressed(bool value) {
    if (_isPressed != value) {
      setState(() {
        _isPressed = value;
      });
    }
  }

  @override
  void didUpdateWidget(covariant ActionButtonTile oldWidget) {
    super.didUpdateWidget(oldWidget);
    if ((!widget.enabled ||
            widget.visualState == ActionButtonVisualState.loading) &&
        _isPressed) {
      _isPressed = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final button = widget.button;
    final visualState = widget.visualState;
    final enabled = widget.enabled;
    final isLoading = visualState == ActionButtonVisualState.loading;
    final isInteractive = enabled && !isLoading;

    final buttonColor = ColorUtils.parseHexColor(
      button.color,
      fallback: widget.accentColor,
    );

    final Color statusTint = switch (visualState) {
      ActionButtonVisualState.success => _successAccent,
      ActionButtonVisualState.failure => _failureAccent,
      _ => buttonColor,
    };

    // Smoked dark glass body with graceful low-saturation color-glow underlay.
    final double tintAlpha = switch (visualState) {
      ActionButtonVisualState.idle =>
        !enabled ? 0.10 : (_isPressed ? 0.34 : 0.22),
      ActionButtonVisualState.loading => 0.28,
      ActionButtonVisualState.success => 0.34,
      ActionButtonVisualState.failure => 0.34,
    };

    final Color topSurface = Color.alphaBlend(
      ColorUtils.withAlphaFactor(
        Colors.white,
        _isPressed ? 0.16 : (enabled ? 0.11 : 0.05),
      ),
      Color.alphaBlend(
        ColorUtils.withAlphaFactor(statusTint, tintAlpha),
        ColorUtils.withAlphaFactor(
          DarkGlassPalette.surfaceElevated,
          enabled ? 0.84 : 0.56,
        ),
      ),
    );

    final Color bottomSurface = Color.alphaBlend(
      ColorUtils.withAlphaFactor(statusTint, tintAlpha * 0.45),
      ColorUtils.withAlphaFactor(
        DarkGlassPalette.surfaceBase,
        enabled ? 0.82 : 0.52,
      ),
    );

    final Color borderColor = switch (visualState) {
      ActionButtonVisualState.success => _successAccent,
      ActionButtonVisualState.failure => _failureAccent,
      ActionButtonVisualState.loading =>
        ColorUtils.withAlphaFactor(statusTint, 0.85),
      ActionButtonVisualState.idle => Color.alphaBlend(
          ColorUtils.withAlphaFactor(
            statusTint,
            !enabled ? 0.18 : (_isPressed ? 0.85 : 0.48),
          ),
          ColorUtils.withAlphaFactor(
            Colors.white,
            !enabled ? 0.08 : (_isPressed ? 0.30 : 0.14),
          ),
        ),
    };

    final double borderWidth = switch (visualState) {
      ActionButtonVisualState.success ||
      ActionButtonVisualState.failure =>
        1.8,
      _ => _isPressed ? 1.5 : 1.0,
    };

    final double glowAlpha = switch (visualState) {
      ActionButtonVisualState.success ||
      ActionButtonVisualState.failure =>
        0.34,
      ActionButtonVisualState.loading => 0.24,
      ActionButtonVisualState.idle =>
        !enabled ? 0.0 : (_isPressed ? 0.32 : 0.15),
    };

    final Color foreground = enabled
        ? const Color(0xFFF8FAFC)
        : ColorUtils.withAlphaFactor(const Color(0xFFF8FAFC), 0.55);

    return Semantics(
      button: true,
      enabled: isInteractive,
      label: button.label,
      child: AnimatedScale(
        scale: (_isPressed && isInteractive) ? 0.96 : 1.0,
        duration: const Duration(milliseconds: 95),
        curve: Curves.easeOutCubic,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: isInteractive ? widget.onTap : null,
            onTapDown: isInteractive ? (_) => _setPressed(true) : null,
            onTapUp: isInteractive ? (_) => _setPressed(false) : null,
            onTapCancel: () => _setPressed(false),
            splashColor: ColorUtils.withAlphaFactor(statusTint, 0.24),
            highlightColor: ColorUtils.withAlphaFactor(Colors.white, 0.06),
            child: AnimatedContainer(
              duration: const Duration(milliseconds: 145),
              curve: Curves.easeOut,
              decoration: BoxDecoration(
                borderRadius: BorderRadius.circular(16),
                gradient: LinearGradient(
                  begin: Alignment.topLeft,
                  end: Alignment.bottomRight,
                  colors: <Color>[topSurface, bottomSurface],
                ),
                border: Border.all(color: borderColor, width: borderWidth),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: ColorUtils.withAlphaFactor(Colors.black, 0.34),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                  if (glowAlpha > 0)
                    BoxShadow(
                      color: ColorUtils.withAlphaFactor(statusTint, glowAlpha),
                      blurRadius: _isPressed ? 16 : 12,
                      spreadRadius: -2,
                    ),
                ],
              ),
              child: Stack(
                children: <Widget>[
                  // Subtle radial color-glow underlay at top center (pure GPU).
                  Positioned.fill(
                    child: IgnorePointer(
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(15),
                          gradient: RadialGradient(
                            center: const Alignment(0.0, -0.75),
                            radius: 1.1,
                            colors: <Color>[
                              ColorUtils.withAlphaFactor(
                                statusTint,
                                _isPressed ? 0.26 : (enabled ? 0.16 : 0.05),
                              ),
                              Colors.transparent,
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 8,
                    ),
                    child: Center(
                      child: Column(
                        mainAxisAlignment: MainAxisAlignment.center,
                        mainAxisSize: MainAxisSize.min,
                        children: <Widget>[
                          if (isLoading)
                            SizedBox(
                              key: Key('action_tile_loading_${button.id}'),
                              width: 26,
                              height: 26,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.6,
                                valueColor: AlwaysStoppedAnimation<Color>(
                                  Color.lerp(statusTint, Colors.white, 0.45) ??
                                      Colors.white,
                                ),
                              ),
                            )
                          else if (button.icon.isNotEmpty)
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: Text(
                                  button.icon,
                                  style: TextStyle(
                                    fontSize: 30,
                                    color: foreground,
                                    height: 1.08,
                                  ),
                                ),
                              ),
                            ),
                          const SizedBox(height: 6),
                          Flexible(
                            child: Text(
                              button.label,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              textAlign: TextAlign.center,
                              style: TextStyle(
                                color: foreground,
                                fontSize: 13.5,
                                fontWeight: FontWeight.w600,
                                letterSpacing: 0.2,
                                height: 1.15,
                                shadows: <Shadow>[
                                  Shadow(
                                    color: ColorUtils.withAlphaFactor(
                                      Colors.black,
                                      0.55,
                                    ),
                                    blurRadius: 4,
                                    offset: const Offset(0, 1),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  if (visualState == ActionButtonVisualState.success)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Icon(
                        Icons.check_circle,
                        key: Key('action_tile_success_${button.id}'),
                        size: 18,
                        color: _successAccent,
                      ),
                    )
                  else if (visualState == ActionButtonVisualState.failure)
                    Positioned(
                      top: 6,
                      right: 6,
                      child: Icon(
                        Icons.error,
                        key: Key('action_tile_failure_${button.id}'),
                        size: 18,
                        color: _failureAccent,
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
