import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/sync/device_mention.dart';
import 'package:nova_mobile/sync/space_task_runner.dart';
import 'package:nova_mobile/sync/space_tasks.dart';
import 'package:nova_mobile/sync/work_log.dart';

// "@设备名 …" in the phone's chat: parsed like the desktop
// (runtime/src/personal-agent/device-mention.ts) and handed to that device.

const List<DelegateTarget> _targets = [
  (device: 'd-mac', name: 'MacBook', kind: 'desktop'),
  (device: 'd-mac-pro', name: 'MacBook Pro', kind: 'desktop'),
  (device: 'd-pad', name: 'iPad', kind: 'phone'),
];

void main() {
  test('a message that opens with @device names that device', () {
    final a = parseDeviceMention('@MacBook 跑一下测试', _targets)!;
    expect((a.target.device, a.goal), ('d-mac', '跑一下测试'));
    final b = parseDeviceMention('  ＠macbook pro，整理下载目录', _targets)!;
    expect((b.target.device, b.goal), ('d-mac-pro', '整理下载目录'));
    expect(parseDeviceMention('帮 @MacBook 跑测试', _targets), isNull);
    expect(parseDeviceMention('@MacBookAir 跑测试', _targets), isNull);
    expect(parseDeviceMention('@MacBook', _targets), isNull);
    expect(parseDeviceMention('@MacBook 跑测试', const []), isNull);
  });

  test('the dropdown offers devices by the typed prefix', () {
    expect(mentionCandidates('@', _targets), hasLength(3));
    expect(mentionCandidates('@mac', _targets).map((t) => t.name), [
      'MacBook',
      'MacBook Pro',
    ]);
    expect(mentionCandidates('hi @mac', _targets), isEmpty);
    // "MacBook " may still go on to "MacBook Pro".
    expect(mentionCandidates('@MacBook ', _targets).map((t) => t.name), [
      'MacBook Pro',
    ]);
    expect(mentionCandidates('@MacBook Pro ', _targets), isEmpty);
  });

  test('the goal carries recent conversation and stays within limits', () {
    expect(mentionGoal('跑测试', const []), '跑测试');
    final goal = mentionGoal('把刚才那个改好', const [
      (role: 'user', text: 'login 页报错'),
      (role: 'assistant', text: '是空指针'),
    ]);
    expect(goal, startsWith('把刚才那个改好\n\n对话背景'));
    expect(goal, endsWith('用户：login 页报错\n助手：是空指针'));
    final long = mentionGoal('fix it', [
      for (var i = 0; i < 6; i++) (role: 'user', text: 'x' * 2000),
    ]);
    expect(long.length, lessThanOrEqualTo(4000));
  });

  test(
    'handOffMention writes the exchange and creates the task there',
    () async {
      final model = WorkModel('phone');
      final tasks = SpaceTasks()..bind(model);
      final source = SpaceDelegateSource(
        tasks: tasks,
        targets: () => _targets,
        conversation: () => 'other',
      );
      final store = ConversationStore(_Memory());
      await store.open();
      final chat = await store.create();
      await store.append(chat, {'role': 'user', 'content': 'login 页报错'});

      expect(await source.handOffMention(store, chat, '随便聊聊'), isFalse);
      expect(
        await source.handOffMention(store, chat, '@MacBook Pro 把它修好'),
        isTrue,
      );
      final op = (model.state['unsent'] as List).single as Map;
      expect(op['executor'], 'd-mac-pro');
      final spec = op['spec'] as Map;
      expect(spec['conversation'], chat, reason: 'the result comes back here');
      expect(spec['goal'], startsWith('把它修好\n\n对话背景'));
      expect(spec['goal'], contains('login 页报错'));
      final messages = store.conversation(chat)['messages'] as List;
      expect(messages[messages.length - 2]['content'], '@MacBook Pro 把它修好');
      expect(messages.last['role'], 'assistant');
      expect(messages.last['content'], contains('已交给 MacBook Pro'));
    },
  );

  test('a device id wins over a display name that equals it', () async {
    final model = WorkModel('phone');
    final tasks = SpaceTasks()..bind(model);
    final source = SpaceDelegateSource(
      tasks: tasks,
      targets: () => const [
        (device: 'd-a', name: 'd-b', kind: 'desktop'),
        (device: 'd-b', name: 'Mac', kind: 'desktop'),
      ],
      conversation: () => 'c',
    );
    await source.execute(SpaceDelegateSource.name, {
      'goal': 'run it',
      'device': 'd-b',
    });
    expect(((model.state['unsent'] as List).single as Map)['executor'], 'd-b');
  });
}

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String data) async => value = data;
}
