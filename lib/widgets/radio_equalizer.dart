import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:ionicons/ionicons.dart';
import 'package:supasoka/models/radio_station.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/safe_network_image.dart';

/// Smooth animated multi-bar equalizer shown on active/playing radio stations.
class RadioEqualizer extends StatefulWidget {
  const RadioEqualizer({
    super.key,
    required this.active,
    this.barCount = 4,
    this.height = 16,
    this.barWidth = 3,
    this.gap = 2.5,
    this.color = BrandPalette.orange,
    this.secondaryColor = BrandPalette.orangeRed,
  });

  final bool active;
  final int barCount;
  final double height;
  final double barWidth;
  final double gap;
  final Color color;
  final Color secondaryColor;

  @override
  State<RadioEqualizer> createState() => _RadioEqualizerState();
}

class _RadioEqualizerState extends State<RadioEqualizer>
    with SingleTickerProviderStateMixin {
  late final AnimationController _ctrl;

  @override
  void initState() {
    super.initState();
    _ctrl = AnimationController(
      vsync: this,
      duration: const Duration(milliseconds: 1050),
    );
    if (widget.active) _ctrl.repeat();
  }

  @override
  void didUpdateWidget(covariant RadioEqualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.active && !_ctrl.isAnimating) {
      _ctrl.repeat();
    } else if (!widget.active && _ctrl.isAnimating) {
      _ctrl.stop();
    }
  }

  @override
  void dispose() {
    _ctrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final totalW =
        widget.barCount * widget.barWidth + (widget.barCount - 1) * widget.gap;

    return SizedBox(
      width: totalW,
      height: widget.height,
      child: AnimatedBuilder(
        animation: _ctrl,
        builder: (context, _) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < widget.barCount; i++) _buildBar(i),
            ],
          );
        },
      ),
    );
  }

  Widget _buildBar(int index) {
    final double factor;
    if (!widget.active) {
      factor = 0.28 + (index % 2) * 0.14;
    } else {
      final phase = _ctrl.value * math.pi * 2 + index * 1.15;
      final wave = 0.5 + 0.5 * math.sin(phase);
      final ripple = 0.5 + 0.5 * math.cos(phase * 1.7 + index);
      factor = (0.24 + 0.76 * (0.65 * wave + 0.35 * ripple)).clamp(0.2, 1.0);
    }

    return Container(
      width: widget.barWidth,
      height: math.max(3, widget.height * factor),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(widget.barWidth),
        gradient: LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: [widget.secondaryColor, widget.color],
        ),
      ),
    );
  }
}

/// Full-bleed, crisp rounded-square station artwork designed for dark UI.
///
/// Renders edge-to-edge with a subtle hairline inner border (or glowing
/// orange-red active ring) and clean gradient initials fallback when no logo
/// is available. Pass [size] for fixed thumbnails or omit [size] to fill the
/// parent constraints (such as an `AspectRatio(aspectRatio: 1)` grid tile).
class RadioStationArtwork extends StatelessWidget {
  const RadioStationArtwork({
    super.key,
    required this.station,
    this.size,
    this.radius = 16,
    this.showBorder = true,
    this.isActive = false,
  });

  final RadioStation station;
  final double? size;
  final double radius;
  final bool showBorder;
  final bool isActive;

  static const _fallbackGradients = <List<Color>>[
    [Color(0xFF1E3A8A), Color(0xFF0284C7)],
    [Color(0xFFC2410C), Color(0xFFFF4500)],
    [Color(0xFF065F46), Color(0xFF10B981)],
    [Color(0xFF5B21B6), Color(0xFFDB2777)],
    [Color(0xFFB45309), Color(0xFFF59E0B)],
    [Color(0xFF115E59), Color(0xFF0EA5E9)],
  ];

  List<Color> _paletteFor(String key) {
    var hash = 0;
    for (final code in key.codeUnits) {
      hash = (hash * 31 + code) & 0x7FFFFFFF;
    }
    return _fallbackGradients[hash % _fallbackGradients.length];
  }

  String _initials(String name) {
    final words = name
        .trim()
        .split(RegExp(r'\s+'))
        .where((w) => w.isNotEmpty)
        .toList();
    if (words.isEmpty) return 'TZ';
    if (words.length == 1) {
      return words.first
          .substring(0, math.min(2, words.first.length))
          .toUpperCase();
    }
    return '${words[0][0]}${words[1][0]}'.toUpperCase();
  }

  @override
  Widget build(BuildContext context) {
    final hasLogo = station.logoUrl.trim().isNotEmpty;
    final palette =
        _paletteFor(station.id.isNotEmpty ? station.id : station.name);
    final decodeW = size != null ? (size! * 3).round().clamp(144, 512) : 360;

    final inner = ClipRRect(
      borderRadius: BorderRadius.circular(radius),
      child: Stack(
        fit: StackFit.expand,
        children: [
          // Rich dark-compatible base or gradient initials fallback
          DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topLeft,
                end: Alignment.bottomRight,
                colors: hasLogo
                    ? const [Color(0xFF182338), Color(0xFF0F172A)]
                    : palette,
              ),
            ),
            child: hasLogo
                ? null
                : LayoutBuilder(
                    builder: (context, constraints) {
                      final dim = constraints.biggest.shortestSide;
                      final iconSize = (dim * 0.24).clamp(14.0, 38.0);
                      final fontSize = (dim * 0.26).clamp(13.0, 42.0);
                      return Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            if (dim >= 76) ...[
                              Icon(
                                Ionicons.radio_outline,
                                color: Colors.white.withValues(alpha: 0.8),
                                size: iconSize,
                              ),
                              const SizedBox(height: 4),
                            ],
                            Text(
                              _initials(station.name),
                              style: inter(
                                fontSize,
                                weight: FontWeight.w900,
                              ).copyWith(
                                color: Colors.white,
                                letterSpacing: -0.5,
                                height: 1,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
          ),

          // Full-bleed edge-to-edge station cover artwork
          if (hasLogo)
            SafeNetworkImage(
              imageUrl: station.logoUrl,
              fit: BoxFit.cover,
              placeholderColor: const Color(0xFF131D31),
              memCacheWidth: decodeW,
            ),

          // Subtle inner hairline frame so light & dark logos blend smoothly
          if (showBorder)
            Positioned.fill(
              child: IgnorePointer(
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(radius),
                    border: Border.all(
                      color: isActive
                          ? BrandPalette.orangeRed
                          : Colors.white.withValues(alpha: 0.12),
                      width: isActive ? 2.0 : 1.0,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );

    final framed = AnimatedContainer(
      duration: const Duration(milliseconds: 260),
      curve: Curves.easeOutCubic,
      width: size,
      height: size,
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(radius),
        boxShadow: isActive
            ? [
                BoxShadow(
                  color: BrandPalette.orangeRed.withValues(alpha: 0.36),
                  blurRadius: 18,
                  spreadRadius: -3,
                  offset: const Offset(0, 6),
                ),
              ]
            : [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.28),
                  blurRadius: 10,
                  offset: const Offset(0, 4),
                ),
              ],
      ),
      child: inner,
    );

    return framed;
  }
}
