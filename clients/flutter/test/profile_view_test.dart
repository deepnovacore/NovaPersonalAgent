import 'dart:async';
import 'dart:convert';

import 'package:fake_async/fake_async.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/memory/local_memory_store.dart';
import 'package:nova_mobile/ui/pending_delete.dart';
import 'package:nova_mobile/ui/profile/profile_export.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';

Map<String, dynamic> _value() => {
  'available_evidence_ids': ['e1'],
  'entries': [
    {
      'key': 'about',
      'kind': 'profile',
      'text': 'NearSide 写的介绍',
      'evidence_ids': ['e1'],
    },
    {
      'key': 'work',
      'kind': 'profile',
      'text': 'ignored',
      'evidence_ids': ['e1'],
      'items': [
        {
          'id': 'w1',
          'title': '示例项目',
          'text': '整理接口',
          'refs': ['e1'],
          'added_at': '2026-11-01T00:00:00Z',
        },
        {
          'id': 'w2',
          'title': '周报',
          'text': '',
          'refs': ['e1'],
          'added_at': '2026-11-10T00:00:00Z',
        },
      ],
    },
    {
      'key': 'interests',
      'kind': 'profile',
      'text': 'ignored',
      'evidence_ids': ['e1'],
      'items': [
        for (var i = 0; i < 7; i++)
          {
            'id': 'i$i',
            'label': '兴趣$i',
            'detail': i == 0 ? '详细说明' : '',
            'refs': ['e1'],
            'added_at': '2026-11-0${i + 1}T00:00:00Z',
          },
      ],
    },
    {
      'key': 'keywords',
      'kind': 'profile',
      'text': 'ignored',
      'evidence_ids': ['e1'],
      'items': [
        for (final (i, text) in ['兴趣6', '接口', '规划', '写作', '跑步'].indexed)
          {
            'id': 'k$i',
            'text': text,
            'refs': ['e1'],
            'added_at': '2026-11-1${i}T00:00:00Z',
          },
      ],
    },
    {
      'key': 't1',
      'kind': 'timeline',
      'text': 'not a profile entry',
      'evidence_ids': ['e1'],
    },
  ],
};

LocalMemoryEntry _memory(String id, String kind, int day) => LocalMemoryEntry(
  id: id,
  kind: kind,
  text: '记忆$id',
  quote: '原话$id',
  createdAt: DateTime.utc(2026, 11, day),
);

void main() {
  test('a work line takes its colon from its own script', () {
    ProfileItem work(String title, String text) =>
        ProfileItem(section: 'work', title: title, text: text);
    expect(
      ProfileView.workLine(work('Payments', 'rewriting the API')),
      'Payments: rewriting the API',
    );
    expect(ProfileView.workLine(work('支付', '重构接口')), '支付：重构接口');
    expect(ProfileView.workLine(work('支付', '重构接口'), english: true), '支付: 重构接口');
  });

  group('local view', () {
    test('maps sections, newest first, and dedupes keywords', () {
      final view = ProfileView.local(value: _value());
      expect(view.about!.text, 'NearSide 写的介绍');
      expect(view.about!.author, ProfileAuthor.nova);
      expect(view.about!.names, ['NearSide 写的介绍']);
      // Newest first; one line per item.
      expect(view.work!.text, '周报\n示例项目：整理接口');
      expect(view.work!.names, ['周报', '示例项目']);
      // Each work item can be opened and forgotten on its own.
      expect(view.workItems.map((w) => w.names), [
        ['周报'],
        ['示例项目'],
      ]);
      final one = view.without({view.workItems.last.key});
      expect(one.work!.text, '周报');
      expect(view.interests.first.title, '兴趣6');
      expect(view.interests, hasLength(7));
      // A keyword that names an interest shows once, as the interest; the
      // hero takes the newest three of the rest.
      expect([for (final tag in view.coreTags) tag.title], ['跑步', '写作', '规划']);
      expect(view.keywords, hasLength(5));
      expect(view.local, isTrue);
      expect(view.canForget && view.canEditAbout && view.canSeeSources, isTrue);
      expect(view.isEmpty, isFalse);
    });

    test('what the user wrote wins over what NearSide drafted', () {
      final view = ProfileView.local(value: _value(), written: ' 我自己写的 ');
      expect(view.about!.text, '我自己写的');
      expect(view.about!.author, ProfileAuthor.you);
      // Nothing to suppress: clearing it is an edit, not a forget.
      expect(view.about!.names, isEmpty);
    });

    test('memory is newest first and keyed by id', () {
      final view = ProfileView.local(
        memory: [
          _memory('a', 'fact', 1),
          _memory('b', 'preference', 2),
          _memory('c', 'fact', 3),
        ],
      );
      expect([for (final item in view.memory) item.memoryId], ['c', 'b', 'a']);
      expect(view.memory.first.key, 'memory:c');
      expect(view.memory.first.quote, '原话c');
      // Memories show on the assistant's page, not here: on their own they
      // leave the profile empty, with its guide.
      expect(view.hasContent, isFalse);
      expect(view.isEmpty, isTrue);
    });

    test('only codes the user can clear ask for an action', () {
      expect(
        ProfileView.local(code: 'processing_consent_required').action,
        ProfileAction.authorize,
      );
      expect(
        ProfileView.local(code: 'model_required').action,
        ProfileAction.model,
      );
      expect(
        ProfileView.local(code: 'source_expired').action,
        ProfileAction.connectors,
      );
      expect(
        ProfileView.local(code: 'profile_checkpoint_storage_full').action,
        ProfileAction.settings,
      );
      // Retried by the system: never shown.
      expect(ProfileView.local(code: 'profile_no_progress').action, isNull);
      expect(ProfileView.local(code: 'rate_limited').action, isNull);
      expect(
        ProfileView.local(reconnect: true).action,
        ProfileAction.connectors,
      );
    });

    test('skeletons only stand in for a profile never written', () {
      expect(ProfileView.local(organizing: true).organizing, isTrue);
      expect(ProfileView.local(organizing: true).isEmpty, isFalse);
      expect(
        ProfileView.local(value: _value(), organizing: true).organizing,
        isFalse,
      );
      // A round writing now keeps filling in, whatever is already shown.
      final running = ProfileView.local(value: _value(), running: true);
      expect(running.running, isTrue);
      expect(running.fillingIn, isTrue);
      expect(running.without({'x'}).running, isTrue);
      expect(running.withRemark('r').running, isTrue);
      expect(ProfileView.local(value: _value()).fillingIn, isFalse);
      // Memory alone does not stop the profile sections from filling in.
      expect(
        ProfileView.local(
          memory: [_memory('a', 'fact', 1)],
          organizing: true,
        ).organizing,
        isTrue,
      );
      expect(ProfileView.local().isEmpty, isTrue);
    });

    test('a legacy single-text section reads as one item', () {
      final view = ProfileView.local(
        value: {
          'entries': [
            {
              'key': 'work',
              'kind': 'profile',
              'text': '旧版工作描述',
              'evidence_ids': ['e1'],
            },
          ],
        },
      );
      expect(view.work!.text, '旧版工作描述');
      expect(view.work!.refs, ['e1']);
    });

    test('hidden keys leave every list', () {
      final view = ProfileView.local(value: _value());
      final hidden = view.without({
        view.interests.first.key,
        view.coreTags.first.key,
        view.work!.key,
      });
      expect(hidden.work, isNull);
      expect(hidden.interests.first.title, '兴趣5');
      expect([for (final tag in hidden.coreTags) tag.title], ['写作', '规划']);
      expect(hidden.keywords.map((k) => k.title), isNot(contains('跑步')));
    });
  });

  group('space view', () {
    test('read-only, with the Host deciding typed versus generated', () {
      final typed = ProfileView.space(const {
        'about': '以前手写的',
        'source': 'empty',
      });
      expect(typed.about!.author, ProfileAuthor.you);
      expect(typed.local, isFalse);
      expect(
        typed.canForget || typed.canEditAbout || typed.canSeeSources,
        isFalse,
      );
      expect(typed.memory, isEmpty);

      final generated = ProfileView.space(const {
        'about': '',
        'source': 'current',
        'work': [
          {'title': 'Orchard', 'text': 'Keeps building'},
        ],
        'interests': ['Running：weekends'],
        'keywords': ['Planning'],
      }, written: '以前手写的');
      // A generated profile replaces the typed introduction.
      expect(generated.about, isNull);
      expect(generated.work!.text, 'Orchard: Keeps building');
      expect(generated.interests.single.title, 'Running');
      expect(generated.interests.single.text, 'weekends');
      expect(generated.coreTags.single.title, 'Planning');
      expect(ProfileView.space(const {}).isEmpty, isTrue);
    });
  });

  group('export', () {
    final view = ProfileView.local(
      value: _value(),
      memory: [_memory('a', 'fact', 1), _memory('b', 'preference', 2)],
    );
    test('markdown holds every section and nothing hidden', () {
      final text = profileMarkdown(view.without({view.interests[1].key}));
      expect(text, startsWith('# 关于我\n\nNearSide 写的介绍\n'));
      expect(text, contains('## 工作\n\n- 周报\n- 示例项目：整理接口'));
      expect(text, contains('- 兴趣0：详细说明'));
      expect(text, isNot(contains('- 兴趣5')));
      // Only the keywords the page shows.
      expect(
        text,
        contains('## 关键词\n\n${view.coreTags.map((e) => e.title).join('、')}\n'),
      );
      expect(view.coreTags.length, lessThan(view.keywords.length));
      expect(text, contains('## 偏好\n\n- 记忆b'));
      expect(text, contains('## 事实\n\n- 记忆a'));
    });

    test('english markdown uses english punctuation', () {
      final text = profileMarkdown(view, language: 'en');
      expect(text, contains('- 示例项目: 整理接口'));
      expect(text, contains('- 兴趣0: 详细说明'));
      expect(text, isNot(contains('、')));
    });

    test('json is structured', () {
      final json = jsonDecode(profileJson(view)) as Map;
      expect(json['about'], 'NearSide 写的介绍');
      expect(json['about_author'], 'nova');
      expect(json['work'], ['周报', '示例项目：整理接口']);
      expect((json['interests'] as List).first, {
        'title': '兴趣6',
        'added_at': '2026-11-07T00:00:00Z',
      });
      expect(json['keywords'], hasLength(5));
      expect((json['memory'] as List).first['kind'], 'preference');
    });
  });

  group('pending forget', () {
    test('undo writes nothing; the window, the next forget and dispose '
        'write', () {
      fakeAsync((async) {
        final written = <String>[];
        final pending = PendingDelete();
        Future<void> Function() commit(String key) =>
            () async => written.add(key);

        pending.delete('a', commit('a'));
        expect(pending.hidden, {'a'});
        pending.undo('a');
        async.elapse(const Duration(seconds: 6));
        expect(written, isEmpty);
        expect(pending.hidden, isEmpty);

        pending.delete('b', commit('b'));
        async.elapse(const Duration(seconds: 5));
        expect(written, isEmpty);
        async.elapse(const Duration(seconds: 1));
        async.flushMicrotasks();
        expect(written, ['b']);
        // Written items stay hidden until the data catches up.
        expect(pending.hidden, {'b'});

        pending.delete('c', commit('c'));
        pending.delete('d', commit('d'));
        async.flushMicrotasks();
        expect(written, ['b', 'c']);
        // Undo only reaches the one still in its window.
        pending.undo('c');
        expect(pending.hidden, containsAll(['c', 'd']));

        pending.dispose();
        async.flushMicrotasks();
        expect(written, ['b', 'c', 'd']);
      });
    });

    test('a flush while the window\'s own write runs waits for it', () {
      fakeAsync((async) {
        final write = Completer<void>();
        final pending = PendingDelete();
        pending.delete('a', () => write.future);
        async.elapse(const Duration(seconds: 5));
        var flushed = false;
        pending.flush().then((_) => flushed = true);
        async.flushMicrotasks();
        expect(flushed, isFalse);
        write.complete();
        async.flushMicrotasks();
        expect(flushed, isTrue);
        pending.dispose();
      });
    });

    test('a flush waits for an earlier write that ends last', () {
      fakeAsync((async) {
        final first = Completer<void>(), second = Completer<void>();
        final pending = PendingDelete();
        pending.delete('a', () => first.future);
        pending.delete('b', () => second.future);
        var flushed = false;
        pending.flush().then((_) => flushed = true);
        second.complete();
        async.flushMicrotasks();
        expect(flushed, isFalse);
        first.complete();
        async.flushMicrotasks();
        expect(flushed, isTrue);
        pending.dispose();
      });
    });

    test('a failed write brings the item back', () {
      fakeAsync((async) {
        Object? failure;
        final pending = PendingDelete(onError: (error) => failure = error);
        pending.delete('a', () async => throw StateError('nope'));
        async.elapse(const Duration(seconds: 6));
        async.flushMicrotasks();
        expect(pending.hidden, isEmpty);
        expect(failure, isA<StateError>());
        pending.dispose();
      });
    });
  });

  test('withPhotos keeps what the page may do', () {
    const view = ProfileView(
      local: true,
      canSeeSources: true,
      canForget: true,
      canEditAbout: true,
      canForgetMemory: true,
    );
    final shown = view.withPhotos(null);
    expect(shown.canSeeSources, isTrue);
    expect(shown.canForget, isTrue);
    expect(shown.canEditAbout, isTrue);
    expect(shown.canForgetMemory, isTrue);
  });
}
