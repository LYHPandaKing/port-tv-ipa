import 'dart:async';
import 'dart:convert';
import 'dart:io';

/// Resolves a playable media URL from a playback page without a WebView.
///
/// tvOS has no WebKit, so the headless-WebView sniffing used on iOS/macOS
/// cannot run on Apple TV. This resolver reproduces the parts of that
/// behaviour that do not need a browser engine:
///
///  * fetch the playback page (and nested iframes) over HTTP with a
///    browser user-agent, cookies and referer chaining;
///  * look for `<video>` / `<source>` elements and direct media URLs
///    (.m3u8 / .mp4 / ...) in the HTML, JSON and inline scripts;
///  * decode the common player-config encodings (URL-encoding, base64,
///    MacCMS-style `player_aaaa` objects with an `encrypt` field);
///  * in legacy-parser mode, extract a media URL embedded in an iframe
///    URL's query parameters, mirroring the old JSBridge behaviour.
///
/// Pages that only reveal the media URL after executing complex
/// JavaScript (or passing an anti-bot challenge) will not resolve here;
/// those need the companion-resolver fallback.
class TvosHttpVideoResolver {
  TvosHttpVideoResolver({
    required this.userAgent,
    this.acceptLanguage = 'zh-CN,zh;q=0.9',
    this.maxDepth = 3,
    this.maxPages = 12,
    void Function(String message)? onLog,
  }) : _onLog = onLog;

  final String userAgent;
  final String acceptLanguage;
  final int maxDepth;
  final int maxPages;
  final void Function(String message)? _onLog;

  static const _mediaExtensions = [
    '.m3u8',
    '.mp4',
    '.mkv',
    '.webm',
    '.mov',
    '.flv',
    '.ts',
  ];

  static const _blockedHosts = [
    'googleads',
    'googlesyndication.com',
    'adtrafficquality',
    'prestrain.html',
    'prestrain%2ehtml',
    'doubleclick.net',
  ];

  final Map<String, Map<String, String>> _cookies = {};
  bool _cancelled = false;

  void cancel() => _cancelled = true;

  void _log(String message) => _onLog?.call(message);

  /// Returns the resolved media URL, or null when nothing was found.
  Future<String?> resolve(
    String pageUrl, {
    bool useLegacyParser = false,
    Duration timeout = const Duration(seconds: 25),
  }) async {
    _cancelled = false;
    final direct = _mediaUrlFromString(pageUrl);
    if (direct != null && _isMediaPath(Uri.parse(direct).path)) {
      return direct;
    }
    // Player wrapper pages (e.g. giriGiriLove's atom.php?url=<m3u8>)
    // carry the stream in a query parameter; no fetch needed.
    final pageUri = Uri.tryParse(pageUrl);
    if (pageUri != null) {
      for (final value in pageUri.queryParameters.values) {
        final candidate = _mediaUrlFromString(value);
        if (candidate != null &&
            _isMediaPath(Uri.parse(candidate).path) &&
            !_isBlocked(candidate)) {
          _log('tvOS resolver: media URL from page query: $candidate');
          return candidate;
        }
      }
    }
    final deadline = DateTime.now().add(timeout);
    final queue = <({Uri uri, String? referer, int depth})>[
      (uri: Uri.parse(pageUrl), referer: null, depth: 0),
    ];
    final visited = <String>{};
    var fetched = 0;

    while (queue.isNotEmpty && !_cancelled) {
      if (DateTime.now().isAfter(deadline) || fetched >= maxPages) break;
      final item = queue.removeAt(0);
      if (!visited.add(item.uri.toString())) continue;
      if (_isBlocked(item.uri.toString())) continue;

      _log('tvOS resolver: fetching ${item.uri}');
      final page = await _fetch(item.uri, referer: item.referer);
      fetched++;
      if (page == null) continue;

      // The page itself is a playlist.
      if (page.body.trimLeft().startsWith('#EXTM3U')) {
        return page.finalUri.toString();
      }

      final candidates = extractMediaCandidates(page.body, page.finalUri);
      if (candidates.isNotEmpty) {
        _log('tvOS resolver: found ${candidates.first}');
        return candidates.first;
      }

      if (item.depth >= maxDepth) continue;
      for (final redirect in extractRedirectUrls(page.body, page.finalUri)) {
        if (_isBlocked(redirect.toString())) continue;
        queue.insert(0, (
          uri: redirect,
          referer: page.finalUri.toString(),
          depth: item.depth + 1,
        ));
      }
      for (final script in extractScriptUrls(page.body, page.finalUri)) {
        if (_isBlocked(script.toString())) continue;
        queue.add((
          uri: script,
          referer: page.finalUri.toString(),
          depth: item.depth + 1,
        ));
      }
      for (final frame in extractFrameUrls(page.body, page.finalUri)) {
        if (_isBlocked(frame.toString())) continue;
        if (useLegacyParser) {
          final embedded = mediaUrlFromQuery(frame);
          if (embedded != null) {
            _log('tvOS resolver: legacy iframe media $embedded');
            return embedded;
          }
        }
        queue.add((
          uri: frame,
          referer: page.finalUri.toString(),
          depth: item.depth + 1,
        ));
      }
    }
    _log('tvOS resolver: no media URL found for $pageUrl');
    return null;
  }

  Future<({Uri finalUri, String body})?> _fetch(
    Uri uri, {
    String? referer,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = userAgent
      ..badCertificateCallback = (cert, host, port) => false;
    try {
      var current = uri;
      var currentReferer = referer;
      for (var redirect = 0; redirect <= 5; redirect++) {
        final request = await client.getUrl(current);
        request.followRedirects = false;
        request.headers.set(
          HttpHeaders.acceptHeader,
          'text/html,application/xhtml+xml,application/json,*/*;q=0.8',
        );
        request.headers.set(HttpHeaders.acceptLanguageHeader, acceptLanguage);
        if (currentReferer != null) {
          request.headers.set(HttpHeaders.refererHeader, currentReferer);
        }
        final cookie = _cookieHeader(current);
        if (cookie != null) {
          request.headers.set(HttpHeaders.cookieHeader, cookie);
        }
        final response = await request.close();
        _storeCookies(current, response.cookies);
        final location = response.headers.value(HttpHeaders.locationHeader);
        if (response.isRedirect && location != null) {
          await response.drain<void>();
          currentReferer = current.toString();
          current = current.resolve(location);
          continue;
        }
        if (response.statusCode < 200 || response.statusCode >= 400) {
          _log('tvOS resolver: HTTP ${response.statusCode} for $current');
          await response.drain<void>();
          return null;
        }
        final bytes = await response.fold<List<int>>(
          <int>[],
          (all, chunk) => all..addAll(chunk),
        );
        // Media URLs are ASCII; decoding leniently keeps them intact even
        // when the page uses a legacy charset we cannot decode exactly.
        final body = utf8.decode(bytes, allowMalformed: true);
        return (finalUri: current, body: body);
      }
      return null;
    } catch (e) {
      _log('tvOS resolver: fetch failed for $uri ($e)');
      return null;
    } finally {
      client.close(force: true);
    }
  }

  String? _cookieHeader(Uri uri) {
    final jar = _cookies[uri.host];
    if (jar == null || jar.isEmpty) return null;
    return jar.entries.map((e) => '${e.key}=${e.value}').join('; ');
  }

  void _storeCookies(Uri uri, List<Cookie> cookies) {
    if (cookies.isEmpty) return;
    final jar = _cookies.putIfAbsent(uri.host, () => {});
    for (final cookie in cookies) {
      jar[cookie.name] = cookie.value;
    }
  }

  bool _isBlocked(String url) {
    final lower = url.toLowerCase();
    return _blockedHosts.any(lower.contains);
  }

  bool _isMediaPath(String path) {
    final lower = path.toLowerCase();
    return _mediaExtensions.any(lower.endsWith);
  }

  /// Media URL embedded in a URL's query parameters (legacy parser mode).
  static String? mediaUrlFromQuery(Uri uri) {
    for (final value in uri.queryParameters.values) {
      final found = _mediaUrlFromString(value);
      if (found != null) return found;
    }
    return null;
  }

  static String? _mediaUrlFromString(String text) {
    final cleaned = _unescape(text);
    final match = RegExp(
      r'https?://[^\s"'
      "'"
      r'<>\\]+?\.(?:m3u8|mp4|mkv|webm|mov|flv)(?:\?[^\s"'
      "'"
      r'<>\\]*)?',
      caseSensitive: false,
    ).firstMatch(cleaned);
    return match?.group(0);
  }

  static String _unescape(String text) {
    return text
        .replaceAll(r'\/', '/')
        .replaceAll('&amp;', '&')
        .replaceAll(r'\u0026', '&')
        .replaceAll(r'\u003d', '=');
  }

  /// All plausible media URLs in [body], best first.
  static List<String> extractMediaCandidates(String body, Uri base) {
    final text = _expandEncodedStrings(_unescape(body));
    final scored = <String, int>{};

    void add(String? raw, int score) {
      if (raw == null) return;
      var value = raw.trim();
      if (value.isEmpty || value.startsWith('blob:')) return;
      if (value.startsWith('//')) value = '${base.scheme}:$value';
      final resolved = base.resolve(value).toString();
      final lower = resolved.toLowerCase();
      if (_blockedHosts.any(lower.contains)) return;
      if (lower.contains('sample') || lower.contains('trailer')) {
        score -= 50;
      }
      if (lower.contains('.m3u8')) score += 30;
      final previous = scored[resolved];
      if (previous == null || score > previous) scored[resolved] = score;
    }

    // MacCMS-style player config: var player_aaaa = {"url": "...", ...}
    for (final match in RegExp(
      r'player_\w+\s*=\s*(\{.*?\})\s*;',
      dotAll: true,
    ).allMatches(text)) {
      try {
        final config = jsonDecode(match.group(1)!) as Map<String, dynamic>;
        var url = config['url']?.toString();
        final encrypt = config['encrypt'];
        if (url != null && encrypt != null && encrypt != 0) {
          if (encrypt == 1) {
            url = Uri.decodeComponent(url);
          } else if (encrypt == 2) {
            url = Uri.decodeComponent(
              utf8.decode(base64Decode(base64.normalize(url))),
            );
          }
        }
        add(url, 100);
      } catch (_) {
        // Not JSON after all; the generic scans below still apply.
      }
    }

    // <video src>, <source src>
    for (final match in RegExp(
      r'''<(?:video|source)\b[^>]*\bsrc\s*=\s*["']([^"']+)["']''',
      caseSensitive: false,
    ).allMatches(text)) {
      add(match.group(1), 90);
    }

    // JSON / JS object values that look like media URLs.
    for (final match in RegExp(
      r'''["'](?:url|file|source|src|playUrl|videoUrl|m3u8)["']\s*:\s*["']([^"']+)["']''',
      caseSensitive: false,
    ).allMatches(text)) {
      final value = match.group(1)!;
      if (_mediaExtensions.any(value.toLowerCase().contains)) {
        add(value, 80);
      }
    }

    // Any absolute media URL in the page.
    for (final match in RegExp(
      r'https?://[^\s"'
      "'"
      r'<>\\]+?\.(?:m3u8|mp4|mkv|webm|mov|flv)(?:\?[^\s"'
      "'"
      r'<>\\]*)?',
      caseSensitive: false,
    ).allMatches(text)) {
      add(match.group(0), 60);
    }

    // Protocol-relative and root-relative media URLs.
    for (final match in RegExp(
      r'''(?:["'(=])((?://|/)[^\s"'<>\\]+?\.(?:m3u8|mp4|mkv|webm|mov|flv)(?:\?[^\s"'<>\\]*)?)''',
      caseSensitive: false,
    ).allMatches(text)) {
      add(match.group(1), 50);
    }

    // Base64 blobs that decode to a media URL.
    for (final match in RegExp(r'[A-Za-z0-9+/=_-]{24,}').allMatches(text)) {
      final token = match.group(0)!;
      try {
        final decoded = utf8.decode(
          base64Decode(
            base64.normalize(token.replaceAll('-', '+').replaceAll('_', '/')),
          ),
          allowMalformed: false,
        );
        final found = _mediaUrlFromString(decoded);
        if (found != null) add(found, 70);
      } catch (_) {
        // Not base64 media; ignore.
      }
    }

    final entries = scored.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    return entries.map((e) => e.key).toList();
  }

  /// Iframe / frame URLs referenced by [body], resolved against [base].
  static List<Uri> extractFrameUrls(String body, Uri base) {
    final urls = <Uri>[];
    final seen = <String>{};
    for (final match in RegExp(
      r'''<(?:iframe|frame)\b[^>]*\b(?:src|data-src|data-url)\s*=\s*["']([^"']+)["']''',
      caseSensitive: false,
    ).allMatches(body)) {
      final raw = _unescape(match.group(1)!).trim();
      if (raw.isEmpty ||
          raw.startsWith('about:') ||
          raw.startsWith('javascript:') ||
          raw.startsWith('data:')) {
        continue;
      }
      final resolved = base.resolve(raw);
      if (seen.add(resolved.toString())) urls.add(resolved);
    }
    return urls;
  }

  /// Decodes common JS string encodings inline so the scans above can
  /// see through them: atob('...'), decodeURIComponent('...'),
  /// unescape('...') and simple 'a' + 'b' concatenation.
  static String _expandEncodedStrings(String text) {
    var expanded = text;
    for (final match in RegExp(
      r"""(?:atob|decodeURIComponent|decodeURI|unescape)\(\s*["']([^"']+)["']\s*\)""",
    ).allMatches(text)) {
      final raw = match.group(1)!;
      String? decoded;
      try {
        decoded = utf8.decode(base64Decode(base64.normalize(raw)));
      } catch (_) {
        try {
          decoded = Uri.decodeComponent(raw);
        } catch (_) {
          decoded = null;
        }
      }
      if (decoded != null) expanded += '\n$decoded';
    }
    // Join adjacent string literals: 'https://cdn/' + 'ep1.m3u8'
    final joined = expanded.replaceAllMapped(
      RegExp(r"""["']\s*\+\s*["']"""),
      (_) => '',
    );
    return '$expanded\n$joined';
  }

  /// Meta-refresh and JavaScript location redirects in [body].
  static List<Uri> extractRedirectUrls(String body, Uri base) {
    final urls = <Uri>[];
    final seen = <String>{};
    void add(String? raw) {
      if (raw == null) return;
      final value = _unescape(raw).trim();
      if (value.isEmpty ||
          value.startsWith('javascript:') ||
          value.startsWith('about:')) {
        return;
      }
      final resolved = base.resolve(value);
      if (seen.add(resolved.toString())) urls.add(resolved);
    }

    for (final match in RegExp(
      r"""<meta\b[^>]*http-equiv\s*=\s*["']refresh["'][^>]*content\s*=\s*["'][^"']*?url=([^"']+)["']""",
      caseSensitive: false,
    ).allMatches(body)) {
      add(match.group(1));
    }
    for (final match in RegExp(
      r"""(?:window\.)?location(?:\.href)?\s*=\s*["']([^"']+)["']"""
      r"""|location\.(?:replace|assign)\(\s*["']([^"']+)["']\s*\)""",
    ).allMatches(body)) {
      add(match.group(1) ?? match.group(2));
    }
    return urls;
  }

  /// External scripts that look like player/API code worth scanning.
  /// Generic libraries (jquery, analytics, ...) are skipped.
  static List<Uri> extractScriptUrls(String body, Uri base) {
    final urls = <Uri>[];
    final seen = <String>{};
    for (final match in RegExp(
      r"""<script\b[^>]*\bsrc\s*=\s*["']([^"']+)["']""",
      caseSensitive: false,
    ).allMatches(body)) {
      final raw = _unescape(match.group(1)!).trim();
      final lower = raw.toLowerCase();
      if (!lower.contains('player') &&
          !lower.contains('play') &&
          !lower.contains('video') &&
          !lower.contains('api')) {
        continue;
      }
      if (lower.contains('jquery') || lower.contains('analytics')) {
        continue;
      }
      final resolved = base.resolve(raw);
      if (seen.add(resolved.toString())) urls.add(resolved);
    }
    return urls;
  }
}
