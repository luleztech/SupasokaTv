import 'dart:async';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:supasoka/theme/brand_palette.dart';

/// Small floating pill with a play button: "Jinsi Ya Kulipia".
///
/// Audio never starts by itself. It plays only after the user taps, taps again to
/// pause / resume, and the small "x" stops it. It also stops when [active] turns
/// false (user left the screen) and when the widget is disposed.
class FloatingAudioGuide extends StatefulWidget {
  const FloatingAudioGuide({
    super.key,
    required this.assetPath,
    this.title = 'Jinsi Ya Kulipia',
    this.active = true,
    this.assetPackage,
  });

  /// e.g. `audio/fungua_zote_guide.mp3` (relative to the `assets/` folder).
  final String assetPath;
  final String title;

  /// Set to false when the screen is no longer visible (audio is stopped).
  final bool active;
  final String? assetPackage;

  @override
  State<FloatingAudioGuide> createState() => _FloatingAudioGuideState();
}

class _FloatingAudioGuideState extends State<FloatingAudioGuide>
    with SingleTickerProviderStateMixin {
  late final AudioPlayer _player;
  late final AnimationController _bars;

  PlayerState _state = PlayerState.stopped;
  Duration _position = Duration.zero;
  Duration _duration = Duration.zero;
  bool _loading = false;
  bool _failed = false;

  final _subs = <StreamSubscription<dynamic>>[];

  bool get _playing => _state == PlayerState.playing;
  bool get _started => _playing || _state == PlayerState.paused;

  @override
  void initState() {
    super.initState();
    _bars = AnimationController(vsync: this, duration: const Duration(milliseconds: 900));
    _player = AudioPlayer()..setReleaseMode(ReleaseMode.stop);
    _subs.add(_player.onPlayerStateChanged.listen((s) {
      if (!mounted) return;
      setState(() => _state = s);
      if (s == PlayerState.playing) {
        _bars.repeat();
      } else {
        _bars.stop();
      }
    }));
    _subs.add(_player.onPositionChanged.listen((p) {
      if (mounted) setState(() => _position = p);
    }));
    _subs.add(_player.onDurationChanged.listen((d) {
      if (mounted) setState(() => _duration = d);
    }));
    _subs.add(_player.onPlayerComplete.listen((_) {
      if (!mounted) return;
      setState(() {
        _state = PlayerState.stopped;
        _position = Duration.zero;
      });
    }));
  }

  @override
  void didUpdateWidget(covariant FloatingAudioGuide oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.active && !widget.active) unawaited(_stop());
  }

  @override
  void dispose() {
    for (final s in _subs) {
      s.cancel();
    }
    _bars.dispose();
    _player.dispose();
    super.dispose();
  }

  List<String> _candidates() {
    final paths = <String>[widget.assetPath];
    final pkg = widget.assetPackage?.trim();
    if (pkg != null && pkg.isNotEmpty) paths.add('packages/$pkg/assets/${widget.assetPath}');
    paths.add('packages/supasoka/assets/${widget.assetPath}');
    final seen = <String>{};
    return paths.where(seen.add).toList(growable: false);
  }

  Future<void> _toggle() async {
    if (_loading) return;
    HapticFeedback.selectionClick();
    try {
      if (_playing) {
        await _player.pause();
        return;
      }
      if (_state == PlayerState.paused) {
        await _player.resume();
        return;
      }
      setState(() {
        _loading = true;
        _failed = false;
      });
      Object? lastErr;
      for (final path in _candidates()) {
        try {
          await _player.play(AssetSource(path));
          lastErr = null;
          break;
        } catch (e) {
          lastErr = e;
        }
      }
      if (lastErr != null) throw lastErr;
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _stop() async {
    try {
      await _player.stop();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _position = Duration.zero;
      _state = PlayerState.stopped;
    });
  }

  @override
  Widget build(BuildContext context) {
    final progress = _duration.inMilliseconds == 0
        ? 0.0
        : (_position.inMilliseconds / _duration.inMilliseconds).clamp(0.0, 1.0);

    return Semantics(
      button: true,
      label: widget.title,
      child: Material(
        color: Colors.transparent,
        elevation: 0,
        child: DecoratedBox(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(999),
            color: const Color(0xF2101828),
            border: Border.all(
              color: _failed
                  ? const Color(0xFFF87171)
                  : BrandPalette.orangeRed.withValues(alpha: _playing ? 0.95 : 0.65),
              width: 1.5,
            ),
            boxShadow: [
              BoxShadow(
                color: BrandPalette.orangeRed.withValues(alpha: _playing ? 0.4 : 0.22),
                blurRadius: _playing ? 22 : 14,
                spreadRadius: -3,
                offset: const Offset(0, 6),
              ),
              BoxShadow(
                color: Colors.black.withValues(alpha: 0.45),
                blurRadius: 14,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          child: InkWell(
            borderRadius: BorderRadius.circular(999),
            onTap: _toggle,
            child: Padding(
              padding: EdgeInsets.fromLTRB(5, 5, _started ? 6 : 14, 5),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  SizedBox(
                    width: 38,
                    height: 38,
                    child: Stack(
                      alignment: Alignment.center,
                      children: [
                        Container(
                          width: 34,
                          height: 34,
                          decoration: const BoxDecoration(
                            shape: BoxShape.circle,
                            gradient: BrandPalette.orangeGradient,
                          ),
                          child: _loading
                              ? const Padding(
                                  padding: EdgeInsets.all(8),
                                  child: CircularProgressIndicator(
                                    strokeWidth: 2.2,
                                    color: Colors.white,
                                  ),
                                )
                              : Icon(
                                  _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                                  color: Colors.white,
                                  size: 24,
                                ),
                        ),
                        if (_started)
                          SizedBox(
                            width: 38,
                            height: 38,
                            child: CircularProgressIndicator(
                              value: progress,
                              strokeWidth: 2.4,
                              backgroundColor: Colors.white.withValues(alpha: 0.12),
                              color: Colors.white,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 9),
                  Text(
                    _failed ? 'Jaribu tena' : widget.title,
                    style: const TextStyle(
                      fontSize: 13.5,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      letterSpacing: -0.1,
                    ),
                  ),
                  if (_playing) ...[
                    const SizedBox(width: 8),
                    _Equalizer(animation: _bars),
                  ],
                  if (_started) ...[
                    const SizedBox(width: 4),
                    InkWell(
                      borderRadius: BorderRadius.circular(999),
                      onTap: _stop,
                      child: Container(
                        width: 30,
                        height: 30,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                          shape: BoxShape.circle,
                          color: Colors.white.withValues(alpha: 0.08),
                        ),
                        child: Icon(
                          Icons.close_rounded,
                          size: 17,
                          color: Colors.white.withValues(alpha: 0.85),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _Equalizer extends StatelessWidget {
  const _Equalizer({required this.animation});

  final Animation<double> animation;

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 18,
      height: 16,
      child: AnimatedBuilder(
        animation: animation,
        builder: (context, _) {
          return Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              for (var i = 0; i < 3; i++)
                Container(
                  width: 3.4,
                  height: 5 + 11 * ((animation.value + i * 0.33) % 1.0 < 0.5
                      ? (animation.value + i * 0.33) % 1.0 * 2
                      : 2 - (animation.value + i * 0.33) % 1.0 * 2),
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(2),
                    color: BrandPalette.orange,
                  ),
                ),
            ],
          );
        },
      ),
    );
  }
}
