import 'package:flutter_test/flutter_test.dart';
import 'package:kazumi/services/player/tvos_external_players.dart';

void main() {
  const media = 'https://cdn.example.com/ep1.m3u8?token=a&b=c';

  test('builds encoded external player URLs', () {
    final byId = {for (final p in tvosExternalPlayers) p.id: p};
    expect(
      byId['infuse']!.buildUrl(media, 'Ep 1').toString(),
      'infuse://x-callback-url/play?url='
      'https%3A%2F%2Fcdn.example.com%2Fep1.m3u8%3Ftoken%3Da%26b%3Dc'
      '&filename=Ep%201',
    );
    expect(
      byId['vlc']!.buildUrl(media, null).toString(),
      startsWith('vlc-x-callback://x-callback-url/stream?url=https%3A'),
    );
    expect(
      byId['vidhub']!.buildUrl(media, null).toString(),
      startsWith('open-vidhub://x-callback-url/open?url=https%3A'),
    );
  });
}
