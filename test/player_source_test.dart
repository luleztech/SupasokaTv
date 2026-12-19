import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:supasoka/data/app_data.dart';
import 'package:supasoka/models/playback_source.dart';
import 'package:supasoka/player/playback_http_headers.dart';
import 'package:supasoka/player/stream_url_classifier.dart';
import 'package:supasoka/screens/player/player_screen.dart';

void main() {
  group('channelDrmFromString', () {
    test('maps admin spellings', () {
      expect(channelDrmFromString('CLEARKEY'), ChannelDrm.clearkey);
      expect(channelDrmFromString('clear-key'), ChannelDrm.clearkey);
      expect(channelDrmFromString('clear_key'), ChannelDrm.clearkey);
      expect(channelDrmFromString('WIDEVINE_L3'), ChannelDrm.widevine);
      expect(channelDrmFromString('widevine'), ChannelDrm.widevine);
      expect(channelDrmFromString('NONE'), ChannelDrm.none);
      expect(channelDrmFromString(null), ChannelDrm.none);
    });
  });

  group('PlaybackSource', () {
    test('direct stream keeps url without gateway resolve', () async {
      const source = PlaybackSource(
        title: 'Test',
        subtitle: 'Sports',
        gradient: [Colors.black, Colors.green],
        isChannel: true,
        url: 'https://cdn.example.com/live/index.m3u8',
      );
      expect((await preparePlaybackSource(source)).url, source.url);
    });

    test('webview engine skips gateway resolve', () async {
      const source = PlaybackSource(
        title: 'Page',
        subtitle: 'Sports',
        gradient: [Colors.black, Colors.green],
        isChannel: true,
        url: 'https://example.com/embed.php?id=1',
        playerEngine: 'webview',
      );
      expect((await preparePlaybackSource(source)).url, source.url);
    });

    test('gateway page uses WebView despite the default exoplayer engine', () {
      const source = PlaybackSource(
        title: 'Gateway',
        subtitle: 'Sports',
        gradient: [Colors.black, Colors.green],
        isChannel: true,
        url: 'https://tv.example/player.php?id=1',
      );

      expect(shouldUseNativeStreamPlayer(source, isAndroid: true), isFalse);
    });

    test('direct HLS stream uses native player on Android', () {
      const source = PlaybackSource(
        title: 'Direct',
        subtitle: 'Sports',
        gradient: [Colors.black, Colors.green],
        isChannel: true,
        url: 'https://cdn.example/live/index.m3u8',
      );

      expect(shouldUseNativeStreamPlayer(source, isAndroid: true), isTrue);
      expect(shouldUseNativeStreamPlayer(source, isAndroid: false), isFalse);
    });

    test('fromChannel parses inline headers and DRM', () {
      const ch = Channel(
        id: 7,
        name: 'Azam One',
        cat: 'movies',
        img: 'https://img.example.com/1.png',
        free: true,
        viewers: '1k',
        streamUrl:
            'https://cdn.example.com/live/stream.mpd|Referer=https://ref.example.com/',
        drm: 'clearkey',
        clearKeyKidKey:
            '00112233445566778899aabbccddeeff:ffeeddccbbaa99887766554433221100',
      );
      final source = PlaybackSource.fromChannel(ch);
      expect(source.url, 'https://cdn.example.com/live/stream.mpd');
      expect(source.drm, ChannelDrm.clearkey);
      expect(source.headers['Referer'], 'https://ref.example.com/');
    });
  });

  test('gateway app identity cannot be overridden by API headers', () {
    final headers =
        mergePlaybackHeaders('https://gateway.example/embed.php?id=1', {
          'X-Requested-With': 'com.jamboplus',
          'x-package-id': 'com.washatv',
          'x-app-package': 'com.nurhd.tv',
          'X-Package-Name': 'com.jamboplus',
          'User-Agent': 'channel-agent',
        });

    expect(headers['X-Requested-With'], 'com.ayubu.supasoka');
    expect(headers['x-package-id'], 'com.ayubu.supasoka');
    expect(headers['x-app-package'], 'com.ayubu.supasoka');
    expect(headers['X-Package-Name'], 'com.ayubu.supasoka');
    expect(headers['User-Agent'], 'channel-agent');
  });

  test('plain HTTP media requests identify the Supasoka app', () {
    final headers = mergePlaybackHeaders('http://stream.example/live/channel', {
      'X-Requested-With': 'com.jamboplus',
      'x-package-id': 'com.washatv',
    });

    expect(headers['X-Requested-With'], 'com.ayubu.supasoka');
    expect(headers['x-package-id'], 'com.ayubu.supasoka');
  });

  test(
    'media requests omit transport-managed headers from defaults and API',
    () {
      final headers =
          mergePlaybackHeaders('https://cdn.example/live/index.m3u8', {
            'Connection': 'close',
            'keep-alive': 'timeout=5',
            'Transfer-Encoding': 'chunked',
            'Upgrade': 'h2c',
            'Authorization': 'token',
          });

      expect(
        headers.keys.map((key) => key.toLowerCase()),
        isNot(
          contains(
            anyOf(
              'connection',
              'keep-alive',
              'proxy-connection',
              'te',
              'trailer',
              'transfer-encoding',
              'upgrade',
            ),
          ),
        ),
      );
      expect(headers['Authorization'], 'token');
    },
  );

  test('WebView identity headers replace conflicting app markers', () {
    final headers = withSupasokaAppIdentity({
      'x-requested-with': 'com.jamboplus',
      'x-package-id': 'com.washatv',
      'Accept': '*/*',
    });

    expect(headers['Accept'], '*/*');
    expect(headers['X-Requested-With'], 'com.ayubu.supasoka');
    expect(headers['x-package-id'], 'com.ayubu.supasoka');
    expect(headers['x-app-package'], 'com.ayubu.supasoka');
    expect(headers['X-Package-Name'], 'com.ayubu.supasoka');
    expect(
      headers.keys.where((key) => key.toLowerCase() == 'x-requested-with'),
      ['X-Requested-With'],
    );
  });

  test('direct CDN media drops gateway page Referer and Origin', () {
    final headers =
        mergePlaybackHeaders('https://cdn.example/live/index.m3u8', {
          'Referer': 'https://nur.mpilalivetv.com/player.php?id=1',
          'Origin': 'https://sokamax.live',
        });

    expect(headers.containsKey('Referer'), isFalse);
    expect(headers.containsKey('Origin'), isFalse);
  });

  test('direct media keeps custom non-gateway Referer and Origin', () {
    final headers = mergePlaybackHeaders(
      'https://cdn.example/live/index.m3u8',
      {'Referer': 'https://tv.example/live/', 'Origin': 'https://tv.example'},
    );

    expect(headers['Referer'], 'https://tv.example/live/');
    expect(headers['Origin'], 'https://tv.example');
  });

  test('bare-IP IPTV media keeps configured gateway headers', () {
    final headers =
        mergePlaybackHeaders('http://192.0.2.10:8080/live/channel', {
          'Referer': 'https://nur.mpilalivetv.com/player.php?id=1',
          'Origin': 'https://sokamax.live',
        });

    expect(headers['Referer'], 'https://nur.mpilalivetv.com/player.php?id=1');
    expect(headers['Origin'], 'https://sokamax.live');
  });

  test('browser playback user-agent matches the shared player headers', () {
    expect(kBrowserPlaybackUserAgent, playbackChromeUserAgent);
  });

  testWidgets('player shows loading state before a source is ready', (
    tester,
  ) async {
    nowPlayingSource.value = null;
    await tester.pumpWidget(const MaterialApp(home: PlayerScreen()));

    expect(find.byType(CircularProgressIndicator), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    nowPlayingSource.value = null;
  });

  testWidgets('player keeps screen awake while open and releases on dispose', (
    tester,
  ) async {
    final calls = <bool>[];
    PlayerScreen.debugWakelockToggleOverride = (enabled) async {
      calls.add(enabled);
    };
    addTearDown(() {
      PlayerScreen.debugWakelockToggleOverride = null;
      nowPlayingSource.value = null;
    });

    nowPlayingSource.value = null;
    await tester.pumpWidget(const MaterialApp(home: PlayerScreen()));
    expect(calls, isNotEmpty);
    expect(calls.last, isTrue);

    final countBeforeResume = calls.length;
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(calls.length, greaterThan(countBeforeResume));
    expect(calls.last, isTrue);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    expect(calls.last, isFalse);
  });
}
