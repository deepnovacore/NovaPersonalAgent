import 'dart:async';

import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/ui/components.dart' show NovaTile;
import 'package:nova_mobile/ui/model_settings_editor.dart';
import 'package:nova_mobile/ui/theme.dart';

class _Backend extends ModelSettingsBackend {
  _Backend({
    this.readOnly = false,
    this.unselected = false,
    this.failSave = false,
    this.extraProviders = const [],
  });
  final bool readOnly, unselected, failSave;
  final List<ModelPreset> extraProviders;
  ModelSettingsInput? saved;
  var followed = false;

  @override
  Future<ModelSettingsView> load() async => ModelSettingsView(
    providerId: unselected ? null : 'host-provider',
    endpoint: '',
    model: unselected ? '' : 'host-model',
    providers: [
      const ModelPreset(
        id: 'host-provider',
        name: 'Host provider',
        endpoint: '',
        recommendedModels: ['host-model'],
        keyUrl: '',
      ),
      ...extraProviders,
    ],
    customEndpoint: false,
    modelDiscovery: false,
    canFollow: true,
    readOnly: readOnly,
    securityText: 'Keys are sent securely to the paired Host.',
    notice: 'Restart running tasks to apply changes.',
  );

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async => true;

  @override
  Future<void> save(ModelSettingsInput input) async {
    if (failSave) throw StateError('save failed');
    saved = input;
  }

  @override
  Future<void> follow() async => followed = true;
}

/// Two key providers: "alpha" has a saved key, "beta" has none until one is
/// typed. Listing answers are scripted per endpoint.
class _Discovery extends ModelSettingsBackend {
  _Discovery({this.fail = false});
  bool fail;
  final calls = <ModelSettingsInput>[];
  final pending = <String, Completer<List<String>>>{};
  bool hold = false;
  ModelSettingsInput? saved;

  static const alpha = 'https://alpha.example/v1',
      beta = 'https://beta.example/v1';

  @override
  Future<ModelSettingsView> load() async => const ModelSettingsView(
    providerId: 'alpha',
    endpoint: alpha,
    model: '',
    providers: [
      ModelPreset(
        id: 'alpha',
        name: 'Alpha',
        endpoint: alpha,
        recommendedModels: [],
        keyUrl: '',
      ),
      ModelPreset(
        id: 'beta',
        name: 'Beta',
        endpoint: beta,
        recommendedModels: ['beta-small'],
        keyUrl: '',
      ),
    ],
    customEndpoint: false,
  );

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async =>
      providerId == 'alpha';

  @override
  Future<List<String>> listModels(ModelSettingsInput input) async {
    calls.add(input);
    if (fail) throw const AgentFailure('model_http_500');
    final models = input.endpoint == alpha
        ? ['alpha-large', 'alpha-small']
        : ['beta-large', 'beta-small'];
    if (!hold) return models;
    final gate = pending[input.endpoint] = Completer<List<String>>();
    return gate.future;
  }

  @override
  Future<void> save(ModelSettingsInput input) async => saved = input;
}

class _Thinking extends _Backend {
  @override
  Future<ModelSettingsView> load() async {
    final base = await super.load();
    return ModelSettingsView(
      providerId: base.providerId,
      endpoint: base.endpoint,
      model: base.model,
      providers: base.providers,
      customEndpoint: false,
      modelDiscovery: false,
      offersThinking: true,
      thinking: ThinkingLevel.low,
    );
  }
}

/// Levels saved per model: the opening model "host-model" thinks high, "b"
/// is off. With [hold], each read waits for the test to answer it.
class _PerModelThinking extends _Backend {
  final levels = {'host-model': ThinkingLevel.high, 'b': ThinkingLevel.off};
  final reads = <String, Completer<ThinkingLevel>>{};
  var hold = false;

  @override
  Future<ModelSettingsView> load() async {
    final base = await super.load();
    return ModelSettingsView(
      providerId: base.providerId,
      endpoint: base.endpoint,
      model: base.model,
      providers: base.providers,
      customEndpoint: false,
      modelDiscovery: false,
      offersThinking: true,
      thinking: levels[base.model]!,
    );
  }

  @override
  Future<ThinkingLevel> thinkingFor(String endpoint, String model) {
    final level = levels[model] ?? ThinkingLevel.auto;
    if (!hold) return Future.value(level);
    return (reads[model] = Completer<ThinkingLevel>()).future;
  }
}

/// [_Discovery] on the conversation lane, where the suggested model has its
/// own saved level.
class _DiscoveryThinking extends _Discovery {
  @override
  Future<ModelSettingsView> load() async {
    final base = await super.load();
    return ModelSettingsView(
      providerId: base.providerId,
      endpoint: base.endpoint,
      model: base.model,
      providers: base.providers,
      customEndpoint: false,
      offersThinking: true,
    );
  }

  @override
  Future<ThinkingLevel> thinkingFor(String endpoint, String model) async =>
      model == 'alpha-large' ? ThinkingLevel.high : ThinkingLevel.auto;
}

Future<void> _pumpHost(
  WidgetTester tester,
  Future<void> Function(BuildContext) open, {
  bool settle = true,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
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
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    // A held listing keeps the spinner turning; step past the transition.
    for (var i = 0; i < 10; i++) {
      await tester.pump(const Duration(milliseconds: 100));
    }
  }
}

Future<void> _open(
  WidgetTester tester,
  ModelSettingsBackend backend, {
  AccountPanelBuilder? chatGpt,
  AccountRoute? accountInUse,
}) => _pumpHost(
  tester,
  (context) => showModelSettingsEditor(
    context,
    backend,
    language: 'en',
    title: 'Host chat model',
    description: 'Follow the Host chat model.',
    accounts: chatGpt,
    accountInUse: accountInUse,
  ),
);

Finder _key(String name) => find.byKey(ValueKey(name));

TextEditingController _text(WidgetTester tester, String name) =>
    tester.widget<TextField>(_key(name)).controller!;

Future<void> _save(WidgetTester tester) async {
  await tester.tap(_key('model.save'));
  await tester.pumpAndSettle();
}

void main() {
  for (final newKey in ['', 'new-write-only-key']) {
    testWidgets('shared form saves metadata and write-only input ($newKey)', (
      tester,
    ) async {
      final backend = _Backend();
      await _open(tester, backend);
      expect(find.text('Host chat model'), findsOneWidget);
      expect(find.byType(AlertDialog), findsNothing);
      expect(find.text('Configured'), findsOneWidget);
      expect(_key('model.endpoint'), findsNothing);
      expect(_key('model.protocol'), findsNothing);
      expect(_key('model.segments'), findsNothing);
      expect(_key('model.credentials'), findsNothing);
      expect(
        find.text('Keys are sent securely to the paired Host.'),
        findsOneWidget,
      );
      expect(_text(tester, 'model.key').text, isEmpty);
      expect(tester.widget<TextField>(_key('model.key')).obscureText, true);
      await tester.enterText(_key('model.key'), newKey);
      await tester.enterText(_key('model.name'), 'changed-model');
      await _save(tester);
      expect(backend.saved!.providerId, 'host-provider');
      expect(backend.saved!.model, 'changed-model');
      expect(backend.saved!.newKey, newKey);
      expect(find.text('Host chat model'), findsNothing);
    });
  }

  testWidgets('the thinking row picks a level and saves it with the model', (
    tester,
  ) async {
    final backend = _Thinking();
    await _open(tester, backend);
    expect(_key('model.thinking'), findsOneWidget);
    expect(find.text('Low'), findsOneWidget);
    await tester.tap(_key('model.thinking'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('High').last);
    await tester.pumpAndSettle();
    expect(find.text('High'), findsOneWidget);
    await _save(tester);
    expect(backend.saved!.thinking, ThinkingLevel.high);
    expect(backend.saved!.model, 'host-model');
  });

  testWidgets('a typed model shows and saves its own stored level', (
    tester,
  ) async {
    final backend = _PerModelThinking();
    await _open(tester, backend);
    expect(find.text('High'), findsOneWidget);
    await tester.enterText(_key('model.name'), 'b');
    await tester.pumpAndSettle();
    expect(find.text('Off'), findsOneWidget);
    await _save(tester);
    expect(backend.saved!.model, 'b');
    expect(backend.saved!.thinking, ThinkingLevel.off);
  });

  testWidgets('saving before the new model\'s level is read writes no level', (
    tester,
  ) async {
    final backend = _PerModelThinking()..hold = true;
    await _open(tester, backend);
    await tester.enterText(_key('model.name'), 'b');
    await tester.pump();
    await _save(tester);
    expect(backend.saved!.model, 'b');
    // Not the previous model's high: the stored level stays as it is.
    expect(backend.saved!.thinking, isNull);
  });

  testWidgets('a late read does not undo a level picked meanwhile', (
    tester,
  ) async {
    final backend = _PerModelThinking()..hold = true;
    await _open(tester, backend);
    await tester.enterText(_key('model.name'), 'b');
    await tester.pump();
    await tester.tap(_key('model.thinking'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Medium').last);
    await tester.pumpAndSettle();
    backend.reads['b']!.complete(ThinkingLevel.off);
    await tester.pumpAndSettle();
    expect(find.text('Medium'), findsOneWidget);
    await _save(tester);
    expect(backend.saved!.thinking, ThinkingLevel.medium);
  });

  testWidgets('a suggested model brings its own stored level', (tester) async {
    final backend = _DiscoveryThinking();
    await _open(tester, backend);
    expect(_text(tester, 'model.name').text, 'alpha-large');
    expect(find.text('High'), findsOneWidget);
    await _save(tester);
    expect(backend.saved!.model, 'alpha-large');
    expect(backend.saved!.thinking, ThinkingLevel.high);
  });

  testWidgets('lanes that offer no thinking show no row', (tester) async {
    await _open(tester, _Backend());
    expect(_key('model.thinking'), findsNothing);
  });

  testWidgets('following hides the form and saves through the backend', (
    tester,
  ) async {
    final backend = _Backend();
    await _open(tester, backend);
    expect(find.text('Follow the Host chat model.'), findsOneWidget);
    expect(_key('model.name'), findsOneWidget);
    await tester.tap(_key('support.follow'));
    await tester.pumpAndSettle();
    expect(_key('model.name'), findsNothing);
    expect(_key('model.provider'), findsNothing);
    expect(backend.followed, false, reason: 'nothing applies before Save');
    await _save(tester);
    expect(backend.followed, true);
    expect(backend.saved, isNull);
  });

  testWidgets('unset Host selection offers providers without custom URL', (
    tester,
  ) async {
    final backend = _Backend(unselected: true);
    await _open(tester, backend);
    expect(find.text('Not chosen'), findsOneWidget);
    // Nothing to key or name until a provider is chosen.
    expect(_key('model.name'), findsNothing);
    expect(find.text('Configured'), findsNothing);
    await tester.tap(_key('model.provider'));
    await tester.pumpAndSettle();
    expect(find.text('Custom (OpenAI-compatible)'), findsNothing);
    await tester.tap(find.text('Host provider').last);
    await tester.pumpAndSettle();
    expect(_text(tester, 'model.name').text, 'host-model');
    await _save(tester);
    expect(backend.saved!.providerId, 'host-provider');
    expect(backend.saved!.model, 'host-model');
  });

  testWidgets('the editor names providers in the reader\'s language '
      'and hides those iOS cannot chat with', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    final backend = _Backend(
      unselected: true,
      extraProviders: [
        ModelPreset.byId('zhipu')!,
        ModelPreset.byId('opencode-go')!,
      ],
    );
    await _open(tester, backend);
    await tester.tap(_key('model.provider'));
    await tester.pumpAndSettle();
    expect(find.text('Zhipu GLM'), findsOneWidget);
    expect(find.text('智谱 GLM'), findsNothing);
    expect(find.text('OpenCode Go'), findsNothing);
    await tester.tap(find.text('Host provider').last);
    await tester.pumpAndSettle();
    debugDefaultTargetPlatformOverride = null;
    // The choice is unsaved: leaving asks, and discarding leaves.
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Discard'));
    await tester.pumpAndSettle();
    expect(backend.saved, isNull);
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.tap(_key('model.provider'));
    await tester.pumpAndSettle();
    expect(find.text('OpenCode Go'), findsOneWidget);
  });

  testWidgets('Host save error names the visible provider and model fields', (
    tester,
  ) async {
    await _open(tester, _Backend(failSave: true));
    await _save(tester);
    expect(
      find.text(
        'Could not save. Check the provider, model name and key, then retry.',
      ),
      findsOneWidget,
    );
    expect(find.textContaining('API URL'), findsNothing);
    expect(find.text('Host chat model'), findsOneWidget);
  });

  testWidgets('readonly model settings disable writes and leave by back', (
    tester,
  ) async {
    final backend = _Backend(readOnly: true);
    await _open(tester, backend);
    expect(tester.widget<FilledButton>(_key('model.save')).onPressed, isNull);
    expect(
      tester.widget<CupertinoSwitch>(find.byType(CupertinoSwitch)).onChanged,
      isNull,
    );
    expect(
      tester
          .widgetList<TextField>(find.byType(TextField))
          .every((field) => field.enabled == false),
      true,
    );
    await tester.tap(_key('support.follow'));
    await tester.pumpAndSettle();
    expect(_key('model.name'), findsOneWidget, reason: 'switch is locked');
    await tester.tap(find.byType(BackButton));
    await tester.pumpAndSettle();
    expect(find.text('Host chat model'), findsNothing);
    expect(backend.saved, isNull);
    expect(backend.followed, false);
  });

  group('unsaved changes', () {
    testWidgets('leaving with an edit asks; keep stays, discard leaves', (
      tester,
    ) async {
      final backend = _Backend();
      await _open(tester, backend);
      await tester.enterText(_key('model.name'), 'edited');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Not saved yet'), findsOneWidget);
      await tester.tap(find.text('Keep editing'));
      await tester.pumpAndSettle();
      expect(_text(tester, 'model.name').text, 'edited');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Discard'));
      await tester.pumpAndSettle();
      expect(find.text('Host chat model'), findsNothing);
      expect(backend.saved, isNull);
    });

    testWidgets('leaving untouched does not ask, and saving pops', (
      tester,
    ) async {
      final backend = _Backend();
      await _open(tester, backend);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Not saved yet'), findsNothing);
      expect(find.text('Host chat model'), findsNothing);
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('model.name'), 'edited');
      await _save(tester);
      expect(find.text('Not saved yet'), findsNothing);
      expect(find.text('Host chat model'), findsNothing);
      expect(backend.saved!.model, 'edited');
    });
  });

  group('segments', () {
    Widget panel(BuildContext context, ValueChanged<AccountRoute?> active) =>
        const Text('chatgpt-panel');

    testWidgets('an active ChatGPT login opens on the subscription', (
      tester,
    ) async {
      final backend = _Backend();
      await _open(
        tester,
        backend,
        chatGpt: panel,
        accountInUse: AccountRoute.chatGpt,
      );
      expect(_key('model.segments'), findsOneWidget);
      expect(find.text('chatgpt-panel'), findsOneWidget);
      expect(_key('model.name'), findsNothing);
      // Subscription changes apply at once; there is nothing to save.
      expect(_key('model.save'), findsNothing);
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(find.text('chatgpt-panel'), findsNothing);
      expect(_key('model.name'), findsOneWidget);
      expect(_key('model.save'), findsOneWidget);
      expect(
        find.text('ChatGPT is in use now; saving switches to this API key.'),
        findsOneWidget,
      );
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      expect(find.text('chatgpt-panel'), findsOneWidget);
    });

    testWidgets('without a ChatGPT login the API key form comes first', (
      tester,
    ) async {
      await _open(tester, _Backend(), chatGpt: panel);
      expect(_key('model.segments'), findsOneWidget);
      expect(find.text('chatgpt-panel'), findsNothing);
      expect(_key('model.name'), findsOneWidget);
      expect(
        find.text('ChatGPT is in use now; saving switches to this API key.'),
        findsNothing,
      );
    });

    testWidgets('the panel reports a new sign-in to the API half', (
      tester,
    ) async {
      ValueChanged<AccountRoute?>? report;
      await _open(
        tester,
        _Backend(),
        chatGpt: (context, active) {
          report = active;
          return const Text('chatgpt-panel');
        },
      );
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      report!(AccountRoute.chatGpt);
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(
        find.text('ChatGPT is in use now; saving switches to this API key.'),
        findsOneWidget,
      );
    });
  });

  group('model list', () {
    testWidgets('is fetched for a provider with a key and offered as a pick', (
      tester,
    ) async {
      final backend = _Discovery();
      await _open(tester, backend);
      expect(backend.calls, hasLength(1));
      expect(backend.calls.single.endpoint, _Discovery.alpha);
      expect(find.text('Load model list'), findsNothing);
      // An empty name takes the first listed model.
      expect(_text(tester, 'model.name').text, 'alpha-large');
      await tester.tap(_key('model.pick'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('alpha-small'));
      await tester.pumpAndSettle();
      expect(_text(tester, 'model.name').text, 'alpha-small');
      // Typing a name by hand still works.
      await tester.enterText(_key('model.name'), 'alpha-custom');
      await _save(tester);
      expect(backend.saved!.model, 'alpha-custom');
    });

    testWidgets('waits for a key, then fetches once typing settles', (
      tester,
    ) async {
      final backend = _Discovery();
      await _pumpHost(
        tester,
        (context) => showModelSettingsEditor(
          context,
          // Same scripted backend, but it lets the key be typed in place.
          _KeyEntry(backend),
          language: 'en',
        ),
      );
      expect(backend.calls, hasLength(1));
      await tester.tap(_key('model.provider'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Beta').last);
      await tester.pumpAndSettle();
      expect(backend.calls, hasLength(1), reason: 'beta has no key yet');
      expect(find.text('Not set'), findsOneWidget);
      expect(_key('model.pick'), findsOneWidget, reason: 'recommended models');
      await tester.enterText(_key('model.key'), 'sk-b');
      await tester.pump(const Duration(milliseconds: 100));
      await tester.enterText(_key('model.key'), 'sk-beta');
      await tester.pump(const Duration(milliseconds: 100));
      expect(backend.calls, hasLength(1), reason: 'debounced');
      await tester.pump(modelListDebounce);
      await tester.pumpAndSettle();
      expect(backend.calls, hasLength(2));
      expect(backend.calls.last.endpoint, _Discovery.beta);
      expect(backend.calls.last.newKey, 'sk-beta');
      await tester.tap(_key('model.pick'));
      await tester.pumpAndSettle();
      expect(find.text('beta-large'), findsOneWidget);
    });

    testWidgets('drops an answer for a provider no longer chosen', (
      tester,
    ) async {
      final backend = _Discovery()..hold = true;
      await _pumpHost(
        tester,
        (context) => showModelSettingsEditor(
          context,
          _KeyEntry(backend),
          language: 'en',
        ),
        settle: false,
      );
      Future<void> step() async {
        for (var i = 0; i < 10; i++) {
          await tester.pump(const Duration(milliseconds: 100));
        }
      }

      expect(backend.pending.keys, [_Discovery.alpha]);
      await tester.tap(_key('model.provider'));
      await step();
      await tester.tap(find.text('Beta').last);
      await step();
      await tester.enterText(_key('model.key'), 'sk-beta');
      await tester.pump(modelListDebounce);
      await tester.pump();
      expect(backend.pending.keys, [_Discovery.alpha, _Discovery.beta]);
      backend.pending[_Discovery.beta]!.complete(['beta-large']);
      backend.pending[_Discovery.alpha]!.complete(['alpha-large']);
      await tester.pumpAndSettle();
      await tester.tap(_key('model.pick'));
      await tester.pumpAndSettle();
      expect(find.text('beta-large'), findsOneWidget);
      expect(find.text('alpha-large'), findsNothing);
    });

    testWidgets('picking the protocol already chosen asks for no new list', (
      tester,
    ) async {
      final backend = _CustomDiscovery();
      await _open(tester, backend);
      expect(backend.calls, 1);
      await tester.tap(_key('model.protocol'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Chat Completions').last);
      await tester.pumpAndSettle();
      expect(backend.calls, 1, reason: 'same protocol: nothing to reload');
      await tester.tap(_key('model.protocol'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Responses'));
      await tester.pumpAndSettle();
      expect(backend.calls, 2);
    });

    testWidgets('a long list is searched by id as well as by name', (
      tester,
    ) async {
      await _pumpHost(
        tester,
        (context) => showChoiceSheet<String>(
          context,
          title: 'Pick',
          options: [
            for (var i = 0; i < 20; i++) ('vendor/model-$i', 'Name $i'),
          ],
          current: null,
        ),
      );
      expect(find.text('Name 7'), findsOneWidget);
      await tester.enterText(
        find.byType(CupertinoSearchTextField),
        'vendor/model-7',
      );
      await tester.pumpAndSettle();
      expect(find.text('Name 7'), findsOneWidget);
      expect(find.text('Name 3'), findsNothing);
      await tester.enterText(find.byType(CupertinoSearchTextField), 'name 3');
      await tester.pumpAndSettle();
      expect(find.text('Name 3'), findsOneWidget);
      expect(find.text('Name 7'), findsNothing);
    });

    testWidgets('a failed fetch offers an inline retry', (tester) async {
      final backend = _Discovery(fail: true);
      await _open(tester, backend);
      expect(_key('model.list.problem'), findsOneWidget);
      expect(_key('model.pick'), findsNothing);
      backend.fail = false;
      await tester.tap(_key('model.retry'));
      await tester.pumpAndSettle();
      expect(backend.calls, hasLength(2));
      expect(_key('model.list.problem'), findsNothing);
      expect(_key('model.pick'), findsOneWidget);
    });
  });

  group('review regressions', () {
    testWidgets('a pending ChatGPT sign-in holds the page until cancelled', (
      tester,
    ) async {
      final backend = _Backend();
      await _open(
        tester,
        backend,
        chatGpt: (context, _) => const _FakeSignIn(),
        accountInUse: AccountRoute.chatGpt,
      );
      await tester.tap(find.text('start sign-in'));
      await tester.pumpAndSettle();
      // No switching to the API form, no removal and no leaving meanwhile.
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(find.text('start sign-in'), findsOneWidget);
      expect(_key('model.name'), findsNothing);
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Host chat model'), findsOneWidget);
      // Cancelling frees everything again; the API form now saves.
      await tester.tap(find.text('cancel sign-in'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(_key('model.name'), findsOneWidget);
      // The panel outlives the segment switch, so nothing it started is
      // orphaned.
      expect(find.text('start sign-in', skipOffstage: false), findsOneWidget);
      await _save(tester);
      expect(backend.saved, isNotNull);
    });

    testWidgets('an old provider\'s model list never fills the next one', (
      tester,
    ) async {
      final backend = _TwoKeys();
      await _pumpHost(
        tester,
        (context) => showModelSettingsEditor(context, backend, language: 'en'),
        settle: false,
      );
      expect(backend.lists.keys, [_TwoKeys.alpha]);
      await tester.tap(_key('model.provider'));
      await _step(tester);
      await tester.tap(find.text('Beta').last);
      await _step(tester);
      // Beta's key lookup is still running when alpha's list arrives.
      backend.lists[_TwoKeys.alpha]!.complete(['alpha-large']);
      await _step(tester);
      expect(_text(tester, 'model.name').text, isEmpty);
      backend.betaKey.complete(true);
      await _step(tester);
      backend.lists[_TwoKeys.beta]!.complete(['beta-large']);
      await tester.pumpAndSettle();
      expect(_text(tester, 'model.name').text, 'beta-large');
      await _save(tester);
      expect(backend.saved!.providerId, 'beta');
      expect(backend.saved!.model, 'beta-large');
    });

    testWidgets('a key that cannot be read is not shown as missing', (
      tester,
    ) async {
      final inner = _Discovery();
      final backend = _Unreadable(inner);
      await _open(tester, backend);
      expect(find.text('Can’t read'), findsOneWidget);
      expect(find.text('Not set'), findsNothing);
      // No new key is offered over one that merely failed to read.
      expect(_key('model.key'), findsNothing);
      expect(inner.calls, isEmpty);
      backend.broken = false;
      await tester.tap(_key('model.credentials.retry'));
      await tester.pumpAndSettle();
      expect(find.text('Configured'), findsOneWidget);
      expect(_key('model.key'), findsOneWidget);
      expect(inner.calls, hasLength(1));
    });

    testWidgets('an automatically suggested model is not an unsaved edit', (
      tester,
    ) async {
      final backend = _Discovery();
      await _open(tester, backend);
      expect(_text(tester, 'model.name').text, 'alpha-large');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Not saved yet'), findsNothing);
      expect(_key('model.name'), findsNothing);
      // A real edit after the suggestion still asks.
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('model.name'), 'alpha-small');
      await tester.tap(find.byType(BackButton));
      await tester.pumpAndSettle();
      expect(find.text('Not saved yet'), findsOneWidget);
    });

    testWidgets('pickers announce the current choice as selected', (
      tester,
    ) async {
      final semantics = tester.ensureSemantics();
      await _open(tester, _Discovery());
      await tester.tap(_key('model.provider'));
      await tester.pumpAndSettle();
      expect(
        tester.getSemantics(find.text('Alpha').last),
        isSemantics(isSelected: true),
      );
      expect(
        tester.getSemantics(find.text('Beta').last),
        isSemantics(isSelected: false),
      );
      semantics.dispose();
    });
  });

  for (final brightness in Brightness.values) {
    for (final language in ['zh', 'en']) {
      testWidgets('page lays out without overflow in ${brightness.name} theme '
          'at 320 wide, $language and 2x text', (tester) async {
        tester.view.physicalSize = const Size(320, 740);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        Nova.dark = brightness == Brightness.dark;
        addTearDown(() => Nova.dark = false);
        await tester.pumpWidget(
          MaterialApp(
            theme: novaTheme(brightness),
            builder: (context, child) => MediaQuery(
              data: MediaQuery.of(
                context,
              ).copyWith(textScaler: const TextScaler.linear(2)),
              child: child!,
            ),
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => showModelSettingsEditor(
                    context,
                    _KeyEntry(_Discovery()),
                    language: language,
                    onManageCredentials: (_) async {},
                    accounts: (context, _) => const Text('panel'),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(
          find.text(language == 'zh' ? '对话模型' : 'Conversation model'),
          findsOneWidget,
        );
        expect(_key('model.segments'), findsOneWidget);
        expect(find.text('Alpha'), findsOneWidget);
        for (final row in ['model.key', 'model.name']) {
          await tester.ensureVisible(_key(row));
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull, reason: row);
        }
      });
    }
  }
}

/// Steps time without settling, for while a spinner keeps frames coming.
Future<void> _step(WidgetTester tester) async {
  for (var i = 0; i < 10; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

/// Stands in for the ChatGPT panel: reports a sign-in to the page the way
/// the real panel does.
class _FakeSignIn extends StatelessWidget {
  const _FakeSignIn();
  @override
  Widget build(BuildContext context) {
    final activity = context.getInheritedWidgetOfExactType<AccountActivity>()!;
    return Column(
      children: [
        TextButton(
          onPressed: () => activity.report(busy: true, signingIn: true),
          child: const Text('start sign-in'),
        ),
        TextButton(
          onPressed: () => activity.report(busy: false, signingIn: false),
          child: const Text('cancel sign-in'),
        ),
      ],
    );
  }
}

/// Two providers that both have keys and recommend nothing; beta's key
/// lookup and both listings are held until the test releases them.
class _TwoKeys extends ModelSettingsBackend {
  static const alpha = 'https://alpha.example/v1',
      beta = 'https://beta.example/v1';
  final lists = <String, Completer<List<String>>>{};
  final betaKey = Completer<bool>();
  ModelSettingsInput? saved;

  @override
  Future<ModelSettingsView> load() async => const ModelSettingsView(
    providerId: 'alpha',
    endpoint: alpha,
    model: '',
    providers: [
      ModelPreset(
        id: 'alpha',
        name: 'Alpha',
        endpoint: alpha,
        recommendedModels: [],
        keyUrl: '',
      ),
      ModelPreset(
        id: 'beta',
        name: 'Beta',
        endpoint: beta,
        recommendedModels: [],
        keyUrl: '',
      ),
    ],
    customEndpoint: false,
  );

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) =>
      providerId == 'beta' ? betaKey.future : Future.value(true);

  @override
  Future<List<String>> listModels(ModelSettingsInput input) =>
      (lists[input.endpoint] = Completer<List<String>>()).future;

  @override
  Future<void> save(ModelSettingsInput input) async => saved = input;
}

/// [_Discovery] whose key store fails to answer until [broken] is cleared.
class _Unreadable extends _KeyEntry {
  _Unreadable(super.inner);
  var broken = true;

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async {
    if (broken) throw StateError('secure storage unavailable');
    return super.hasCredential(providerId, endpoint);
  }
}

/// [_Discovery] behind a form that takes a typed key.
/// A custom OpenAI-compatible endpoint with a saved key, so its model list
/// is fetched; counts the fetches.
class _CustomDiscovery extends ModelSettingsBackend {
  var calls = 0;

  @override
  Future<ModelSettingsView> load() async => const ModelSettingsView(
    providerId: null,
    endpoint: 'https://custom.example/v1',
    model: 'm',
    providers: [],
  );

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async => true;

  @override
  Future<List<String>> listModels(ModelSettingsInput input) async {
    calls++;
    return ['m', 'n'];
  }

  @override
  Future<void> save(ModelSettingsInput input) async {}
}

class _KeyEntry extends ModelSettingsBackend {
  _KeyEntry(this.inner);
  final _Discovery inner;

  @override
  Future<ModelSettingsView> load() async {
    final view = await inner.load();
    return ModelSettingsView(
      providerId: view.providerId,
      endpoint: view.endpoint,
      model: view.model,
      providers: view.providers,
      customEndpoint: false,
      allowKeyEntry: true,
    );
  }

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) =>
      inner.hasCredential(providerId, endpoint);

  @override
  Future<List<String>> listModels(ModelSettingsInput input) =>
      inner.listModels(input);

  @override
  Future<void> save(ModelSettingsInput input) => inner.save(input);
}
