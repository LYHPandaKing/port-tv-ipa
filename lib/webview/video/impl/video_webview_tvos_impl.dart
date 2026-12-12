import 'package:kazumi/services/storage/storage.dart';
import 'package:kazumi/utils/http_headers.dart';
import 'package:kazumi/utils/media.dart';
import 'package:kazumi/webview/video/impl/tvos_http_video_resolver.dart';
import 'package:kazumi/webview/video/video_webview_controller.dart';
import 'package:kazumi_tvos_webview/kazumi_tvos_webview.dart';

/// tvOS video-source resolution.
///
/// tvOS has no public WebKit, but the system still ships it: the
/// kazumi_tvos_webview plugin loads it at runtime (the approach
/// sideloaded tvOS browsers use) and runs the same sniffing scripts
/// as iOS. When that is unavailable, resolution falls back to the
/// HTTP-only [TvosHttpVideoResolver].
class VideoWebviewTvosImpl extends VideoWebviewController<Object> {
  TvosHttpVideoResolver? _resolver;
  bool _disposed = false;

  @override
  Future<void> init() async {
    _resolver ??= TvosHttpVideoResolver(
      userAgent: getRandomUA(),
      acceptLanguage: getRandomAcceptedLanguage(),
      onLog: (message) {
        if (!_disposed) logEventController.add(message);
      },
    );
    initEventController.add(true);
  }

  @override
  Future<void> loadUrl(
    String url,
    bool useLegacyParser, {
    int offset = 0,
  }) async {
    await init();
    count = 0;
    this.offset = offset;
    isIframeLoaded = false;
    isVideoSourceLoaded = false;
    videoLoadingEventController.add(true);
    logEventController.add('tvOS resolver: resolving $url');

    // HTTP first: it is fast and cannot crash the process. The
    // runtime-loaded private WebKit is the fallback for pages that
    // only reveal the stream to a real browser engine.
    final resolved = await _resolver!.resolve(
      url,
      useLegacyParser: useLegacyParser,
    );
    if (_disposed) return;
    if (resolved != null) {
      isIframeLoaded = true;
      isVideoSourceLoaded = true;
      videoLoadingEventController.add(false);
      logEventController.add('Loading video source: $resolved');
      notifyVideoSourceResolved(resolved);
      return;
    }

    if (!GStorage.getSetting(SettingsKeys.tvUseNativeWebView)) {
      // The private WebKit currently crashes the process on some
      // pages; keep it opt-in (Settings > 界面 > 电视界面) until the
      // crash is understood. HTTP-only failure shows an error
      // instead of exiting to the home screen.
      videoLoadingEventController.add(false);
      logEventController.add(
        'tvOS resolver: HTTP found nothing and native WebKit '
        'sniffing is disabled in settings.',
      );
      return;
    }
    logEventController.add(
      'tvOS resolver: HTTP found nothing, trying native WebKit sniffing',
    );
    if (await _resolveWithNativeWebView(url, useLegacyParser)) return;
    if (_disposed) return;
    videoLoadingEventController.add(false);
    logEventController.add(
      'tvOS resolver: could not resolve a media URL from this page. '
      'The site may need JavaScript execution or an anti-bot check.',
    );
  }

  Future<bool> _resolveWithNativeWebView(
    String url,
    bool useLegacyParser,
  ) async {
    if (!await KazumiTvosWebView.isAvailable()) return false;
    final sniffed = await KazumiTvosWebView.resolve(
      url,
      useLegacyParser: useLegacyParser,
      userAgent: getRandomUA(),
    );
    if (_disposed || sniffed == null) return false;

    var mediaUrl = sniffed.url;
    if (sniffed.kind == 'iframe') {
      mediaUrl = decodeVideoSource(sniffed.url);
      if (mediaUrl == sniffed.url) return false;
    }
    isIframeLoaded = true;
    isVideoSourceLoaded = true;
    videoLoadingEventController.add(false);
    logEventController.add('Loading video source: $mediaUrl');
    await notifySniffedSource(
      mediaUrl,
      method: sniffed.method,
      body: sniffed.body,
    );
    return true;
  }

  @override
  Future<void> unloadPage() async {
    _resolver?.cancel();
  }

  @override
  Future<void> dispose() async {
    _disposed = true;
    _resolver?.cancel();
    _resolver = null;
    disposeEventControllers();
  }
}
