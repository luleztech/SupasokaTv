import 'dart:async';

import 'package:cached_network_image/cached_network_image.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/models/playback_source.dart';
import 'package:supasoka/player/playback_http_headers.dart';
import 'package:supasoka/screens/payment_screen.dart';
import 'package:supasoka/screens/player/player_theme.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/playback_service.dart';
import 'package:supasoka/services/radio_player_controller.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/widgets/channel_card.dart' show categoryPillLabel;
import 'package:supasoka/widgets/player/native_stream_player.dart';
import 'package:supasoka/widgets/player/player_chrome.dart';
import 'package:supasoka/widgets/player/web_stream_player.dart';
import 'package:wakelock_plus/wakelock_plus.dart';

/// Active [PlaybackSource] being played by [PlayerScreen].
final ValueNotifier<PlaybackSource?> nowPlayingSource =
    ValueNotifier<PlaybackSource?>(null);

int _activePlaybackRequestId = 0;

String _fitCssValue(String mode) {
  return switch (mode) {
    'Full' => 'cover',
    'Fit' => 'contain',
    'Contain' => 'scale-down',
    'Stretched' => 'fill',
    _ => 'contain',
  };
}

void _openPayment(BuildContext context) {
  Navigator.of(
    context,
  ).push(MaterialPageRoute<void>(builder: (_) => const PaymentScreen()));
}

void _failPlaybackRequest(BuildContext context, int requestId, String message) {
  if (requestId != _activePlaybackRequestId) return;
  _activePlaybackRequestId++;
  nowPlayingSource.value = null;
  if (!context.mounted) return;
  final navigator = Navigator.of(context, rootNavigator: true);
  final messenger = ScaffoldMessenger.maybeOf(context);
  if (navigator.canPop()) navigator.pop();
  messenger?.showSnackBar(
    SnackBar(
      content: Text(message),
      behavior: SnackBarBehavior.floating,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
    ),
  );
}

/// Opens the JamboPlus-style player for [channelId], or payment if locked.
Future<void> openChannelPlayback(BuildContext context, int channelId) async {
  final store = context.read<ContentStore>();
  final channel = store.channelById(channelId);
  if (channel == null) {
    if (!context.mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      const SnackBar(
        content: Text('Kituo hakijapatikana'),
        behavior: SnackBarBehavior.floating,
      ),
    );
    return;
  }
  await openChannelPlaybackForChannel(context, channel);
}

/// Opens the JamboPlus-style player for [channel], resolving DRM/session if needed.
Future<void> openChannelPlaybackForChannel(
  BuildContext context,
  Channel channel, {
  bool pushScreen = true,
}) async {
  final isPremium = SubscriptionStore.isPremiumActiveLocal();
  if (!channel.free && !isPremium) {
    _openPayment(context);
    return;
  }

  // Pause active radio stream cleanly before starting TV playback.
  try {
    unawaited(context.read<RadioPlayerController>().pauseForExternalPlayback());
  } catch (_) {}

  final requestId = ++_activePlaybackRequestId;
  final session = peekCachedPlayback(channel.id);
  final initial = PlaybackSource.fromChannel(channel, session: session);
  final needsSession =
      session == null && channelRequiresPlaybackResolve(channel);

  if (pushScreen) {
    final canStartImmediately =
        !needsSession &&
        initial.url.trim().isNotEmpty &&
        (initial.playerEngine == 'webview' ||
            !isGatewayPlaybackUrl(initial.url));
    nowPlayingSource.value = canStartImmediately ? initial : null;
    unawaited(PlayerScreen.open(context));
  }

  await _resolveAndPrepareChannel(
    context: context,
    channel: channel,
    session: session,
    requestId: requestId,
  );
}

Future<void> _resolveAndPrepareChannel({
  required BuildContext context,
  required Channel channel,
  required ApiPlaybackSession? session,
  required int requestId,
}) async {
  var resolvedSession = session;
  if (resolvedSession == null && channelRequiresPlaybackResolve(channel)) {
    final result = await resolveChannelPlayback(channel.id);
    if (requestId != _activePlaybackRequestId) return;
    if (result.code == PlaybackResolveCode.premiumRequired) {
      _activePlaybackRequestId++;
      nowPlayingSource.value = null;
      if (context.mounted) {
        Navigator.of(context, rootNavigator: true).pop();
        _openPayment(context);
      }
      return;
    }
    final resultSession = result.session;
    if (result.code != PlaybackResolveCode.ok || resultSession == null) {
      if (!context.mounted) return;
      _failPlaybackRequest(
        context,
        requestId,
        result.code == PlaybackResolveCode.updateRequired
            ? 'Tafadhali sasisha programu ili kutazama kituo hiki.'
            : 'Mfululizo unachelewa kupatikana. Jaribu tena.',
      );
      return;
    }
    resolvedSession = resultSession;
  } else if (resolvedSession == null && channel.id > 0) {
    unawaited(resolveChannelPlayback(channel.id));
  }

  if (requestId != _activePlaybackRequestId) return;
  final effectiveUrl =
      (resolvedSession != null && resolvedSession.streamUrl.trim().isNotEmpty)
      ? resolvedSession.streamUrl
      : channel.streamUrl;
  if (effectiveUrl.trim().isEmpty) {
    if (!context.mounted) return;
    _failPlaybackRequest(
      context,
      requestId,
      'Hakuna stream kwa ${channel.name}',
    );
    return;
  }

  final source = PlaybackSource.fromChannel(channel, session: resolvedSession);
  if (source.url.trim().isNotEmpty &&
      (source.playerEngine == 'webview' || !isGatewayPlaybackUrl(source.url))) {
    nowPlayingSource.value = source;
  }
  final prepared = await preparePlaybackSource(source);
  if (requestId != _activePlaybackRequestId) return;
  nowPlayingSource.value = prepared;
}

/// Full-screen player with auto-hiding controls, green progress, buffering
/// indicator, and an in-player live-channel switcher (ported from JamboPlus).
class PlayerScreen extends StatefulWidget {
  const PlayerScreen({super.key});

  static bool _isOpen = false;

  @visibleForTesting
  static Future<void> Function(bool enabled)? debugWakelockToggleOverride;

  static Future<void> open(BuildContext context) async {
    if (_isOpen) return;
    _isOpen = true;
    unawaited(
      SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]),
    );
    try {
      await Navigator.of(context, rootNavigator: true).push(
        PageRouteBuilder<void>(
          opaque: true,
          transitionDuration: Duration.zero,
          reverseTransitionDuration: Duration.zero,
          pageBuilder: (_, _, _) => const PlayerScreen(),
        ),
      );
    } finally {
      _isOpen = false;
    }
  }

  @override
  State<PlayerScreen> createState() => _PlayerScreenState();
}

class _PlayerScreenState extends State<PlayerScreen>
    with WidgetsBindingObserver {
  bool _controls = true;
  bool _playing = false;
  bool _buffering = true;
  double _position = 0;
  double _duration = 0;
  String _lang = 'sw';
  String _quality = '480p';
  List<String> _languages = const ['sw', 'en'];
  List<String> _qualities = _defaultQualities;
  String? _playerError;
  int _reloadToken = 0;
  bool _humanCheck = false;
  bool _isExiting = false;
  String _fitMode = 'Fit';
  bool _defaultsApplied = false;
  bool _isLocked = false;
  bool _isMuted = false;
  double _playbackSpeed = 1.0;
  double _zoomLevel = 1.0;
  bool _isFullscreen = false;
  bool _isPortrait = false;
  DateTime _lastPosUi = DateTime.fromMillisecondsSinceEpoch(0);
  final _streamController = WebStreamController();
  Timer? _hideTimer;
  Timer? _rebufferTimer;
  Timer? _surfaceTimer;
  Timer? _bufferSafetyTimer;
  Future<void>? _orientationTask;

  static const _langLabels = <String, String>{
    'sw': 'Kiswahili',
    'en': 'English',
  };

  static const _defaultLanguages = <String>['sw', 'en'];
  static const _defaultQualities = <String>[
    '144p',
    '240p',
    '360p',
    '480p',
    '720p',
    '1080p',
    '1440p',
    '2160p',
    'Auto',
  ];

  Future<void> _runOrientation(Future<void> Function() action) {
    final previous = _orientationTask ?? Future<void>.value();
    final next = previous.catchError((_) {}).then((_) => action());
    _orientationTask = next;
    return next;
  }

  Future<void> _restorePortraitMode() {
    return _runOrientation(() async {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.portraitUp,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
      SystemChrome.setSystemUIOverlayStyle(
        const SystemUiOverlayStyle(
          statusBarColor: Colors.transparent,
          statusBarIconBrightness: Brightness.light,
          statusBarBrightness: Brightness.dark,
          systemNavigationBarColor: Color(0xFF00040C),
          systemNavigationBarIconBrightness: Brightness.light,
        ),
      );
    });
  }

  Future<void> _enterLandscapeMode() {
    return _runOrientation(() async {
      await SystemChrome.setPreferredOrientations(const [
        DeviceOrientation.landscapeLeft,
        DeviceOrientation.landscapeRight,
      ]);
      await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
    });
  }

  Future<void> _toggleOrientation() async {
    final nextIsPortrait = !_isPortrait;
    setState(() => _isPortrait = nextIsPortrait);
    await _runOrientation(() async {
      if (nextIsPortrait) {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.portraitUp,
          DeviceOrientation.portraitDown,
        ]);
      } else {
        await SystemChrome.setPreferredOrientations(const [
          DeviceOrientation.landscapeLeft,
          DeviceOrientation.landscapeRight,
        ]);
      }
    });
    _scheduleHide();
  }

  Future<void> _setKeepScreenOn(bool enabled) async {
    if (enabled && (!mounted || _isExiting)) return;
    try {
      final override = PlayerScreen.debugWakelockToggleOverride;
      if (override != null) {
        await override(enabled);
      } else {
        await WakelockPlus.toggle(enable: enabled);
      }
    } catch (_) {}
  }

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    unawaited(_setKeepScreenOn(true));
    unawaited(_enterLandscapeMode());
    _scheduleHide();
    _startBuffer();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && mounted && !_isExiting) {
      unawaited(_setKeepScreenOn(true));
      unawaited(_streamController.play());
    }
  }

  @override
  void didChangeMetrics() {
    if (!mounted || _isExiting) return;
    _surfaceTimer?.cancel();
    _surfaceTimer = Timer(const Duration(milliseconds: 450), () {
      if (!mounted || _isExiting) return;
      unawaited(_setKeepScreenOn(true));
      unawaited(_streamController.play());
    });
  }

  void _startBuffer() {
    if (!_isExiting) {
      unawaited(_setKeepScreenOn(true));
    }
    _rebufferTimer?.cancel();
    _bufferSafetyTimer?.cancel();
    _bufferSafetyTimer = Timer(const Duration(milliseconds: 1200), () {
      if (mounted) {
        setState(() {
          _buffering = false;
          _playing = true;
        });
      }
    });
    setState(() {
      _buffering = true;
      _playing = false;
      _humanCheck = false;
      _defaultsApplied = false;
      _position = 0;
      _duration = 0;
      _lang = 'sw';
      _quality = '480p';
      _playbackSpeed = 1.0;
      _qualities = _defaultQualities;
      _languages = _defaultLanguages;
      _playerError = null;
      _fitMode = 'Fit';
      _reloadToken++;
    });
  }

  List<String> _mergeQualities(List<String> fromStream) {
    final heights = <int>{};
    for (final q in [..._defaultQualities, ...fromStream]) {
      if (q == 'Auto') continue;
      final n = int.tryParse(q.replaceAll(RegExp(r'[^0-9]'), ''));
      if (n != null && n > 0) heights.add(n);
    }
    final sorted = heights.toList()..sort();
    return [...sorted.map((h) => '${h}p'), 'Auto'];
  }

  Future<void> _applySmartDefaults() async {
    if (_defaultsApplied) return;
    _defaultsApplied = true;
    final actualQuality = await _streamController.setQuality('480p');
    if (actualQuality != null && mounted) {
      setState(() => _quality = actualQuality);
    }
    await _streamController.setLanguage('sw');
    await _streamController.setFit(_fitMode);
  }

  void _scheduleHide() {
    _hideTimer?.cancel();
    _hideTimer = Timer(const Duration(seconds: 4), () {
      if (mounted) setState(() => _controls = false);
    });
  }

  void _toggleControls() {
    setState(() => _controls = !_controls);
    if (_controls) _scheduleHide();
  }

  @override
  void dispose() {
    _isExiting = true;
    WidgetsBinding.instance.removeObserver(this);
    _hideTimer?.cancel();
    _rebufferTimer?.cancel();
    _surfaceTimer?.cancel();
    _bufferSafetyTimer?.cancel();
    unawaited(_setKeepScreenOn(false));
    unawaited(_restorePortraitMode());
    super.dispose();
  }

  void _onPlaybackState({
    bool? playing,
    bool? buffering,
    double? position,
    double? duration,
  }) {
    if (!mounted) return;
    final isNowPlaying = playing == true || (position != null && position > 0);
    bool? nextBuffering = buffering;
    if (isNowPlaying || buffering == false) {
      _rebufferTimer?.cancel();
      _rebufferTimer = null;
      _bufferSafetyTimer?.cancel();
      nextBuffering = false;
    } else if (buffering == true && _playing && !_buffering) {
      _rebufferTimer ??= Timer(const Duration(milliseconds: 1500), () {
        if (!mounted) return;
        setState(() => _buffering = true);
      });
      nextBuffering = null;
    }

    final playChanged =
        (playing != null && playing != _playing) || (isNowPlaying && !_playing);
    final bufChanged = nextBuffering != null && nextBuffering != _buffering;
    final durChanged = duration != null && duration != _duration;
    final now = DateTime.now();
    final posDue = now.difference(_lastPosUi).inMilliseconds >= 800;
    final posChanged =
        position != null && posDue && (position - _position).abs() >= 0.5;

    if (!playChanged &&
        !bufChanged &&
        !durChanged &&
        !posChanged &&
        !_controls) {
      return;
    }
    if (posChanged) _lastPosUi = now;

    setState(() {
      if (playing != null) _playing = playing;
      if (isNowPlaying) _playing = true;
      if (nextBuffering != null) _buffering = nextBuffering;
      if (position != null && (posChanged || playChanged)) _position = position;
      if (duration != null) _duration = duration;
    });
  }

  void _onQualities(List<String> items) {
    if (!mounted) return;
    final merged = _mergeQualities(items);
    if (listEquals(merged, _qualities)) {
      _applySmartDefaults();
      return;
    }
    setState(() => _qualities = merged);
    _applySmartDefaults();
  }

  void _onLanguages(List<String> items) {
    if (!mounted) return;
    if (!listEquals(_languages, _defaultLanguages)) {
      setState(() => _languages = _defaultLanguages);
    }
    _applySmartDefaults();
  }

  void _onQualityChanged(String value) {
    if (!mounted || value.isEmpty || value == _quality) return;
    setState(() => _quality = value);
  }

  void _onLanguageChanged(String value) {
    if (!mounted) return;
    final code = value.toLowerCase().split('-').first;
    if ((code == 'sw' || code == 'en') && code != _lang) {
      setState(() => _lang = code);
    }
  }

  void _onPlayerError(String message) {
    if (!mounted) return;
    _rebufferTimer?.cancel();
    setState(() {
      _humanCheck = false;
      _buffering = false;
      _playing = false;
      _playerError = message;
    });
  }

  String _fmt(double seconds) {
    if (!seconds.isFinite || seconds < 0) return '0:00';
    final s = seconds.floor();
    final hours = s ~/ 3600;
    final minutes = (s % 3600) ~/ 60;
    final secs = (s % 60).toString().padLeft(2, '0');
    return hours > 0
        ? '$hours:${minutes.toString().padLeft(2, '0')}:$secs'
        : '$minutes:$secs';
  }

  Future<void> _exit() async {
    if (_isExiting) return;
    _activePlaybackRequestId++;
    nowPlayingSource.value = null;
    setState(() => _isExiting = true);
    unawaited(_setKeepScreenOn(false));
    _hideTimer?.cancel();
    _surfaceTimer?.cancel();
    await Future<void>.delayed(const Duration(milliseconds: 280));
    await _restorePortraitMode();
    if (mounted) Navigator.of(context).pop();
  }

  Future<void> _openSwitcher() async {
    await ChannelSwitcherSheet.show(
      context,
      onSwitched: () {
        if (mounted) _startBuffer();
      },
    );
    if (mounted) _scheduleHide();
  }

  Future<void> _openLanguagePicker(PlaybackSource src) async {
    _hideTimer?.cancel();
    final picked = await LanguagePickerSheet.show(
      context,
      languages: _languages.isEmpty ? _defaultLanguages : _languages,
      selected: _lang,
    );
    if (!mounted) return;
    if (picked != null && picked != _lang) {
      setState(() => _lang = picked);
      await _streamController.setLanguage(picked);
    }
    _scheduleHide();
  }

  Future<void> _openQualityPicker() async {
    _hideTimer?.cancel();
    final picked = await QualityPickerSheet.show(
      context,
      qualities: _qualities,
      selected: _quality,
    );
    if (!mounted) return;
    if (picked != null && picked != _quality) {
      final actualQuality = await _streamController.setQuality(picked);
      if (!mounted) return;
      if (actualQuality != null) {
        setState(() => _quality = actualQuality);
      } else {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text('Ubora huu haupatikani kwenye stream hii.'),
          ),
        );
      }
    }
    _scheduleHide();
  }

  void _cycleFitMode() {
    const modes = ['Full', 'Fit', 'Contain', 'Stretched'];
    final currentIndex = modes.indexOf(_fitMode);
    _setFit(modes[(currentIndex + 1) % modes.length]);
    _scheduleHide();
  }

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder<PlaybackSource?>(
      valueListenable: nowPlayingSource,
      builder: (context, src, _) {
        if (_isExiting) {
          return const Scaffold(backgroundColor: PlayerColors.navyDeep);
        }
        if (src == null) {
          return PopScope<void>(
            canPop: false,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) unawaited(_exit());
            },
            child: const Scaffold(
              backgroundColor: PlayerColors.navyDeep,
              body: Center(
                child: CircularProgressIndicator(color: Colors.white),
              ),
            ),
          );
        }

        final isWebEmbed =
            src.playerEngine == 'webview' || isGatewayPlaybackUrl(src.url);
        final isNative = shouldUseNativeStreamPlayer(
          src,
          isAndroid: !kIsWeb && defaultTargetPlatform == TargetPlatform.android,
        );
        final playerSessionKey = Object.hash(
          src.drm,
          src.clearKey,
          src.licenseUrl,
          Object.hashAll(
            src.headers.entries.map(
              (entry) => Object.hash(entry.key, entry.value),
            ),
          ),
        );

        return PopScope<void>(
          canPop: false,
          onPopInvokedWithResult: (didPop, _) {
            if (!didPop) unawaited(_exit());
          },
          child: Scaffold(
            backgroundColor: PlayerColors.navyDeep,
            body: Stack(
              fit: StackFit.expand,
              children: [
                Transform.scale(
                  scale: _zoomLevel,
                  alignment: Alignment.center,
                  child: isNative
                      ? NativeStreamPlayer(
                          key: ValueKey(
                            'native|${src.channelId ?? src.title}|${src.url}|$playerSessionKey|$_reloadToken',
                          ),
                          source: src,
                          controller: _streamController,
                          fitMode: _fitMode,
                          onState: _onPlaybackState,
                          onQualities: _onQualities,
                          onLanguages: _onLanguages,
                          onQualityChanged: _onQualityChanged,
                          onLanguageChanged: _onLanguageChanged,
                          onError: _onPlayerError,
                        )
                      : WebStreamPlayer(
                          key: ValueKey(
                            'web|${src.channelId ?? src.title}|${src.url}|$playerSessionKey|$_reloadToken',
                          ),
                          source: src,
                          controller: _streamController,
                          onState: _onPlaybackState,
                          onQualities: _onQualities,
                          onLanguages: _onLanguages,
                          onQualityChanged: _onQualityChanged,
                          onLanguageChanged: _onLanguageChanged,
                          onHumanCheck: (needed) {
                            if (!mounted) return;
                            setState(() {
                              _humanCheck = needed;
                              if (needed) {
                                _controls = false;
                                _buffering = false;
                                _playerError = null;
                                _hideTimer?.cancel();
                              }
                            });
                          },
                          onError: _onPlayerError,
                          controlsVisible: _controls,
                          onToggleControls: _toggleControls,
                        ),
                ),

                if (isWebEmbed) ...[
                  if (!_humanCheck && !_controls && _playerError == null)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.translucent,
                        onTap: () {
                          setState(() => _controls = true);
                          _scheduleHide();
                        },
                      ),
                    ),
                  if (_controls)
                    SafeArea(
                      child: Align(
                        alignment: Alignment.topLeft,
                        child: Padding(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 16,
                            vertical: 8,
                          ),
                          child: Row(
                            children: [
                              _circleBtn(Icons.chevron_left_rounded, _exit),
                              const Spacer(),
                              _circleBtn(
                                _isPortrait
                                    ? Icons.screen_lock_landscape_rounded
                                    : Icons.screen_lock_portrait_rounded,
                                _toggleOrientation,
                              ),
                              const SizedBox(width: 8),
                              _circleBtn(
                                _isFullscreen
                                    ? Icons.fullscreen_exit_rounded
                                    : Icons.fullscreen_rounded,
                                _toggleFullscreen,
                              ),
                              const SizedBox(width: 8),
                              _circleBtn(Icons.refresh_rounded, () {
                                setState(() => _reloadToken++);
                                _startBuffer();
                              }),
                            ],
                          ),
                        ),
                      ),
                    ),
                  if (_controls && !_humanCheck && _playerError == null)
                    Positioned(
                      right: 12,
                      bottom: 56,
                      child: SafeArea(
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _tool(
                              Icons.high_quality_rounded,
                              'Ubora · $_quality',
                              _openQualityPicker,
                              accent: true,
                            ),
                            _tool(
                              Icons.fit_screen_rounded,
                              _fitMode,
                              _cycleFitMode,
                            ),
                            _tool(
                              Icons.speed_rounded,
                              '${_playbackSpeed}x',
                              _toggleSpeed,
                            ),
                          ],
                        ),
                      ),
                    ),
                  if (_playerError != null && !_humanCheck) _errorOverlay(),
                ] else ...[
                  if (!_humanCheck &&
                      !_controls &&
                      _playerError == null &&
                      !_isLocked)
                    Positioned.fill(
                      child: GestureDetector(
                        behavior: HitTestBehavior.opaque,
                        onTap: () {
                          setState(() => _controls = true);
                          _scheduleHide();
                        },
                      ),
                    ),

                  if (_isLocked && !_humanCheck && _playerError == null)
                    Positioned(
                      top: MediaQuery.of(context).padding.top + 16,
                      left: 20,
                      child: GestureDetector(
                        onTap: _toggleLock,
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 8,
                          ),
                          decoration: BoxDecoration(
                            color: const Color(0xCC06122A),
                            borderRadius: BorderRadius.circular(20),
                            border: Border.all(
                              color: PlayerColors.green,
                              width: 1.5,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: PlayerColors.green.withValues(
                                  alpha: 0.3,
                                ),
                                blurRadius: 10,
                              ),
                            ],
                          ),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              const Icon(
                                Icons.lock_rounded,
                                color: PlayerColors.green,
                                size: 18,
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Imefungwa · Gusa Kufungua',
                                style: PlayerTheme.body(
                                  12,
                                  color: Colors.white,
                                  weight: FontWeight.w700,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),

                  if (_buffering &&
                      !_playing &&
                      _playerError == null &&
                      !_humanCheck)
                    const IgnorePointer(
                      child: Center(
                        child: SizedBox(
                          width: 54,
                          height: 54,
                          child: CircularProgressIndicator(
                            strokeWidth: 4,
                            color: PlayerColors.green,
                          ),
                        ),
                      ),
                    ),

                  if (_playerError != null && !_humanCheck) _errorOverlay(),

                  if (_humanCheck)
                    Align(
                      alignment: Alignment.topLeft,
                      child: Padding(
                        padding: EdgeInsets.fromLTRB(
                          16,
                          MediaQuery.of(context).padding.top + 8,
                          16,
                          0,
                        ),
                        child: _circleBtn(Icons.chevron_left_rounded, _exit),
                      ),
                    )
                  else if (_controls && !_isLocked)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: _toggleControls,
                      child: Container(
                        decoration: BoxDecoration(
                          gradient: LinearGradient(
                            begin: Alignment.topCenter,
                            end: Alignment.bottomCenter,
                            colors: [
                              const Color(0xFF06122A).withValues(alpha: 0.7),
                              Colors.transparent,
                              Colors.transparent,
                              const Color(0xFF06122A).withValues(alpha: 0.85),
                            ],
                            stops: const [0, 0.25, 0.65, 1],
                          ),
                        ),
                        child: Stack(
                          children: [
                            _topBar(src),
                            _centerTransport(),
                            _bottomBar(src),
                          ],
                        ),
                      ),
                    ),
                ],
              ],
            ),
          ),
        );
      },
    );
  }

  void _seekRelative(double delta) {
    final next = (_position + delta).clamp(
      0.0,
      _duration > 0 ? _duration : 86400.0,
    );
    setState(() => _position = next);
    _streamController.seek(next);
    _scheduleHide();
  }

  void _toggleMute() {
    setState(() => _isMuted = !_isMuted);
    _streamController.setMuted(_isMuted);
    _scheduleHide();
  }

  void _toggleSpeed() {
    final speeds = [0.75, 1.0, 1.25, 1.5, 2.0];
    final idx = speeds.indexOf(_playbackSpeed);
    final next = speeds[(idx + 1) % speeds.length];
    setState(() => _playbackSpeed = next);
    _streamController.setPlaybackRate(next);
    _scheduleHide();
  }

  void _toggleLock() {
    setState(() {
      _isLocked = !_isLocked;
      if (_isLocked) _controls = false;
    });
  }

  void _cycleZoom() {
    final levels = [1.0, 1.25, 1.5, 2.0];
    final idx = levels.indexOf(_zoomLevel);
    final next = levels[(idx + 1) % levels.length];
    setState(() => _zoomLevel = next);
    final fit = next > 1.0 ? 'cover' : _fitCssValue(_fitMode);
    _streamController.setZoom(next, fit);
    _scheduleHide();
  }

  Future<void> _toggleFullscreen() async {
    setState(() => _isFullscreen = !_isFullscreen);
    await _streamController.toggleFullscreen(_isFullscreen);
    _scheduleHide();
  }

  void _switchChannelDelta(int delta) {
    final all = context.read<ContentStore>().channels;
    if (all.isEmpty) return;
    final currentId = int.tryParse(nowPlayingSource.value?.channelId ?? '');
    var idx = all.indexWhere((c) => c.id == currentId);
    if (idx == -1) idx = 0;
    final isPremium = SubscriptionStore.isPremiumActiveLocal();
    for (var step = 1; step <= all.length; step++) {
      final candidate = all[(idx + delta * step + all.length) % all.length];
      if (candidate.free || isPremium) {
        unawaited(() async {
          await openChannelPlaybackForChannel(
            context,
            candidate,
            pushScreen: false,
          );
          if (mounted) _startBuffer();
        }());
        return;
      }
    }
  }

  void _showStreamInfo(PlaybackSource src) {
    _hideTimer?.cancel();
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: PlayerColors.bg,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(24)),
      ),
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(22),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(
                  Icons.info_outline_rounded,
                  color: PlayerColors.green,
                  size: 24,
                ),
                const SizedBox(width: 10),
                Text(
                  'Taarifa ya Kituo & Player',
                  style: PlayerTheme.heading(18),
                ),
              ],
            ),
            const SizedBox(height: 16),
            _infoRow('Jina la Kituo', src.title),
            _infoRow('Aina ya Player', 'ExoPlayer (Full Controls)'),
            _infoRow(
              'Mfumo wa Mtiririko',
              src.url.startsWith('https') ? 'HTTPS (Salama)' : 'HTTP',
            ),
            _infoRow('Cache ya Vipande', 'Vipande 15+ (Buffered & Cached)'),
            _infoRow(
              'Hali ya Video',
              _playing
                  ? 'Inacheza (Live)'
                  : (_buffering ? 'Inapakia...' : 'Imesimama'),
            ),
            const SizedBox(height: 16),
            Center(
              child: ElevatedButton.icon(
                onPressed: () => Navigator.pop(ctx),
                icon: const Icon(Icons.check_rounded, color: Colors.white),
                label: const Text(
                  'Funga',
                  style: TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: PlayerColors.green,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _infoRow(String label, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 4),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(
            label,
            style: PlayerTheme.body(
              12,
              color: PlayerColors.textHint,
              weight: FontWeight.w600,
            ),
          ),
          Text(
            value,
            style: PlayerTheme.body(
              12.5,
              color: Colors.white,
              weight: FontWeight.w700,
            ),
          ),
        ],
      ),
    );
  }

  void _setFit(String mode) {
    if (_fitMode == mode ||
        !const ['Full', 'Fit', 'Contain', 'Stretched'].contains(mode)) {
      return;
    }
    setState(() => _fitMode = mode);
    unawaited(_streamController.setFit(mode));
  }

  Widget _topBar(PlaybackSource src) {
    final compact = MediaQuery.sizeOf(context).width < 480;
    return Align(
      alignment: Alignment.topCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          10,
          MediaQuery.of(context).padding.top + 6,
          10,
          0,
        ),
        child: Row(
          children: [
            _circleBtn(Icons.chevron_left_rounded, _exit),
            const SizedBox(width: 8),
            GestureDetector(
              onTap: () => _showStreamInfo(src),
              child: Container(
                width: 36,
                height: 36,
                decoration: BoxDecoration(
                  color: PlayerColors.section,
                  borderRadius: BorderRadius.circular(10),
                  border: Border.all(
                    color: PlayerColors.green.withValues(alpha: 0.4),
                    width: 1.2,
                  ),
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(9),
                  child: src.imageUrl != null && src.imageUrl!.isNotEmpty
                      ? CachedNetworkImage(
                          imageUrl: src.imageUrl!,
                          fit: BoxFit.cover,
                          errorWidget: (_, _, _) => const Icon(
                            Icons.link_rounded,
                            color: PlayerColors.green,
                            size: 20,
                          ),
                        )
                      : const Icon(
                          Icons.link_rounded,
                          color: PlayerColors.green,
                          size: 20,
                        ),
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  LayoutBuilder(
                    builder: (context, constraints) {
                      final showLiveBadge = constraints.maxWidth >= 64;
                      return Row(
                        children: [
                          Flexible(
                            child: Text(
                              src.title,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: PlayerTheme.body(
                                14,
                                color: Colors.white,
                                weight: FontWeight.w700,
                              ),
                            ),
                          ),
                          if (showLiveBadge) ...[
                            const SizedBox(width: 4),
                            const GreenBadge('● LIVE'),
                          ],
                        ],
                      );
                    },
                  ),
                  Text(
                    src.subtitle,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PlayerTheme.body(
                      10.5,
                      color: Colors.white.withValues(alpha: 0.6),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 6),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                _circleBtn(
                  Icons.info_outline_rounded,
                  () => _showStreamInfo(src),
                ),
                if (!compact) ...[
                  const SizedBox(width: 4),
                  _circleBtn(
                    _isPortrait
                        ? Icons.screen_lock_landscape_rounded
                        : Icons.screen_lock_portrait_rounded,
                    _toggleOrientation,
                  ),
                  const SizedBox(width: 4),
                  _circleBtn(Icons.zoom_in_rounded, _cycleZoom),
                  const SizedBox(width: 4),
                  _circleBtn(
                    _isFullscreen
                        ? Icons.fullscreen_exit_rounded
                        : Icons.fullscreen_rounded,
                    _toggleFullscreen,
                  ),
                ],
                const SizedBox(width: 4),
                _circleBtn(Icons.refresh_rounded, _startBuffer),
                const SizedBox(width: 4),
                _circleBtn(
                  _isLocked ? Icons.lock_rounded : Icons.lock_open_rounded,
                  _toggleLock,
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _centerTransport() {
    return Center(
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          GestureDetector(
            onTap: () => _switchChannelDelta(-1),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.skip_previous_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
          ),
          const SizedBox(width: 18),
          GestureDetector(
            onTap: () => _seekRelative(-10),
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.replay_10_rounded,
                color: Colors.white,
                size: 30,
              ),
            ),
          ),
          const SizedBox(width: 18),
          GestureDetector(
            onTap: () async {
              if (_playing) {
                await _streamController.pause();
              } else {
                await _streamController.play();
              }
              _scheduleHide();
            },
            child: Container(
              width: 76,
              height: 76,
              decoration: BoxDecoration(
                color: PlayerColors.green,
                shape: BoxShape.circle,
                boxShadow: [
                  BoxShadow(
                    color: PlayerColors.green.withValues(alpha: 0.4),
                    blurRadius: 16,
                    spreadRadius: 2,
                  ),
                ],
              ),
              child: Icon(
                _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                color: Colors.white,
                size: 44,
              ),
            ),
          ),
          const SizedBox(width: 18),
          GestureDetector(
            onTap: () => _seekRelative(10),
            child: Container(
              width: 52,
              height: 52,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.forward_10_rounded,
                color: Colors.white,
                size: 30,
              ),
            ),
          ),
          const SizedBox(width: 18),
          GestureDetector(
            onTap: () => _switchChannelDelta(1),
            child: Container(
              width: 48,
              height: 48,
              decoration: BoxDecoration(
                color: Colors.white.withValues(alpha: 0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.skip_next_rounded,
                color: Colors.white,
                size: 28,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _bottomBar(PlaybackSource src) {
    return Align(
      alignment: Alignment.bottomCenter,
      child: Padding(
        padding: EdgeInsets.fromLTRB(
          20,
          0,
          20,
          MediaQuery.of(context).padding.bottom + 14,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                GestureDetector(
                  onTap: () async {
                    if (_playing) {
                      await _streamController.pause();
                    } else {
                      await _streamController.play();
                    }
                    _scheduleHide();
                  },
                  child: Icon(
                    _playing ? Icons.pause_rounded : Icons.play_arrow_rounded,
                    color: Colors.white,
                    size: 26,
                  ),
                ),
                const SizedBox(width: 14),
                GestureDetector(
                  onTap: () => _switchChannelDelta(1),
                  child: const Icon(
                    Icons.skip_next_rounded,
                    color: Colors.white70,
                    size: 24,
                  ),
                ),
                const SizedBox(width: 14),
                GestureDetector(
                  onTap: _toggleMute,
                  child: Icon(
                    _isMuted
                        ? Icons.volume_off_rounded
                        : Icons.volume_up_rounded,
                    color: _isMuted ? Colors.redAccent : Colors.white70,
                    size: 22,
                  ),
                ),
                if (!src.isChannel &&
                    _duration > 0 &&
                    !src.url.toLowerCase().contains('.m3u8')) ...[
                  const SizedBox(width: 14),
                  Text(
                    _fmt(_position),
                    style: PlayerTheme.body(
                      11.5,
                      color: Colors.white,
                      weight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: SliderTheme(
                      data: SliderThemeData(
                        trackHeight: 5,
                        activeTrackColor: PlayerColors.green,
                        inactiveTrackColor: Colors.white.withValues(
                          alpha: 0.22,
                        ),
                        thumbColor: Colors.white,
                        overlayShape: SliderComponentShape.noOverlay,
                        thumbShape: const RoundSliderThumbShape(
                          enabledThumbRadius: 6,
                        ),
                      ),
                      child: Slider(
                        value: _duration > 0
                            ? _position.clamp(0, _duration)
                            : 0,
                        max: _duration > 0 ? _duration : 1,
                        onChanged: _duration > 0
                            ? (value) {
                                setState(() => _position = value);
                                _streamController.seek(value);
                              }
                            : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Text(
                    _fmt(_duration),
                    style: PlayerTheme.body(
                      11.5,
                      color: Colors.white.withValues(alpha: 0.6),
                      weight: FontWeight.w700,
                    ),
                  ),
                ],
              ],
            ),
            const SizedBox(height: 10),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              child: Row(
                children: [
                  _tool(
                    _isPortrait
                        ? Icons.screen_lock_landscape_rounded
                        : Icons.screen_lock_portrait_rounded,
                    _isPortrait ? 'Mlalo' : 'Wima',
                    _toggleOrientation,
                  ),
                  _tool(
                    Icons.zoom_in_rounded,
                    'Zoom · ${_zoomLevel}x',
                    _cycleZoom,
                  ),
                  _tool(
                    Icons.fullscreen_rounded,
                    _isFullscreen ? 'Toka Kamili' : 'Full Screen',
                    _toggleFullscreen,
                  ),
                  _tool(
                    Icons.replay_10_rounded,
                    '-10s',
                    () => _seekRelative(-10),
                  ),
                  _tool(
                    Icons.forward_10_rounded,
                    '+10s',
                    () => _seekRelative(10),
                  ),
                  _tool(
                    Icons.speed_rounded,
                    '${_playbackSpeed}x',
                    _toggleSpeed,
                  ),
                  _tool(
                    Icons.translate_rounded,
                    'Lugha · ${_langLabels[_lang] ?? 'Kiswahili'}',
                    () => _openLanguagePicker(src),
                  ),
                  _tool(
                    Icons.high_quality_rounded,
                    'Ubora · $_quality',
                    _openQualityPicker,
                  ),
                  _tool(Icons.fit_screen_rounded, _fitMode, _cycleFitMode),
                  _tool(
                    Icons.live_tv_rounded,
                    src.isChannel ? 'Badili Kituo' : 'Vituo',
                    _openSwitcher,
                    accent: true,
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _tool(
    IconData icon,
    String label,
    VoidCallback onTap, {
    bool accent = false,
  }) {
    return Padding(
      padding: const EdgeInsets.only(right: 9),
      child: GestureDetector(
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 9),
          decoration: BoxDecoration(
            color: accent
                ? PlayerColors.green
                : Colors.white.withValues(alpha: 0.14),
            borderRadius: BorderRadius.circular(13),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(icon, color: Colors.white, size: 16),
              const SizedBox(width: 6),
              Text(
                label,
                style: PlayerTheme.body(
                  11.5,
                  color: Colors.white,
                  weight: FontWeight.w700,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _errorOverlay() {
    return Center(
      child: Container(
        constraints: const BoxConstraints(maxWidth: 430),
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: const Color(0xE61A2740),
          borderRadius: BorderRadius.circular(20),
          border: Border.all(color: Colors.white24),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(
              Icons.error_outline_rounded,
              color: Colors.white,
              size: 42,
            ),
            const SizedBox(height: 10),
            Text(
              'Video haikuweza kuchezwa',
              style: PlayerTheme.body(
                16,
                color: Colors.white,
                weight: FontWeight.w800,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              _playerError ?? '',
              maxLines: 3,
              overflow: TextOverflow.ellipsis,
              textAlign: TextAlign.center,
              style: PlayerTheme.body(11.5, color: Colors.white70),
            ),
            const SizedBox(height: 14),
            TextButton.icon(
              onPressed: _startBuffer,
              icon: const Icon(
                Icons.refresh_rounded,
                color: PlayerColors.green,
              ),
              label: Text(
                'Jaribu tena',
                style: PlayerTheme.body(
                  13,
                  color: Colors.white,
                  weight: FontWeight.w700,
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _circleBtn(IconData icon, VoidCallback onTap) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: 42,
        height: 42,
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.14),
          borderRadius: BorderRadius.circular(13),
        ),
        child: Icon(icon, color: Colors.white, size: 22),
      ),
    );
  }
}

/// In-player live channel switcher (modern bottom sheet).
class ChannelSwitcherSheet extends StatefulWidget {
  final VoidCallback onSwitched;
  const ChannelSwitcherSheet({super.key, required this.onSwitched});

  static Future<void> show(
    BuildContext context, {
    required VoidCallback onSwitched,
  }) {
    return showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0xFF06122A).withValues(alpha: 0.55),
      builder: (_) => ChannelSwitcherSheet(onSwitched: onSwitched),
    );
  }

  @override
  State<ChannelSwitcherSheet> createState() => _ChannelSwitcherSheetState();
}

class _ChannelSwitcherSheetState extends State<ChannelSwitcherSheet> {
  String _cat = 'all';

  static IconData _iconForCat(String cat) {
    return switch (cat.toLowerCase()) {
      'all' => Icons.grid_view_rounded,
      'free' || 'bure' => Icons.live_tv_rounded,
      'football' || 'mpira' || 'sports' => Icons.sports_soccer_rounded,
      'movies' ||
      'tamthilia' ||
      'entertainment' => Icons.theater_comedy_rounded,
      'news' || 'habari' => Icons.newspaper_rounded,
      'katuni' || 'kids' => Icons.animation_rounded,
      'trending' => Icons.trending_up_rounded,
      _ => Icons.tv_rounded,
    };
  }

  @override
  Widget build(BuildContext context) {
    final all = context.watch<ContentStore>().channels;
    final src = nowPlayingSource.value;
    final subscribed = SubscriptionStore.isPremiumActiveLocal();
    Channel? current;
    final currentId = int.tryParse(src?.channelId ?? '');
    if (currentId != null) {
      for (final c in all) {
        if (c.id == currentId) {
          current = c;
          break;
        }
      }
    }

    final catKeys = <String>['all'];
    final seen = <String>{'all'};
    for (final c in all) {
      if (c.cat.isNotEmpty && seen.add(c.cat)) {
        catKeys.add(c.cat);
      }
    }

    final activeCat = catKeys.contains(_cat) ? _cat : 'all';
    final list = all
        .where((c) => activeCat == 'all' || c.cat == activeCat)
        .toList();

    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.of(context).size.height * 0.78,
      ),
      padding: const EdgeInsets.only(top: 10, bottom: 16),
      decoration: const BoxDecoration(
        color: PlayerColors.bg,
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: 42,
            height: 5,
            margin: const EdgeInsets.only(bottom: 12),
            decoration: BoxDecoration(
              color: PlayerColors.navyMid.withValues(alpha: 0.45),
              borderRadius: BorderRadius.circular(3),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(22, 0, 22, 12),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('Badili Kituo', style: PlayerTheme.heading(19)),
                      Text(
                        '${all.length} vituo vya moja kwa moja',
                        style: PlayerTheme.body(
                          11,
                          color: PlayerColors.textHint,
                          weight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 11,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: PlayerColors.green.withValues(alpha: 0.10),
                    borderRadius: BorderRadius.circular(11),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const PulseDot(size: 7),
                      const SizedBox(width: 6),
                      Text(
                        'LIVE',
                        style: PlayerTheme.body(
                          11,
                          color: PlayerColors.green,
                          weight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          if (current != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Container(
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: PlayerColors.section,
                  borderRadius: BorderRadius.circular(20),
                ),
                child: Row(
                  children: [
                    _preview(current),
                    const SizedBox(width: 13),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'UNATAZAMA SASA',
                            style: PlayerTheme.body(
                              10,
                              color: PlayerColors.green,
                              weight: FontWeight.w800,
                            ),
                          ),
                          const SizedBox(height: 2),
                          Text(
                            current.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: PlayerTheme.body(
                              15,
                              color: PlayerColors.textPrimary,
                              weight: FontWeight.w800,
                            ),
                          ),
                          Row(
                            children: [
                              const Icon(
                                Icons.tv_rounded,
                                size: 14,
                                color: PlayerColors.textHint,
                              ),
                              const SizedBox(width: 4),
                              Expanded(
                                child: Text(
                                  categoryPillLabel(current.cat),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: PlayerTheme.body(
                                    11.5,
                                    color: PlayerColors.textHint,
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),

          SizedBox(
            height: 38,
            child: ListView.separated(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 16),
              itemCount: catKeys.length,
              separatorBuilder: (_, _) => const SizedBox(width: 8),
              itemBuilder: (_, i) {
                final key = catKeys[i];
                final active = key == activeCat;
                final color = active
                    ? Colors.white
                    : PlayerColors.textSecondary;
                final label = key == 'all' ? 'Zote' : categoryPillLabel(key);
                return GestureDetector(
                  onTap: () => setState(() => _cat = key),
                  child: Container(
                    padding: const EdgeInsets.symmetric(horizontal: 13),
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      gradient: active
                          ? const LinearGradient(
                              colors: [PlayerColors.navy, PlayerColors.navyMid],
                            )
                          : null,
                      color: active ? null : PlayerColors.section,
                      borderRadius: BorderRadius.circular(13),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Icon(_iconForCat(key), size: 15, color: color),
                        const SizedBox(width: 5),
                        Text(
                          label,
                          style: PlayerTheme.body(
                            12,
                            color: color,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            ),
          ),
          const SizedBox(height: 10),

          Flexible(
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              shrinkWrap: true,
              itemCount: list.length,
              separatorBuilder: (_, _) => const SizedBox(height: 9),
              itemBuilder: (_, i) =>
                  _channelRow(context, list[i], src?.channelId, subscribed),
            ),
          ),
        ],
      ),
    );
  }

  Widget _preview(Channel c) {
    return SizedBox(
      width: 96,
      height: 58,
      child: Stack(
        children: [
          ChannelArt(
            channel: c,
            width: 96,
            height: 58,
            borderRadius: BorderRadius.circular(14),
          ),
          const Positioned(top: 6, left: 6, child: GreenBadge('● LIVE')),
          const Positioned(
            bottom: 6,
            right: 7,
            child: Equalizer(color: Colors.white, height: 13),
          ),
        ],
      ),
    );
  }

  Widget _channelRow(
    BuildContext context,
    Channel c,
    String? nowId,
    bool subscribed,
  ) {
    final current = nowId == c.id.toString();
    final locked = !c.free && !subscribed;
    return GestureDetector(
      onTap: () {
        if (locked) {
          Navigator.of(context).pop();
          _openPayment(context);
          return;
        }
        final sheetCtx = context;
        unawaited(() async {
          await openChannelPlaybackForChannel(sheetCtx, c, pushScreen: false);
          if (sheetCtx.mounted) Navigator.of(sheetCtx).pop();
          widget.onSwitched();
        }());
      },
      child: Container(
        padding: const EdgeInsets.all(10),
        decoration: BoxDecoration(
          color: current
              ? PlayerColors.green.withValues(alpha: 0.07)
              : PlayerColors.section,
          borderRadius: BorderRadius.circular(18),
          border: Border.all(
            color: current
                ? PlayerColors.green.withValues(alpha: 0.35)
                : Colors.transparent,
            width: 1.5,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 78,
              height: 52,
              child: ChannelArt(
                channel: c,
                width: 78,
                height: 52,
                borderRadius: BorderRadius.circular(13),
              ),
            ),
            const SizedBox(width: 13),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          c.name,
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: PlayerTheme.body(
                            14.5,
                            color: PlayerColors.textPrimary,
                            weight: FontWeight.w700,
                          ),
                        ),
                      ),
                      if (!c.free) ...[
                        const SizedBox(width: 7),
                        const PremiumChannelBadge(),
                      ],
                    ],
                  ),
                  const SizedBox(height: 2),
                  Text(
                    categoryPillLabel(c.cat),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: PlayerTheme.body(11.5, color: PlayerColors.textHint),
                  ),
                ],
              ),
            ),
            const SizedBox(width: 8),
            if (current)
              const Equalizer(height: 16)
            else if (locked)
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: PlayerColors.navy,
                  borderRadius: BorderRadius.circular(11),
                ),
                child: const Icon(
                  Icons.lock_rounded,
                  color: Colors.white,
                  size: 16,
                ),
              )
            else
              Container(
                width: 34,
                height: 34,
                decoration: BoxDecoration(
                  color: PlayerColors.section,
                  borderRadius: BorderRadius.circular(11),
                  boxShadow: PlayerColors.shadow(blur: 16, y: 8, opacity: 0.3),
                ),
                child: const Icon(
                  Icons.play_arrow_rounded,
                  color: PlayerColors.green,
                  size: 20,
                ),
              ),
          ],
        ),
      ),
    );
  }
}

/// Audio language picker — Kiswahili / English when tracks are available.
class LanguagePickerSheet extends StatelessWidget {
  final List<String> languages;
  final String selected;
  const LanguagePickerSheet({
    super.key,
    required this.languages,
    required this.selected,
  });

  static const _labels = <String, String>{'sw': 'Kiswahili', 'en': 'English'};

  static Future<String?> show(
    BuildContext context, {
    required List<String> languages,
    required String selected,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0xFF06122A).withValues(alpha: 0.55),
      builder: (_) =>
          LanguagePickerSheet(languages: languages, selected: selected),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(
              20,
              10,
              20,
              16 + MediaQuery.paddingOf(context).bottom,
            ),
            decoration: const BoxDecoration(
              color: PlayerColors.bg,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 42,
                      height: 5,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: PlayerColors.navyMid.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Text('Badili Lugha', style: PlayerTheme.heading(19)),
                  const SizedBox(height: 4),
                  Text(
                    'Kiswahili au English pekee',
                    style: PlayerTheme.body(
                      12,
                      color: PlayerColors.textHint,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ...languages.map((code) {
                    final active = code == selected;
                    final label = _labels[code] ?? code.toUpperCase();
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.of(context).pop(code),
                          borderRadius: BorderRadius.circular(16),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? PlayerColors.green.withValues(alpha: 0.10)
                                  : PlayerColors.section,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: active
                                    ? PlayerColors.green.withValues(alpha: 0.45)
                                    : Colors.transparent,
                                width: 1.5,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.translate_rounded,
                                  color: active
                                      ? PlayerColors.green
                                      : PlayerColors.navy,
                                  size: 22,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Text(
                                    label,
                                    style: PlayerTheme.body(
                                      15,
                                      color: PlayerColors.textPrimary,
                                      weight: FontWeight.w700,
                                    ),
                                  ),
                                ),
                                if (active)
                                  const Icon(
                                    Icons.check_circle_rounded,
                                    color: PlayerColors.green,
                                    size: 22,
                                  )
                                else
                                  Icon(
                                    Icons.circle_outlined,
                                    color: PlayerColors.textHint.withValues(
                                      alpha: 0.5,
                                    ),
                                    size: 22,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Stream quality choices are resolved to renditions exposed by the stream.
class QualityPickerSheet extends StatelessWidget {
  final List<String> qualities;
  final String selected;
  const QualityPickerSheet({
    super.key,
    required this.qualities,
    required this.selected,
  });

  static Future<String?> show(
    BuildContext context, {
    required List<String> qualities,
    required String selected,
  }) {
    return showModalBottomSheet<String>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      barrierColor: const Color(0xFF06122A).withValues(alpha: 0.55),
      builder: (_) =>
          QualityPickerSheet(qualities: qualities, selected: selected),
    );
  }

  @override
  Widget build(BuildContext context) {
    final maxHeight = MediaQuery.sizeOf(context).height * 0.72;
    return SafeArea(
      child: Align(
        alignment: Alignment.bottomCenter,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: Container(
            width: double.infinity,
            padding: EdgeInsets.fromLTRB(
              20,
              10,
              20,
              16 + MediaQuery.paddingOf(context).bottom,
            ),
            decoration: const BoxDecoration(
              color: PlayerColors.bg,
              borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
            ),
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Center(
                    child: Container(
                      width: 42,
                      height: 5,
                      margin: const EdgeInsets.only(bottom: 14),
                      decoration: BoxDecoration(
                        color: PlayerColors.navyMid.withValues(alpha: 0.45),
                        borderRadius: BorderRadius.circular(3),
                      ),
                    ),
                  ),
                  Text('Badili Ubora', style: PlayerTheme.heading(19)),
                  const SizedBox(height: 4),
                  Text(
                    '480p ndiyo chaguo-msingi. Chagua ubora wa chini kupunguza buffering, au wa juu kwa picha kali zaidi. Baadhi ya viwango hutegemea stream.',
                    style: PlayerTheme.body(
                      12,
                      color: PlayerColors.textHint,
                      weight: FontWeight.w600,
                    ),
                  ),
                  const SizedBox(height: 16),
                  ...qualities.map((q) {
                    final active = q == selected;
                    final isDefault = q == '480p';
                    return Padding(
                      padding: const EdgeInsets.only(bottom: 10),
                      child: Material(
                        color: Colors.transparent,
                        child: InkWell(
                          onTap: () => Navigator.of(context).pop(q),
                          borderRadius: BorderRadius.circular(16),
                          child: Container(
                            width: double.infinity,
                            padding: const EdgeInsets.symmetric(
                              horizontal: 16,
                              vertical: 14,
                            ),
                            decoration: BoxDecoration(
                              color: active
                                  ? PlayerColors.green.withValues(alpha: 0.10)
                                  : PlayerColors.section,
                              borderRadius: BorderRadius.circular(16),
                              border: Border.all(
                                color: active
                                    ? PlayerColors.green.withValues(alpha: 0.45)
                                    : Colors.transparent,
                                width: 1.5,
                              ),
                            ),
                            child: Row(
                              children: [
                                Icon(
                                  Icons.high_quality_rounded,
                                  color: active
                                      ? PlayerColors.green
                                      : PlayerColors.navy,
                                  size: 22,
                                ),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Row(
                                    children: [
                                      Text(
                                        q,
                                        style: PlayerTheme.body(
                                          15,
                                          color: PlayerColors.textPrimary,
                                          weight: FontWeight.w700,
                                        ),
                                      ),
                                      if (isDefault) ...[
                                        const SizedBox(width: 8),
                                        Text(
                                          'chaguo-msingi',
                                          style: PlayerTheme.body(
                                            11,
                                            color: PlayerColors.textHint,
                                            weight: FontWeight.w600,
                                          ),
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                                if (active)
                                  const Icon(
                                    Icons.check_circle_rounded,
                                    color: PlayerColors.green,
                                    size: 22,
                                  )
                                else
                                  Icon(
                                    Icons.circle_outlined,
                                    color: PlayerColors.textHint.withValues(
                                      alpha: 0.5,
                                    ),
                                    size: 22,
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    );
                  }),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
