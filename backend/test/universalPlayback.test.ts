import assert from 'node:assert/strict';
import { describe, it } from 'node:test';

import { playbackHeadersForStreamUrl } from '../src/lib/cdnTokenHeaders.ts';
import { classifyStreamUrl } from '../src/lib/streamUrl.ts';
import {
  BROWSER_UA,
  capMpdVideoHeight,
  isBlockedGatewayBody,
  packageCandidates,
  presentResolvedMedia,
  playerPolicy,
  rewriteHlsForPhone,
  rewriteMpdForPhone,
  type ResolvedMedia,
} from '../src/lib/universalPlayback.ts';

const CDN_MPD = 'https://cdn.example/live/master.mpd';

function media(overrides: Partial<ResolvedMedia>): ResolvedMedia {
  return {
    streamUrl: CDN_MPD,
    drm: 'none',
    clearKey: '',
    licenseUrl: '',
    licenseHeaders: {},
    mediaHeaders: { 'User-Agent': BROWSER_UA, Referer: 'https://embed.example/' },
    rewrite: 'none',
    ...overrides,
  };
}

describe('package and url class', () => {
  it('uses only the Supasoka package id for gateway requests', () => {
    assert.deepEqual(packageCandidates(), ['com.ayubu.supasoka']);
    assert.equal(playerPolicy().appPackageHeader, 'com.ayubu.supasoka');
  });

  describe('CDN playback headers', () => {
    it('identifies plain HTTP media requests as Supasoka', () => {
      const headers = playbackHeadersForStreamUrl('http://stream.example/live/channel');
      assert.equal(headers['X-Requested-With'], 'com.ayubu.supasoka');
    });

    it('uses the shared mobile browser user-agent', () => {
      const payload = Buffer.from(JSON.stringify({ url: 'https://tv.example/' })).toString(
        'base64url',
      );
      const headers = playbackHeadersForStreamUrl(
        `https://cdn.example/tok_header.${payload}.signature/master.mpd`,
      );

      assert.equal(headers['User-Agent'], BROWSER_UA);
      assert.equal(
        BROWSER_UA,
        'Mozilla/5.0 (Linux; Android 14; Mobile) AppleWebKit/537.36 (KHTML, like Gecko) Chrome/130.0.6723.107 Mobile Safari/537.36',
      );
      assert.equal(headers.Referer, 'https://tv.example/');
      assert.equal(headers.Origin, 'https://tv.example');
    });
  });

  it('classifies the gateway shapes without treating a direct manifest as a gateway', () => {
    assert.equal(classifyStreamUrl('https://cdn.example/live/a.mpd'), 'direct');
    assert.equal(
      classifyStreamUrl('https://sokamax.live/embed.php?app=1&key=abc'),
      'embed-api',
    );
    assert.equal(
      classifyStreamUrl('https://nur.example/v2/player.php?channel=4'),
      'json-player',
    );
    assert.equal(classifyStreamUrl('https://bein.example/v4/stream.php?channel=1'), 'stream-php');
    assert.equal(isBlockedGatewayBody('<html>App Haijatambuliwa</html>'), true);
  });
});

describe('present to the installed app', () => {
  it('leaves a Widevine CDN manifest on the CDN and hides license secrets', () => {
    const presented = presentResolvedMedia({
      channelId: 7,
      apiOrigin: 'https://api.example',
      tokenized: false,
      baseHeaders: { 'User-Agent': 'ExoPlayer' },
      media: media({
        drm: 'widevine',
        licenseUrl: 'https://license.example/wv',
        licenseHeaders: { 'nv-authorizations': 'secret' },
        mediaHeaders: {
          'User-Agent': BROWSER_UA,
          Referer: 'https://embed.example/',
          'X-Requested-With': 'com.ayubu.supasoka',
          'nv-authorizations': 'secret',
        },
      }),
    });
    assert.equal(presented.streamUrl, CDN_MPD);
    assert.equal(presented.drm, 'widevine');
    assert.equal(presented.licenseRelay?.licenseUrl, 'https://license.example/wv');
    assert.equal(presented.licenseRelay?.headers['nv-authorizations'], 'secret');
    assert.equal(presented.playbackHeaders['nv-authorizations'], undefined);
    assert.equal(presented.playbackHeaders['X-Requested-With'], undefined);
    assert.equal(presented.playbackHeaders.Referer, 'https://embed.example/');
  });

  it('points ClearKey DASH at play.mpd and leaves tokenized URLs on the CDN', () => {
    const clear = presentResolvedMedia({
      channelId: 7,
      apiOrigin: 'https://api.example',
      tokenized: false,
      baseHeaders: { 'User-Agent': 'ExoPlayer' },
      media: media({ drm: 'clearkey', clearKey: 'aabb:ccdd' }),
    });
    assert.equal(clear.streamUrl, 'https://api.example/api/v1/public/channels/7/play.mpd?ck=1');
    assert.equal(clear.drm, 'clearkey');
    assert.equal(clear.clearKeyKidKey, 'aabb:ccdd');
    assert.equal(clear.licenseRelay, null);

    const token = presentResolvedMedia({
      channelId: 7,
      apiOrigin: 'https://api.example',
      tokenized: true,
      baseHeaders: { 'User-Agent': 'ExoPlayer' },
      media: media({
        streamUrl: 'https://cdn.example/tok_aa.bb.cc/master.mpd',
        drm: 'clearkey',
        clearKey: 'aabb:ccdd',
      }),
    });
    assert.equal(token.streamUrl, 'https://cdn.example/tok_aa.bb.cc/master.mpd');
  });
});

describe('manifest rewrite', () => {
  it('caps video height, injects ClearKey, and keeps segments on the CDN', () => {
    const mpd = [
      '<MPD>',
      '<Period>',
      '<AdaptationSet mimeType="video/mp4">',
      '<Representation id="360" height="360" bandwidth="800000"><BaseURL>360.m4s</BaseURL></Representation>',
      '<Representation id="1080" height="1080" bandwidth="5000000"><BaseURL>1080.m4s</BaseURL></Representation>',
      '</AdaptationSet>',
      '<AdaptationSet mimeType="audio/mp4">',
      '<Representation id="audio" bandwidth="128000"><BaseURL>audio.m4s</BaseURL></Representation>',
      '</AdaptationSet>',
      '<ContentProtection schemeIdUri="urn:uuid:edef8ba9-79d6-4ace-a3c8-27dcd51d21ed"/>',
      '</Period>',
      '</MPD>',
    ].join('');
    const rewritten = rewriteMpdForPhone(mpd, CDN_MPD, 'clearkey');
    assert.equal(rewritten.includes('height="1080"'), false);
    assert.equal(rewritten.includes('height="360"'), true);
    assert.equal(rewritten.includes('id="audio"'), true);
    assert.equal(rewritten.includes('urn:uuid:1077efec-c0b2-4d02-ace3-3c1e52e2fb4b'), true);
    assert.equal(rewritten.includes('edef8ba9-79d6-4ace-a3c8-27dcd51d21ed'), false);
    assert.equal(rewritten.includes('https://cdn.example/live/360.m4s'), true);
    assert.equal(rewritten.includes('/api/'), false);
  });

  it('does not blank a manifest whose only rung is above the cap', () => {
    const mpd =
      '<MPD><Period><AdaptationSet height="1080"><Representation height="1080" bandwidth="1"></Representation></AdaptationSet></Period></MPD>';
    const capped = capMpdVideoHeight(mpd, 720);
    assert.equal(capped.includes('Representation'), true);
  });

  it('absolutizes HLS URIs onto the CDN', () => {
    const playlist = [
      '#EXTM3U',
      '#EXT-X-MEDIA:URI="audio.m3u8"',
      'video/index.m3u8',
      'https://cdn.example/abs.ts',
    ].join('\n');
    const rewritten = rewriteHlsForPhone(playlist, 'https://cdn.example/live/master.m3u8');
    assert.equal(rewritten.includes('https://cdn.example/live/audio.m3u8'), true);
    assert.equal(rewritten.includes('https://cdn.example/live/video/index.m3u8'), true);
    assert.equal(rewritten.includes('https://cdn.example/abs.ts'), true);
    assert.equal(rewritten.includes('/api/'), false);
  });
});
