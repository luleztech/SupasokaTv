import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/player/embed_api_resolver.dart';
import 'package:supasoka/player/playback_http_headers.dart';
import 'package:supasoka/services/playback_service.dart';
import 'package:supasoka/theme/brand_palette.dart';

/// DRM protection applied to a channel stream.
enum ChannelDrm { none, widevine, clearkey }

ChannelDrm channelDrmFromString(String? value) {
  final v = (value ?? 'none').trim().toLowerCase().replaceAll(RegExp(r'[-_\s]'), '');
  return switch (v) {
    'widevine' || 'widevinel1' || 'widevinel3' || 'playready' => ChannelDrm.widevine,
    'clearkey' => ChannelDrm.clearkey,
    _ => ChannelDrm.none,
  };
}

/// What is currently loaded into the player (matches JamboPlus [PlaybackSource]).
class PlaybackSource {
  final String title;
  final String subtitle;
  final List<Color> gradient;
  final bool isChannel;
  final String? channelId;
  final String? imageUrl;
  final String url;
  final ChannelDrm drm;
  final String clearKey;
  final String licenseUrl;
  final Map<String, String> headers;
  final String playerEngine;

  const PlaybackSource({
    required this.title,
    required this.subtitle,
    required this.gradient,
    required this.isChannel,
    this.channelId,
    this.imageUrl,
    this.url = '',
    this.drm = ChannelDrm.none,
    this.clearKey = '',
    this.licenseUrl = '',
    this.headers = const {},
    this.playerEngine = 'exoplayer',
  });

  PlaybackSource copyWith({
    String? title,
    String? subtitle,
    List<Color>? gradient,
    bool? isChannel,
    String? channelId,
    String? imageUrl,
    String? url,
    ChannelDrm? drm,
    String? clearKey,
    String? licenseUrl,
    Map<String, String>? headers,
    String? playerEngine,
  }) {
    return PlaybackSource(
      title: title ?? this.title,
      subtitle: subtitle ?? this.subtitle,
      gradient: gradient ?? this.gradient,
      isChannel: isChannel ?? this.isChannel,
      channelId: channelId ?? this.channelId,
      imageUrl: imageUrl ?? this.imageUrl,
      url: url ?? this.url,
      drm: drm ?? this.drm,
      clearKey: clearKey ?? this.clearKey,
      licenseUrl: licenseUrl ?? this.licenseUrl,
      headers: headers ?? this.headers,
      playerEngine: playerEngine ?? this.playerEngine,
    );
  }

  factory PlaybackSource.fromChannel(
    Channel c, {
    ApiPlaybackSession? session,
    String playerEngine = 'exoplayer',
  }) {
    final rawUrl = (session != null && session.streamUrl.trim().isNotEmpty)
        ? session.streamUrl
        : c.streamUrl;
    final parsed = parseInlineHeaders(rawUrl);
    final cleanUrl = parsed.url;
    final fromApi = <String, String>{...parsed.inlineHeaders};

    var origin = c.origin.trim();
    var referer = c.referer.trim();
    var userAgent = c.userAgent.trim();

    if (origin.isNotEmpty) fromApi['Origin'] = origin;
    if (referer.isNotEmpty) fromApi['Referer'] = referer;
    if (userAgent.isNotEmpty) fromApi['User-Agent'] = userAgent;

    if (session != null && session.playbackHeaders.isNotEmpty) {
      fromApi.addAll(session.playbackHeaders);
    }

    final rawLicenseUrl = (session != null && session.licenseUrl.trim().isNotEmpty)
        ? session.licenseUrl.trim()
        : c.licenseUrl.trim();
    if (rawLicenseUrl.startsWith('{')) {
      try {
        final decoded = jsonDecode(rawLicenseUrl);
        if (decoded is Map) {
          fromApi.putIfAbsent(
            'Referer',
            () => decoded['ref']?.toString() ?? decoded['referer']?.toString() ?? '',
          );
          fromApi.putIfAbsent(
            'Origin',
            () => decoded['orig']?.toString() ?? decoded['origin']?.toString() ?? '',
          );
          fromApi.putIfAbsent(
            'User-Agent',
            () => decoded['ua']?.toString() ?? decoded['userAgent']?.toString() ?? '',
          );
          fromApi.removeWhere((_, v) => v.trim().isEmpty);
        }
      } catch (_) {}
    }

    final drmStr = (session != null && session.drm.trim().isNotEmpty)
        ? session.drm
        : c.drm;
    final clearKey = (session != null && session.clearKeyKidKey.trim().isNotEmpty)
        ? session.clearKeyKidKey.trim()
        : c.clearKeyKidKey.trim();

    return PlaybackSource(
      title: c.name,
      subtitle: c.cat,
      gradient: const [BrandPalette.bgMid, BrandPalette.accent],
      isChannel: true,
      channelId: c.id.toString(),
      imageUrl: c.img,
      url: cleanUrl,
      drm: channelDrmFromString(drmStr),
      clearKey: clearKey,
      licenseUrl: rawLicenseUrl.startsWith('{') ? '' : rawLicenseUrl,
      headers: mergePlaybackHeaders(cleanUrl, fromApi.isEmpty ? null : fromApi),
      playerEngine: playerEngine.trim().toLowerCase(),
    );
  }
}

/// Resolves gateway/embed URLs (page warm + API + DRM) matching JamboPlus.
Future<PlaybackSource> preparePlaybackSource(PlaybackSource source) async {
  if (source.playerEngine == 'webview') return source;
  if (!EmbedApiResolver.isGatewayUrl(source.url)) return source;
  final resolved = await EmbedApiResolver.resolve(source.url);
  if (resolved == null) return source;
  final merged = <String, String>{
    ...source.headers,
    ...resolved.headers,
  };
  final drm = resolved.clearKey.isNotEmpty
      ? ChannelDrm.clearkey
      : (resolved.licenseUrl.isNotEmpty ? ChannelDrm.widevine : source.drm);
  return source.copyWith(
    url: resolved.streamUrl,
    licenseUrl:
        resolved.licenseUrl.isNotEmpty ? resolved.licenseUrl : source.licenseUrl,
    drm: drm,
    clearKey: resolved.clearKey.isNotEmpty ? resolved.clearKey : source.clearKey,
    headers: mergePlaybackHeaders(resolved.streamUrl, merged),
  );
}

bool shouldUseNativeStreamPlayer(
  PlaybackSource source, {
  required bool isAndroid,
}) {
  if (!isAndroid ||
      source.url.trim().isEmpty ||
      source.playerEngine == 'webview' ||
      isGatewayPlaybackUrl(source.url)) {
    return false;
  }
  final lowerUrl = source.url.toLowerCase();
  return source.playerEngine == 'exoplayer' ||
      lowerUrl.contains('.m3u8') ||
      lowerUrl.contains('.mpd') ||
      lowerUrl.contains('.mp4') ||
      lowerUrl.contains('.ts');
}
