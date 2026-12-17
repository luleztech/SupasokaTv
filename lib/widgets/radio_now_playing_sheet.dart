import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:supasoka/models/radio_station.dart';
import 'package:supasoka/services/radio_catalog_service.dart';
import 'package:supasoka/services/radio_player_controller.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/radio_equalizer.dart';

/// Opens the full-screen studio Radio Now Playing sheet.
Future<void> showRadioNowPlayingSheet(BuildContext context) {
  return showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    barrierColor: Colors.black.withValues(alpha: 0.78),
    builder: (_) => const RadioNowPlayingSheet(),
  );
}

class RadioNowPlayingSheet extends StatelessWidget {
  const RadioNowPlayingSheet({super.key});

  String _formatCountdown(Duration d) {
    final mins = d.inMinutes;
    final secs = d.inSeconds % 60;
    return '${mins.toString().padLeft(2, '0')}:${secs.toString().padLeft(2, '0')}';
  }

  void _openSleepTimerPicker(
    BuildContext context,
    RadioPlayerController player,
  ) {
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: const Color(0xFF0C1426),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (sheetCtx) {
        const presets = <({String label, Duration duration})>[
          (label: 'Dakika 15', duration: Duration(minutes: 15)),
          (label: 'Dakika 30', duration: Duration(minutes: 30)),
          (label: 'Dakika 45', duration: Duration(minutes: 45)),
          (label: 'Saa 1 (Dakika 60)', duration: Duration(minutes: 60)),
        ];
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 20),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Center(
                  child: Container(
                    width: 38,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.white.withValues(alpha: 0.2),
                      borderRadius: BorderRadius.circular(99),
                    ),
                  ),
                ),
                const SizedBox(height: 16),
                Text(
                  'Kipima Muda cha Kulala',
                  style: inter(17, weight: FontWeight.w800)
                      .copyWith(color: BrandPalette.white),
                ),
                const SizedBox(height: 4),
                Text(
                  'Redio itazima yenyewe muda utakapoisha.',
                  style: inter(12.5, weight: FontWeight.w500).copyWith(
                    color: BrandPalette.white.withValues(alpha: 0.55),
                  ),
                ),
                const SizedBox(height: 14),
                for (final preset in presets)
                  Padding(
                    padding: const EdgeInsets.only(bottom: 8),
                    child: Material(
                      color: Colors.white.withValues(alpha: 0.05),
                      borderRadius: BorderRadius.circular(14),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () {
                          HapticFeedback.selectionClick();
                          player.setSleepTimer(preset.duration);
                          Navigator.of(sheetCtx).pop();
                        },
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 14,
                          ),
                          child: Row(
                            children: [
                              const Icon(
                                Ionicons.time_outline,
                                size: 18,
                                color: BrandPalette.orange,
                              ),
                              const SizedBox(width: 12),
                              Text(
                                preset.label,
                                style: inter(14, weight: FontWeight.w700)
                                    .copyWith(color: BrandPalette.white),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  ),
                if (player.hasSleepTimer)
                  TextButton.icon(
                    onPressed: () {
                      player.cancelSleepTimer();
                      Navigator.of(sheetCtx).pop();
                    },
                    icon: const Icon(
                      Ionicons.close_circle_outline,
                      color: Color(0xFFF87171),
                      size: 18,
                    ),
                    label: Text(
                      'Zima Kipima Muda',
                      style: inter(13.5, weight: FontWeight.w700)
                          .copyWith(color: const Color(0xFFF87171)),
                    ),
                  ),
              ],
            ),
          ),
        );
      },
    );
  }

  void _shareStation(RadioStation station) {
    final link = station.pageUrl.isNotEmpty
        ? station.pageUrl
        : kRadioTanzaniaOrigin;
    final text =
        'Sikiliza ${station.name} (${station.displaySubtitle}) mubashara BURE kwenye Supasoka Radio! $link';
    unawaited(SharePlus.instance.share(ShareParams(text: text)));
  }

  @override
  Widget build(BuildContext context) {
    final player = context.watch<RadioPlayerController>();
    final catalog = context.watch<RadioCatalogStore>();
    final station = player.currentStation;

    if (station == null) {
      return const SizedBox.shrink();
    }

    final isFav = catalog.isFavorite(station.id);
    final track = player.nowPlayingTrack;
    final isPlaying = player.isPlaying;
    final isBusy = player.isBusy;
    final isError = player.status == RadioPlaybackStatus.error;
    final sleepLeft = player.sleepRemaining;

    return Container(
      decoration: const BoxDecoration(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
        gradient: LinearGradient(
          begin: Alignment.topCenter,
          end: Alignment.bottomCenter,
          colors: [
            Color(0xFF141F35),
            Color(0xFF0A1120),
            BrandPalette.bgDeep,
          ],
          stops: [0.0, 0.45, 1.0],
        ),
      ),
      child: Stack(
        children: [
          // Soft ambient halo behind artwork
          Positioned(
            top: -60,
            left: 0,
            right: 0,
            child: IgnorePointer(
              child: Center(
                child: Container(
                  width: 300,
                  height: 260,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    gradient: RadialGradient(
                      colors: [
                        (isPlaying
                                ? BrandPalette.orangeRed
                                : BrandPalette.accent)
                            .withValues(alpha: 0.2),
                        Colors.transparent,
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
          SingleChildScrollView(
            padding: EdgeInsets.fromLTRB(
              24,
              12,
              24,
              24 + MediaQuery.paddingOf(context).bottom,
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Drag handle
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.white.withValues(alpha: 0.22),
                    borderRadius: BorderRadius.circular(99),
                  ),
                ),
                const SizedBox(height: 16),

                // Top header bar
                Row(
                  children: [
                    _GhostIconBtn(
                      icon: Ionicons.chevron_down,
                      tooltip: 'Funga',
                      onTap: () => Navigator.of(context).pop(),
                    ),
                    const Spacer(),
                    Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(
                          'REDIO TANZANIA',
                          style: inter(10, weight: FontWeight.w800).copyWith(
                            color: BrandPalette.white.withValues(alpha: 0.5),
                            letterSpacing: 1.4,
                          ),
                        ),
                        const SizedBox(height: 3),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Container(
                              width: 6,
                              height: 6,
                              decoration: BoxDecoration(
                                shape: BoxShape.circle,
                                color: isError
                                    ? const Color(0xFFF87171)
                                    : isPlaying
                                        ? const Color(0xFF22C55E)
                                        : BrandPalette.accentWarm,
                              ),
                            ),
                            const SizedBox(width: 6),
                            Text(
                              isPlaying ? 'Mubashara · Bure' : player.statusLabel,
                              style: inter(11.5, weight: FontWeight.w700)
                                  .copyWith(
                                color: isError
                                    ? const Color(0xFFFCA5A5)
                                    : BrandPalette.white.withValues(alpha: 0.88),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                    const Spacer(),
                    _GhostIconBtn(
                      icon: Ionicons.share_outline,
                      tooltip: 'Shiriki',
                      onTap: () => _shareStation(station),
                    ),
                  ],
                ),
                const SizedBox(height: 28),

                // Centerpiece Studio Cover Art with Apple Music-style play scale spring
                AnimatedScale(
                  scale: isPlaying ? 1.0 : 0.92,
                  duration: const Duration(milliseconds: 360),
                  curve: Curves.easeOutBack,
                  child: RadioStationArtwork(
                    station: station,
                    size: 224,
                    radius: 26,
                    isActive: isPlaying,
                  ),
                ),
                const SizedBox(height: 28),

                // Title + Location + Heart row (clean editorial left-aligned block)
                Row(
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            station.name,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: inter(22, weight: FontWeight.w800).copyWith(
                              color: BrandPalette.white,
                              letterSpacing: -0.4,
                              height: 1.15,
                            ),
                          ),
                          const SizedBox(height: 5),
                          Text(
                            station.displaySubtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: inter(14, weight: FontWeight.w500).copyWith(
                              color: BrandPalette.white.withValues(alpha: 0.6),
                            ),
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(width: 12),
                    IconButton(
                      onPressed: () {
                        HapticFeedback.selectionClick();
                        unawaited(catalog.toggleFavorite(station.id));
                      },
                      icon: Icon(
                        isFav ? Ionicons.heart : Ionicons.heart_outline,
                        size: 26,
                        color: isFav
                            ? const Color(0xFFFF4D6D)
                            : BrandPalette.white.withValues(alpha: 0.72),
                      ),
                    ),
                  ],
                ),

                const SizedBox(height: 18),

                // Live Track / Broadcast Status Bar
                Container(
                  width: double.infinity,
                  padding: const EdgeInsets.symmetric(
                    horizontal: 14,
                    vertical: 11,
                  ),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(14),
                    color: Colors.white.withValues(alpha: 0.05),
                    border: Border.all(
                      color: Colors.white.withValues(alpha: 0.08),
                    ),
                  ),
                  child: Row(
                    children: [
                      RadioEqualizer(
                        active: isPlaying,
                        barCount: 4,
                        height: 16,
                        barWidth: 2.8,
                        gap: 2.2,
                      ),
                      const SizedBox(width: 12),
                      Expanded(
                        child: Text(
                          track != null && track.isNotEmpty
                              ? track.displayLine
                              : isError
                                  ? (player.errorMessage ??
                                      'Jaribu tena kuunganisha')
                                  : 'Matangazo ya moja kwa moja · Bure 100%',
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: inter(12.5, weight: FontWeight.w600).copyWith(
                            color: isError
                                ? const Color(0xFFFCA5A5)
                                : BrandPalette.white.withValues(alpha: 0.85),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),

                const SizedBox(height: 26),

                // Primary Transport Controls
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    _TransportIconBtn(
                      icon: Ionicons.shuffle_outline,
                      tooltip: 'Kituo Nasibu',
                      size: 22,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(player.playRandom());
                      },
                    ),
                    _TransportIconBtn(
                      icon: Ionicons.play_skip_back,
                      tooltip: 'Kituo Kilichopita',
                      size: 28,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(player.playPrevious());
                      },
                    ),
                    GestureDetector(
                      onTap: () {
                        HapticFeedback.mediumImpact();
                        if (isError) {
                          unawaited(player.retryCurrent());
                        } else {
                          unawaited(player.togglePlayPause());
                        }
                      },
                      child: Container(
                        width: 72,
                        height: 72,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          gradient: BrandPalette.orangeGradient,
                          boxShadow: [
                            BoxShadow(
                              color:
                                  BrandPalette.orangeRed.withValues(alpha: 0.45),
                              blurRadius: 24,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        alignment: Alignment.center,
                        child: isBusy
                            ? const SizedBox(
                                width: 26,
                                height: 26,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2.8,
                                  color: Colors.white,
                                ),
                              )
                            : Icon(
                                isError
                                    ? Ionicons.refresh
                                    : isPlaying
                                        ? Ionicons.pause
                                        : Ionicons.play,
                                color: Colors.white,
                                size: 32,
                              ),
                      ),
                    ),
                    _TransportIconBtn(
                      icon: Ionicons.play_skip_forward,
                      tooltip: 'Kituo Kinachofuata',
                      size: 28,
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(player.playNext());
                      },
                    ),
                    _TransportIconBtn(
                      icon: Ionicons.moon_outline,
                      tooltip: 'Kipima Muda',
                      size: 22,
                      color: sleepLeft != null
                          ? BrandPalette.orange
                          : BrandPalette.white.withValues(alpha: 0.78),
                      onTap: () => _openSleepTimerPicker(context, player),
                    ),
                  ],
                ),

                const SizedBox(height: 22),

                // Volume Slider
                Row(
                  children: [
                    GestureDetector(
                      onTap: () {
                        HapticFeedback.selectionClick();
                        unawaited(player.toggleMute());
                      },
                      child: Icon(
                        player.isMuted || player.volume <= 0.01
                            ? Ionicons.volume_mute
                            : Ionicons.volume_low,
                        color: BrandPalette.white.withValues(alpha: 0.52),
                        size: 18,
                      ),
                    ),
                    Expanded(
                      child: SliderTheme(
                        data: SliderTheme.of(context).copyWith(
                          trackHeight: 4,
                          activeTrackColor: BrandPalette.white,
                          inactiveTrackColor:
                              Colors.white.withValues(alpha: 0.14),
                          thumbColor: BrandPalette.white,
                          overlayColor:
                              BrandPalette.white.withValues(alpha: 0.14),
                          thumbShape: const RoundSliderThumbShape(
                            enabledThumbRadius: 6.5,
                          ),
                        ),
                        child: Slider(
                          value: player.volume,
                          onChanged: (v) => unawaited(player.setVolume(v)),
                        ),
                      ),
                    ),
                    Icon(
                      Ionicons.volume_high,
                      color: BrandPalette.white.withValues(alpha: 0.52),
                      size: 18,
                    ),
                  ],
                ),

                const SizedBox(height: 10),

                // Bottom Utility Row
                Row(
                  children: [
                    Expanded(
                      child: _BottomPill(
                        icon: Ionicons.moon_outline,
                        label: sleepLeft != null
                            ? 'Zima: ${_formatCountdown(sleepLeft)}'
                            : 'Kipima Muda',
                        highlighted: sleepLeft != null,
                        onTap: () => _openSleepTimerPicker(context, player),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: _BottomPill(
                        icon: Ionicons.stop_circle_outline,
                        label: 'Zima Redio',
                        danger: true,
                        onTap: () {
                          HapticFeedback.selectionClick();
                          unawaited(player.stop());
                          Navigator.of(context).pop();
                        },
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

class _GhostIconBtn extends StatelessWidget {
  const _GhostIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: Material(
        color: Colors.white.withValues(alpha: 0.07),
        shape: const CircleBorder(),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: onTap,
          child: SizedBox(
            width: 38,
            height: 38,
            child: Icon(icon, color: BrandPalette.white, size: 19),
          ),
        ),
      ),
    );
  }
}

class _TransportIconBtn extends StatelessWidget {
  const _TransportIconBtn({
    required this.icon,
    required this.tooltip,
    required this.onTap,
    this.size = 24,
    this.color,
  });

  final IconData icon;
  final String tooltip;
  final VoidCallback onTap;
  final double size;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    return Tooltip(
      message: tooltip,
      child: IconButton(
        onPressed: onTap,
        icon: Icon(
          icon,
          size: size,
          color: color ?? BrandPalette.white.withValues(alpha: 0.9),
        ),
      ),
    );
  }
}

class _BottomPill extends StatelessWidget {
  const _BottomPill({
    required this.icon,
    required this.label,
    required this.onTap,
    this.highlighted = false,
    this.danger = false,
  });

  final IconData icon;
  final String label;
  final VoidCallback onTap;
  final bool highlighted;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final fg = danger
        ? const Color(0xFFFCA5A5)
        : highlighted
            ? BrandPalette.orange
            : BrandPalette.white.withValues(alpha: 0.8);
    final bg = danger
        ? const Color(0x18F87171)
        : highlighted
            ? BrandPalette.orangeRed.withValues(alpha: 0.16)
            : Colors.white.withValues(alpha: 0.06);

    return Material(
      color: bg,
      borderRadius: BorderRadius.circular(14),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(icon, size: 16, color: fg),
              const SizedBox(width: 7),
              Flexible(
                child: Text(
                  label,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: inter(12.5, weight: FontWeight.w700)
                      .copyWith(color: fg),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
