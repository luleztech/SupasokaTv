import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import { isEmbedApiPlayer, normalizeStreamUrl } from '../src/lib/streamUrl.ts';

describe('isEmbedApiPlayer', () => {
  it('detects sokamax embed.php?app=&key=', () => {
    assert.equal(
      isEmbedApiPlayer(`https://sokamax.live/embed.php?app=160&key=${'a'.repeat(64)}`),
      true,
    );
  });

  it('rejects embed without key', () => {
    assert.equal(isEmbedApiPlayer('https://sokamax.live/embed.php?app=160'), false);
  });

  it('rejects direct mpd', () => {
    assert.equal(
      isEmbedApiPlayer('https://cdn.example.com/live/stream.mpd?token=1'),
      false,
    );
  });

  it('accepts pasted links with noise', () => {
    const url = normalizeStreamUrl(
      `Watch:\nhttps://sokamax.live/embed.php?app=1&key=${'c'.repeat(64)}\n`,
    );
    assert.equal(isEmbedApiPlayer(url), true);
  });
});
