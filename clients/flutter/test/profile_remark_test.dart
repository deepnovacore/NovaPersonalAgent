import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/profile_remark.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  const input = (name: '阿简', style: '温和', profile: '在做 NearSide 的发布\n关注：骑行');

  test('a remark that invents a fact is dropped', () {
    expect(
      acceptProfileRemark('{"remark":"你忙着 NearSide 的发布，也爱骑行。"}', input.profile),
      '你忙着 NearSide 的发布，也爱骑行。',
    );
    expect(
      acceptProfileRemark('{"remark":"你上周骑了 120 公里。"}', input.profile),
      isNull,
    );
    expect(acceptProfileRemark('not json', input.profile), isNull);
    expect(
      acceptProfileRemark('{"remark":"x","extra":1}', input.profile),
      isNull,
    );
  });

  test('the prompt carries the persona style as tone-only context', () {
    expect(
      profileRemarkMessages(input).first['content'],
      contains('<user_role_setting>'),
    );
    expect(
      profileRemarkMessages((
        name: 'NearSide',
        style: '',
        profile: 'x',
      )).first['content'],
      isNot(contains('<user_role_setting>')),
    );
  });

  test(
    'the remark is cached per persona and profile and survives restart',
    () async {
      SharedPreferences.setMockInitialValues({});
      var calls = 0;
      Future<String> model(
        List<Map<String, dynamic>> messages,
        Future<void> cancelled,
      ) async {
        calls++;
        return '{"remark":"你在忙 NearSide 的发布。"}';
      }

      final remark = ProfileRemark(model: model);
      await remark.open();
      expect(remark.current(input), isNull);
      await remark.refresh(input);
      await remark.refresh(input);
      expect(calls, 1);
      expect(remark.current(input), '你在忙 NearSide 的发布。');
      expect(
        remark.current((name: '小满', style: '温和', profile: input.profile)),
        isNull,
      );
      remark.dispose();

      final reopened = ProfileRemark(model: model);
      await reopened.open();
      expect(reopened.current(input), '你在忙 NearSide 的发布。');
      reopened.dispose();
    },
  );

  test('a failure waits before trying the same input again', () async {
    SharedPreferences.setMockInitialValues({});
    var now = DateTime(2026, 11, 26), calls = 0;
    final remark = ProfileRemark(
      model: (messages, cancelled) async {
        calls++;
        throw StateError('no_model');
      },
      now: () => now,
    );
    await remark.refresh(input);
    await remark.refresh(input);
    expect(calls, 1);
    now = now.add(const Duration(minutes: 11));
    await remark.refresh(input);
    expect(calls, 2);
    remark.dispose();
  });
}
