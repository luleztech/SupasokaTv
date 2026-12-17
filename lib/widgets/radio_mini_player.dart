import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:ionicons/ionicons.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/services/radio_player_controller.dart';
import 'package:supasoka/theme/app_typography.dart';
import 'package:supasoka/theme/brand_palette.dart';
import 'package:supasoka/widgets/radio_equalizer.dart';
import 'package:supasoka/widgets/radio_now_playing_sheet.dart';

/// Sleek floating docked mini-player bar sitting cleanly above the bottom bar
/// whenever a Tanzania radio station is active.
class RadioMiniPlayer extends StatelessWidget {
  const RadioMiniPlayer({super.key});

  @override
  Widget build(BuildContext context) {
    final player = context.watch<RadioPlayerController>();
    final station = player.currentStation;
    if (station == null) return const SizedBox.shrink();

    final isPlaying = player.isPlaying;
    final isBusy = player.isBusy;
    final isError = player.status == RadioPlaybackStatus.error;
    final track = player.nowPlayingTrack;
    final subtitle = (track != null && track.isNotEmpty)
        ? track.displayLine
        : isError
            ? (player.errorMessage ?? 'Hitilafu — Gusa kujaribu tena')
            : '${player.statusLabel}  ·  ${station.displayCity}';

    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
      child: Material(
        color: Colors.transparent,
        child: InkWell(
          borderRadius: BorderRadius.circular(16),
          onTap: () {
            HapticFeedback.selectionClick();
            unawaited(showRadioNowPlayingSheet(context));
          },
          child: Ink(
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(16),
              color: const Color(0xFA121C30),
              border: Border.all(
                color: isError
                    ? const Color(0x77F87171)
                    : isPlaying
                        ? BrandPalette.orangeRed.withValues(alpha: 0.55)
                        : Colors.white.withValues(alpha: 0.1),
                width: 1.1,
              ),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withValues(alpha: 0.5),
                  blurRadius: 20,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(15),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Padding(
                    padding: const EdgeInsets.fromLTRB(9, 8, 6, 8),
                    child: Row(
                      children: [
                        RadioStationArtwork(
                          station: station,
                          size: 44,
                          radius: 10,
                          showBorder: false,
                          isActive: isPlaying,
                        ),
                        const SizedBox(width: 11),
                        Expanded(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Row(
                                children: [
                                  Flexible(
                                    child: Text(
                                      station.name,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                      style: inter(13.5, weight: FontWeight.w700)
                                          .copyWith(
                                        color: BrandPalette.white,
                                        height: 1.15,
                                      ),
                                    ),
                                  ),
                                  if (isPlaying) ...[
                                    const SizedBox(width: 7),
                                    const RadioEqualizer(
                                      active: true,
                                      barCount: 3,
                                      height: 11,
                                      barWidth: 2.2,
                                      gap: 1.6,
                                    ),
                                  ],
                                ],
                              ),
                              const SizedBox(height: 2.5),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: inter(11.5, weight: FontWeight.w500)
                                    .copyWith(
                                  color: isError
                                      ? const Color(0xFFFCA5A5)
                                      : BrandPalette.white
                                          .withValues(alpha: 0.56),
                                  height: 1.15,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 6),
                        // Play / Pause / Retry
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: isPlaying ? 'Simamisha' : 'Cheza',
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            if (isError) {
                              unawaited(player.retryCurrent());
                            } else {
                              unawaited(player.togglePlayPause());
                            }
                          },
                          icon: isBusy
                              ? const SizedBox(
                                  width: 20,
                                  height: 20,
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: BrandPalette.orangeRed,
                                  ),
                                )
                              : Icon(
                                  isError
                                      ? Ionicons.refresh
                                      : isPlaying
                                          ? Ionicons.pause
                                          : Ionicons.play,
                                  color: BrandPalette.white,
                                  size: 22,
                                ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Kituo Kinachofuata',
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            unawaited(player.playNext());
                          },
                          icon: Icon(
                            Ionicons.play_skip_forward,
                            size: 19,
                            color: BrandPalette.white.withValues(alpha: 0.85),
                          ),
                        ),
                        IconButton(
                          visualDensity: VisualDensity.compact,
                          tooltip: 'Funga',
                          onPressed: () {
                            HapticFeedback.selectionClick();
                            unawaited(player.stop());
                          },
                          icon: Icon(
                            Ionicons.close,
                            size: 18,
                            color: BrandPalette.white.withValues(alpha: 0.48),
                          ),
                        ),
                      ],
                    ),
                  ),
                  // Subtle live hairline accent bar along the bottom edge
                  Container(
                    height: 2,
                    decoration: BoxDecoration(
                      gradient: isPlaying
                          ? BrandPalette.orangeGradient
                          : LinearGradient(
                              colors: [
                                Colors.white.withValues(alpha: 0.06),
                                Colors.white.withValues(alpha: 0.06),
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
    );
  }
}
