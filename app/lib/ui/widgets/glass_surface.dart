import 'package:material_ui/material_ui.dart';

import 'package:desk_console/utils/color_utils.dart';

/// Shared zero-blur Dark Glassmorphism (`dark_glass`) palette and decorations.
///
/// Optimized for continuous LCD operation on mid-range Android GPUs (e.g.
/// Dimensity 6020): simulates frosted dark glass purely with GPU gradients,
/// specular highlights, crisp luminous borders, and subtle shadows—no
/// `BackdropFilter` / `ImageFilter.blur` passes anywhere.
abstract final class DarkGlassPalette {
  static const Color defaultAccent = Color(0xFF38BDF8);
  static const Color bgTopLeft = Color(0xFF050914);
  static const Color bgMiddle = Color(0xFF0A1224);
  static const Color bgBottomRight = Color(0xFF0D1D2E);

  static const Color surfaceBase = Color(0xFF0F192E);
  static const Color surfaceElevated = Color(0xFF15223C);
  static const Color successGlow = Color(0xFF10B981);
  static const Color warningGlow = Color(0xFFF59E0B);
  static const Color failureGlow = Color(0xFFF43F5E);

  /// Builds a frosted dark-glass card decoration with diagonal specular sheen,
  /// crisp 1px luminous border, and soft elevation shadow.
  static BoxDecoration cardDecoration({
    required Color accentColor,
    double borderRadius = 16,
    double borderWidth = 1.0,
    double tintStrength = 0.08,
  }) {
    final topColor = Color.alphaBlend(
      ColorUtils.withAlphaFactor(Colors.white, 0.09),
      Color.alphaBlend(
        ColorUtils.withAlphaFactor(accentColor, tintStrength),
        ColorUtils.withAlphaFactor(surfaceElevated, 0.82),
      ),
    );
    final bottomColor = ColorUtils.withAlphaFactor(surfaceBase, 0.74);
    final borderColor = Color.alphaBlend(
      ColorUtils.withAlphaFactor(accentColor, 0.24),
      ColorUtils.withAlphaFactor(Colors.white, 0.14),
    );

    return BoxDecoration(
      borderRadius: BorderRadius.circular(borderRadius),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[topColor, bottomColor],
      ),
      border: Border.all(color: borderColor, width: borderWidth),
      boxShadow: <BoxShadow>[
        BoxShadow(
          color: ColorUtils.withAlphaFactor(Colors.black, 0.42),
          blurRadius: 16,
          offset: const Offset(0, 6),
        ),
        BoxShadow(
          color: ColorUtils.withAlphaFactor(accentColor, 0.08),
          blurRadius: 14,
          spreadRadius: -2,
        ),
      ],
    );
  }

  /// Builds a recessed translucent empty-slot decoration for unoccupied grid cells.
  static BoxDecoration emptySlotDecoration({
    required Color accentColor,
    double borderRadius = 16,
  }) {
    return BoxDecoration(
      borderRadius: BorderRadius.circular(borderRadius),
      gradient: LinearGradient(
        begin: Alignment.topLeft,
        end: Alignment.bottomRight,
        colors: <Color>[
          ColorUtils.withAlphaFactor(Colors.white, 0.045),
          ColorUtils.withAlphaFactor(surfaceBase, 0.34),
        ],
      ),
      border: Border.all(
        color: Color.alphaBlend(
          ColorUtils.withAlphaFactor(accentColor, 0.10),
          ColorUtils.withAlphaFactor(Colors.white, 0.08),
        ),
      ),
    );
  }
}

/// Full-viewport dark-glass ambient backdrop rendered with zero live blur.
///
/// Wrapped in [RepaintBoundary] so the gradient backdrop stays cached on GPU
/// across button taps and animations.
class DarkGlassBackground extends StatelessWidget {
  const DarkGlassBackground({
    super.key,
    required this.accentColor,
    required this.child,
  });

  final Color accentColor;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final secondaryOrb = Color.lerp(
          accentColor,
          const Color(0xFF6366F1),
          0.45,
        ) ??
        const Color(0xFF6366F1);

    return Stack(
      fit: StackFit.expand,
      children: <Widget>[
        RepaintBoundary(
          child: DecoratedBox(
            decoration: const BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                stops: <double>[0.0, 0.52, 1.0],
                colors: <Color>[
                  DarkGlassPalette.bgTopLeft,
                  DarkGlassPalette.bgMiddle,
                  DarkGlassPalette.bgBottomRight,
                ],
              ),
            ),
            child: Stack(
              fit: StackFit.expand,
              children: <Widget>[
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(-0.88, -0.95),
                      radius: 1.05,
                      colors: <Color>[
                        ColorUtils.withAlphaFactor(accentColor, 0.17),
                        ColorUtils.withAlphaFactor(accentColor, 0.05),
                        Colors.transparent,
                      ],
                      stops: const <double>[0.0, 0.45, 1.0],
                    ),
                  ),
                ),
                DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: RadialGradient(
                      center: const Alignment(0.92, 0.96),
                      radius: 0.95,
                      colors: <Color>[
                        ColorUtils.withAlphaFactor(secondaryOrb, 0.14),
                        ColorUtils.withAlphaFactor(secondaryOrb, 0.04),
                        Colors.transparent,
                      ],
                      stops: const <double>[0.0, 0.45, 1.0],
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
        child,
      ],
    );
  }
}
