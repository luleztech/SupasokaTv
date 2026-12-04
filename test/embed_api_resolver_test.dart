import 'package:flutter_test/flutter_test.dart';
import 'package:supasoka/player/embed_api_resolver.dart';
import 'package:supasoka/services/playback_service.dart';

void main() {
  test('detects sokamax embed.php?app=&key=', () {
    expect(
      EmbedApiResolver.isEmbedApiPlayer(
        'https://sokamax.live/embed.php?app=160&key=${'a' * 64}',
      ),
      isTrue,
    );
  });

  test('detects embed.php and player.php gateway paths', () {
    expect(
      EmbedApiResolver.isEmbedApiPlayer('https://sokamax.live/embed.php?app=160'),
      isTrue,
    );
    expect(
      EmbedApiResolver.isEmbedApiPlayer('https://example.com/player.php?id=1'),
      isTrue,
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
