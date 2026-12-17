import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supasoka/models/radio_station.dart';
import 'package:supasoka/player/playback_http_headers.dart';

const String kRadioTanzaniaOrigin = 'https://radio-tanzania.com';
const String _kBundledAssetPath = 'assets/data/tanzania_radios.json';
const String _kCachePrefsKey = 'supasoka_tz_radios_cache_v1';
const String _kCacheTimePrefsKey = 'supasoka_tz_radios_cache_ts_v1';
const String _kFavoritesPrefsKey = 'supasoka_tz_radio_favs_v1';
const String _kRecentsPrefsKey = 'supasoka_tz_radio_recents_v1';

const Duration _kAutoRefreshInterval = Duration(hours: 6);
const int _kMaxRecents = 15;
const int _kMaxRemotePages = 10;

/// Decodes common HTML entities encountered in radio-tanzania.com attributes.
String decodeHtmlEntities(String input) {
  if (!input.contains('&')) return input;
  var out = input
      .replaceAll('&amp;', '&')
      .replaceAll('&quot;', '"')
      .replaceAll('&#039;', "'")
      .replaceAll('&#39;', "'")
      .replaceAll('&apos;', "'")
      .replaceAll('&lt;', '<')
      .replaceAll('&gt;', '>')
      .replaceAll('&nbsp;', ' ')
      .replaceAll('&middot;', '·')
      .replaceAll('&#183;', '·');
  out = out.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
    final code = int.tryParse(m.group(1) ?? '');
    return code != null ? String.fromCharCode(code) : m.group(0)!;
  });
  return out;
}

/// Parses `<div class="scard"` station entries from a radio-tanzania.com HTML page.
List<RadioStation> parseRadioTanzaniaHtml(
  String html, {
  int startRank = 1,
}) {
  final parts = html.split('<div class="scard"');
  if (parts.length <= 1) return const <RadioStation>[];

  final idRe = RegExp(r'data-id="([^"]*)"');
  final streamIdRe = RegExp(r'data-stream-id="([^"]*)"');
  final streamUrlRe = RegExp(r'data-stream-url="([^"]*)"');
  final titleRe = RegExp(r'data-title="([^"]*)"');
  final logoRe = RegExp(r'data-logo="([^"]*)"');
  final metaRe = RegExp(r'data-meta="([^"]*)"');
  final hrefRe = RegExp(r'data-href="([^"]*)"');

  final seen = <String>{};
  final stations = <RadioStation>[];
  var rank = startRank;

  for (var i = 1; i < parts.length; i++) {
    final block = parts[i];
    final id = (idRe.firstMatch(block)?.group(1) ?? '').trim();
    if (id.isEmpty || !seen.add(id)) continue;

    final title = decodeHtmlEntities(
      (titleRe.firstMatch(block)?.group(1) ?? '').trim(),
    );
    final streamUrl = decodeHtmlEntities(
      (streamUrlRe.firstMatch(block)?.group(1) ?? '').trim(),
    );
    if (title.isEmpty || streamUrl.isEmpty) continue;

    final streamId = (streamIdRe.firstMatch(block)?.group(1) ?? '').trim();
    final logoUrl = decodeHtmlEntities(
      (logoRe.firstMatch(block)?.group(1) ?? '').trim(),
    );
    final meta = decodeHtmlEntities(
      (metaRe.firstMatch(block)?.group(1) ?? '').trim(),
    );
    final pageUrl = decodeHtmlEntities(
      (hrefRe.firstMatch(block)?.group(1) ?? '').trim(),
    );

    final (city, frequency) = _splitMeta(meta);

    stations.add(
      RadioStation(
        id: id,
        streamId: streamId,
        name: title,
        streamUrl: streamUrl,
        logoUrl: logoUrl,
        city: city,
        frequency: frequency,
        meta: meta,
        pageUrl: pageUrl,
        rank: rank++,
      ),
    );
  }
  return stations;
}

(String city, String frequency) _splitMeta(String meta) {
  final trimmed = meta.trim();
  if (trimmed.isEmpty) return ('Tanzania', '');
  if (trimmed.contains('·')) {
    final segments = trimmed.split('·');
    final city = segments.first.trim();
    final freq = segments.skip(1).map((s) => s.trim()).where((s) => s.isNotEmpty).join(' · ');
    return (city.isEmpty ? 'Tanzania' : city, freq);
  }
  if (RegExp(r'\b(FM|AM|kHz|MHz)\b', caseSensitive: false).hasMatch(trimmed)) {
    return ('Tanzania', trimmed);
  }
  return (trimmed, '');
}

/// Manages all Tanzanian radio stations from radio-tanzania.com:
/// - Instant load from the bundled 223-station catalog (`assets/data/tanzania_radios.json`)
/// - Optional live background refresh from https://radio-tanzania.com/stations
/// - Persisted Favorites and Recently Played history
class RadioCatalogStore extends ChangeNotifier {
  RadioCatalogStore({
    http.Client? httpClient,
    AssetBundle? assetBundle,
    List<RadioStation>? initialStations,
  })  : _httpClient = httpClient ?? http.Client(),
        _assetBundle = assetBundle ?? rootBundle {
    if (initialStations != null) {
      _stations = List<RadioStation>.unmodifiable(initialStations);
      _ready = true;
    }
  }

  final http.Client _httpClient;
  final AssetBundle _assetBundle;

  List<RadioStation> _stations = const <RadioStation>[];
  Set<String> _favoriteIds = <String>{};
  List<String> _recentIds = <String>[];
  bool _ready = false;
  bool _loading = false;
  bool _refreshing = false;
  DateTime? _lastSyncedAt;
  String? _lastError;

  List<RadioStation> get stations => _stations;
  Set<String> get favoriteIds => Set<String>.unmodifiable(_favoriteIds);
  List<String> get recentIds => List<String>.unmodifiable(_recentIds);
  bool get ready => _ready;
  bool get loading => _loading;
  bool get refreshing => _refreshing;
  DateTime? get lastSyncedAt => _lastSyncedAt;
  String? get lastError => _lastError;

  RadioStation? stationById(String id) {
    for (final s in _stations) {
      if (s.id == id) return s;
    }
    return null;
  }

  bool isFavorite(String stationId) => _favoriteIds.contains(stationId);

  List<RadioStation> get favoriteStations =>
      _stations.where((s) => _favoriteIds.contains(s.id)).toList(growable: false);

  List<RadioStation> get recentStations {
    final byId = {for (final s in _stations) s.id: s};
    return _recentIds
        .map((id) => byId[id])
        .whereType<RadioStation>()
        .toList(growable: false);
  }

  /// Top popular stations (rank 1..14) for the featured horizontal rail.
  List<RadioStation> get featuredStations =>
      _stations.take(14).toList(growable: false);

  /// Cities sorted by station count descending.
  List<MapEntry<String, int>> get citiesByCount {
    final counts = <String, int>{};
    for (final s in _stations) {
      final city = s.displayCity;
      counts[city] = (counts[city] ?? 0) + 1;
    }
    final entries = counts.entries.toList()
      ..sort((a, b) {
        final cmp = b.value.compareTo(a.value);
        return cmp != 0 ? cmp : a.key.compareTo(b.key);
      });
    return entries;
  }

  /// Ensures local catalog, favorites, and recents are loaded; optionally triggers
  /// a silent background sync with radio-tanzania.com when stale.
  Future<void> ensureLoaded() async {
    if (_ready || _loading) return;
    _loading = true;
    notifyListeners();

    try {
      final prefs = await SharedPreferences.getInstance();
      _favoriteIds = (prefs.getStringList(_kFavoritesPrefsKey) ?? const <String>[]).toSet();
      _recentIds = List<String>.from(
        prefs.getStringList(_kRecentsPrefsKey) ?? const <String>[],
      );

      final bundled = await _loadBundledStations();
      final cachedRaw = prefs.getString(_kCachePrefsKey);
      final cachedTs = prefs.getInt(_kCacheTimePrefsKey);
      if (cachedTs != null) {
        _lastSyncedAt = DateTime.fromMillisecondsSinceEpoch(cachedTs);
      }

      if (cachedRaw != null && cachedRaw.isNotEmpty) {
        final cached = _decodeStationsJson(cachedRaw);
        if (cached.isNotEmpty) {
          _stations = _mergeStations(primary: cached, fallback: bundled);
        } else {
          _stations = bundled;
        }
      } else {
        _stations = bundled;
      }

      _ready = true;
      _loading = false;
      notifyListeners();

      final isStale = _lastSyncedAt == null ||
          DateTime.now().difference(_lastSyncedAt!) > _kAutoRefreshInterval;
      if (!kIsWeb && isStale) {
        unawaited(refreshFromWeb(silent: true));
      }
    } catch (e) {
      _lastError = e.toString();
      _ready = true;
      _loading = false;
      notifyListeners();
    }
  }

  /// Pulls the latest full Tanzania radio catalog live from https://radio-tanzania.com/stations.
  Future<bool> refreshFromWeb({bool silent = false}) async {
    if (_refreshing) return false;
    if (kIsWeb) return false;

    _refreshing = true;
    if (!silent) {
      _lastError = null;
      notifyListeners();
    }

    try {
      final fetched = <RadioStation>[];
      final seen = <String>{};
      var rank = 1;

      for (var page = 1; page <= _kMaxRemotePages; page++) {
        final uri = Uri.parse(
          page == 1
              ? '$kRadioTanzaniaOrigin/stations'
              : '$kRadioTanzaniaOrigin/stations?page=$page',
        );
        final res = await _httpClient.get(
          uri,
          headers: const {
            'User-Agent': playbackChromeUserAgent,
            'Accept': 'text/html,application/xhtml+xml',
          },
        ).timeout(const Duration(seconds: 12));

        if (res.statusCode != 200 || res.body.isEmpty) break;

        final pageStations = parseRadioTanzaniaHtml(res.body, startRank: rank);
        if (pageStations.isEmpty) break;

        var addedOnPage = 0;
        for (final st in pageStations) {
          if (seen.add(st.id)) {
            fetched.add(st.copyWith(rank: rank++));
            addedOnPage++;
          }
        }
        if (addedOnPage < 40) break;
      }

      if (fetched.isNotEmpty) {
        final merged = _mergeStations(primary: fetched, fallback: _stations);
        _stations = merged;
        _lastSyncedAt = DateTime.now();
        _lastError = null;
        unawaited(_persistCache(merged, _lastSyncedAt!));
        _refreshing = false;
        notifyListeners();
        return true;
      }
    } catch (e) {
      if (!silent) {
        _lastError = 'Imeshindwa kusasisha orodha sasa hivi';
      }
    }

    _refreshing = false;
    notifyListeners();
    return false;
  }

  Future<void> toggleFavorite(String stationId) async {
    if (_favoriteIds.contains(stationId)) {
      _favoriteIds.remove(stationId);
    } else {
      _favoriteIds.add(stationId);
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kFavoritesPrefsKey, _favoriteIds.toList());
    } catch (_) {}
  }

  Future<void> recordPlayed(String stationId) async {
    _recentIds.remove(stationId);
    _recentIds.insert(0, stationId);
    if (_recentIds.length > _kMaxRecents) {
      _recentIds = _recentIds.sublist(0, _kMaxRecents);
    }
    notifyListeners();
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setStringList(_kRecentsPrefsKey, _recentIds);
    } catch (_) {}
  }

  Future<List<RadioStation>> _loadBundledStations() async {
    try {
      final raw = await _assetBundle.loadString(_kBundledAssetPath);
      return _decodeStationsJson(raw);
    } catch (_) {
      return const <RadioStation>[];
    }
  }

  List<RadioStation> _decodeStationsJson(String raw) {
    try {
      final decoded = jsonDecode(raw);
      if (decoded is! List) return const <RadioStation>[];
      return decoded
          .whereType<Map>()
          .map((m) => RadioStation.fromJson(Map<String, dynamic>.from(m)))
          .where((s) => s.id.isNotEmpty && s.name.isNotEmpty && s.streamUrl.isNotEmpty)
          .toList(growable: false);
    } catch (_) {
      return const <RadioStation>[];
    }
  }

  /// Merges freshly fetched stations with bundled/existing genre tags so live
  /// stream URLs stay fresh without losing genre metadata.
  List<RadioStation> _mergeStations({
    required List<RadioStation> primary,
    required List<RadioStation> fallback,
  }) {
    final fallbackById = {for (final s in fallback) s.id: s};
    final out = <RadioStation>[];
    final seen = <String>{};

    for (final st in primary) {
      if (!seen.add(st.id)) continue;
      final existing = fallbackById[st.id];
      final genres = st.genres.isNotEmpty
          ? st.genres
          : (existing?.genres ?? const <String>[]);
      out.add(st.copyWith(genres: genres));
    }

    for (final st in fallback) {
      if (seen.add(st.id)) {
        out.add(st.copyWith(rank: out.length + 1));
      }
    }
    return List<RadioStation>.unmodifiable(out);
  }

  Future<void> _persistCache(List<RadioStation> list, DateTime syncedAt) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final encoded = jsonEncode(list.map((s) => s.toJson()).toList());
      await prefs.setString(_kCachePrefsKey, encoded);
      await prefs.setInt(_kCacheTimePrefsKey, syncedAt.millisecondsSinceEpoch);
    } catch (_) {}
  }

  @override
  void dispose() {
    _httpClient.close();
    super.dispose();
  }
}
