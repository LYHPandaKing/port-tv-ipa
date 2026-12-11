import 'dart:convert';
import 'dart:io';

import 'package:kazumi/utils/http_headers.dart';
import 'package:kazumi/webview/captcha/captcha_webview_controller.dart';

/// tvOS captcha handling without a WebView.
///
/// Apple TV has no WebKit, so the page is fetched over HTTP instead.
/// Image captchas whose `<img>` is present in the initial HTML can be
/// surfaced to the user; flows that need JavaScript execution (auto
/// click, custom scripts, canvas capture) cannot run here and are
/// logged as unsupported rather than silently pretending to succeed.
class CaptchaWebviewTvosImpl extends CaptchaWebviewController<Object> {
  final String _userAgent = getRandomUA();
  String _pageHtml = '';
  String _cookieString = '';
  Uri? _pageUri;

  @override
  Future<void> init() async {
    initEventController.add(true);
  }

  Future<void> _fetch(String url) async {
    _pageUri = Uri.parse(url);
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 10)
      ..userAgent = _userAgent;
    try {
      final request = await client.getUrl(_pageUri!);
      request.headers.set(
        HttpHeaders.acceptLanguageHeader,
        getRandomAcceptedLanguage(),
      );
      final response = await request.close();
      _cookieString = response.cookies
          .map((c) => '${c.name}=${c.value}')
          .join('; ');
      final bytes = await response.fold<List<int>>(
        <int>[],
        (all, chunk) => all..addAll(chunk),
      );
      _pageHtml = utf8.decode(bytes, allowMalformed: true);
      logEventController.add(
        '[Captcha tvOS] Fetched $url (${response.statusCode})',
      );
    } catch (e) {
      logEventController.add('[Captcha tvOS] Fetch failed: $e');
      _pageHtml = '';
    } finally {
      client.close(force: true);
    }
  }

  @override
  Future<void> loadPage(
    String url,
    String captchaXpath, {
    String? inputXpath,
  }) async {
    await _fetch(url);
    // Best effort: find a captcha-looking image in the static HTML.
    final match = RegExp(
      r'''<img\b[^>]*(?:captcha|verify|code)[^>]*\bsrc\s*=\s*["']([^"']+)["']'''
      r'''|<img\b[^>]*\bsrc\s*=\s*["']([^"']*(?:captcha|verify)[^"']*)["']''',
      caseSensitive: false,
    ).firstMatch(_pageHtml);
    final src = match?.group(1) ?? match?.group(2);
    if (src != null && _pageUri != null) {
      captchaWasFound = true;
      captchaImageFoundController.add(_pageUri!.resolve(src).toString());
    } else {
      logEventController.add(
        '[Captcha tvOS] No static captcha image found; '
        'this site may need JavaScript to render it.',
      );
    }
  }

  @override
  Future<void> loadPageForButtonClick(String url, String buttonXpath) async {
    await _fetch(url);
    logEventController.add(
      '[Captcha tvOS] Auto-click verification needs a WebView and is '
      'not available on Apple TV.',
    );
  }

  @override
  Future<void> loadPageForCustomScript(String url, String script) async {
    await _fetch(url);
    logEventController.add(
      '[Captcha tvOS] Custom-script verification needs a WebView and is '
      'not available on Apple TV.',
    );
  }

  @override
  Future<void> submitCaptchaInteract(
    String captchaCode,
    String inputXpath,
    String buttonXpath,
  ) async {
    logEventController.add(
      '[Captcha tvOS] Captcha submission needs a WebView and is not '
      'available on Apple TV.',
    );
  }

  @override
  Future<String> getCookieString(String pageUrl) async => _cookieString;

  @override
  Future<String> getPageHtml() async => _pageHtml;

  @override
  Future<String> getUserAgent() async => _userAgent;

  @override
  Future<void> unloadPage() async {
    _pageHtml = '';
    captchaWasFound = false;
    buttonWasClicked = false;
  }

  @override
  void dispose() {
    captchaImageFoundController.close();
    captchaDisappearedController.close();
    initEventController.close();
    logEventController.close();
  }
}
