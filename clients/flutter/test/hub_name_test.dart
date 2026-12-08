import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/sync_server_page.dart';

void main() {
  const official = 'https://hub.example.test/beta/hub';

  test('the build’s server shows by name, whatever its path or slash', () {
    for (final url in [
      official,
      '$official/',
      'https://HUB.example.test/beta/hub',
      'https://hub.example.test/old/hub',
    ]) {
      expect(hubName(url, 'zh', official: official), '加密服务器', reason: url);
    }
    expect(hubName(official, 'en', official: official), 'Encrypted server');
  });

  test('a server of one’s own shows as typed', () {
    const own = 'https://relay.home.test/hub';
    expect(hubName(own, 'zh', official: official), own);
  });

  test('a build without a server names nothing as official', () {
    expect(hubName(official, 'zh', official: ''), official);
  });
}
