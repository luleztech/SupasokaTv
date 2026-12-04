import 'package:supasoka/player/cdn_token_headers.dart';

const playbackChromeUserAgent =
    'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.6723.107 Mobile Safari/537.36';

/// Stream/embed gateways authorize via `X-Requested-With`.
/// Android application id used by playback gateways to identify this app.
const playbackAppPackageMarker = 'com.ayubu.supasoka';

const _appIdentityHeaderNames = [
  'X-Requested-With',
  'x-package-id',
  'x-app-package',
  'X-Package-Name',
];

Map<String, String> withSupasokaAppIdentity(
  Map<String, String> headers, {
  bool includeAliases = true,
}) {
  final normalized = Map<String, String>.from(headers)
    ..removeWhere(
      (name, _) => _appIdentityHeaderNames.any(
        (identityName) => name.toLowerCase() == identityName.toLowerCase(),
      ),
    );
  final names = includeAliases
      ? _appIdentityHeaderNames
      : const ['X-Requested-With'];
  for (final name in names) {
    normalized[name] = playbackAppPackageMarker;
  }
  return normalized;
}

const _browserOnlyHeaders = {
  'sec-fetch-dest',
  'sec-fetch-mode',
  'sec-fetch-site',
  'sec-fetch-user',
  'upgrade-insecure-requests',
  'sec-ch-ua',
  'sec-ch-ua-mobile',
  'sec-ch-ua-platform',
};

const _transportManagedHeaders = {
  'connection',
  'keep-alive',
  'proxy-connection',
  'te',
  'trailer',
  'transfer-encoding',
  'upgrade',
};

const _gatewayPageHosts = ['mpilalivetv', 'sokamax'];
final _ipv4Host = RegExp(r'^\d{1,3}(?:\.\d{1,3}){3}$');

bool _isGatewayPageHeader(String value) {
  final host = Uri.tryParse(value.trim())?.host.toLowerCase() ?? '';
  return host.isNotEmpty && _gatewayPageHosts.any(host.contains);
}

final _iptvPortPath = RegExp(
  r'^https?://[^/]+:\d{2,5}/(live|stream|play|hls|iptv|channel|ch)/',
  caseSensitive: false,
);
final _iptvPortTriple = RegExp(
  r'^https?://[^/]+:\d{2,5}/[^/]+/[^/]+/[^/?#]+$',
  caseSensitive: false,
);
final _iptvHostPath = RegExp(
  r'^https?://[^/]+/(live|stream|play|hls|iptv|channel|ch)/[^/?#]+',
  caseSensitive: false,
);

/// Direct HLS/DASH/file URLs and plain HTTP streams.
/// Browser page headers (`Origin`, `Referer` of the stream host) make these
/// servers answer 403. Token CDNs and `.php` gateways still need those headers.
bool isDirectMediaUrl(String rawUrl) {
  final u = rawUrl.trim();
  if (u.isEmpty) return false;
  if (u.toLowerCase().contains('.php')) return false;
  if (CdnTokenHeaders.isTokenizedCdnUrl(u)) return false;
  final uri = Uri.tryParse(u);
  if (uri == null) return false;
  final path = uri.path.toLowerCase();
  if (path.endsWith('.m3u8') ||
      path.endsWith('.m3u') ||
      path.endsWith('.mpd') ||
      path.endsWith('.mp4') ||
      path.endsWith('.m4v') ||
      path.endsWith('.ts') ||
      path.endsWith('.mkv') ||
      path.endsWith('.webm')) {
    return true;
  }
  if (_isLikelyIptvLiveUrl(u)) return true;
  if (uri.scheme == 'http' && !_isDocumentPath(path)) return true;
  return false;
}

/// HTML / PHP / embed pages stay in the WebView. Everything else is a stream.
bool isGatewayPlaybackUrl(String rawUrl) {
  final u = rawUrl.trim();
  if (u.isEmpty) return false;
  if (CdnTokenHeaders.isTokenizedCdnUrl(u) || isDirectMediaUrl(u)) return false;
  final lower = u.toLowerCase();
  if (lower.contains('.php') ||
      lower.contains('.html') ||
      lower.contains('.htm') ||
      lower.contains('/embed/') ||
      lower.contains('/player/')) {
    return true;
  }
  final uri = Uri.tryParse(u);
  return uri != null && uri.scheme == 'https';
}

bool _isDocumentPath(String path) {
  return path.endsWith('.html') ||
      path.endsWith('.htm') ||
      path.endsWith('.asp') ||
      path.endsWith('.aspx') ||
      path.endsWith('.cgi') ||
      path.endsWith('.jsp');
}

bool _isLikelyIptvLiveUrl(String url) {
  final base = url.split('#').first;
  return _iptvPortPath.hasMatch(base) ||
      _iptvPortTriple.hasMatch(base) ||
      _iptvHostPath.hasMatch(base);
}

/// CDNs / `.php` gateways often reject players without browser-like headers.
/// Tokenized Azam/Nagra URLs (`tok_<jwt>`) require Referer/Origin from the JWT.
/// Direct media uses player headers only — no page Origin/Referer.
Map<String, String> playbackHttpHeaders(String rawUrl) {
  final u = rawUrl.trim();
  if (u.isEmpty) return const {};
  Uri parsed;
  try {
    parsed = Uri.parse(u);
  } catch (_) {
    return const {};
  }
  if (!parsed.hasScheme || !parsed.hasAuthority) return const {};
  if (parsed.scheme != 'http' && parsed.scheme != 'https') return const {};

  if (isDirectMediaUrl(u)) {
    final headers = <String, String>{
      'User-Agent': playbackChromeUserAgent,
      'Accept': '*/*',
      'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
    };
    if (parsed.scheme == 'http') {
      headers['X-Requested-With'] = playbackAppPackageMarker;
    }
    return headers;
  }

  final cdnOrigin = '${parsed.scheme}://${parsed.authority}';
  final tokenHeaders = CdnTokenHeaders.refererOriginForUrl(u);
  final referer = tokenHeaders?['referer'] ?? '$cdnOrigin/';
  final origin = tokenHeaders?['origin'] ?? cdnOrigin;

  final headers = <String, String>{
    'Referer': referer,
    'Origin': origin,
    'User-Agent': playbackChromeUserAgent,
    'Accept-Language': 'en-US,en;q=0.9,sw;q=0.8',
    'Accept':
        'text/html,application/xhtml+xml,application/xml;q=0.9,application/dash+xml,application/vnd.apple.mpegurl;q=0.8,*/*;q=0.7',
    'Sec-Fetch-Dest': 'document',
    'Sec-Fetch-Mode': 'navigate',
    'Sec-Fetch-Site': 'same-origin',
    'Sec-Fetch-User': '?1',
    'Upgrade-Insecure-Requests': '1',
  };
  // Embed/gateway hosts expect the installed app's package marker.
  final lower = u.toLowerCase();
  if (lower.contains('.php') ||
      lower.contains('.html') ||
      lower.contains('.htm') ||
      lower.contains('/embed/') ||
      lower.contains('/gateway/') ||
      lower.contains('/player/') ||
      lower.contains('/play/')) {
    headers['X-Requested-With'] = playbackAppPackageMarker;
    headers['x-package-id'] = playbackAppPackageMarker;
    headers['x-app-package'] = playbackAppPackageMarker;
    headers['X-Package-Name'] = playbackAppPackageMarker;
  }
  return headers;
}

/// Merges admin/API headers over URL-derived defaults. Explicit values win,
/// except a direct-media URL never keeps an Origin/Referer of its own host.
Map<String, String> mergePlaybackHeaders(
  String streamUrl, [
  Map<String, dynamic>? fromApi,
]) {
  final merged = <String, String>{};
  void putHeader(String rawName, String rawValue) {
    final name = _canonicalHeaderName(rawName.trim());
    final value = rawValue.trim();
    if (name.isEmpty || value.isEmpty) return;
    merged.removeWhere((key, _) => key.toLowerCase() == name.toLowerCase());
    merged[name] = value;
  }

  playbackHttpHeaders(streamUrl).forEach(putHeader);
  if (fromApi != null) {
    fromApi.forEach((key, value) {
      putHeader(key.toString(), value?.toString() ?? '');
    });
  }
  // Never let a wrong package marker through — gateways identify Supasoka.
  final lowerUrl = streamUrl.toLowerCase();
  final requiresAppMarker =
      lowerUrl.contains('.php') ||
      lowerUrl.contains('.html') ||
      lowerUrl.contains('.htm') ||
      lowerUrl.contains('/embed/') ||
      lowerUrl.contains('/gateway/') ||
      lowerUrl.contains('/player/') ||
      lowerUrl.contains('/play/');
  final httpMediaRequiresAppMarker =
      isDirectMediaUrl(streamUrl) &&
      Uri.tryParse(streamUrl.trim())?.scheme.toLowerCase() == 'http';
  final providedIdentityHeaders =
      fromApi?.keys
          .where(
            (key) => _appIdentityHeaderNames.any(
              (name) => key.toLowerCase() == name.toLowerCase(),
            ),
          )
          .toList() ??
      const <String>[];
  final enforcedIdentityHeaders = requiresAppMarker
      ? _appIdentityHeaderNames
      : httpMediaRequiresAppMarker
      ? [...providedIdentityHeaders, 'X-Requested-With']
      : providedIdentityHeaders;
  if (enforcedIdentityHeaders.isNotEmpty) {
    for (final name in enforcedIdentityHeaders) {
      putHeader(name, playbackAppPackageMarker);
    }
  }
  if (isDirectMediaUrl(streamUrl)) {
    merged.removeWhere(
      (key, _) =>
          _browserOnlyHeaders.contains(key.toLowerCase()) ||
          _transportManagedHeaders.contains(key.toLowerCase()),
    );
    final host = Uri.tryParse(streamUrl.trim())?.host.toLowerCase() ?? '';
    if (host.isNotEmpty) {
      final origin = _headerIgnoreCase(merged, 'origin');
      final referer = _headerIgnoreCase(merged, 'referer');
      // Only remove if NOT explicitly passed via fromApi
      final hasExplicitOrigin =
          fromApi != null &&
          fromApi.keys.any((k) => k.toLowerCase() == 'origin');
      final hasExplicitReferer =
          fromApi != null &&
          fromApi.keys.any((k) => k.toLowerCase() == 'referer');
      if (!hasExplicitOrigin &&
          origin != null &&
          origin.toLowerCase().contains(host)) {
        merged.removeWhere((key, _) => key.toLowerCase() == 'origin');
      }
      if (!hasExplicitReferer &&
          referer != null &&
          referer.toLowerCase().contains(host)) {
        merged.removeWhere((key, _) => key.toLowerCase() == 'referer');
      }
    }
    merged['Accept'] = '*/*';
  }
  // Re-apply any explicit fromApi headers to guarantee they are never stripped
  if (fromApi != null) {
    fromApi.forEach((key, value) {
      if (requiresAppMarker &&
          _appIdentityHeaderNames.any(
            (name) => key.toLowerCase() == name.toLowerCase(),
          )) {
        return;
      }
      if (enforcedIdentityHeaders.any(
        (name) => key.toLowerCase() == name.toLowerCase(),
      )) {
        return;
      }
      putHeader(key.toString(), value?.toString() ?? '');
    });
  }
  for (final name in enforcedIdentityHeaders) {
    putHeader(name, playbackAppPackageMarker);
  }
  if (isDirectMediaUrl(streamUrl)) {
    final host = Uri.tryParse(streamUrl.trim())?.host.toLowerCase() ?? '';
    if (host.isNotEmpty && !_ipv4Host.hasMatch(host)) {
      merged.removeWhere((key, value) {
        final lowerKey = key.toLowerCase();
        return (lowerKey == 'referer' || lowerKey == 'origin') &&
            _isGatewayPageHeader(value);
      });
    }
  }
  merged.removeWhere(
    (key, _) => _transportManagedHeaders.contains(key.toLowerCase()),
  );
  return merged;
}

String? _headerIgnoreCase(Map<String, String> headers, String name) {
  for (final entry in headers.entries) {
    if (entry.key.toLowerCase() == name) return entry.value;
  }
  return null;
}

String _canonicalHeaderName(String name) {
  switch (name.toLowerCase()) {
    case 'referer':
      return 'Referer';
    case 'origin':
      return 'Origin';
    case 'user-agent':
      return 'User-Agent';
    case 'accept':
      return 'Accept';
    case 'accept-language':
      return 'Accept-Language';
    case 'authorization':
      return 'Authorization';
    case 'nv-authorizations':
      return 'nv-authorizations';
    case 'content-type':
      return 'Content-Type';
    case 'connection':
      return 'Connection';
    case 'x-requested-with':
      return 'X-Requested-With';
    default:
      return name;
  }
}

class ParsedStreamUrl {
  final String url;
  final Map<String, String> inlineHeaders;
  const ParsedStreamUrl(this.url, this.inlineHeaders);
}

ParsedStreamUrl parseInlineHeaders(String rawUrl) {
  final trimmed = rawUrl.trim();
  if (!trimmed.contains('|')) {
    return ParsedStreamUrl(trimmed, const {});
  }
  final parts = trimmed.split('|');
  final mainUrl = parts[0].trim();
  final headers = <String, String>{};
  for (int i = 1; i < parts.length; i++) {
    final segment = parts[i].trim();
    if (segment.isEmpty) continue;
    final pairs = segment.split('&');
    for (final pair in pairs) {
      final eqIdx = pair.indexOf('=');
      if (eqIdx > 0) {
        final key = pair.substring(0, eqIdx).trim();
        final value = pair.substring(eqIdx + 1).trim();
        if (key.isNotEmpty && value.isNotEmpty) {
          headers[key] = value;
        }
      }
    }
  }
  return ParsedStreamUrl(mainUrl, headers);
}
