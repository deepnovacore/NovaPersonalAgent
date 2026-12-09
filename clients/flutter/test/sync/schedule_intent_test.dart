import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/schedule_intent.dart';

void main() {
  test('only a clear yes is a schedule', () {
    expect(scheduleIntentFrom('{"schedule": true}'), isTrue);
    expect(scheduleIntentFrom('```json\n{"schedule":true}\n```'), isTrue);
    expect(scheduleIntentFrom('{"schedule": false}'), isFalse);
    expect(scheduleIntentFrom('{"schedule": "yes"}'), isFalse);
    expect(scheduleIntentFrom('schedule'), isFalse);
    expect(scheduleIntentFrom('{broken'), isFalse);
  });

  test(
    'the first words go to the model; a failure keeps the task as it was',
    () async {
      List<Map<String, dynamic>>? asked;
      expect(
        await isScheduleRequest('每天 7:30 当我的英语老师', (messages) async {
          asked = messages;
          return '{"schedule": true}';
        }),
        isTrue,
      );
      expect(asked!.last, {'role': 'user', 'content': '每天 7:30 当我的英语老师'});
      expect(
        await isScheduleRequest(
          '总结昨天下午 3 点的会',
          (_) async => throw StateError('x'),
        ),
        isFalse,
      );
      var called = false;
      expect(
        await isScheduleRequest('  ', (_) async {
          called = true;
          return '{"schedule": true}';
        }),
        isFalse,
      );
      expect(called, isFalse);
    },
  );
}
