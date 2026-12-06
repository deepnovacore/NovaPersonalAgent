import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/endpoint.dart';

void main() {
  test('a hub address with a path prefix keeps it on every route', () {
    for (final base in [
      'https://hub.example.invalid/space/hub',
      'https://hub.example.invalid/space/hub/',
      'https://hub.example.invalid/space/hub//',
    ]) {
      expect(
        underBase(Uri.parse(base), '/v1/chain?space=s&after=0').toString(),
        'https://hub.example.invalid/space/hub/v1/chain?space=s&after=0',
      );
      expect(
        underBase(Uri.parse(base), 'v1/live').toString(),
        'https://hub.example.invalid/space/hub/v1/live',
      );
    }
    expect(
      underBase(
        Uri.parse('https://hub.example.invalid'),
        '/v1/live',
      ).toString(),
      'https://hub.example.invalid/v1/live',
    );
  });
}
