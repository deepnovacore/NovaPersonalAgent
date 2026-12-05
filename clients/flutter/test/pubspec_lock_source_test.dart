// The lockfile must name pub.dev: a `pub get` under a mirror
// (PUB_HOSTED_URL) rewrites every source and must not be committed.
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

void main() {
  test('pubspec.lock resolves every hosted package from pub.dev', () {
    final hosts = RegExp(r'url: "?([^"\s]+)"?')
        .allMatches(File('pubspec.lock').readAsStringSync())
        .map((m) => m[1])
        .toSet();
    expect(hosts, {'https://pub.dev'});
  });
}
