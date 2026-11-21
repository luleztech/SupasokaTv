import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

import 'web_stream_probe.dart';

/// Resolves `embed.php?app=<n>&key=<k>` players (e.g. sokamax.live) via
/// `player.php?app=&key=&api=1` → { mpdPath, licenseUrl, authXmlToken }.
///
/// [authXmlToken] must be sent as HTTP header `nv-authorizations` on the
/// Widevine license request.
class EmbedApiResolver {
  EmbedApiResolver._();

  static const _packageName = 'com.ayubu.supasoka';
  static const _cacheTtl = Duration(seconds: 60);
  static final Map<String, _CacheEntry> _cache = {};

  static bool isEmbedApiPlayer(String playerUrl) {
    final trimmed = playerUrl.trim();
    if (trimmed.isEmpty) return false;
    final uri = Uri.tryParse(trimmed);
    if (uri == null) return false;
    final path = uri.path.toLowerCase();
    if (!path.endsWith('/embed.php') && path != 'embed.php') return false;
    final app = uri.queryParameters['app']?.trim() ?? '';
    final key = uri.queryParameters['key']?.trim() ?? '';
    return app.isNotEmpty && key.isNotEmpty;
  }

  static Future<WebStreamProbeResult?> resolve(
    String playerUrl, {
    String originalUrl = '',
  }) async {
    final url = playerUrl.trim();
    if (!isEmbedApiPlayer(url)) return null;

    final now = DateTime.now();
    final cached = _cache[url];
    if (cached != null && cached.expiresAt.isAfter(now)) {
      return cached.result;
    }

    final uri = Uri.parse(url);
    final origin = '${uri.scheme}://${uri.host}${uri.hasPort ? ':${uri.port}' : ''}';
    final app = uri.queryParameters['app']!.trim();
    final key = uri.queryParameters['key']!.trim();
    final apiUrl = Uri.parse('$origin/player.php').replace(
      queryParameters: {'app': app, 'key': key, 'api': '1'},
    );

    final hdrs = <String, String>{
      'User-Agent':
          'Mozilla/5.0 (Linux; Android 11; Pixel 5) AppleWebKit/537.36 (KHTML, like Gecko) '
          'Chrome/90.0.4430.91 Mobile Safari/537.36',
      'Accept': 'application/json',
      'X-Requested-With': _packageName,
      'Referer': '$origin/',
    };

    try {
      final resp = await http
          .get(apiUrl, headers: hdrs)
          .timeout(const Duration(seconds: 15));
      Map<String, dynamic>? data;
      try {
        final decoded = jsonDecode(resp.body);
        if (decoded is Map<String, dynamic>) data = decoded;
      } catch (_) {
        data = null;
      }

      if (resp.statusCode != 200 ||
          data == null ||
          data['success'] != true ||
          (data['mpdPath']?.toString().trim().isEmpty ?? true)) {
        final err =
            (data?['error'] ?? data?['message'] ?? '').toString().take(120);
        debugPrint(
          'Embed API resolver: no stream (HTTP ${resp.statusCode}, error=$err)',
        );
        return null;
      }

      final streamUrl = data['mpdPath'].toString().trim();
      final licenseUrl = (data['licenseUrl'] ?? '').toString().trim();
      final authXmlToken = (data['authXmlToken'] ?? '').toString().trim();
      final isHls = streamUrl.toLowerCase().contains('.m3u8');
      final headers = <String, String>{
        'User-Agent': 'ExoPlayer',
        'Referer': '$origin/',
        if (authXmlToken.isNotEmpty) 'nv-authorizations': authXmlToken,
      };

      final result = WebStreamProbeResult(
        kind: isHls ? WebResolvedKind.hls : WebResolvedKind.dash,
        playbackUrl: streamUrl,
        originalUrl: originalUrl.isNotEmpty ? originalUrl : url,
        headers: headers,
        licenseUrl: licenseUrl,
        authToken: authXmlToken,
        drmType: licenseUrl.isNotEmpty ? 'WIDEVINE' : 'NONE',
      );
      _cache[url] = _CacheEntry(result, now.add(_cacheTtl));
      return result;
    } catch (e) {
      debugPrint('Embed API resolver failed: $e');
      return null;
    }
  }
}

class _CacheEntry {
  _CacheEntry(this.result, this.expiresAt);
  final WebStreamProbeResult result;
  final DateTime expiresAt;
}

extension on String {
  String take(int n) => length <= n ? this : substring(0, n);
}
