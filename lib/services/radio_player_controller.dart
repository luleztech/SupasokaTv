import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:audioplayers/audioplayers.dart' as ap;
import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;
import 'package:media_kit/media_kit.dart' as mk;
import 'package:supasoka/models/radio_station.dart';
import 'package:supasoka/player/playback_http_headers.dart';
import 'package:supasoka/services/radio_catalog_service.dart';

enum RadioPlaybackStatus {
  idle,
  connecting,
  buffering,
  playing,
  paused,
  error,
}

/// Manages live Tanzania radio streaming across the whole app.
///
/// - 100% free: never checks subscriptions or payments.
/// - Uses MediaKit (libmpv/FFmpeg) on native platforms for rock-solid Shoutcast,
///   Icecast, AAC/MP3/OGG, Zeno.fm, Mixlr, and custom-port stream decoding.
/// - Uses AudioPlayers on Web and as automatic secondary fallback on native.
/// - Automatically falls back across direct URL and `https://a.tunzilla.com/`
///   HTTPS relay (the same relay radio-tanzania.com uses for HTTP streams).
/// - Polls live "now playing" track metadata from radio-tanzania.com when available.
/// - Supports Sleep Timer, Next/Prev/Shuffle, Volume/Mute, and clean pause when
///   TV playback opens.
class RadioPlayerController extends ChangeNotifier {
  RadioPlayerController({
    RadioCatalogStore? catalog,
    http.Client? httpClient,
  })  : _catalog = catalog,
        _httpClient = httpClient ?? http.Client();

  RadioCatalogStore? _catalog;
  final http.Client _httpClient;

  /// Allows wiring [RadioCatalogStore] after construction if needed.
  void attachCatalog(RadioCatalogStore catalog) {
    _catalog = catalog;
  }

  // Active engine state (lazily created on first playback).
  mk.Player? _mkPlayer;
  ap.AudioPlayer? _apPlayer;
  bool _usingAudioPlayers = false;
  final List<StreamSubscription<dynamic>> _engineSubs = [];

  RadioStation? _currentStation;
  List<RadioStation> _queue = const <RadioStation>[];
  RadioPlaybackStatus _status = RadioPlaybackStatus.idle;
  String? _errorMessage;
  RadioTrackInfo? _nowPlayingTrack;
  double _volume = 1.0;
  bool _muted = false;
  double _volumeBeforeMute = 1.0;

  // Attempt & fallback coordination.
  int _sessionId = 0;
  List<String> _candidates = const <String>[];
  int _candidateIndex = 0;
  bool _triedAudioPlayersFallback = false;
  Timer? _connectWatchdog;

  // Live song metadata polling.
  Timer? _trackPollTimer;
  final Set<String> _noTrackEndpointIds = <String>{};

  // Sleep timer.
  DateTime? _sleepEndsAt;
  Timer? _sleepTicker;
  Duration? _sleepRemaining;

  RadioStation? get currentStation => _currentStation;
  List<RadioStation> get queue => _queue;
  RadioPlaybackStatus get status => _status;
  String? get errorMessage => _errorMessage;
  RadioTrackInfo? get nowPlayingTrack => _nowPlayingTrack;
  double get volume => _muted ? 0.0 : _volume;
  bool get isMuted => _muted;
  Duration? get sleepRemaining => _sleepRemaining;
  bool get hasSleepTimer => _sleepEndsAt != null;

  bool get hasActiveStation => _currentStation != null;
  bool get isPlaying => _status == RadioPlaybackStatus.playing;
  bool get isBusy =>
      _status == RadioPlaybackStatus.connecting ||
      _status == RadioPlaybackStatus.buffering;

  bool isStationSelected(String stationId) => _currentStation?.id == stationId;

  bool isStationPlaying(String stationId) =>
      _currentStation?.id == stationId && isPlaying;

  bool isStationBusy(String stationId) =>
      _currentStation?.id == stationId && isBusy;

  String get statusLabel {
    switch (_status) {
      case RadioPlaybackStatus.idle:
        return 'Tayari';
      case RadioPlaybackStatus.connecting:
        return 'Inaunganisha...';
      case RadioPlaybackStatus.buffering:
        return 'Inapakia...';
      case RadioPlaybackStatus.playing:
        return 'Mubashara · Bure';
      case RadioPlaybackStatus.paused:
        return 'Imesimamishwa';
      case RadioPlaybackStatus.error:
        return _errorMessage ?? 'Mtandao haupatikani — Gusa kujaribu tena';
    }
  }

  /// Starts playing [station] immediately (or toggles pause/resume if already selected).
  Future<void> playOrToggleStation(
    RadioStation station, {
    List<RadioStation>? queue,
  }) async {
    if (queue != null && queue.isNotEmpty) {
      _queue = List<RadioStation>.unmodifiable(queue);
    } else if (_queue.isEmpty && _catalog != null && _catalog!.stations.isNotEmpty) {
      _queue = _catalog!.stations;
    }

    if (_currentStation?.id == station.id) {
      if (_status == RadioPlaybackStatus.playing) {
        await pause();
        return;
      }
      if (_status == RadioPlaybackStatus.paused) {
        await resume();
        return;
      }
      if (_status == RadioPlaybackStatus.connecting ||
          _status == RadioPlaybackStatus.buffering) {
        return;
      }
    }

    await playStation(station, queue: queue);
  }

  /// Plays [station] from scratch, with automatic URL + engine fallback.
  Future<void> playStation(
    RadioStation station, {
    List<RadioStation>? queue,
  }) async {
    if (queue != null && queue.isNotEmpty) {
      _queue = List<RadioStation>.unmodifiable(queue);
    } else if (_queue.isEmpty && _catalog != null && _catalog!.stations.isNotEmpty) {
      _queue = _catalog!.stations;
    }

    final session = ++_sessionId;
    _cancelWatchdog();
    _stopTrackPolling();

    _currentStation = station;
    _nowPlayingTrack = null;
    _errorMessage = null;
    _candidates = station.playbackCandidates();
    _candidateIndex = 0;
    _triedAudioPlayersFallback = false;
    _status = RadioPlaybackStatus.connecting;
    notifyListeners();

    unawaited(_catalog?.recordPlayed(station.id));

    if (_candidates.isEmpty) {
      _status = RadioPlaybackStatus.error;
      _errorMessage = 'Kiungo cha redio hakipatikani';
      notifyListeners();
      return;
    }

    await _stopActiveEnginesSilently();
    if (session != _sessionId) return;

    await _startCandidate(session, useAudioPlayers: kIsWeb);
  }

  Future<void> retryCurrent() async {
    final st = _currentStation;
    if (st == null) return;
    await playStation(st, queue: _queue);
  }

  Future<void> pause() async {
    if (_currentStation == null) return;
    _cancelWatchdog();
    _stopTrackPolling();
    try {
      if (_usingAudioPlayers) {
        await _apPlayer?.pause();
      } else {
        await _mkPlayer?.pause();
      }
    } catch (_) {}
    _status = RadioPlaybackStatus.paused;
    notifyListeners();
  }

  /// Called when TV video playback starts so radio audio never overlaps video.
  Future<void> pauseForExternalPlayback() async {
    if (_status == RadioPlaybackStatus.playing ||
        _status == RadioPlaybackStatus.connecting ||
        _status == RadioPlaybackStatus.buffering) {
      await pause();
    }
  }

  Future<void> resume() async {
    final st = _currentStation;
    if (st == null) return;
    // Live radio streams are better reconnected cleanly if engine stopped or errored.
    if (_status == RadioPlaybackStatus.error || _status == RadioPlaybackStatus.idle) {
      await playStation(st, queue: _queue);
      return;
    }
    _status = RadioPlaybackStatus.connecting;
    notifyListeners();
    try {
      if (_usingAudioPlayers) {
        await _apPlayer?.resume();
      } else {
        await _mkPlayer?.play();
      }
      _startTrackPolling(st);
    } catch (_) {
      await playStation(st, queue: _queue);
    }
  }

  Future<void> togglePlayPause() async {
    if (_currentStation == null) return;
    if (_status == RadioPlaybackStatus.playing ||
        _status == RadioPlaybackStatus.buffering ||
        _status == RadioPlaybackStatus.connecting) {
      await pause();
    } else {
      await resume();
    }
  }

  Future<void> stop() async {
    _sessionId++;
    _cancelWatchdog();
    _stopTrackPolling();
    cancelSleepTimer(notify: false);
    await _stopActiveEnginesSilently();
    _currentStation = null;
    _nowPlayingTrack = null;
    _errorMessage = null;
    _status = RadioPlaybackStatus.idle;
    notifyListeners();
  }

  Future<void> playNext() async {
    final list = _effectiveQueue();
    if (list.isEmpty) return;
    final current = _currentStation;
    if (current == null) {
      await playStation(list.first, queue: list);
      return;
    }
    final idx = list.indexWhere((s) => s.id == current.id);
    final nextIdx = idx < 0 ? 0 : (idx + 1) % list.length;
    await playStation(list[nextIdx], queue: list);
  }

  Future<void> playPrevious() async {
    final list = _effectiveQueue();
    if (list.isEmpty) return;
    final current = _currentStation;
    if (current == null) {
      await playStation(list.first, queue: list);
      return;
    }
    final idx = list.indexWhere((s) => s.id == current.id);
    final prevIdx = idx <= 0 ? list.length - 1 : idx - 1;
    await playStation(list[prevIdx], queue: list);
  }

  Future<void> playRandom({List<RadioStation>? pool}) async {
    final list = (pool != null && pool.isNotEmpty) ? pool : _effectiveQueue();
    if (list.isEmpty) return;
    final rng = math.Random();
    RadioStation pick = list[rng.nextInt(list.length)];
    if (list.length > 1 && pick.id == _currentStation?.id) {
      pick = list[(list.indexOf(pick) + 1) % list.length];
    }
    await playStation(pick, queue: list);
  }

  Future<void> setVolume(double value) async {
    final clamped = value.clamp(0.0, 1.0);
    _volume = clamped;
    _muted = clamped <= 0.001;
    if (!_muted) _volumeBeforeMute = clamped;
    await _applyVolumeToEngines();
    notifyListeners();
  }

  Future<void> toggleMute() async {
    if (_muted) {
      _muted = false;
      _volume = _volumeBeforeMute > 0.05 ? _volumeBeforeMute : 0.85;
    } else {
      _volumeBeforeMute = _volume > 0.05 ? _volume : 0.85;
      _muted = true;
    }
    await _applyVolumeToEngines();
    notifyListeners();
  }

  void setSleepTimer(Duration duration) {
    _sleepTicker?.cancel();
    _sleepEndsAt = DateTime.now().add(duration);
    _sleepRemaining = duration;
    notifyListeners();

    _sleepTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      final end = _sleepEndsAt;
      if (end == null) {
        _sleepTicker?.cancel();
        return;
      }
      final left = end.difference(DateTime.now());
      if (left <= Duration.zero) {
        cancelSleepTimer(notify: false);
        unawaited(pause());
      } else {
        _sleepRemaining = left;
        notifyListeners();
      }
    });
  }

  void cancelSleepTimer({bool notify = true}) {
    _sleepTicker?.cancel();
    _sleepTicker = null;
    _sleepEndsAt = null;
    _sleepRemaining = null;
    if (notify) notifyListeners();
  }

  List<RadioStation> _effectiveQueue() {
    if (_queue.isNotEmpty) return _queue;
    return _catalog?.stations ?? const <RadioStation>[];
  }

  Future<void> _startCandidate(int session, {required bool useAudioPlayers}) async {
    if (session != _sessionId) return;
    if (_candidateIndex >= _candidates.length) {
      // On native, if MediaKit exhausted all candidates, try AudioPlayers once as fallback.
      if (!useAudioPlayers && !_triedAudioPlayersFallback) {
        _triedAudioPlayersFallback = true;
        _candidateIndex = 0;
        await _startCandidate(session, useAudioPlayers: true);
        return;
      }
      _cancelWatchdog();
      _status = RadioPlaybackStatus.error;
      _errorMessage = 'Kituo hakijaitika — Gusa kujaribu tena';
      notifyListeners();
      return;
    }

    final url = _candidates[_candidateIndex];
    _usingAudioPlayers = useAudioPlayers;
    _status = RadioPlaybackStatus.connecting;
    notifyListeners();

    _armConnectWatchdog(session);

    try {
      if (useAudioPlayers) {
        await _playWithAudioPlayers(url, session);
      } else {
        await _playWithMediaKit(url, session);
      }
    } catch (_) {
      if (session != _sessionId) return;
      await _advanceFallback(session);
    }
  }

  Future<void> _playWithMediaKit(String url, int session) async {
    final player = _ensureMediaKitPlayer();
    if (player == null) {
      // MediaKit unavailable on this platform/test environment -> fallback to AudioPlayers.
      _triedAudioPlayersFallback = true;
      await _startCandidate(session, useAudioPlayers: true);
      return;
    }

    await player.setVolume((_muted ? 0.0 : _volume) * 100.0);
    await player.open(
      mk.Media(
        url,
        httpHeaders: const <String, String>{
          'User-Agent': playbackChromeUserAgent,
          'Icy-MetaData': '1',
        },
      ),
      play: true,
    );
  }

  Future<void> _playWithAudioPlayers(String url, int session) async {
    final player = _ensureAudioPlayers();
    await player.setVolume(_muted ? 0.0 : _volume);
    await player.play(ap.UrlSource(url));
  }

  mk.Player? _ensureMediaKitPlayer() {
    if (_mkPlayer != null) return _mkPlayer;
    try {
      final player = mk.Player(
        configuration: const mk.PlayerConfiguration(
          bufferSize: 4 * 1024 * 1024,
        ),
      );
      _mkPlayer = player;
      _bindMediaKitListeners(player);
      return player;
    } catch (_) {
      return null;
    }
  }

  void _bindMediaKitListeners(mk.Player player) {
    _engineSubs.add(
      player.stream.playing.listen((playing) {
        if (_usingAudioPlayers || _currentStation == null) return;
        if (playing) {
          _cancelWatchdog();
          if (_status != RadioPlaybackStatus.playing) {
            _status = RadioPlaybackStatus.playing;
            _errorMessage = null;
            notifyListeners();
            _startTrackPolling(_currentStation!);
          }
        }
      }),
    );

    _engineSubs.add(
      player.stream.buffering.listen((buffering) {
        if (_usingAudioPlayers || _currentStation == null) return;
        if (buffering && _status == RadioPlaybackStatus.playing) {
          _status = RadioPlaybackStatus.buffering;
          notifyListeners();
        } else if (!buffering &&
            player.state.playing &&
            _status != RadioPlaybackStatus.playing) {
          _cancelWatchdog();
          _status = RadioPlaybackStatus.playing;
          _errorMessage = null;
          notifyListeners();
          _startTrackPolling(_currentStation!);
        }
      }),
    );

    _engineSubs.add(
      player.stream.error.listen((err) {
        if (_usingAudioPlayers || _currentStation == null) return;
        if (err.trim().isEmpty) return;
        if (_status == RadioPlaybackStatus.paused || _status == RadioPlaybackStatus.idle) {
          return;
        }
        unawaited(_advanceFallback(_sessionId));
      }),
    );
  }

  ap.AudioPlayer _ensureAudioPlayers() {
    if (_apPlayer != null) return _apPlayer!;
    final player = ap.AudioPlayer()..setReleaseMode(ap.ReleaseMode.stop);
    _apPlayer = player;
    _engineSubs.add(
      player.onPlayerStateChanged.listen((state) {
        if (!_usingAudioPlayers || _currentStation == null) return;
        if (state == ap.PlayerState.playing) {
          _cancelWatchdog();
          _status = RadioPlaybackStatus.playing;
          _errorMessage = null;
          notifyListeners();
          _startTrackPolling(_currentStation!);
        } else if (state == ap.PlayerState.paused &&
            _status != RadioPlaybackStatus.paused) {
          _status = RadioPlaybackStatus.paused;
          notifyListeners();
        }
      }),
    );
    return player;
  }

  void _armConnectWatchdog(int session) {
    _cancelWatchdog();
    _connectWatchdog = Timer(const Duration(seconds: 9), () {
      if (session != _sessionId) return;
      if (_status == RadioPlaybackStatus.connecting ||
          _status == RadioPlaybackStatus.buffering) {
        unawaited(_advanceFallback(session));
      }
    });
  }

  void _cancelWatchdog() {
    _connectWatchdog?.cancel();
    _connectWatchdog = null;
  }

  Future<void> _advanceFallback(int session) async {
    if (session != _sessionId) return;
    _cancelWatchdog();
    _candidateIndex++;
    await _stopActiveEnginesSilently();
    if (session != _sessionId) return;
    await _startCandidate(session, useAudioPlayers: _usingAudioPlayers);
  }

  Future<void> _stopActiveEnginesSilently() async {
    try {
      await _mkPlayer?.stop();
    } catch (_) {}
    try {
      await _apPlayer?.stop();
    } catch (_) {}
  }

  Future<void> _applyVolumeToEngines() async {
    final effective = _muted ? 0.0 : _volume;
    try {
      await _mkPlayer?.setVolume(effective * 100.0);
    } catch (_) {}
    try {
      await _apPlayer?.setVolume(effective);
    } catch (_) {}
  }

  void _startTrackPolling(RadioStation station) {
    _stopTrackPolling();
    if (kIsWeb || _noTrackEndpointIds.contains(station.id)) return;
    unawaited(_fetchNowPlayingTrack(station.id));
    _trackPollTimer = Timer.periodic(const Duration(seconds: 25), (_) {
      if (_currentStation?.id != station.id ||
          _status != RadioPlaybackStatus.playing) {
        _stopTrackPolling();
        return;
      }
      unawaited(_fetchNowPlayingTrack(station.id));
    });
  }

  void _stopTrackPolling() {
    _trackPollTimer?.cancel();
    _trackPollTimer = null;
  }

  Future<void> _fetchNowPlayingTrack(String stationId) async {
    if (_noTrackEndpointIds.contains(stationId)) return;
    try {
      final uri = Uri.parse(
        '$kRadioTanzaniaOrigin/api/stations/${Uri.encodeComponent(stationId)}/last-song',
      );
      final res = await _httpClient.get(
        uri,
        headers: const {
          'Accept': 'application/json',
          'User-Agent': playbackChromeUserAgent,
        },
      ).timeout(const Duration(seconds: 8));

      if (_currentStation?.id != stationId) return;
      if (res.statusCode == 404) {
        _noTrackEndpointIds.add(stationId);
        _stopTrackPolling();
        return;
      }
      if (res.statusCode != 200 || res.body.isEmpty) return;

      final decoded = jsonDecode(res.body);
      final data = (decoded is Map && decoded['data'] is Map)
          ? Map<String, dynamic>.from(decoded['data'] as Map)
          : (decoded is Map ? Map<String, dynamic>.from(decoded) : null);
      if (data == null) return;

      final title = (data['title'] ?? data['song'] ?? data['name'] ?? '').toString().trim();
      final artist = (data['artist'] ?? '').toString().trim();
      final art = (data['image'] ?? data['artwork'] ?? '').toString().trim();

      final track = RadioTrackInfo(title: title, artist: artist, artworkUrl: art);
      if (track.isNotEmpty &&
          track.displayLine != _nowPlayingTrack?.displayLine) {
        _nowPlayingTrack = track;
        notifyListeners();
      }
    } catch (_) {
      // Metadata is strictly optional — ignore network errors silently.
    }
  }

  @override
  void dispose() {
    _sessionId++;
    _cancelWatchdog();
    _stopTrackPolling();
    cancelSleepTimer(notify: false);
    for (final s in _engineSubs) {
      s.cancel();
    }
    _engineSubs.clear();
    unawaited(_mkPlayer?.dispose());
    unawaited(_apPlayer?.dispose());
    _httpClient.close();
    super.dispose();
  }
}
