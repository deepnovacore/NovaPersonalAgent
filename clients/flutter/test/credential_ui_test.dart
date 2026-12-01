import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/credential_ui.dart';

Future<void> _open(
  WidgetTester tester,
  Future<void> Function(BuildContext) open,
) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () => open(context),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('onDispose runs when the sheet leaves without a result', (
    tester,
  ) async {
    var disposed = 0;
    final key = GlobalKey();
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Builder(
            key: key,
            builder: (context) => TextButton(
              onPressed: () => showCredentialKeySheet<String>(
                context,
                language: 'en',
                title: 'x',
                state: CredentialState.missing,
                onDispose: () => disposed++,
                onSave: (k, _) async => CredentialSaveOutcome.done(k),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(disposed, 0);
    // The whole navigator goes away; the route's future never completes.
    await tester.pumpWidget(const SizedBox());
    expect(disposed, 1);
  });

  testWidgets('clearing the key in code updates Save and the hint', (
    tester,
  ) async {
    late TextEditingController field;
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'en',
        title: 'x',
        state: CredentialState.configured,
        above: (setState, busy, key) {
          field = key;
          return const [];
        },
        onSave: (k, _) async => CredentialSaveOutcome.done(k),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'k',
    );
    await tester.pump();
    expect(find.text(CredentialCopy('en').replacing), findsOneWidget);
    field.clear();
    await tester.pump();
    expect(find.text(CredentialCopy('en').replacing), findsNothing);
  });

  testWidgets('a missing key shows one status line and no long notes', (
    tester,
  ) async {
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'zh',
        title: 'ElevenLabs',
        state: CredentialState.missing,
        onSave: (key, _) async => CredentialSaveOutcome.done(key),
      ),
    );
    expect(find.text('ElevenLabs'), findsOneWidget);
    expect(find.text('未配置'), findsOneWidget);
    expect(find.text('粘贴 API Key'), findsOneWidget);
    // The storage note stays folded until asked for.
    expect(find.byKey(const ValueKey('credential.where.body')), findsNothing);
    await tester.tap(find.byKey(const ValueKey('credential.where')));
    await tester.pump();
    expect(find.byKey(const ValueKey('credential.where.body')), findsOneWidget);
  });

  testWidgets('save stays off until a key is typed over a saved one', (
    tester,
  ) async {
    String? saved;
    await _open(tester, (context) async {
      saved = await showCredentialKeySheet<String>(
        context,
        language: 'zh',
        title: 'ElevenLabs',
        state: CredentialState.configured,
        onSave: (key, _) async => CredentialSaveOutcome.done(key),
      );
    });
    expect(find.text('已配置'), findsOneWidget);
    expect(find.text('已保存 · 输入新 Key 替换'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.text('ElevenLabs'), findsOneWidget, reason: 'Nothing to save.');
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'sk_new',
    );
    await tester.pump();
    expect(find.text('输入新 Key 会替换已保存的'), findsOneWidget);
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(saved, 'sk_new');
    expect(find.text('ElevenLabs'), findsNothing);
  });

  testWidgets('an error stays under the field and the sheet stays open', (
    tester,
  ) async {
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'zh',
        title: 'ElevenLabs',
        state: CredentialState.missing,
        onSave: (key, _) async =>
            const CredentialSaveOutcome.failed('没能存进钥匙串，再点一次保存'),
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'sk_x',
    );
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('credential.error')), findsOneWidget);
    expect(find.text('没能存进钥匙串，再点一次保存'), findsOneWidget);
    expect(find.text('ElevenLabs'), findsOneWidget);
  });

  testWidgets('saving spins in place of the save action', (tester) async {
    final gate = Completer<void>();
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'zh',
        title: 'ElevenLabs',
        onSave: (key, _) async {
          await gate.future;
          return CredentialSaveOutcome.done(key);
        },
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'sk_x',
    );
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pump();
    expect(find.byKey(const ValueKey('sheet.busy')), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(find.text('ElevenLabs'), findsNothing);
  });

  testWidgets('a key that needs a test model asks for one in the sheet', (
    tester,
  ) async {
    final calls = <(String, String)>[];
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'zh',
        title: 'DeepSeek',
        state: CredentialState.configured,
        modelHint: '用来测试的模型名',
        onSave: (key, model) async {
          calls.add((key, model));
          return model.isEmpty
              ? const CredentialSaveOutcome.needsModel('这家没有列出模型')
              : CredentialSaveOutcome.done(key);
        },
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'sk_x',
    );
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('credential.model')), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('credential.model')),
      'deepseek-chat',
    );
    await tester.pump();
    await tester.tap(find.text('保存'));
    await tester.pumpAndSettle();
    expect(calls, [('sk_x', ''), ('sk_x', 'deepseek-chat')]);
  });

  testWidgets('status chips read the same everywhere', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Column(
          children: [
            CredentialStatusChip(CredentialState.configured, language: 'zh'),
            CredentialStatusChip(CredentialState.missing, language: 'zh'),
            CredentialStatusChip(
              CredentialState.repair,
              language: 'zh',
              reason: 'Key 被拒绝',
            ),
          ],
        ),
      ),
    );
    expect(find.text('已配置'), findsOneWidget);
    expect(find.text('未配置'), findsOneWidget);
    expect(find.text('需修复：Key 被拒绝'), findsOneWidget);
  });

  testWidgets('a throwing save unsticks the sheet', (tester) async {
    var calls = 0;
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'en',
        title: 'Service',
        state: CredentialState.missing,
        onSave: (key, _) async {
          if (calls++ == 0) throw StateError('keychain');
          return CredentialSaveOutcome.done(key);
        },
      ),
    );
    await tester.enterText(
      find.byKey(const ValueKey('credential.secret')),
      'k',
    );
    await tester.pump();
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('credential.error')), findsOneWidget);
    // Not busy any more: it can be saved again, and dismissed.
    await tester.tap(find.text('Save'));
    await tester.pumpAndSettle();
    expect(calls, 2);
    expect(find.text('Service'), findsNothing);
  });

  testWidgets('the Get one link is asked for at build time', (tester) async {
    final link = ValueNotifier<VoidCallback?>(() {});
    await _open(
      tester,
      (context) => showCredentialKeySheet<String>(
        context,
        language: 'en',
        title: 'Service',
        watch: ValueNotifier(CredentialState.missing),
        onGetKey: () => link.value,
        onSave: (key, _) async => CredentialSaveOutcome.done(key),
      ),
    );
    expect(find.byKey(const ValueKey('credential.keyLink')), findsOneWidget);
  });
}
