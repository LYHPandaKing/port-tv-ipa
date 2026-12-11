import 'package:flutter/material.dart';
import 'package:kazumi/bean/dialog/dialog_helper.dart';
import 'package:kazumi/services/logging/logger.dart';
import 'package:url_launcher/url_launcher.dart';

/// An external player app on Apple TV that accepts a stream URL
/// through its public URL scheme.
///
/// Note: none of these schemes can carry HTTP headers, so streams
/// that require a specific Referer/User-Agent may fail externally
/// even though they play in Kazumi's built-in player. Danmaku is
/// also only available in the built-in player.
class TvosExternalPlayer {
  const TvosExternalPlayer({
    required this.id,
    required this.name,
    required this.probeScheme,
    required this.buildUrl,
  });

  final String id;
  final String name;

  /// Scheme probed with canLaunchUrl; must also be listed in
  /// LSApplicationQueriesSchemes in the tvOS Info.plist.
  final String probeScheme;
  final Uri Function(String mediaUrl, String? title) buildUrl;

  Future<bool> get isInstalled =>
      canLaunchUrl(Uri(scheme: probeScheme, host: 'x-callback-url'));

  Future<bool> launch(String mediaUrl, {String? title}) => launchUrl(
    buildUrl(mediaUrl, title),
    mode: LaunchMode.externalApplication,
  );
}

String _encode(String value) => Uri.encodeComponent(value);

final tvosExternalPlayers = <TvosExternalPlayer>[
  TvosExternalPlayer(
    id: 'infuse',
    name: 'Infuse',
    probeScheme: 'infuse',
    buildUrl: (mediaUrl, title) => Uri.parse(
      'infuse://x-callback-url/play?url=${_encode(mediaUrl)}'
      '${title == null ? '' : '&filename=${_encode(title)}'}',
    ),
  ),
  TvosExternalPlayer(
    id: 'vlc',
    name: 'VLC',
    probeScheme: 'vlc-x-callback',
    buildUrl: (mediaUrl, title) => Uri.parse(
      'vlc-x-callback://x-callback-url/stream?url=${_encode(mediaUrl)}',
    ),
  ),
  TvosExternalPlayer(
    id: 'vidhub',
    name: 'VidHub',
    probeScheme: 'open-vidhub',
    // /open is the form verified to play on current tvOS builds;
    // the newer /play is documented but not yet honoured there.
    buildUrl: (mediaUrl, title) =>
        Uri.parse('open-vidhub://x-callback-url/open?url=${_encode(mediaUrl)}'),
  ),
];

Future<List<TvosExternalPlayer>> installedTvosExternalPlayers() async {
  final installed = <TvosExternalPlayer>[];
  for (final player in tvosExternalPlayers) {
    if (await player.isInstalled) installed.add(player);
  }
  return installed;
}

/// On tvOS, after a media URL is resolved, offer to hand playback to
/// an installed external player. Returns true when an external
/// player was launched (the caller should skip internal playback).
/// When no external player is installed, returns false immediately
/// without showing anything.
Future<bool> offerTvosExternalPlayback(String mediaUrl, {String? title}) async {
  if (!mediaUrl.startsWith('http')) return false;
  final installed = await installedTvosExternalPlayers();
  if (installed.isEmpty) return false;

  final choice = await KazumiDialog.show<String>(
    builder: (context) => AlertDialog(
      title: const Text('選擇播放器'),
      content: const Text(
        '用 Kazumi 內置播放器可以睇彈幕；'
        '跳去外部播放器就冇彈幕，部分需要 Referer 嘅來源亦可能播唔到。',
      ),
      actions: [
        TextButton(
          autofocus: true,
          onPressed: () => Navigator.of(context).pop('internal'),
          child: const Text('Kazumi 內置'),
        ),
        for (final player in installed)
          TextButton(
            onPressed: () => Navigator.of(context).pop(player.id),
            child: Text(player.name),
          ),
      ],
    ),
  );
  if (choice == null || choice == 'internal') return false;

  final player = installed.firstWhere((p) => p.id == choice);
  final launched = await player.launch(mediaUrl, title: title);
  KazumiLogger().i(
    'External player ${player.name} launch '
    '${launched ? 'succeeded' : 'failed'} for $mediaUrl',
  );
  return launched;
}
