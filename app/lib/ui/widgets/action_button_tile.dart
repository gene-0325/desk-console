import 'package:flutter/foundation.dart';
import 'package:material_ui/material_ui.dart';

import 'package:desk_console/models/connection_config.dart';
import 'package:desk_console/models/protocol_messages.dart';
import 'package:desk_console/services/icon_cache_service.dart';
import 'package:desk_console/services/ws_client.dart';
import 'package:desk_console/ui/widgets/glass_surface.dart';
import 'package:desk_console/utils/color_utils.dart';

/// Renders a Protocol v0.7 custom button icon image (`Image.memory`) when
/// available, with ironclad fallback to the button's `icon` emoji (or default
/// icon when emoji is empty) while loading, on HTTP/network failure, or on
/// corrupt image bytes.
class ConsoleButtonIcon extends StatefulWidget {
  const ConsoleButtonIcon({
    super.key,
    required this.button,
    required this.foregroundColor,
    this.connectionConfig,
    this.iconCacheService,
    this.imageSize = 40.0,
    this.borderRadius = 10.0,
    this.emojiFontSize = 30.0,
    this.fallbackIconSize = 28.0,
    this.fallbackIconColor,
    this.enabled = true,
    this.enableTestKeys = true,
  });

  final ConsoleButton button;
  final Color foregroundColor;
  final ConnectionConfig? connectionConfig;
  final IconCacheService? iconCacheService;
  final double imageSize;
  final double borderRadius;
  final double emojiFontSize;
  final double fallbackIconSize;
  final Color? fallbackIconColor;
  final bool enabled;
  final bool enableTestKeys;

  @override
  State<ConsoleButtonIcon> createState() => _ConsoleButtonIconState();
}

class _ConsoleButtonIconState extends State<ConsoleButtonIcon> {
  Uint8List? _imageBytes;
  String? _activeFilename;
  int _loadGeneration = 0;

  @override
  void initState() {
    super.initState();
    _syncIconBytes();
  }

  @override
  void didUpdateWidget(covariant ConsoleButtonIcon oldWidget) {
    super.didUpdateWidget(oldWidget);
    final nextFilename = widget.button.validIconImage;
    final filenameChanged = nextFilename != _activeFilename;
    final shouldRetryLoad = nextFilename != null &&
        _imageBytes == null &&
        (oldWidget.connectionConfig != widget.connectionConfig ||
            oldWidget.iconCacheService != widget.iconCacheService);

    if (filenameChanged || shouldRetryLoad) {
      _syncIconBytes();
    }
  }

  void _syncIconBytes() {
    final safeFilename = widget.button.validIconImage;
    final cache = widget.iconCacheService;
    final config = widget.connectionConfig;

    _activeFilename = safeFilename;
    _loadGeneration += 1;
    final generation = _loadGeneration;

    if (safeFilename == null || cache == null) {
      _imageBytes = null;
      return;
    }

    // Layer 1: Synchronous memory lookup avoids any frame flicker on rebuilds.
    final memBytes = cache.getFromMemory(safeFilename);
    if (memBytes != null && memBytes.isNotEmpty) {
      _imageBytes = memBytes;
      return;
    }

    // Show emoji fallback smoothly while disk/network load is in progress.
    _imageBytes = null;

    cache
        .getIconBytesForEndpoint(
      safeFilename,
      host: config?.normalizedHost ?? '',
      port: config?.port ?? 0,
      token: config?.normalizedToken ?? '',
    )
        .then((Uint8List? fetched) {
      if (!mounted || generation != _loadGeneration) {
        return;
      }
      if (fetched != null && fetched.isNotEmpty) {
        setState(() {
          _imageBytes = fetched;
        });
      }
    });
  }

  Widget _buildFallback() {
    final button = widget.button;
    final hasEmoji = button.icon.trim().isNotEmpty;
    if (hasEmoji) {
      return Text(
        button.icon,
        key: widget.enableTestKeys
            ? Key('action_tile_fallback_emoji_${button.id}')
            : null,
        style: TextStyle(
          fontSize: widget.emojiFontSize,
          color: widget.foregroundColor,
          height: 1.08,
        ),
      );
    }

    if (button.isFolder) {
      return Icon(
        Icons.folder_rounded,
        key: widget.enableTestKeys
            ? Key('action_tile_fallback_icon_${button.id}')
            : null,
        size: widget.fallbackIconSize,
        color: widget.fallbackIconColor ?? widget.foregroundColor,
      );
    }

    if (button.validIconImage != null) {
      return Icon(
        Icons.apps_rounded,
        key: widget.enableTestKeys
            ? Key('action_tile_fallback_icon_${button.id}')
            : null,
        size: widget.fallbackIconSize,
        color: widget.fallbackIconColor ?? widget.foregroundColor,
      );
    }

    return const SizedBox.shrink();
  }

  Widget _buildCenteredFallback() {
    return Center(
      child: FittedBox(
        fit: BoxFit.scaleDown,
        child: _buildFallback(),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _imageBytes;
    if (bytes == null) {
      return _buildFallback();
    }

    Widget imageWidget = SizedBox(
      width: widget.imageSize,
      height: widget.imageSize,
      child: Image.memory(
        bytes,
        key: widget.enableTestKeys
            ? Key('action_tile_icon_image_${widget.button.id}')
            : null,
        width: widget.imageSize,
        height: widget.imageSize,
        fit: BoxFit.contain,
        gaplessPlayback: true,
        filterQuality: FilterQuality.medium,
        frameBuilder: (
          BuildContext context,
          Widget child,
          int? frame,
          bool wasSynchronouslyLoaded,
        ) {
          if (wasSynchronouslyLoaded || frame != null) {
            return ClipRRect(
              key: widget.enableTestKeys
                  ? Key('action_tile_icon_image_frame_${widget.button.id}')
                  : null,
              borderRadius: BorderRadius.circular(widget.borderRadius),
              child: Padding(
                padding: const EdgeInsets.all(1.5),
                child: child,
              ),
            );
          }
          return _buildCenteredFallback();
        },
        errorBuilder: (
          BuildContext context,
          Object error,
          StackTrace? stackTrace,
        ) {
          return _buildCenteredFallback();
        },
      ),
    );

    if (!widget.enabled) {
      imageWidget = Opacity(opacity: 0.55, child: imageWidget);
    }

    return imageWidget;
  }
}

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
    this.connectionConfig,
    this.iconCacheService,
  });

  final ConsoleButton button;
  final ActionButtonVisualState visualState;
  final bool enabled;
  final VoidCallback onTap;
  final Color accentColor;
  final ConnectionConfig? connectionConfig;
  final IconCacheService? iconCacheService;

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
    final isFolder = button.isFolder;
    final folderChildCount = isFolder
        ? button.children
            .where((ConsoleButton child) => !child.isFolder)
            .length
            .clamp(0, ConsoleButton.maxFolderChildren)
        : 0;
    final isLoading = !isFolder && visualState == ActionButtonVisualState.loading;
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
                          else if (button.icon.isNotEmpty ||
                              isFolder ||
                              button.validIconImage != null)
                            Flexible(
                              child: FittedBox(
                                fit: BoxFit.scaleDown,
                                child: ConsoleButtonIcon(
                                  button: button,
                                  foregroundColor: foreground,
                                  connectionConfig: widget.connectionConfig,
                                  iconCacheService: widget.iconCacheService,
                                  enabled: enabled,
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
                  if (isFolder) ...<Widget>[
                    // Subtle top-left folder tab highlight for instant recognition.
                    Positioned(
                      top: 6,
                      left: 10,
                      child: IgnorePointer(
                        child: Container(
                          width: 22,
                          height: 3.5,
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: ColorUtils.withAlphaFactor(
                              Color.lerp(buttonColor, Colors.white, 0.45) ??
                                  buttonColor,
                              enabled ? 0.85 : 0.35,
                            ),
                          ),
                        ),
                      ),
                    ),
                    // Top-right folder tag with child count badge.
                    Positioned(
                      top: 6,
                      right: 6,
                      child: IgnorePointer(
                        child: Container(
                          key: Key('folder_badge_${button.id}'),
                          padding: const EdgeInsets.symmetric(
                            horizontal: 6,
                            vertical: 2,
                          ),
                          decoration: BoxDecoration(
                            borderRadius: BorderRadius.circular(999),
                            color: Color.alphaBlend(
                              ColorUtils.withAlphaFactor(
                                buttonColor,
                                enabled ? 0.28 : 0.14,
                              ),
                              ColorUtils.withAlphaFactor(
                                DarkGlassPalette.bgTopLeft,
                                0.72,
                              ),
                            ),
                            border: Border.all(
                              color: ColorUtils.withAlphaFactor(
                                buttonColor,
                                enabled ? 0.72 : 0.30,
                              ),
                              width: 0.9,
                            ),
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: <Widget>[
                              Icon(
                                Icons.folder_rounded,
                                size: 11,
                                color: Color.lerp(
                                      buttonColor,
                                      Colors.white,
                                      0.65,
                                    ) ??
                                    Colors.white,
                              ),
                              const SizedBox(width: 3),
                              Text(
                                '$folderChildCount',
                                style: TextStyle(
                                  color: foreground,
                                  fontSize: 10.5,
                                  fontWeight: FontWeight.w700,
                                  height: 1.1,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ] else if (visualState == ActionButtonVisualState.success)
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

/// Fixed bottom-right 12th-slot ("上一頁") return tile inside a folder sub-grid.
///
/// Styled with zero-blur Dark Glassmorphism (`dark_glass`) to match
/// [ActionButtonTile] while remaining visually distinct as navigation control.
class FolderBackTile extends StatefulWidget {
  const FolderBackTile({
    super.key,
    required this.onTap,
    this.accentColor = DarkGlassPalette.defaultAccent,
  });

  final VoidCallback onTap;
  final Color accentColor;

  @override
  State<FolderBackTile> createState() => _FolderBackTileState();
}

class _FolderBackTileState extends State<FolderBackTile> {
  bool _isPressed = false;

  void _setPressed(bool value) {
    if (_isPressed != value) {
      setState(() {
        _isPressed = value;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final accent = widget.accentColor;
    final topSurface = Color.alphaBlend(
      ColorUtils.withAlphaFactor(
        Colors.white,
        _isPressed ? 0.16 : 0.10,
      ),
      Color.alphaBlend(
        ColorUtils.withAlphaFactor(accent, _isPressed ? 0.24 : 0.14),
        ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceElevated, 0.86),
      ),
    );
    final bottomSurface = Color.alphaBlend(
      ColorUtils.withAlphaFactor(accent, 0.08),
      ColorUtils.withAlphaFactor(DarkGlassPalette.surfaceBase, 0.84),
    );
    final borderColor = Color.alphaBlend(
      ColorUtils.withAlphaFactor(accent, _isPressed ? 0.88 : 0.52),
      ColorUtils.withAlphaFactor(Colors.white, 0.18),
    );

    return Semantics(
      button: true,
      enabled: true,
      label: '上一頁',
      child: AnimatedScale(
        scale: _isPressed ? 0.96 : 1.0,
        duration: const Duration(milliseconds: 95),
        curve: Curves.easeOutCubic,
        child: Material(
          color: Colors.transparent,
          borderRadius: BorderRadius.circular(16),
          clipBehavior: Clip.antiAlias,
          child: InkWell(
            onTap: widget.onTap,
            onTapDown: (_) => _setPressed(true),
            onTapUp: (_) => _setPressed(false),
            onTapCancel: () => _setPressed(false),
            splashColor: ColorUtils.withAlphaFactor(accent, 0.24),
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
                border: Border.all(
                  color: borderColor,
                  width: _isPressed ? 1.5 : 1.1,
                ),
                boxShadow: <BoxShadow>[
                  BoxShadow(
                    color: ColorUtils.withAlphaFactor(Colors.black, 0.34),
                    blurRadius: 10,
                    offset: const Offset(0, 4),
                  ),
                  BoxShadow(
                    color: ColorUtils.withAlphaFactor(
                      accent,
                      _isPressed ? 0.28 : 0.14,
                    ),
                    blurRadius: _isPressed ? 14 : 10,
                    spreadRadius: -2,
                  ),
                ],
              ),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: 10,
                  vertical: 8,
                ),
                child: Center(
                  child: Column(
                    mainAxisAlignment: MainAxisAlignment.center,
                    mainAxisSize: MainAxisSize.min,
                    children: <Widget>[
                      Flexible(
                        child: FittedBox(
                          fit: BoxFit.scaleDown,
                          child: Icon(
                            Icons.arrow_back_rounded,
                            size: 28,
                            color: Color.lerp(accent, Colors.white, 0.45) ??
                                Colors.white,
                          ),
                        ),
                      ),
                      const SizedBox(height: 6),
                      Flexible(
                        child: Text(
                          '上一頁',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: const Color(0xFFF8FAFC),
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
            ),
          ),
        ),
      ),
    );
  }
}
