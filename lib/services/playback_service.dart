import 'dart:async';
import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:supasoka/config/api_config.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/player/embed_api_resolver.dart';
import 'package:supasoka/services/app_update_service.dart';
import 'package:supasoka/services/user_identity.dart';

/// Cleans pasted stream URLs (drops zero-width chars, joins line breaks, unwraps quotes).
String normalizeStreamUrl(String raw) {
  var s = raw.replaceAll(RegExp(r'[\u200B-\u200D\uFEFF]'), '').trim();
  if (s.isEmpty) return '';
  if ((s.startsWith('"') && s.endsWith('"')) ||
      (s.startsWith("'") && s.endsWith("'"))) {
    s = s.substring(1, s.length - 1).trim();
  }
  s = s.replaceAll(RegExp(r'[\r\n]+'), '');
  final match = RegExp(r'https?://\S+', caseSensitive: false).firstMatch(s);
  if (match != null) {
    var found = match.group(0)!;
    if (found.endsWith('"') || found.endsWith("'")) {
      found = found.substring(0, found.length - 1);
    }
    return found.trim();
  }
  return s.contains(RegExp(r'\s')) ? '' : s;
}

/// Returns the first non-empty normalized stream URL from [candidates].
String firstStreamUrl(Iterable<Object?> candidates) {
  for (final c in candidates) {
    if (c == null) continue;
    final url = normalizeStreamUrl(c.toString());
    if (url.isNotEmpty) return url;
  }
  return '';
}

enum PlaybackResolveCode { ok, updateRequired, premiumRequired, unavailable }

class ApiPlaybackSession {
  const ApiPlaybackSession({
    required this.streamUrl,
    this.drm = 'none',
    this.clearKeyKidKey = '',
    this.licenseUrl = '',
    this.free = true,
    this.audioLanguage = 'sw',
    this.playbackHeaders = const {},
  });

  final String streamUrl;
  final String drm;
  final String clearKeyKidKey;
  final String licenseUrl;
  final bool free;

  /// Preferred audio track: `sw` (Swahili) | `en` (English).
  final String audioLanguage;
  final Map<String, String> playbackHeaders;
}

String normalizePlaybackAudioLanguage(String? raw) {
  final r = (raw ?? 'sw').toLowerCase().trim();
  if (r == 'en' || r.startsWith('en-') || r == 'english' || r == 'eng') {
    return 'en';
  }
  if (r == 'sw' ||
      r.startsWith('sw-') ||
      r == 'swahili' ||
      r == 'kiswahili' ||
      r == 'swa') {
    return 'sw';
  }
  return 'sw';
}

/// Play-time audio preference: playback API wins when `en`; else channel config (admin).
String resolvePlaybackAudioLanguage({
  required ApiPlaybackSession session,
  Channel? channel,
}) {
  final api = normalizePlaybackAudioLanguage(session.audioLanguage);
  final cfg = normalizePlaybackAudioLanguage(channel?.audioLanguage);
  if (api == 'en' || cfg == 'en') return 'en';
  return 'sw';
}

ApiPlaybackSession sessionWithResolvedAudioLanguage(
  ApiPlaybackSession session,
  Channel? channel,
) {
  return ApiPlaybackSession(
    streamUrl: session.streamUrl,
    drm: session.drm,
    clearKeyKidKey: session.clearKeyKidKey,
    licenseUrl: session.licenseUrl,
    free: session.free,
    audioLanguage: resolvePlaybackAudioLanguage(
      session: session,
      channel: channel,
    ),
    playbackHeaders: session.playbackHeaders,
  );
}

String _normalizedDrmLabel(String raw) =>
    raw.trim().toLowerCase().replaceAll(RegExp(r'[-_\s]'), '');

/// Public channel list omits DRM secrets — those channels need `/playback` first.
bool channelRequiresPlaybackResolve(Channel channel) {
  final url = normalizeStreamUrl(channel.streamUrl);
  // embed.php?app=&key= (sokamax) — server resolves MPD + Widevine license relay.
  if (EmbedApiResolver.isEmbedApiPlayer(url)) return true;
  final drm = _normalizedDrmLabel(channel.drm);
  if (drm == 'none' || drm.isEmpty) return false;
  // Free ClearKey already ships the key in public config — play without waiting.
  if (drm == 'clearkey' && channel.clearKeyKidKey.trim().isNotEmpty) {
    return false;
  }
  return true;
}

/// True when a session advertises DRM but is missing keys/license from the API.
bool playbackSessionMissingSecrets(ApiPlaybackSession session) {
  final drm = _normalizedDrmLabel(session.drm);
  switch (drm) {
    case 'none':
    case '':
      return false;
    case 'clearkey':
      return session.clearKeyKidKey.trim().isEmpty;
    case 'widevine':
    case 'widevinel1':
    case 'widevinel3':
    case 'playready':
      return session.licenseUrl.trim().isEmpty;
    default:
      return true;
  }
}

String nativeDrmTypeForSession(ApiPlaybackSession session) {
  final drm = _normalizedDrmLabel(session.drm);
  switch (drm) {
    case 'clearkey':
      return session.clearKeyKidKey.trim().isEmpty ? 'NONE' : 'CLEARKEY';
    case 'widevine':
      return 'WIDEVINE';
    case 'widevinel1':
      return 'WIDEVINE_L1';
    case 'widevinel3':
      return 'WIDEVINE_L3';
    case 'playready':
      return 'PLAYREADY';
    default:
      // Resolver may attach a Widevine license without flipping drm label.
      if (session.licenseUrl.trim().isNotEmpty) return 'WIDEVINE';
      return 'NONE';
  }
}

class PlaybackResolveResult {
  const PlaybackResolveResult._({
    required this.code,
    this.session,
    this.updatePayload,
    this.transient = false,
  });

  /// True when the lookup failed because of timeout / network / server overload —
  /// the channel itself may be perfectly fine, so don't tell the viewer it has no link.
  final bool transient;

  final PlaybackResolveCode code;
  final ApiPlaybackSession? session;
  final Map<String, dynamic>? updatePayload;

  factory PlaybackResolveResult.ok(ApiPlaybackSession session) =>
      PlaybackResolveResult._(code: PlaybackResolveCode.ok, session: session);

  factory PlaybackResolveResult.updateRequired(Map<String, dynamic>? payload) =>
      PlaybackResolveResult._(
        code: PlaybackResolveCode.updateRequired,
        updatePayload: payload,
      );

  factory PlaybackResolveResult.premiumRequired() =>
      const PlaybackResolveResult._(code: PlaybackResolveCode.premiumRequired);

  factory PlaybackResolveResult.unavailable({bool transient = false}) =>
      PlaybackResolveResult._(
        code: PlaybackResolveCode.unavailable,
        transient: transient,
      );
}

Future<Map<String, String>> _versionHeaders() async {
  final params = await appVersionQueryParams();
  return {
    'Cache-Control': 'no-cache',
    'Accept': 'application/json',
    'X-App-Build': params['appBuild'] ?? '',
    'X-App-Version': params['appVersion'] ?? '',
    'X-Supasoka-Build': params['appBuild'] ?? '',
    'X-Supasoka-Version': params['appVersion'] ?? '',
    ...await UserIdentity.deviceHeaders(),
  };
}

/// Server-authoritative stream URL — list cache enables one-tap play; API refreshes DRM/premium.
/// Results are cached so repeat opens feel instant (stale-while-revalidate).
const _playbackCacheTtl = Duration(minutes: 5);

final Map<int, ({ApiPlaybackSession session, DateTime fetchedAt})>
_playbackCache = {};

/// Instant read — no await. Used for one-tap channel open.
ApiPlaybackSession? peekCachedPlayback(int channelId) {
  final cached = _playbackCache[channelId];
  if (cached == null) return null;
  if (DateTime.now().difference(cached.fetchedAt) >= _playbackCacheTtl) {
    return null;
  }
  return cached.session;
}

Map<String, String> _playbackHeadersFromJson(Object? raw) {
  if (raw is! Map) return const {};
  final out = <String, String>{};
  raw.forEach((key, value) {
    final k = key.toString().trim();
    final v = value?.toString().trim() ?? '';
    if (k.isNotEmpty && v.isNotEmpty) out[k] = v;
  });
  return out;
}

ApiPlaybackSession apiSessionFromChannel(Channel channel) {
  return ApiPlaybackSession(
    streamUrl: normalizeStreamUrl(channel.streamUrl),
    drm: channel.drm,
    clearKeyKidKey: channel.clearKeyKidKey.trim(),
    licenseUrl: channel.licenseUrl.trim(),
    free: channel.free,
    audioLanguage: normalizePlaybackAudioLanguage(channel.audioLanguage),
    playbackHeaders: _channelRequestHeaders(channel),
  );
}

Map<String, String> _channelRequestHeaders(Channel channel) {
  final headers = <String, String>{};
  final referer = channel.referer.trim();
  final origin = channel.origin.trim();
  final userAgent = channel.userAgent.trim();
  if (referer.isNotEmpty) headers['Referer'] = referer;
  if (origin.isNotEmpty) headers['Origin'] = origin;
  if (userAgent.isNotEmpty) headers['User-Agent'] = userAgent;
  return headers;
}

void invalidatePlaybackCache([int? channelId]) {
  if (channelId == null) {
    _playbackCache.clear();
  } else {
    _playbackCache.remove(channelId);
  }
}

/// One slow or dropped request (cold server, weak mobile data) must not look like
/// "no stream": retry once, with a longer wait, before giving up.
Future<PlaybackResolveResult> _fetchChannelPlayback(int channelId) async {
  final first = await _fetchChannelPlaybackOnce(
    channelId,
    const Duration(seconds: 8),
  );
  if (first.code == PlaybackResolveCode.unavailable && first.transient) {
    await Future<void>.delayed(const Duration(milliseconds: 500));
    return _fetchChannelPlaybackOnce(channelId, const Duration(seconds: 12));
  }
  return first;
}

Future<PlaybackResolveResult> _fetchChannelPlaybackOnce(
  int channelId,
  Duration timeout,
) async {
  final base = apiConfigUrl.trim();
  if (base.isEmpty) return PlaybackResolveResult.unavailable();

  final userId = await UserIdentity.getOrCreatePublicId();
  final origin = base.replaceAll(RegExp(r'/$'), '');
  final versionParams = await appVersionQueryParams();
  final uri = Uri.parse('$origin/api/v1/public/playback/$channelId').replace(
    queryParameters: {
      'userId': userId,
      ...versionParams,
      '_': DateTime.now().millisecondsSinceEpoch.toString(),
    },
  );

  try {
    final res = await http
        .get(uri, headers: await _versionHeaders())
        .timeout(timeout);

    Map<String, dynamic>? j;
    try {
      j = jsonDecode(res.body) as Map<String, dynamic>?;
    } catch (_) {
      j = null;
    }

    if (res.statusCode == 426 || j?['updateRequired'] == true) {
      return PlaybackResolveResult.updateRequired(j);
    }
    if (res.statusCode == 403 && j?['premiumRequired'] == true) {
      _playbackCache.remove(channelId);
      if (j?['deviceMismatch'] == true) {
        UserIdentity.deviceMismatchNotifier.value = true;
      }
      return PlaybackResolveResult.premiumRequired();
    }
    if (res.statusCode != 200 || j == null || j['ok'] != true) {
      final code = res.statusCode;
      return PlaybackResolveResult.unavailable(
        transient: code >= 500 || code == 429 || code == 408,
      );
    }

    final streamUrl = firstStreamUrl([
      j['streamUrl'],
      j['url'],
      j['stream_url'],
    ]);
    if (streamUrl.isEmpty) return PlaybackResolveResult.unavailable();

    return PlaybackResolveResult.ok(
      ApiPlaybackSession(
        streamUrl: streamUrl,
        drm: (j['drm'] ?? 'none').toString(),
        clearKeyKidKey: (j['clearKeyKidKey'] ?? '').toString(),
        licenseUrl: (j['licenseUrl'] ?? '').toString(),
        free: j['free'] is bool ? j['free'] as bool : true,
        audioLanguage: normalizePlaybackAudioLanguage(
          j['audioLanguage']?.toString(),
        ),
        playbackHeaders: _playbackHeadersFromJson(j['playbackHeaders']),
      ),
    );
  } catch (e) {
    // Timeout / socket error: the request never got an answer about the channel.
    assert(() {
      // ignore: avoid_print
      print('Supasoka playback fetch failed: $e');
      return true;
    }());
    return PlaybackResolveResult.unavailable(transient: true);
  }
}

Future<PlaybackResolveResult> resolveChannelPlayback(
  int channelId, {
  bool bypassCache = false,
}) async {
  final cached = _playbackCache[channelId];
  final now = DateTime.now();
  if (!bypassCache &&
      cached != null &&
      now.difference(cached.fetchedAt) < _playbackCacheTtl) {
    unawaited(_refreshPlaybackCacheEntry(channelId));
    return PlaybackResolveResult.ok(cached.session);
  }
  final result = await _fetchChannelPlayback(channelId);
  if (result.code == PlaybackResolveCode.ok && result.session != null) {
    _playbackCache[channelId] = (session: result.session!, fetchedAt: now);
  } else {
    _playbackCache.remove(channelId);
  }
  return result;
}

/// Prefetch playback sessions in the background so the first tap is instant.
Future<void> warmPlaybackCache(
  Iterable<int> channelIds, {
  int concurrency = 8,
}) async {
  final pending = channelIds.where((id) => id > 0).toList();
  if (pending.isEmpty) return;
  var index = 0;
  Future<void> worker() async {
    while (index < pending.length) {
      final id = pending[index++];
      if (peekCachedPlayback(id) != null) continue;
      try {
        await resolveChannelPlayback(id);
      } catch (_) {}
    }
  }

  final workers = List<Future<void>>.generate(
    concurrency.clamp(1, pending.length),
    (_) => worker(),
  );
  await Future.wait(workers);
}

Future<void> _refreshPlaybackCacheEntry(int channelId) async {
  final result = await _fetchChannelPlayback(channelId);
  if (result.code == PlaybackResolveCode.ok && result.session != null) {
    _playbackCache[channelId] = (
      session: result.session!,
      fetchedAt: DateTime.now(),
    );
  } else {
    _playbackCache.remove(channelId);
  }
}
