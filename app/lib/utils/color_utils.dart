import 'package:material_ui/material_ui.dart';

/// Safe color parsing and contrast utilities compatible across Flutter 3.x
/// without using deprecated `Color.withOpacity`.
abstract final class ColorUtils {
  static const Color defaultButtonColor = Color(0xFF2563EB);

  /// Safely parses `#RGB`, `#RRGGBB`, or `#AARRGGBB` (with or without `#`).
  /// Returns [fallback] when [rawHex] is null, empty, or malformed.
  static Color parseHexColor(
    String? rawHex, {
    Color fallback = defaultButtonColor,
  }) {
    if (rawHex == null) {
      return fallback;
    }
    var cleaned = rawHex.trim();
    if (cleaned.startsWith('#')) {
      cleaned = cleaned.substring(1);
    } else if (cleaned.startsWith('0x') || cleaned.startsWith('0X')) {
      cleaned = cleaned.substring(2);
    }

    if (cleaned.length == 3) {
      final r = cleaned[0];
      final g = cleaned[1];
      final b = cleaned[2];
      cleaned = 'FF$r$r$g$g$b$b';
    } else if (cleaned.length == 6) {
      cleaned = 'FF$cleaned';
    } else if (cleaned.length != 8) {
      return fallback;
    }

    final parsed = int.tryParse(cleaned, radix: 16);
    if (parsed == null) {
      return fallback;
    }
    return Color(parsed);
  }

  /// Picks a high-contrast foreground color (dark slate or white)
  /// for text and icons rendered over [background].
  static Color contrastForeground(Color background) {
    return background.computeLuminance() > 0.45
        ? const Color(0xFF0F172A)
        : Colors.white;
  }

  /// Applies an opacity factor (`0.0..1.0`) using `Color.withAlpha`,
  /// avoiding deprecated `Color.withOpacity` across Flutter 3.22–3.29+.
  static Color withAlphaFactor(Color color, double opacity) {
    final clamped = opacity.clamp(0.0, 1.0);
    return color.withAlpha((clamped * 255).round());
  }
}
