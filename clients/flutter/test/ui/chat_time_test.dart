import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/chat_time.dart';

void main() {
  // Local times: the labels follow this phone's timezone, whatever it is.
  final now = DateTime(2026, 12, 9, 21, 45);

  test('labels say only as much of the date as is needed', () {
    expect(chatTimeLabel(DateTime(2026, 12, 9, 18, 52), now, 'zh'), '18:52');
    expect(chatTimeLabel(DateTime(2026, 12, 9, 8, 5), now, 'zh'), '08:05');
    expect(chatTimeLabel(DateTime(2026, 12, 8, 21, 3), now, 'zh'), '昨天 21:03');
    expect(chatTimeLabel(DateTime(2026, 12, 7, 9, 10), now, 'zh'), '周一 09:10');
    expect(
      chatTimeLabel(DateTime(2026, 11, 8, 9, 10), now, 'zh'),
      '11月8日 周日 09:10',
    );
    expect(
      chatTimeLabel(DateTime(2025, 12, 8, 9, 10), now, 'zh'),
      '2025年12月8日 周一 09:10',
    );
    expect(
      chatTimeLabel(DateTime(2026, 12, 8, 21, 3), now, 'en'),
      'Yesterday 21:03',
    );
    expect(chatTimeLabel(DateTime(2026, 12, 7, 9, 10), now, 'en'), 'Mon 09:10');
    expect(
      chatTimeLabel(DateTime(2025, 12, 8, 9, 10), now, 'en'),
      'Mon, Dec 8, 2025 09:10',
    );
  });

  test(
    'a time line goes above the first message, a 10-minute gap and a new day',
    () {
      final at = DateTime(2026, 12, 9, 18, 52);
      expect(needsChatTime(null, at), isTrue);
      expect(needsChatTime(at, at.add(const Duration(minutes: 9))), isFalse);
      expect(needsChatTime(at, at.add(const Duration(minutes: 10))), isTrue);
      expect(
        needsChatTime(
          DateTime(2026, 12, 8, 23, 58),
          DateTime(2026, 12, 9, 0, 1),
        ),
        isTrue,
      );
    },
  );
}
