import 'dart:async';

import 'package:flutter/material.dart';
import 'package:provider/provider.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/player/playback_helpers.dart';
import 'package:supasoka/player/playback_http_headers.dart';
import 'package:supasoka/player/stream_url_utils.dart';
import 'package:supasoka/screens/payment_screen.dart';
import 'package:supasoka/services/content_store.dart';
import 'package:supasoka/services/playback_service.dart';
import 'package:supasoka/services/player_playback_service.dart';
import 'package:supasoka/services/premium_recovery.dart';
import 'package:supasoka/services/subscription_store.dart';
import 'package:supasoka/widgets/supasoka_loader.dart';

Future<void> _applyUpdatePayload(BuildContext context, Map<String, dynamic>? payload) async {
  if (payload == null) return;
  final store = context.read<ContentStore>();
  await store.applyServerUpdatePayload(payload);
}

bool _sessionNeedsFreshPlaybackResolve(ApiPlaybackSession session) {
  // Direct CDN `tok_` URLs are fine when playbackHeaders (Referer/Origin) are present.
  return playbackSessionMissingSecrets(session);
}

Map<String, dynamic> _channelDataForSession(ApiPlaybackSession session, Channel? channel) {
  return {
    'streamUrl': session.streamUrl,
    'stream_url': session.streamUrl,
    'drmType': nativeDrmTypeForSession(session),
    'drm_type': nativeDrmTypeForSession(session),
    'licenseUrl': session.licenseUrl,
    'license_url': session.licenseUrl,
    'drmClearKey': session.clearKeyKidKey,
    'drm_clear_key': session.clearKeyKidKey,
    'clearKeyHex': session.clearKeyKidKey,
    'audioLanguage': session.audioLanguage,
    'audio_language': session.audioLanguage,
    if (channel?.audioLanguage != null) 'channelAudioLanguage': channel!.audioLanguage,
    'headers': mergePlaybackHeaders(session.streamUrl, session.playbackHeaders),
  };
}

void _showNoStream(BuildContext context, {bool transient = false}) {
  if (!context.mounted) return;
  ScaffoldMessenger.maybeOf(context)?.showSnackBar(
    SnackBar(
      content: Text(
        transient
            ? 'Imeshindwa kuunganisha na seva. Angalia intaneti kisha jaribu tena.'
            : 'This channel has no stream link yet.',
      ),
    ),
  );
}

Future<void> _openResolvedPlayback(
  BuildContext context,
  ApiPlaybackSession session, {
  Channel? channel,
}) async {
  final url = normalizeStreamUrl(session.streamUrl);
  if (url.isEmpty) {
    _showNoStream(context);
    return;
  }
  final cleaned = ApiPlaybackSession(
    streamUrl: url,
    drm: session.drm,
    clearKeyKidKey: session.clearKeyKidKey,
    licenseUrl: session.licenseUrl,
    free: session.free,
    audioLanguage: session.audioLanguage,
    playbackHeaders: session.playbackHeaders,
  );
  final resolved = sessionWithResolvedAudioLanguage(cleaned, channel);
  final channelData = _channelDataForSession(resolved, channel);
  final headers = mergePlaybackHeaders(resolved.streamUrl, resolved.playbackHeaders);
  if (headers.isNotEmpty) {
    channelData['headers'] = headers;
  }

  await PlayerPlaybackService.open(
    context: context,
    url: resolved.streamUrl,
    channelId: channel?.id,
    channelName: channel?.name,
    channelData: channelData,
    extractClearKey: clearKeyPayloadFromData,
    normalizeDrm: normalizedDrmType,
    extractToken: playbackTokenFromData,
    extractHeaders: playbackHeadersFromData,
    extractAudioLanguage: playbackAudioLanguageFromData,
  );
}

Future<void> _openQuickFromChannel(BuildContext context, Channel channel) async {
  await _openResolvedPlayback(context, apiSessionFromChannel(channel), channel: channel);
}

Future<void> _refreshPlaybackAfterQuickOpen(Channel channel) async {
  try {
    await resolveChannelPlayback(channel.id, bypassCache: true);
  } catch (_) {}
}

Future<bool> _tryPremiumRecoveryAndPlay(
  BuildContext context,
  Channel channel,
) async {
  // Always ask the server — paid orders may unlock via reconcile even when
  // local pending prefs were cleared (timeout / "Anza upya").
  final unlocked = await PremiumRecovery.ensurePremiumUnlocked();
  if (!unlocked) return false;
  invalidatePlaybackCache(channel.id);
  final retry = await resolveChannelPlayback(channel.id, bypassCache: true);
  if (!context.mounted) return true;
  if (retry.code == PlaybackResolveCode.ok && retry.session != null) {
    await _openResolvedPlayback(context, retry.session!, channel: channel);
    return true;
  }
  return false;
}

Future<void> _handlePremiumRequired(
  BuildContext context,
  Channel channel,
) async {
  invalidatePlaybackCache(channel.id);
  unawaited(SubscriptionStore.syncPremiumFromBackend());
  if (SubscriptionStore.isPremiumActiveLocal()) {
    final retry = await resolveChannelPlayback(channel.id, bypassCache: true);
    if (!context.mounted) return;
    if (retry.code == PlaybackResolveCode.ok && retry.session != null) {
      await _openResolvedPlayback(context, retry.session!, channel: channel);
      return;
    }
  }
  if (await _tryPremiumRecoveryAndPlay(context, channel)) return;
  if (!context.mounted) return;
  await Navigator.of(context).push<void>(
    MaterialPageRoute<void>(builder: (_) => const PaymentScreen()),
  );
}

Future<void> _handlePlaybackResolve(
  BuildContext context,
  Channel channel,
  PlaybackResolveResult resolved,
) async {
  switch (resolved.code) {
    case PlaybackResolveCode.updateRequired:
      await _applyUpdatePayload(context, resolved.updatePayload);
      return;
    case PlaybackResolveCode.premiumRequired:
      await _handlePremiumRequired(context, channel);
      return;
    case PlaybackResolveCode.unavailable:
      final retry = await resolveChannelPlayback(channel.id, bypassCache: true);
      if (!context.mounted) return;
      if (retry.code == PlaybackResolveCode.ok && retry.session != null) {
        await _openResolvedPlayback(context, retry.session!, channel: channel);
        return;
      }
      if (channel.free &&
          normalizeStreamUrl(channel.streamUrl).isNotEmpty &&
          !channelRequiresPlaybackResolve(channel)) {
        await _openQuickFromChannel(context, channel);
        return;
      }
      _showNoStream(context, transient: retry.transient || resolved.transient);
      return;
    case PlaybackResolveCode.ok:
      await _openResolvedPlayback(context, resolved.session!, channel: channel);
  }
}

/// Resolves stream from server (build + premium checks) before opening the player.
Future<void> openChannelPlayback(BuildContext context, int channelId) async {
  final store = context.read<ContentStore>();
  if (store.updateRequired) return;

  final ch = store.channelById(channelId);
  if (ch == null) return;
  await openChannelPlaybackForChannel(context, ch);
}

/// Resolve over the network, but only show the splash loader if it is actually
/// slow (>350 ms) — so a tap never looks like the app is "thinking" in silence.
Future<PlaybackResolveResult> _resolveWithFeedback(
  int channelId, {
  required bool bypassCache,
}) async {
  PlaybackResolveResult? result;
  await AppLoader.run(
    () async {
      result = await resolveChannelPlayback(channelId, bypassCache: bypassCache);
    },
    minimum: Duration.zero,
    showAfter: const Duration(milliseconds: 350),
    maxWait: const Duration(seconds: 25),
  );
  return result ?? PlaybackResolveResult.unavailable(transient: true);
}

/// Ignores accidental double taps while a channel is already being opened.
bool _channelOpenInFlight = false;
const _openGuardMinHold = Duration(milliseconds: 800);

/// One-tap open. Plays immediately whenever a verified session is already known
/// (the catalog warms these in the background); the network is only awaited when
/// there is genuinely nothing to play yet. Paid channels still go through the
/// server premium gate: `/playback` rejects non-subscribers.
Future<void> openChannelPlaybackForChannel(BuildContext context, Channel channel) async {
  final store = context.read<ContentStore>();
  if (store.updateRequired) return;
  if (_channelOpenInFlight) return;

  _channelOpenInFlight = true;
  final started = DateTime.now();
  try {
    await _openChannelNow(context, channel);
  } finally {
    final held = DateTime.now().difference(started);
    if (held >= _openGuardMinHold) {
      _channelOpenInFlight = false;
    } else {
      Timer(_openGuardMinHold - held, () => _channelOpenInFlight = false);
    }
  }
}

Future<void> _openChannelNow(BuildContext context, Channel channel) async {
  final needsSecrets = channelRequiresPlaybackResolve(channel);

  // Paid channels: gate on premium.
  if (!channel.free) {
    if (SubscriptionStore.isPremiumActiveLocal()) {
      // Expiry is judged on the server clock locally; re-confirm without blocking the tap.
      unawaited(SubscriptionStore.syncPremiumFromBackend());
    } else {
      // Not premium as far as this phone knows — ask the server before sending the
      // viewer to the pay screen (they may have just paid / paid elsewhere).
      var confirmed = false;
      await AppLoader.run(
        () async {
          confirmed = await SubscriptionStore.syncAndCheckPremiumActive();
        },
        minimum: Duration.zero,
        showAfter: const Duration(milliseconds: 350),
        maxWait: const Duration(seconds: 25),
      );
      if (!context.mounted) return;
      if (!confirmed) {
        await _handlePremiumRequired(context, channel);
        return;
      }
    }
  }

  // Instant path: a recently resolved session is already in memory.
  final cached = peekCachedPlayback(channel.id);
  if (cached != null &&
      normalizeStreamUrl(cached.streamUrl).isNotEmpty &&
      (!needsSecrets || !_sessionNeedsFreshPlaybackResolve(cached))) {
    await _openResolvedPlayback(context, cached, channel: channel);
    // Revalidate (token / premium) in the background for next time.
    unawaited(resolveChannelPlayback(channel.id, bypassCache: !channel.free));
    return;
  }

  // Paid or DRM channels must use the playback API — the public list strips
  // ClearKey / license URLs and never carries paid stream links.
  if (!channel.free || needsSecrets) {
    final resolved = await _resolveWithFeedback(channel.id, bypassCache: true);
    if (!context.mounted) return;
    await _handlePlaybackResolve(context, channel, resolved);
    return;
  }

  // Free, non-DRM: the list URL plays right now; refresh the session behind it.
  final listUrl = normalizeStreamUrl(channel.streamUrl);
  if (listUrl.isNotEmpty) {
    await _openQuickFromChannel(context, channel);
    unawaited(_refreshPlaybackAfterQuickOpen(channel));
    return;
  }

  final resolved = await _resolveWithFeedback(channel.id, bypassCache: false);
  if (!context.mounted) return;
  await _handlePlaybackResolve(context, channel, resolved);
}
