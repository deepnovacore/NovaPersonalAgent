import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/background_owner.dart';

void main() {
  final now = DateTime.utc(2026, 12, 3, 12);
  SeenDevice ago(Duration d, [String? kind]) =>
      (at: now.subtract(d).millisecondsSinceEpoch, kind: kind);
  String? owner(
    Map<String, SeenDevice> seen,
    BackgroundWork work, {
    String preference = 'auto',
  }) => backgroundOwner(
    members: ['phone', 'mac', 'ipad'],
    seen: seen,
    preference: preference,
    now: now,
    work: work,
  );

  test('auto prefers a desktop seen recently', () {
    final seen = {
      'phone': ago(Duration.zero, 'phone'),
      'mac': ago(const Duration(minutes: 5), 'desktop'),
    };
    expect(owner(seen, BackgroundWork.extraction), 'mac');
    expect(owner(seen, BackgroundWork.all), 'mac');
  });

  test('a desktop that learns no memories never owns extraction', () {
    // Online to sync, but without memory models: the phone keeps extracting.
    final seen = {
      'phone': ago(Duration.zero, 'phone'),
      'mac': ago(const Duration(minutes: 1), 'desktop'),
    };
    String? pick(BackgroundWork work, {String preference = 'auto'}) =>
        backgroundOwner(
          members: ['phone', 'mac'],
          seen: seen,
          preference: preference,
          now: now,
          work: work,
          extractionOff: {'mac'},
        );
    expect(pick(BackgroundWork.extraction), 'phone');
    expect(pick(BackgroundWork.extraction, preference: 'mac'), 'phone');
    expect(pick(BackgroundWork.all), 'mac');
  });

  test('extraction moves after half an hour, the rest after two days', () {
    final away = {
      'phone': ago(Duration.zero, 'phone'),
      'mac': ago(const Duration(minutes: 31), 'desktop'),
    };
    expect(owner(away, BackgroundWork.extraction), 'phone');
    expect(owner(away, BackgroundWork.all), 'mac');
    final gone = {...away, 'mac': ago(const Duration(days: 3), 'desktop')};
    expect(owner(gone, BackgroundWork.all), 'phone');
  });

  test('a chosen device keeps the work while it is around', () {
    final seen = {
      'phone': ago(const Duration(minutes: 10), 'phone'),
      'mac': ago(Duration.zero, 'desktop'),
    };
    expect(
      owner(seen, BackgroundWork.extraction, preference: 'phone'),
      'phone',
    );
    final away = {...seen, 'phone': ago(const Duration(hours: 1), 'phone')};
    expect(owner(away, BackgroundWork.extraction, preference: 'phone'), 'mac');
    expect(owner(away, BackgroundWork.all, preference: 'phone'), 'phone');
  });

  test('phones agree on one owner; nobody seen means nobody', () {
    final seen = {
      'phone': ago(Duration.zero, 'phone'),
      'ipad': ago(const Duration(minutes: 3), 'phone'),
    };
    expect(owner(seen, BackgroundWork.extraction), 'ipad');
    expect(owner({}, BackgroundWork.all), isNull);
  });
}
