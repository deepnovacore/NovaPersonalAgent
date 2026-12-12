import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/persona/user_name.dart';
import 'package:nova_mobile/space/space_identity.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('a name the user gives', () {
    for (final (message, name) in [
      ('我叫小雨', '小雨'),
      ('你好，我叫林小雨。', '林小雨'),
      ('以后叫我小王吧', '小王'),
      ('叫我阿雨就好', '阿雨'),
      ('我的名字是欧阳娜娜', '欧阳娜娜'),
      ('call me alex', 'Alex'),
      ('call me Alex please', 'Alex'),
      ('Hi, my name is Robin.', 'Robin'),
    ]) {
      test('$message → $name', () => expect(userNameFrom(message), name));
    }
  });

  group('not a name', () {
    for (final message in [
      '我叫了外卖',
      '我叫林小雨今天很累',
      '别叫我宝宝',
      '你叫我干嘛',
      '我是学生',
      '我是小雨', // only right after the name question
      '你的名字是 NearSide 吗',
      "don't call me Bob",
      'Please call me when you arrive',
      'call me tomorrow morning',
      '她叫我小王',
      '我妈叫我小宝',
      'call me later',
      'I am tired',
      '',
    ]) {
      test(message, () => expect(userNameFrom(message), isNull));
    }
  });

  test('a bare 我是 / I am answers the name question only', () {
    expect(userNameFrom('我是小雨', askedName: true), '小雨');
    expect(userNameFrom('嗯，我是小雨', askedName: true), '小雨');
    expect(userNameFrom("I'm Sam", askedName: true), 'Sam');
    expect(userNameFrom('我是来问天气的', askedName: true), isNull);
    expect(userNameFrom('我是程序员', askedName: true), isNull);
    expect(userNameFrom("I'm not sure", askedName: true), isNull);
  });

  test('only a question about the name counts as asking', () {
    expect(askedForUserName('嗨，我是 NearSide。怎么称呼你？'), isTrue);
    expect(askedForUserName("What's your name?"), isTrue);
    expect(askedForUserName('I already know your name.'), isFalse);
    expect(askedForUserName('你的名字真好听'), isFalse);
  });

  test('the tab shows a short name only', () {
    expect(tabUserName('小雨'), '小雨');
    expect(tabUserName('欧阳娜娜'), '欧阳娜娜');
    expect(tabUserName('欧阳娜娜子'), isNull);
    expect(tabUserName('Robin'), 'Robin');
    expect(tabUserName('Alexander'), isNull);
    expect(tabUserName(''), isNull);
  });

  test('the store keeps the name and hands back the one it replaced', () async {
    SharedPreferences.setMockInitialValues({});
    final store = UserNameStore();
    await store.load();
    expect(store.name, isEmpty);
    expect(await store.set('小雨'), isEmpty);
    expect(await store.set('阿雨'), '小雨');
    final again = UserNameStore();
    await again.load();
    expect(again.name, '阿雨');
    await expectLater(store.set('<b>x</b>'), throwsArgumentError);
    expect(await store.set(''), '阿雨');
    expect(store.name, isEmpty);
  });

  SpaceRecord space(String id) => SpaceRecord(
    id: id,
    name: id,
    mode: SpaceMode.standalone,
    device: 'device-$id',
  );

  test('each Space keeps its own name', () async {
    SharedPreferences.setMockInitialValues({});
    debugResetIdentityMigration();
    final store = UserNameStore();
    await store.load(space: space('a'));
    await store.set('小雨');
    await store.load(space: space('b'));
    expect(store.name, isEmpty);
    await store.set('Sam');
    await store.load(space: space('a'));
    expect(store.name, '小雨');
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('$userNamePreferenceKey.space.b'), 'Sam');
    expect(preferences.getString(userNamePreferenceKey), isNull);
  });

  test(
    'the old shared name and portrait move into the first Space only',
    () async {
      SharedPreferences.setMockInitialValues({
        userNamePreferenceKey: '小雨',
        petAvatarPreferenceKey: '{"mode":"default"}',
      });
      debugResetIdentityMigration();
      final store = UserNameStore();
      await store.load(space: space('first'));
      expect(store.name, '小雨');
      await store.load(space: space('other'));
      expect(store.name, isEmpty);
      final preferences = await SharedPreferences.getInstance();
      expect(preferences.getString(userNamePreferenceKey), isNull);
      expect(preferences.getString(petAvatarPreferenceKey), isNull);
      expect(
        preferences.getString('$petAvatarPreferenceKey.space.first'),
        '{"mode":"default"}',
      );
      // Once only: a later launch never moves anything again.
      await preferences.setString(userNamePreferenceKey, '阿雨');
      debugResetIdentityMigration();
      await UserNameStore().load(space: space('other'));
      expect(preferences.getString(userNamePreferenceKey), '阿雨');
    },
  );

  test(
    'an experience Space opened first leaves them for a personal one',
    () async {
      SharedPreferences.setMockInitialValues({
        userNamePreferenceKey: '小雨',
        petAvatarPreferenceKey: '{"mode":"default"}',
      });
      debugResetIdentityMigration();
      const experience = SpaceRecord(
        id: 'trial',
        name: 'Trial',
        mode: SpaceMode.standalone,
        personaId: 'demo',
      );
      await UserNameStore().load(space: experience);
      final preferences = await SharedPreferences.getInstance();
      expect(
        preferences.getString('$petAvatarPreferenceKey.space.trial'),
        isNull,
      );
      expect(preferences.getString(petAvatarPreferenceKey), isNotNull);
      final store = UserNameStore();
      await store.load(space: space('mine'));
      expect(store.name, '小雨');
      expect(
        preferences.getString('$petAvatarPreferenceKey.space.mine'),
        '{"mode":"default"}',
      );
    },
  );

  test('the chat saves a name without asking', () async {
    final registry = ToolRegistry(
      snapshot: () => {},
      mutate: (_, {required operationId}) async => {},
      hasConflict: () => false,
      fetch: (_) async => {},
      automaticExecution: true,
      setUserName: (name) async => {'status': 'completed', 'name': name},
    );
    final tool = registry.definitions.singleWhere(
      (t) => t.name == 'profile.set_user_name',
    );
    expect(registry.needsApproval(tool, {'name': '小雨'}), isFalse);
    expect(
      (tool.wire['function'] as Map)['description'],
      contains('do not ask for confirmation'),
    );
  });

  test('the owner token takes the form of address, else 你', () {
    final card = <String, dynamic>{
      'title': '{user}要在周五前回复评审',
      'facts': [
        {'text': '用户反馈集中在登录'},
      ],
    };
    final named = addressUser(card, '小雨');
    expect(named['title'], '小雨要在周五前回复评审');
    expect(addressUser('{user}这周在收尾', ''), '你这周在收尾');
    expect(identical(addressUser(card['facts'], '小雨'), card['facts']), isTrue);
  });
}
