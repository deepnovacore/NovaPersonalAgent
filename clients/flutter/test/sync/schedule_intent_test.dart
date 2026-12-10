import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/schedule_intent.dart';

void main() {
  test('only a clear true or false is an answer', () {
    expect(scheduleIntentFrom('{"schedule": true}'), isTrue);
    expect(scheduleIntentFrom('```json\n{"schedule":true}\n```'), isTrue);
    expect(scheduleIntentFrom('{"schedule": false}'), isFalse);
    expect(scheduleIntentFrom('{"schedule": "yes"}'), isNull);
    expect(scheduleIntentFrom('schedule'), isNull);
    expect(scheduleIntentFrom('{broken'), isNull);
  });

  test('the first words go to the model; a failure is asked once more, '
      'then left unknown', () async {
    List<Map<String, dynamic>>? asked;
    expect(
      await isScheduleRequest('每天 7:30 当我的英语老师', (messages) async {
        asked = messages;
        return '{"schedule": true}';
      }),
      isTrue,
    );
    expect(asked!.last, {'role': 'user', 'content': '每天 7:30 当我的英语老师'});
    var tries = 0;
    expect(
      await isScheduleRequest('每天 7:30 当我的英语老师', (_) async {
        if (++tries == 1) throw StateError('timeout');
        return '{"schedule": true}';
      }),
      isTrue,
    );
    expect(tries, 2);
    tries = 0;
    expect(
      await isScheduleRequest('总结昨天下午 3 点的会', (_) async {
        tries++;
        throw StateError('x');
      }),
      isNull,
    );
    expect(tries, 2);
    expect(
      await isScheduleRequest('总结昨天下午 3 点的会', (_) async {
        return '{"schedule": false}';
      }),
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
  });
}
