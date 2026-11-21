import 'package:flutter_test/flutter_test.dart';
import 'package:supasoka/player/embed_api_resolver.dart';
import 'package:supasoka/player/stream_url_utils.dart';

void main() {
  test('detects sokamax embed.php?app=&key=', () {
    expect(
      EmbedApiResolver.isEmbedApiPlayer(
        'https://sokamax.live/embed.php?app=160&key=${'a' * 64}',
      ),
      isTrue,
    );
  });

  test('rejects embed without key', () {
    expect(
      EmbedApiResolver.isEmbedApiPlayer('https://sokamax.live/embed.php?app=160'),
      isFalse,
    );
  });

  test('rejects direct mpd', () {
    expect(
      EmbedApiResolver.isEmbedApiPlayer(
        'https://cdn.example.com/live/stream.mpd?token=1',
      ),
      isFalse,
    );
  });

  test('paste noise still yields a playable embed link', () {
    final raw =
        'Watch here:\nhttps://sokamax.live/embed.php?app=160&key=${'b' * 64}\n';
    final url = normalizeStreamUrl(raw);
    expect(EmbedApiResolver.isEmbedApiPlayer(url), isTrue);
  });
}
