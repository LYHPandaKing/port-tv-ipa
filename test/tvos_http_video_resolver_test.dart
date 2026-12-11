import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/webview/video/impl/tvos_http_video_resolver.dart';

void main() {
  final base = Uri.parse('https://example.com/play/123.html');

  group('extractMediaCandidates', () {
    test('finds video/source elements first', () {
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        '<video><source src="/media/ep1.m3u8?token=abc"></video>'
        '<script>var x = "https://cdn.example.com/other.mp4";</script>',
        base,
      );
      expect(candidates.first, 'https://example.com/media/ep1.m3u8?token=abc');
    });

    test('decodes MacCMS player_aaaa with base64 encrypt', () {
      final encoded = base64Encode(
        utf8.encode(Uri.encodeComponent('https://cdn.example.com/ep1.m3u8')),
      );
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        'var player_aaaa = {"url":"$encoded","encrypt":2,"from":"test"};',
        base,
      );
      expect(candidates.first, 'https://cdn.example.com/ep1.m3u8');
    });

    test('decodes MacCMS player_aaaa with escape encrypt', () {
      final encoded = Uri.encodeComponent('https://cdn.example.com/ep2.m3u8');
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        'var player_aaaa = {"url":"$encoded","encrypt":1};',
        base,
      );
      expect(candidates.first, 'https://cdn.example.com/ep2.m3u8');
    });

    test('unescapes JSON-escaped media URLs', () {
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        r'{"url":"https:\/\/cdn.example.com\/ep3.m3u8?x=1\u0026y=2"}',
        base,
      );
      expect(candidates.first, 'https://cdn.example.com/ep3.m3u8?x=1&y=2');
    });

    test('finds base64-encoded media URLs', () {
      final encoded = base64Encode(
        utf8.encode('https://cdn.example.com/ep4.m3u8'),
      );
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        '<script>var u = "$encoded";</script>',
        base,
      );
      expect(candidates, contains('https://cdn.example.com/ep4.m3u8'));
    });

    test('ignores ad hosts and blob URLs', () {
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        '<video src="blob:https://example.com/123"></video>'
        '<script>var a="https://googleads.example.com/ad.m3u8";</script>',
        base,
      );
      expect(candidates, isEmpty);
    });
  });

  group('extractFrameUrls', () {
    test('resolves relative iframe URLs and skips placeholders', () {
      final frames = TvosHttpVideoResolver.extractFrameUrls(
        '<iframe src="/player/?id=1"></iframe>'
        '<iframe src="about:blank"></iframe>'
        '<iframe data-src="//player.example.com/embed/2"></iframe>',
        base,
      );
      expect(frames.map((u) => u.toString()), [
        'https://example.com/player/?id=1',
        'https://player.example.com/embed/2',
      ]);
    });
  });

  group('mediaUrlFromQuery', () {
    test('extracts media URL embedded in iframe query (legacy parser)', () {
      final uri = Uri.parse(
        'https://player.example.com/?url=${Uri.encodeComponent('https://cdn.example.com/ep5.m3u8')}',
      );
      expect(
        TvosHttpVideoResolver.mediaUrlFromQuery(uri),
        'https://cdn.example.com/ep5.m3u8',
      );
    });
  });

  group('standalone enhancements', () {
    test('decodes atob() media URLs', () {
      final encoded = base64Encode(
        utf8.encode('https://cdn.example.com/atob.m3u8'),
      );
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        "var u = atob('$encoded');",
        base,
      );
      expect(candidates.first, 'https://cdn.example.com/atob.m3u8');
    });

    test('joins concatenated string literals', () {
      final candidates = TvosHttpVideoResolver.extractMediaCandidates(
        "var u = 'https://cdn.example.com/' + 'ep.m3u8';",
        base,
      );
      expect(candidates.first, 'https://cdn.example.com/ep.m3u8');
    });

    test('extracts JS and meta-refresh redirects', () {
      expect(
        TvosHttpVideoResolver.extractRedirectUrls(
          "<script>window.location.href = '/player/2';</script>",
          base,
        ).map((u) => u.toString()),
        ['https://example.com/player/2'],
      );
      expect(
        TvosHttpVideoResolver.extractRedirectUrls(
          '<meta http-equiv="refresh" content="0;url=/next">',
          base,
        ).map((u) => u.toString()),
        ['https://example.com/next'],
      );
    });

    test('only queues player-like external scripts', () {
      expect(
        TvosHttpVideoResolver.extractScriptUrls(
          '<script src="/js/jquery.min.js"></script>'
          '<script src="/js/player.js"></script>',
          base,
        ).map((u) => u.toString()),
        ['https://example.com/js/player.js'],
      );
    });
  });
}
