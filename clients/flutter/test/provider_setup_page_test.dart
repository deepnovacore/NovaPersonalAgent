import 'dart:async';
import 'dart:ui' show Tristate;

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/nova_notice.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/agent_core/model_catalog.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_presets.dart';
import 'package:nova_mobile/agent_core/model_probe.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/ui/provider_setup_copy.dart';
import 'package:nova_mobile/ui/provider_logo.dart';
import 'package:nova_mobile/ui/provider_setup_page.dart';
import 'package:nova_mobile/ui/theme.dart';

const _openRouter = 'https://openrouter.ai/api/v1';

/// Reads the saved list slowly, as secure storage can.
class _SlowSavedBackend extends _Backend {
  _SlowSavedBackend({super.saved});
  @override
  Future<List<SavedProvider>> savedProviders() async {
    await Future<void>.delayed(const Duration(milliseconds: 50));
    return super.savedProviders();
  }
}

class _Backend extends ModelSettingsBackend {
  _Backend({
    this.endpoint = _openRouter,
    this.model = 'openai/gpt-4.1-mini',
    Set<String>? keyed,
    List<SavedProvider>? saved,
  }) : keyed = keyed ?? {},
       saved = saved ?? [];
  String endpoint, model;
  final Set<String> keyed;
  final List<SavedProvider> saved;
  final listCalls = <ModelSettingsInput>[];
  final probeCalls = <ModelSettingsInput>[];
  final saves = <ModelSettingsInput>[];
  final credentialSaves = <ModelSettingsInput>[];
  final deleted = <String>[];
  ModelListResult Function(ModelSettingsInput) lister = (_) =>
      const ModelListOk([]);
  ProbeResult Function(ModelSettingsInput) prober = (_) =>
      const ProbeToolCalled();
  Future<void>? gate;

  /// Holds every probe until it completes, to catch one mid-flight.
  Future<void>? probeGate;
  var mergeNotice = false;

  @override
  Future<bool> takeMergeNotice() async {
    final merged = mergeNotice;
    mergeNotice = false;
    return merged;
  }

  @override
  Future<ModelSettingsView> load() async => ModelSettingsView(
    providerId: ModelPreset.forEndpoint(endpoint)?.id,
    endpoint: endpoint,
    model: model,
  );

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async =>
      keyed.contains(endpoint);

  @override
  Future<ModelListResult> listModelsDetailed(ModelSettingsInput input) async {
    listCalls.add(input);
    await gate;
    return lister(input);
  }

  @override
  Future<ProbeResult> probe(ModelSettingsInput input) async {
    probeCalls.add(input);
    await probeGate;
    return prober(input);
  }

  @override
  Future<void> save(ModelSettingsInput input) async {
    saves.add(input);
    endpoint = input.endpoint;
    model = input.model;
    keyed.add(input.endpoint);
    _remember(input);
  }

  @override
  Future<void> saveCredential(ModelSettingsInput input) async {
    credentialSaves.add(input);
    keyed.add(input.endpoint);
    _remember(input);
  }

  void _remember(ModelSettingsInput input) {
    if (saved.any((p) => p.endpoint == input.endpoint)) return;
    saved.add(
      SavedProvider(
        id: 'id-${saved.length}',
        endpoint: input.endpoint,
        label: ModelPreset.forEndpoint(input.endpoint)?.name ?? 'Custom',
      ),
    );
  }

  @override
  Future<List<SavedProvider>> savedProviders() async => List.of(saved);

  @override
  Future<void> deleteProvider(String id) async {
    deleted.add(id);
    saved.removeWhere((p) => p.id == id);
  }
}

ListedModel _m(String id, {bool? tools}) =>
    ListedModel(id: id, toolCalls: tools);

Future<void> _open(
  WidgetTester tester,
  _Backend backend, {
  String language = 'zh',
  Future<bool> Function(BuildContext)? onChatGpt,
  Future<void> Function(BuildContext)? onManageCredentials,
  Size size = const Size(800, 2600),
  double textScale = 1,
}) async {
  tester.view.physicalSize = size;
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    MaterialApp(
      theme: novaTheme(),
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(
          context,
        ).copyWith(textScaler: TextScaler.linear(textScale)),
        child: child!,
      ),
      home: Scaffold(
        body: Builder(
          builder: (context) => TextButton(
            onPressed: () async => showProviderSetupPage(
              context,
              backend,
              await backend.load(),
              language: language,
              onChatGpt: onChatGpt,
              onManageCredentials: onManageCredentials,
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

Finder _key(String name) => find.byKey(ValueKey(name));

/// Whether the provider chip for [id] says it is the chosen one.
bool _chipSelected(WidgetTester tester, String id) =>
    tester
        .widget<Semantics>(
          find
              .descendant(
                of: _key('provider.chip.$id'),
                matching: find.byType(Semantics),
              )
              .first,
        )
        .properties
        .selected ==
    true;
Future<void> _type(WidgetTester tester, String name, String text) async {
  await tester.enterText(_key(name), text);
  await tester.pump();
}

Future<void> _chip(WidgetTester tester, String id) async {
  await tester.tap(_key('provider.chip.$id'));
  await tester.pumpAndSettle();
}

Future<void> _test(WidgetTester tester) async {
  await tester.tap(_key('provider.test'));
  await tester.pumpAndSettle();
}

bool _enabled(WidgetTester tester) =>
    tester.widget<FilledButton>(_key('provider.test')).onPressed != null;

void main() {
  group('Zhipu plan or pay as you go', () {
    const plan = 'https://open.bigmodel.cn/api/coding/paas/v4';
    const pay = 'https://open.bigmodel.cn/api/paas/v4';
    const noPlan = ProbeFailed(
      ModelRequestFailure(
        'model_http_429',
        status: 429,
        body: '{"error":{"code":"1113","message":"余额不足或无可用资源包,请充值。"}}',
      ),
    );
    _Backend zhipu(ProbeResult Function(ModelSettingsInput) planAnswer) =>
        _Backend()
          ..lister = ((_) => ModelListOk([_m('glm-4.5-air', tools: true)]))
          ..prober = (input) => input.endpoint == plan
              ? planAnswer(input)
              : const ProbeToolCalled();

    testWidgets('a key the plan serves is saved at the plan address', (
      tester,
    ) async {
      final backend = zhipu((_) => const ProbeToolCalled());
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await _test(tester);
      expect(backend.probeCalls.first.endpoint, plan);
      expect(backend.probeCalls.first.newKey, 'abc.def');
      expect(backend.credentialSaves.single.providerId, 'zhipu-coding');
      expect(backend.credentialSaves.single.endpoint, plan);
      expect(find.textContaining('套餐额度'), findsOneWidget);
      expect(find.text('套餐'), findsWidgets);
    });

    testWidgets('without a plan the key goes to pay as you go, and says so', (
      tester,
    ) async {
      final backend = zhipu((_) => noPlan);
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await _test(tester);
      expect(backend.credentialSaves.single.providerId, 'zhipu');
      expect(backend.credentialSaves.single.endpoint, pay);
      expect(find.textContaining('从账户余额扣'), findsOneWidget);
      expect(find.text('按量'), findsOneWidget);
    });

    testWidgets('an unclear answer leaves the chosen address alone', (
      tester,
    ) async {
      final backend = zhipu(
        (_) => const ProbeFailed(AgentFailure('network_unavailable')),
      );
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await _test(tester);
      expect(backend.credentialSaves.single.endpoint, pay);
    });

    testWidgets('one chip for Zhipu; the pasted key is checked before saving', (
      tester,
    ) async {
      final backend = zhipu((_) => const ProbeToolCalled());
      await _open(tester, backend);
      expect(_key('provider.chip.zhipu-coding'), findsNothing);
      await _chip(tester, 'zhipu');
      expect(find.text('贴 Key 后自动判断扣套餐还是扣余额'), findsOneWidget);
      await _type(tester, 'provider.key', 'abc.def');
      expect(find.textContaining('正在确认'), findsOneWidget);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('智谱 GLM Coding Plan · 扣套餐额度'), findsOneWidget);
      expect(_key('provider.planTips'), findsOneWidget);
      // Still the Zhipu chip, now on the plan's address.
      expect(_chipSelected(tester, 'zhipu'), isTrue);
      final probes = backend.probeCalls.length;
      await _test(tester);
      // Settled while typing: saving asks the plan address no second time.
      // Only the model test itself; no second plan check.
      expect(backend.probeCalls.length - probes, 1);
      expect(backend.credentialSaves.single.endpoint, plan);
    });

    testWidgets('the billing row switches by hand and keeps the choice', (
      tester,
    ) async {
      final backend = zhipu((_) => noPlan);
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('按量付费 · 扣账户余额'), findsOneWidget);
      expect(_key('provider.planTips'), findsNothing);
      await tester.tap(_key('provider.billing'));
      await tester.pumpAndSettle();
      expect(find.text('智谱 GLM Coding Plan · 扣套餐额度'), findsOneWidget);
      await _test(tester);
      // The plan refuses this key, but the hand-made choice is not undone.
      expect(backend.credentialSaves.where((i) => i.endpoint == pay), isEmpty);
      expect(find.text('智谱 GLM Coding Plan · 扣套餐额度'), findsOneWidget);
    });

    testWidgets('saving straight after pasting asks the plan address once', (
      tester,
    ) async {
      final backend = zhipu((_) => noPlan);
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      // Well inside the pause that would start a check of its own.
      await _test(tester);
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(backend.probeCalls.where((i) => i.endpoint == plan), hasLength(1));
      expect(backend.credentialSaves.single.endpoint, pay);
    });

    testWidgets('an answer for a provider left meanwhile is dropped', (
      tester,
    ) async {
      final hold = Completer<void>();
      final backend = zhipu((_) => const ProbeToolCalled())
        ..probeGate = hold.future;
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await tester.pump(const Duration(seconds: 1));
      expect(backend.probeCalls, hasLength(1));
      await _chip(tester, 'deepseek');
      await _type(tester, 'provider.key', 'abc.def');
      hold.complete();
      await tester.pumpAndSettle();
      expect(_chipSelected(tester, 'deepseek'), isTrue);
      expect(_key('provider.billing'), findsNothing);
    });

    testWidgets('clearing the key goes back to waiting for one', (
      tester,
    ) async {
      final backend = zhipu((_) => const ProbeToolCalled());
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.text('智谱 GLM Coding Plan · 扣套餐额度'), findsOneWidget);
      await _type(tester, 'provider.key', '');
      await tester.pumpAndSettle();
      expect(find.text('贴 Key 后自动判断扣套餐还是扣余额'), findsOneWidget);
      expect(_key('provider.planTips'), findsNothing);
    });

    testWidgets('an unclear answer claims neither half', (tester) async {
      final backend = zhipu(
        (_) => const ProbeFailed(AgentFailure('network_unavailable')),
      );
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await tester.pump(const Duration(seconds: 1));
      await tester.pumpAndSettle();
      expect(find.textContaining('没能确认'), findsOneWidget);
      expect(find.textContaining('扣套餐额度'), findsNothing);
    });

    testWidgets('a model typed by hand survives the move to the plan', (
      tester,
    ) async {
      final backend = zhipu((_) => const ProbeToolCalled());
      await _open(tester, backend);
      await _chip(tester, 'zhipu');
      await _type(tester, 'provider.key', 'abc.def');
      await tester.tap(_key('provider.manual'));
      await tester.pump();
      await _type(tester, 'provider.model', 'glm-4.6');
      await _test(tester);
      expect(backend.credentialSaves.single.endpoint, plan);
      expect(backend.credentialSaves.single.model, 'glm-4.6');
    });

    testWidgets('Command Code makes no claim about billing', (tester) async {
      await _open(tester, _Backend());
      await _chip(tester, 'commandcode');
      expect(_key('provider.billing'), findsNothing);
    });

    testWidgets('Bailian plan keys are told apart by their prefix', (
      tester,
    ) async {
      await _open(tester, _Backend());
      expect(_key('provider.chip.bailian-coding'), findsNothing);
      await _chip(tester, 'qwen');
      await _type(tester, 'provider.key', 'sk-sp-abc');
      expect(find.textContaining('Coding Plan · 扣套餐额度'), findsOneWidget);
      await _type(tester, 'provider.key', 'sk-abc');
      expect(find.text('按量付费 · 扣账户余额'), findsOneWidget);
    });

    testWidgets('a plan-only provider says so without asking', (tester) async {
      await _open(tester, _Backend());
      await _chip(tester, 'opencode-go');
      expect(find.text('OpenCode Go · 扣套餐额度'), findsOneWidget);
      expect(_key('provider.planTips'), findsOneWidget);
      await _chip(tester, 'deepseek');
      expect(_key('provider.billing'), findsNothing);
      expect(_key('provider.planTips'), findsNothing);
    });

    testWidgets('other providers send no plan request', (tester) async {
      final backend = _Backend()
        ..lister = (_) => ModelListOk([_m('deepseek-v3.1')]);
      await _open(tester, backend);
      await _chip(tester, 'deepseek');
      await _type(tester, 'provider.key', 'sk-deep');
      await _test(tester);
      expect(backend.probeCalls.map((i) => i.endpoint).toSet(), {
        'https://api.deepseek.com',
      });
    });
  });

  testWidgets('credential setup opens the full page, not a dialog', (
    tester,
  ) async {
    await _open(tester, _Backend());
    expect(find.byType(ProviderSetupPage), findsOneWidget);
    expect(find.byType(AlertDialog), findsNothing);
    expect(find.text('配置密钥'), findsOneWidget);
    expect(find.text('填 API Key'), findsOneWidget);
    // Chips are tiled with Wrap, one per preset plus Custom.
    final wrap = find.ancestor(
      of: _key('provider.chip.deepseek'),
      matching: find.byType(Wrap),
    );
    expect(wrap, findsOneWidget);
    expect(
      find.descendant(
        of: wrap,
        matching: find.byWidgetPredicate(
          (w) =>
              w.key is ValueKey<String> &&
              (w.key! as ValueKey<String>).value.startsWith('provider.chip.'),
        ),
      ),
      // Plans sold beside pay-as-you-go share their brand's chip.
      findsNWidgets(
        modelPresets.where((p) => ModelPreset.chipOf(p.id) == null).length + 1,
      ),
    );
    for (final preset in modelPresets) {
      if (ModelPreset.chipOf(preset.id) != null) continue;
      expect(
        find.text(preset.shortLabel('zh')),
        findsWidgets,
        reason: preset.id,
      );
    }
    expect(_key('provider.baseUrl'), findsNothing);
    expect(_key('provider.model'), findsNothing);
    expect(find.text('用账号登录 · 不用填 Key'), findsNothing);
    // Back returns to the caller.
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.byType(ProviderSetupPage), findsNothing);
  });

  testWidgets('merged keys are mentioned once, quietly', (tester) async {
    final backend = _Backend()..mergeNotice = true;
    await _open(tester, backend);
    expect(_key('provider.mergeNotice'), findsOneWidget);
    expect(find.text('同一厂商的多把密钥已合并为一把。'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(_key('provider.mergeNotice'), findsNothing);
    await tester.pageBack();
    await tester.pumpAndSettle();

    await _open(tester, _Backend()..mergeNotice = true, language: 'en');
    expect(
      find.text('Several keys for one provider were merged into one.'),
      findsOneWidget,
    );
  });

  testWidgets('opens straight into the saved list, form folded', (
    tester,
  ) async {
    final backend = _SlowSavedBackend(
      saved: [
        const SavedProvider(
          id: 'a',
          endpoint: _openRouter,
          label: 'OpenRouter',
        ),
      ],
    );
    await tester.pumpWidget(
      MaterialApp(
        theme: novaTheme(),
        home: Scaffold(
          body: Builder(
            builder: (context) => TextButton(
              onPressed: () async => showProviderSetupPage(
                context,
                backend,
                await backend.load(),
                language: 'zh',
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    // The first frames of the push: no add form that later folds away.
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      if (find.byType(ProviderSetupPage).evaluate().isNotEmpty) break;
    }
    expect(find.byType(ProviderSetupPage), findsOneWidget);
    expect(_key('provider.saved.a'), findsOneWidget);
    expect(_key('provider.key'), findsNothing);
    await tester.pumpAndSettle();
    expect(_key('provider.saved.a'), findsOneWidget);
    expect(_key('provider.key'), findsNothing);
  });

  testWidgets('saved providers and chips show the provider logo', (
    tester,
  ) async {
    await _open(
      tester,
      _Backend(
        saved: [
          const SavedProvider(
            id: 'a',
            endpoint: _openRouter,
            label: 'OpenRouter',
          ),
          const SavedProvider(
            id: 'b',
            endpoint: 'https://llm.example.test/v1',
            label: 'example',
          ),
        ],
      ),
    );
    Iterable<String> assets(String key) => tester
        .widgetList<Image>(
          find.descendant(of: _key(key), matching: find.byType(Image)),
        )
        .map((i) => (i.image as AssetImage).assetName);
    expect(assets('provider.saved.a'), ['assets/providers/openrouter.png']);
    expect(assets('provider.saved.b'), isEmpty);
    expect(
      tester
          .getSize(
            find.descendant(
              of: _key('provider.saved.a'),
              matching: find.byType(ProviderLogo),
            ),
          )
          .width,
      30,
    );
    expect(
      find.descendant(of: _key('provider.saved.b'), matching: find.text('E')),
      findsOneWidget,
    );
    await tester.tap(_key('provider.add'));
    await tester.pumpAndSettle();
    expect(assets('provider.chip.deepseek'), ['assets/providers/deepseek.png']);
  });

  testWidgets('English readers get English provider names', (tester) async {
    await _open(tester, _Backend(), language: 'en');
    for (final id in [
      'qwen',
      'moonshot-cn',
      'zhipu',
      'ark',
      'stepfun',
      'hunyuan',
      'qianfan',
    ]) {
      final preset = ModelPreset.byId(id)!;
      expect(preset.nameEn, isNotNull, reason: id);
      // Chips carry the brand alone, in English for English readers.
      expect(
        find.descendant(
          of: _key('provider.chip.$id'),
          matching: find.text(preset.shortLabel('en')),
        ),
        findsOneWidget,
        reason: id,
      );
      expect(find.text(preset.name), findsNothing, reason: id);
    }
  });

  testWidgets('OpenCode Go is hidden on iOS, where chat cannot send its '
      'session header', (tester) async {
    debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
    addTearDown(() => debugDefaultTargetPlatformOverride = null);
    await _open(tester, _Backend());
    expect(_key('provider.chip.opencode-go'), findsNothing);
    expect(_key('provider.chip.deepseek'), findsOneWidget);
    expect(_key('provider.chip.custom'), findsOneWidget);
    debugDefaultTargetPlatformOverride = null;
    await tester.pageBack();
    await tester.pumpAndSettle();
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(_key('provider.chip.opencode-go'), findsOneWidget);
  });

  testWidgets('the ChatGPT sign-in group reuses the supplied sign-in', (
    tester,
  ) async {
    var calls = 0;
    await _open(
      tester,
      _Backend(),
      onChatGpt: (_) async {
        calls++;
        return true;
      },
    );
    expect(find.text('用账号登录 · 不用填 Key'), findsOneWidget);
    expect(find.text('用 Plus / Pro 套餐的额度'), findsOneWidget);
    await tester.tap(_key('provider.chatgpt'));
    await tester.pumpAndSettle();
    expect(calls, 1);
    // A signed-in account closes the page.
    expect(find.byType(ProviderSetupPage), findsNothing);
  });

  testWidgets('the key can be shown and hidden', (tester) async {
    await _open(tester, _Backend());
    bool obscured() =>
        tester.widget<TextField>(_key('provider.key')).obscureText;
    expect(obscured(), isTrue);
    final semantics = tester.ensureSemantics();
    SemanticsNode toggle() => tester.getSemantics(_key('provider.key.toggle'));
    expect(
      toggle().getSemanticsData().flagsCollection.isToggled,
      Tristate.isFalse,
    );
    await tester.tap(_key('provider.key.toggle'));
    await tester.pump();
    expect(obscured(), isFalse);
    expect(find.text('隐藏'), findsOneWidget);
    expect(
      toggle().getSemanticsData().flagsCollection.isToggled,
      Tristate.isTrue,
    );
    await tester.tap(_key('provider.key.toggle'));
    await tester.pump();
    expect(obscured(), isTrue);
    semantics.dispose();
  });

  testWidgets('Test and save validates the key without switching the model', (
    tester,
  ) async {
    final backend = _Backend()
      ..lister = (_) => ModelListOk([
        _m('other-model', tools: true),
        _m('deepseek-chat'),
        _m('deepseek-v3.1'),
      ]);
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    expect(_enabled(tester), isFalse);
    await _type(tester, 'provider.key', ' sk-deep ');
    expect(_enabled(tester), isTrue);
    await _test(tester);
    expect(backend.listCalls.single.endpoint, 'https://api.deepseek.com');
    expect(backend.listCalls.single.newKey, 'sk-deep');
    expect(backend.probeCalls.map((i) => i.model), ['deepseek-v3.1']);
    expect(backend.saves, isEmpty);
    final saved = backend.credentialSaves.single;
    expect(saved.providerId, 'deepseek');
    expect(saved.endpoint, 'https://api.deepseek.com');
    expect(saved.model, 'deepseek-v3.1');
    expect(saved.newKey, 'sk-deep');
    expect(saved.protocol, ModelProtocol.chatCompletions);
    expect(backend.model, 'openai/gpt-4.1-mini');
    expect(backend.endpoint, _openRouter);
    expect(find.byType(ProviderSetupPage), findsOneWidget);
    expect(find.textContaining('当前模型未更改'), findsOneWidget);
  });

  testWidgets(
    'switching provider clears a typed key and swaps the model hint',
    (tester) async {
      await _open(tester, _Backend());
      await _type(tester, 'provider.key', 'old-provider-key');
      await _chip(tester, 'deepseek');
      expect(
        tester.widget<TextField>(_key('provider.key')).controller!.text,
        '',
      );
      expect(find.text('Qwen'), findsOneWidget);
    },
  );

  testWidgets(
    'a rejected first model is reported without changing the selected model',
    (tester) async {
      final backend = _Backend()
        ..lister = ((_) => ModelListOk([_m('deepseek-v4'), _m('deepseek-v3')]))
        ..prober = (input) => input.model == 'deepseek-v4'
            ? const ProbeNoToolCall()
            : const ProbeToolCalled();
      await _open(tester, backend);
      await _chip(tester, 'deepseek');
      await _type(tester, 'provider.key', 'sk');
      await _test(tester);
      expect(backend.probeCalls.map((i) => i.model), [
        'deepseek-v4',
        'deepseek-v3',
      ]);
      expect(backend.credentialSaves.single.model, 'deepseek-v3');
      // The note explains the fallback, so the page stays.
      expect(find.byType(ProviderSetupPage), findsOneWidget);
      expect(find.textContaining('deepseek-v4 没测试通过'), findsOneWidget);
      expect(find.textContaining('「deepseek-v3」测试通过，密钥已保存'), findsOneWidget);
      expect(find.byKey(const ValueKey('provider.saved.id-0')), findsOneWidget);
    },
  );

  testWidgets('no model calling the tool keeps the key but selects nothing', (
    tester,
  ) async {
    final backend = _Backend()
      ..lister = ((_) => ModelListOk([_m('deepseek-a'), _m('deepseek-b')]))
      ..prober = ((_) => const ProbeNoToolCall());
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'sk');
    await _test(tester);
    expect(backend.saves, isEmpty);
    expect(backend.credentialSaves.single.newKey, 'sk');
    expect(find.textContaining('服务商已连上'), findsOneWidget);
    expect(
      find.textContaining('试了 deepseek-a、deepseek-b，都没测试通过'),
      findsOneWidget,
    );
  });

  testWidgets('models the provider never answered about store nothing', (
    tester,
  ) async {
    // Every listed model names another protocol, so none is even tried.
    final backend = _Backend()
      ..lister = ((_) => const ModelListOk([
        ListedModel(id: 'deepseek-a', protocols: [WireProtocol.messages]),
      ]));
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'sk-unproven');
    await _test(tester);
    expect(backend.probeCalls, isEmpty);
    expect(backend.saves, isEmpty);
    expect(backend.credentialSaves, isEmpty);
    expect(_key('provider.failed'), findsOneWidget);
    expect(find.textContaining('都要用 NearSide 还不支持的接口'), findsOneWidget);
    expect(find.text('服务商'), findsNothing);

    // Only server errors: also unproven.
    backend
      ..lister = ((_) => ModelListOk([_m('deepseek-a'), _m('deepseek-b')]))
      ..prober = ((_) => ProbeFailed(
        const ModelRequestFailure('model_http_500', status: 500, body: '{}'),
      ));
    await _test(tester);
    expect(backend.credentialSaves, isEmpty);
    expect(_key('provider.failed'), findsOneWidget);

    // The provider says the model is not available: it read the key.
    backend.prober = (_) => ProbeFailed(
      const ModelRequestFailure(
        'model_http_403',
        status: 403,
        body: '{"error":{"message":"no access to model deepseek-a"}}',
      ),
    );
    await _test(tester);
    expect(backend.saves, isEmpty);
    expect(backend.credentialSaves.single.newKey, 'sk-unproven');
  });

  test('the example model is the preset\'s own recommended model', () {
    const copy = ProviderSetupCopy('en');
    expect(
      copy.exampleModel(ProviderKind.anthropic),
      'e.g. ${ModelPreset.byId('anthropic')!.recommendedModels.first}',
    );
    expect(
      copy.exampleModel(ProviderKind.gemini),
      'e.g. ${ModelPreset.byId('gemini')!.recommendedModels.first}',
    );
    expect(
      copy.exampleModel(ProviderKind.openAiResponses),
      'e.g. ${ModelPreset.byId('openai')!.recommendedModels.first}',
    );
    expect(
      ProviderSetupCopy('zh').exampleModel(ProviderKind.anthropic),
      '例如 claude-sonnet-5-5',
    );
  });

  testWidgets('the Test and save note says what is stored when', (
    tester,
  ) async {
    await _open(tester, _Backend());
    // A short note: what the test does, that the current model stays, and
    // the gate (nothing is saved when no model answers).
    expect(find.textContaining('验证 Key'), findsOneWidget);
    expect(find.textContaining('不会切换你正在用的模型'), findsOneWidget);
    expect(find.textContaining('没有模型回应就不保存'), findsOneWidget);
    expect(find.textContaining('都成了才保存'), findsNothing);
  });

  testWidgets('Test and save drops the keyboard', (tester) async {
    final gate = Completer<void>();
    final backend = _Backend()
      ..gate = gate.future
      ..lister = ((_) => ModelListOk([_m('deepseek-a')]));
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'sk');
    bool focused() => tester
        .widget<EditableText>(
          find.descendant(
            of: _key('provider.key'),
            matching: find.byType(EditableText),
          ),
        )
        .focusNode
        .hasFocus;
    expect(focused(), isTrue);
    await tester.tap(_key('provider.test'));
    await tester.pump();
    expect(find.text('正在测试…'), findsOneWidget);
    expect(focused(), isFalse);
    gate.complete();
    await tester.pumpAndSettle();
  });

  testWidgets('a rejected key blocks the save and names the reason', (
    tester,
  ) async {
    final backend = _Backend()
      ..lister = ((_) => ModelListOk([_m('deepseek-a')]))
      ..prober = (_) => ProbeFailed(
        const ModelRequestFailure('model_http_401', status: 401, body: '{}'),
      );
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'bad');
    await _test(tester);
    expect(backend.saves, isEmpty);
    expect(backend.credentialSaves, isEmpty);
    expect(_key('provider.failed'), findsOneWidget);
    expect(find.textContaining('API Key 无效或没有权限'), findsOneWidget);
    expect(_enabled(tester), isTrue);
  });

  testWidgets('a failing list reports why and opens the model name field', (
    tester,
  ) async {
    final backend = _Backend()
      ..lister = ((_) => const ModelListFailed(ListFailure.auth, status: 401));
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'bad');
    await _test(tester);
    expect(find.textContaining('连接失败：API Key 无效或没有权限'), findsOneWidget);
    expect(backend.probeCalls, isEmpty);
    expect(_key('provider.model'), findsOneWidget);
  });

  testWidgets('a typed model name is tried alone even if listing fails', (
    tester,
  ) async {
    final backend = _Backend()
      ..lister = ((_) =>
          const ModelListFailed(ListFailure.server, status: 500));
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'sk');
    await tester.tap(_key('provider.manual'));
    await tester.pump();
    expect(find.text('不填模型名'), findsOneWidget);
    expect(_key('provider.manualNote'), findsOneWidget);
    await _type(tester, 'provider.model', 'my-model');
    await _test(tester);
    expect(backend.probeCalls.map((i) => i.model), ['my-model']);
    expect(backend.credentialSaves.single.model, 'my-model');
    expect(backend.credentialSaves.single.newKey, 'sk');
  });

  testWidgets(
    'a typed model without tools keeps the provider but not the model',
    (tester) async {
      final backend = _Backend()..prober = ((_) => const ProbeNoToolCall());
      await _open(tester, backend);
      await _chip(tester, 'deepseek');
      await _type(tester, 'provider.key', 'sk');
      await tester.tap(_key('provider.manual'));
      await tester.pump();
      await _type(tester, 'provider.model', 'chatty');
      await _test(tester);
      expect(backend.saves, isEmpty);
      expect(backend.credentialSaves, hasLength(1));
      expect(find.textContaining('chatty 没有调用工具'), findsOneWidget);
    },
  );

  testWidgets('an empty list asks for a model name, then probes it', (
    tester,
  ) async {
    final backend = _Backend();
    await _open(tester, backend);
    await _chip(tester, 'ark');
    await _type(tester, 'provider.key', 'sk');
    await _test(tester);
    expect(backend.probeCalls, isEmpty);
    expect(_key('provider.noList'), findsOneWidget);
    expect(find.textContaining('这家没有列出模型'), findsOneWidget);
    expect(_key('provider.manual'), findsNothing);
    expect(_enabled(tester), isFalse);
    await _type(tester, 'provider.model', 'ep-123');
    expect(_enabled(tester), isTrue);
    await _test(tester);
    expect(backend.probeCalls.single.model, 'ep-123');
    expect(backend.credentialSaves.single.model, 'ep-123');
  });

  testWidgets('a probe failure for a missing model names the example', (
    tester,
  ) async {
    final backend = _Backend()
      ..prober = (_) => ProbeFailed(
        const ModelRequestFailure('model_not_found', status: 404, body: '{}'),
      );
    await _open(tester, backend);
    await _chip(tester, 'ark');
    await _type(tester, 'provider.key', 'sk');
    await _test(tester);
    await _type(tester, 'provider.model', 'nope');
    await _test(tester);
    expect(find.textContaining('模型「nope」不存在'), findsOneWidget);
    expect(backend.saves, isEmpty);
  });

  testWidgets('editing while a test runs discards its result', (tester) async {
    final gate = Completer<void>();
    final backend = _Backend()
      ..gate = gate.future
      ..lister = ((_) => ModelListOk([_m('deepseek-a')]));
    await _open(tester, backend);
    await _chip(tester, 'deepseek');
    await _type(tester, 'provider.key', 'first');
    await tester.tap(_key('provider.test'));
    await tester.pump();
    expect(find.text('正在测试…'), findsOneWidget);
    await _type(tester, 'provider.key', 'second');
    expect(find.text('测试并保存'), findsOneWidget);
    gate.complete();
    await tester.pumpAndSettle();
    expect(backend.probeCalls, isEmpty);
    expect(backend.saves, isEmpty);
    expect(find.byType(ProviderSetupPage), findsOneWidget);
    expect(
      tester.widget<TextField>(_key('provider.key')).controller!.text,
      'second',
    );
  });

  testWidgets('a saved key lets a blank key field test; custom shows the URL', (
    tester,
  ) async {
    final backend = _Backend(
      endpoint: 'https://model.example/v1/chat/completions',
      model: 'm',
      keyed: {'https://model.example/v1/chat/completions'},
    );
    await _open(tester, backend);
    expect(_key('provider.baseUrl'), findsOneWidget);
    expect(
      tester.widget<TextField>(_key('provider.baseUrl')).controller!.text,
      'https://model.example/v1/chat/completions',
    );
    expect(find.text('Chat Completions'), findsOneWidget);
    expect(find.text('Responses'), findsOneWidget);
    expect(_enabled(tester), isTrue);
    // A saved key belongs to its endpoint only.
    await _type(tester, 'provider.baseUrl', 'https://other.example/v1');
    expect(_enabled(tester), isFalse);
    await _type(tester, 'provider.baseUrl', 'other.example/v1');
    expect(find.text('接口地址要以 http:// 或 https:// 开头'), findsOneWidget);
    await _type(tester, 'provider.baseUrl', '');
    expect(_enabled(tester), isFalse);
  });

  testWidgets('editing a custom URL clears a typed key', (tester) async {
    await _open(
      tester,
      _Backend(endpoint: 'https://model.example/v1', model: 'm'),
    );
    await _type(tester, 'provider.key', 'typed-key');
    await _type(tester, 'provider.baseUrl', 'https://other.example/v1');
    expect(tester.widget<TextField>(_key('provider.key')).controller!.text, '');
  });

  testWidgets(
    'a configured provider opens the list and keeps the form closed',
    (tester) async {
      final backend = _Backend(
        saved: [
          const SavedProvider(
            id: 'x',
            endpoint: _openRouter,
            label: 'OpenRouter',
          ),
        ],
        keyed: {_openRouter},
      );
      await _open(tester, backend);
      expect(_key('provider.baseUrl'), findsNothing);
      expect(_key('provider.test'), findsNothing);
      expect(_key('provider.add'), findsOneWidget);
      await tester.tap(_key('provider.add'));
      await tester.pumpAndSettle();
      expect(_key('provider.test'), findsOneWidget);
      expect(_key('provider.add'), findsNothing);
      // The saved key counts for the preset the page opened on.
      expect(_enabled(tester), isTrue);
    },
  );

  testWidgets('an official address typed as custom suggests the preset', (
    tester,
  ) async {
    final backend = _Backend(endpoint: 'https://model.example/v1', model: 'm');
    await _open(tester, backend);
    expect(_key('provider.suggestion'), findsNothing);
    await _type(tester, 'provider.baseUrl', 'https://api.deepseek.com/v1');
    await _type(tester, 'provider.key', 'typed-key');
    expect(_key('provider.suggestion'), findsOneWidget);
    expect(find.textContaining('「DeepSeek」的官方地址'), findsOneWidget);
    await tester.tap(_key('provider.usePreset'));
    await tester.pumpAndSettle();
    expect(_key('provider.suggestion'), findsNothing);
    expect(_key('provider.baseUrl'), findsNothing);
    // The key typed so far is kept when switching to the preset.
    expect(
      tester.widget<TextField>(_key('provider.key')).controller!.text,
      'typed-key',
    );
  });

  testWidgets('a plain-http network address is flagged and not testable', (
    tester,
  ) async {
    await _open(tester, _Backend());
    await _chip(tester, 'custom');
    await _type(tester, 'provider.baseUrl', 'http://192.168.1.20:11434/v1');
    expect(_key('provider.unencrypted'), findsOneWidget);
    expect(find.textContaining('这个地址不加密'), findsOneWidget);
    expect(_enabled(tester), isFalse);
    await _type(tester, 'provider.baseUrl', 'https://models.lan/v1');
    expect(_key('provider.unencrypted'), findsNothing);
    await _type(tester, 'provider.key', 'k');
    expect(_enabled(tester), isTrue);
  });

  testWidgets('a custom loopback address may also go without a key', (
    tester,
  ) async {
    await _open(
      tester,
      _Backend(endpoint: 'http://localhost:8080/v1', model: 'm'),
    );
    expect(_enabled(tester), isTrue);
    await _type(tester, 'provider.baseUrl', 'https://remote.example/v1');
    expect(_enabled(tester), isFalse);
  });

  testWidgets('the credential manager link refreshes the saved list', (
    tester,
  ) async {
    final backend = _Backend();
    var opened = 0;
    await _open(
      tester,
      backend,
      onManageCredentials: (_) async {
        opened++;
        backend.saved.add(
          const SavedProvider(
            id: 'v',
            endpoint: 'https://api.groq.com/openai/v1',
            label: 'Groq',
          ),
        );
      },
    );
    expect(find.text('服务商'), findsNothing);
    await tester.tap(_key('model.credentials'));
    await tester.pumpAndSettle();
    expect(opened, 1);
    expect(find.byKey(const ValueKey('provider.saved.v')), findsOneWidget);
  });

  group('provider detail', () {
    _Backend withProviders({String? current}) {
      final backend =
          _Backend(
              endpoint: current ?? 'https://api.deepseek.com',
              model: 'deepseek-chat',
              saved: [
                const SavedProvider(
                  id: 'a',
                  endpoint: 'https://api.deepseek.com',
                  label: 'DeepSeek',
                ),
                const SavedProvider(
                  id: 'b',
                  endpoint: 'https://api.groq.com/openai/v1',
                  label: 'Groq',
                ),
              ],
              keyed: {
                'https://api.deepseek.com',
                'https://api.groq.com/openai/v1',
              },
            )
            ..lister = (input) => ModelListOk([
              const ListedModel(
                id: 'm-1',
                toolCalls: true,
                contextTokens: 131072,
                vision: true,
                reasoning: true,
              ),
              _m('m-2'),
              _m('m-3', tools: false),
              _m('m-4', tools: true),
              _m('m-5'),
            ]);
      return backend;
    }

    testWidgets('lists providers; detail shows status, address, key and tags', (
      tester,
    ) async {
      await _open(tester, withProviders());
      expect(find.text('DeepSeek'), findsOneWidget);
      expect(find.textContaining('正在使用 deepseek-chat'), findsOneWidget);
      expect(find.textContaining('api.groq.com/openai/v1'), findsOneWidget);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      expect(find.byType(ProviderDetailPage), findsOneWidget);
      expect(find.text('已连接'), findsOneWidget);
      expect(find.text('api.groq.com/openai/v1'), findsOneWidget);
      expect(
        find.descendant(
          of: _key('provider.key.row'),
          matching: find.text('已配置'),
        ),
        findsOneWidget,
      );
      // Three previews, the rest behind "view all".
      expect(find.byKey(const ValueKey('provider.model.m-1')), findsOneWidget);
      // Models that can use tools are listed first; m-3 cannot.
      expect(find.byKey(const ValueKey('provider.model.m-4')), findsOneWidget);
      expect(find.byKey(const ValueKey('provider.model.m-3')), findsNothing);
      expect(find.text('查看全部 5 个'), findsOneWidget);
      // Capabilities the listing stated are plain; the rest say 未确认.
      expect(find.text('工具调用'), findsWidgets);
      expect(find.text('工具调用 · 未确认'), findsWidgets);
      expect(find.text('看图'), findsOneWidget);
      expect(find.text('推理'), findsOneWidget);
      expect(find.text('128K'), findsOneWidget);
      await tester.tap(_key('provider.viewAll'));
      await tester.pumpAndSettle();
      expect(find.text('Groq · 全部模型'), findsOneWidget);
      expect(find.byKey(const ValueKey('provider.model.m-5')), findsOneWidget);
      expect(find.text('不支持工具调用'), findsOneWidget);
    });

    testWidgets('a failing list shows the reason, a missing list explains', (
      tester,
    ) async {
      final backend = withProviders()
        ..lister = ((_) =>
            const ModelListFailed(ListFailure.auth, status: 401));
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      expect(find.text('列模型失败'), findsOneWidget);
      expect(find.textContaining('API Key 无效或没有权限'), findsOneWidget);
      backend.lister = (_) =>
          const ModelListFailed(ListFailure.notSupported, status: 404);
      await tester.tap(find.text('刷新'));
      await tester.pumpAndSettle();
      expect(find.text('已连接'), findsOneWidget);
      expect(_key('provider.noListNote'), findsOneWidget);
    });

    testWidgets('credential model details cannot switch the selected model', (
      tester,
    ) async {
      final backend = withProviders();
      await _open(tester, backend);
      await tester.tap(_key('provider.saved.b'));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.model.m-1'));
      await tester.pumpAndSettle();
      expect(_key('provider.model.use'), findsNothing);
      expect(find.textContaining('这里只查看模型能力'), findsOneWidget);
      expect(backend.probeCalls, isEmpty);
      expect(backend.saves, isEmpty);
      expect(backend.model, 'deepseek-chat');
    });

    testWidgets('a custom Responses provider keeps its protocol', (
      tester,
    ) async {
      final backend = withProviders();
      backend.saved.add(
        const SavedProvider(
          id: 'c',
          endpoint: 'https://relay.example/v1',
          label: 'relay.example',
          protocol: ModelProtocol.responses,
        ),
      );
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.c')));
      await tester.pumpAndSettle();
      expect(
        tester.widget<ChoiceChip>(_key('provider.protocol.responses')).selected,
        isTrue,
      );
      expect(backend.listCalls.last.protocol, ModelProtocol.responses);
      await tester.tap(find.byKey(const ValueKey('provider.model.m-1')));
      await tester.pumpAndSettle();
      expect(_key('provider.model.use'), findsNothing);
      expect(backend.saves, isEmpty);
    });

    testWidgets('changing the key stores it without choosing a model', (
      tester,
    ) async {
      final backend = withProviders();
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.key.row'));
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(_key('credential.secret')).obscureText,
        isTrue,
      );
      await tester.enterText(_key('credential.secret'), '  new-secret ');
      await tester.tap(_key('credential.secret.toggle'));
      await tester.pump();
      expect(
        tester.widget<TextField>(_key('credential.secret')).obscureText,
        isFalse,
      );
      await tester.pump();
      await tester.tap(_saveKey);
      await tester.pumpAndSettle();
      // The new key was listed and tried before it replaced the stored one.
      expect(backend.listCalls.map((c) => c.newKey), contains('new-secret'));
      expect(backend.probeCalls.single.newKey, 'new-secret');
      expect(backend.credentialSaves.single.newKey, 'new-secret');
      expect(
        backend.credentialSaves.single.endpoint,
        'https://api.groq.com/openai/v1',
      );
      expect(backend.saves, isEmpty);
    });

    testWidgets('a key with a control character is rejected before any call', (
      tester,
    ) async {
      final backend = withProviders();
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.key.row'));
      await tester.pumpAndSettle();
      final listed = backend.listCalls.length;
      await tester.enterText(_key('credential.secret'), 'sk_a\tsk_b');
      await tester.pump();
      await tester.tap(_saveKey);
      await tester.pumpAndSettle();
      expect(backend.listCalls, hasLength(listed));
      expect(backend.probeCalls, isEmpty);
      expect(backend.credentialSaves, isEmpty);
      expect(find.byKey(const ValueKey('credential.error')), findsOneWidget);
    });

    testWidgets('a new key the provider rejects does not replace the old', (
      tester,
    ) async {
      final backend = withProviders()
        ..prober = ((_) => ProbeFailed(
          const ModelRequestFailure('model_http_401', status: 401, body: '{}'),
        ));
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.key.row'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('credential.secret'), 'typo');
      await tester.pump();
      await tester.tap(_saveKey);
      await tester.pumpAndSettle();
      expect(backend.credentialSaves, isEmpty);
      expect(find.textContaining('API Key 无效或没有权限'), findsOneWidget);

      // A listing that refuses the key stops before any probe.
      backend.probeCalls.clear();
      backend.lister = (_) =>
          const ModelListFailed(ListFailure.auth, status: 401);
      await tester.enterText(_key('credential.secret'), 'typo2');
      await tester.pump();
      await tester.tap(_saveKey);
      await tester.pumpAndSettle();
      expect(backend.probeCalls, isEmpty);
      expect(backend.credentialSaves, isEmpty);
    });

    testWidgets('a provider whose models all use another API keeps its key', (
      tester,
    ) async {
      final backend = withProviders()
        ..lister = ((_) => const ModelListOk([
          ListedModel(id: 'x-1', protocols: [WireProtocol.messages]),
        ]));
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.key.row'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('credential.secret'), 'k-wrong-api');
      await tester.pump();
      await tester.tap(_saveKey);
      await tester.pumpAndSettle();
      expect(backend.probeCalls, isEmpty);
      expect(backend.credentialSaves, isEmpty);
      expect(find.textContaining('都要用 NearSide 还不支持的接口'), findsOneWidget);
    });

    group('a new key with nothing to test it on', () {
      _Backend relay() {
        final backend = withProviders()
          ..saved.add(
            const SavedProvider(
              id: 'c',
              endpoint: 'https://relay.example/v1',
              label: 'relay.example',
            ),
          )
          ..lister = ((_) => const ModelListOk([]));
        return backend;
      }

      Future<void> openKeyDialog(WidgetTester tester, _Backend backend) async {
        await _open(tester, backend);
        await tester.tap(find.byKey(const ValueKey('provider.saved.c')));
        await tester.pumpAndSettle();
        await tester.tap(_key('provider.key.row'));
        await tester.pumpAndSettle();
      }

      testWidgets('is not stored until a typed model name works', (
        tester,
      ) async {
        final backend = relay();
        await openKeyDialog(tester, backend);
        expect(_key('credential.model'), findsNothing);
        await tester.enterText(_key('credential.secret'), 'k-new');
        await tester.pump();
        await tester.tap(_saveKey);
        await tester.pumpAndSettle();
        // Nothing was probed or stored; the dialog asks for a model name.
        expect(backend.probeCalls, isEmpty);
        expect(backend.credentialSaves, isEmpty);
        expect(_key('credential.model'), findsOneWidget);
        expect(find.textContaining('填一个模型名'), findsOneWidget);
        expect(
          tester.widget<TextField>(_key('credential.secret')).controller!.text,
          'k-new',
        );

        // A model the provider rejects with the key leaves the old key alone.
        backend.prober = (_) => ProbeFailed(
          const ModelRequestFailure('model_http_401', status: 401, body: '{}'),
        );
        await tester.enterText(_key('credential.model'), 'typed-model');
        await tester.pump();
        await tester.tap(_saveKey);
        await tester.pumpAndSettle();
        expect(backend.probeCalls.single.model, 'typed-model');
        expect(backend.probeCalls.single.newKey, 'k-new');
        expect(backend.credentialSaves, isEmpty);
        expect(find.textContaining('API Key 无效或没有权限'), findsOneWidget);

        // A model that answers proves the key, and only then is it stored.
        backend.probeCalls.clear();
        backend.prober = (_) => const ProbeToolCalled();
        await tester.enterText(_key('credential.model'), 'typed-model');
        await tester.pump();
        await tester.tap(_saveKey);
        await tester.pumpAndSettle();
        expect(backend.probeCalls.single.model, 'typed-model');
        expect(backend.credentialSaves.single.newKey, 'k-new');
        expect(
          backend.credentialSaves.single.endpoint,
          'https://relay.example/v1',
        );
      });

      testWidgets('cancelling the model prompt leaves the old key', (
        tester,
      ) async {
        final backend = relay();
        await openKeyDialog(tester, backend);
        await tester.enterText(_key('credential.secret'), 'k-new');
        await tester.pump();
        await tester.tap(_saveKey);
        await tester.pumpAndSettle();
        await tester.tap(find.text('取消').last);
        await tester.pumpAndSettle();
        expect(backend.probeCalls, isEmpty);
        expect(backend.credentialSaves, isEmpty);
      });
    });

    testWidgets('a custom provider can be declared as Responses again', (
      tester,
    ) async {
      final backend = withProviders();
      backend.saved.add(
        const SavedProvider(
          id: 'c',
          endpoint: 'https://relay.example/v1',
          label: 'relay.example',
        ),
      );
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.c')));
      await tester.pumpAndSettle();
      // Presets have a fixed API; a custom endpoint chooses.
      expect(
        tester
            .widget<ChoiceChip>(_key('provider.protocol.chatCompletions'))
            .selected,
        isTrue,
      );
      await tester.tap(_key('provider.protocol.responses'));
      await tester.pumpAndSettle();
      expect(backend.credentialSaves.single.protocol, ModelProtocol.responses);
      expect(backend.credentialSaves.single.newKey, isEmpty);
      expect(
        tester.widget<ChoiceChip>(_key('provider.protocol.responses')).selected,
        isTrue,
      );
      // Models are listed and tried with the declared API from now on.
      expect(backend.listCalls.last.protocol, ModelProtocol.responses);
      await tester.tap(find.byKey(const ValueKey('provider.model.m-1')));
      await tester.pumpAndSettle();
      expect(_key('provider.model.use'), findsNothing);
      expect(backend.saves, isEmpty);
    });

    testWidgets(
      'editing the active provider protocol leaves the model route unchanged',
      (tester) async {
        final backend = _Backend(
          endpoint: 'https://relay.example/v1',
          model: 'relay-model',
          saved: [
            const SavedProvider(
              id: 'c',
              endpoint: 'https://relay.example/v1',
              label: 'Relay',
            ),
          ],
          keyed: {'https://relay.example/v1'},
        )..lister = ((_) => ModelListOk([_m('relay-model')]));
        await _open(tester, backend);
        await tester.tap(_key('provider.saved.c'));
        await tester.pumpAndSettle();
        await tester.tap(_key('provider.protocol.responses'));
        await tester.pumpAndSettle();
        expect(
          backend.credentialSaves.single.protocol,
          ModelProtocol.responses,
        );
        expect(backend.saves, isEmpty);
        expect(backend.model, 'relay-model');
        expect(backend.listCalls.last.protocol, ModelProtocol.responses);
      },
    );

    testWidgets('a preset has no protocol choice', (tester) async {
      await _open(tester, withProviders());
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      expect(_key('provider.protocol.responses'), findsNothing);
    });

    testWidgets('a key being checked cannot be dismissed half way', (
      tester,
    ) async {
      final gate = Completer<void>();
      final backend = withProviders();
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      backend.gate = gate.future;
      await tester.tap(_key('provider.key.row'));
      await tester.pumpAndSettle();
      await tester.enterText(_key('credential.secret'), 'k2');
      await tester.pump();
      await tester.tap(_saveKey);
      await tester.pump();
      // The check runs inside the sheet, which stays put until it is done.
      expect(_key('sheet.busy'), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pump();
      expect(_key('credential.secret'), findsOneWidget);
      gate.complete();
      await tester.pumpAndSettle();
      expect(_key('credential.secret'), findsNothing);
      expect(find.byType(ProviderDetailPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('a listing cut at the page cap says so', (tester) async {
      final backend = withProviders()
        ..lister = ((_) =>
            ModelListOk([_m('m-1'), _m('m-2')], truncated: true));
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      expect(find.text('只显示了前 2 个模型，这家列出的比这更多。'), findsOneWidget);
      backend.lister = (_) => ModelListOk([_m('m-1')]);
      await tester.tap(find.text('刷新'));
      await tester.pumpAndSettle();
      expect(_key('provider.truncated'), findsNothing);
    });

    testWidgets('deleting asks first; the provider in use cannot be deleted', (
      tester,
    ) async {
      final backend = withProviders();
      await _open(tester, backend);
      // DeepSeek is the chat provider in use: delete is disabled and says why.
      await tester.tap(find.byKey(const ValueKey('provider.saved.a')));
      await tester.pumpAndSettle();
      expect(find.textContaining('先换成别的服务商再删除'), findsOneWidget);
      await tester.tap(_key('provider.delete'));
      await tester.pumpAndSettle();
      expect(find.byType(AlertDialog), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.delete'));
      await tester.pumpAndSettle();
      // Leaves at once; deleted only after the undo window.
      expect(find.byType(ProviderDetailPage), findsNothing);
      expect(find.byKey(const ValueKey('provider.saved.b')), findsNothing);
      await tester.tap(find.byKey(NovaFloatingNotice.actionKey));
      await tester.pumpAndSettle();
      expect(backend.deleted, isEmpty);
      await tester.tap(find.byKey(const ValueKey('provider.saved.b')));
      await tester.pumpAndSettle();
      await tester.tap(_key('provider.delete'));
      await tester.pumpAndSettle();
      await tester.pump(const Duration(seconds: 7));
      await tester.pumpAndSettle();
      expect(backend.deleted, ['b']);
      expect(find.byType(ProviderDetailPage), findsNothing);
      expect(find.byKey(const ValueKey('provider.saved.b')), findsNothing);
    });

    testWidgets('a hand-typed model in use is listed and marked 手填', (
      tester,
    ) async {
      final backend = withProviders()..model = 'typed-model';
      await _open(tester, backend);
      await tester.tap(find.byKey(const ValueKey('provider.saved.a')));
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('provider.model.typed-model')),
        findsOneWidget,
      );
      expect(find.text('手填'), findsOneWidget);
    });
  });

  testWidgets('every part of the setup form fits a 360x780 phone', (
    tester,
  ) async {
    final backend = _Backend(
      endpoint: 'http://192.168.1.5:8080/v1',
      model: 'm',
      keyed: {'http://192.168.1.5:8080/v1'},
    )..lister = ((_) => const ModelListFailed(ListFailure.network));
    await _open(
      tester,
      backend,
      size: const Size(360, 780),
      onChatGpt: (_) async => false,
      onManageCredentials: (_) async {},
    );
    final list = find.byType(Scrollable).first;
    Future<void> reveal(String name, {double delta = 200}) async {
      await tester.scrollUntilVisible(_key(name), delta, scrollable: list);
      await tester.ensureVisible(_key(name));
      await tester.pumpAndSettle();
      final box = tester.getRect(_key(name));
      expect(box.left, greaterThanOrEqualTo(0), reason: name);
      expect(box.right, lessThanOrEqualTo(360), reason: name);
    }

    // A custom address: URL, protocol chips, key, manual model, warnings.
    await reveal('provider.chatgpt');
    await reveal('provider.baseUrl');
    await reveal('provider.key');
    await reveal('provider.unencrypted');
    await tester.tap(_key('provider.manual'));
    await tester.pumpAndSettle();
    await reveal('provider.manualNote');
    await reveal('provider.model');
    await reveal('provider.chip.custom', delta: -200);
    await reveal('provider.chip.groq', delta: -200);
    await reveal('provider.manual');
    await reveal('provider.baseUrl', delta: -200);
    await _type(tester, 'provider.baseUrl', 'https://api.deepseek.com/v1');
    await _type(tester, 'provider.key', 'sk');
    await reveal('provider.suggestion');
    await reveal('provider.usePreset');
    await reveal('provider.test');
    await tester.tap(_key('provider.test'));
    await tester.pumpAndSettle();
    await reveal('provider.failed');
    await reveal('model.credentials');
    expect(tester.takeException(), isNull);
  });

  for (final language in ['zh', 'en']) {
    for (final width in [320.0, 360.0]) {
      testWidgets('setup and detail fit $width / $language / 2x text', (
        tester,
      ) async {
        final backend = _Backend(
          saved: [
            const SavedProvider(
              id: 'a',
              endpoint: 'https://api.deepseek.com',
              label: 'DeepSeek',
            ),
          ],
          keyed: {'https://api.deepseek.com'},
        )..lister = ((_) => ModelListOk([_m('deepseek-chat')]));
        await _open(
          tester,
          backend,
          language: language,
          size: Size(width, 740),
          textScale: 2,
          onChatGpt: (_) async => false,
        );
        final list = find.byType(Scrollable).first;
        Future<void> reveal(String name) async {
          await tester.scrollUntilVisible(_key(name), 200, scrollable: list);
          await tester.ensureVisible(_key(name));
          await tester.pumpAndSettle();
        }

        await reveal('provider.add');
        await tester.tap(_key('provider.add'));
        await tester.pumpAndSettle();
        await reveal('provider.test');
        expect(tester.takeException(), isNull);
        await tester.drag(list, const Offset(0, 4000));
        await tester.pumpAndSettle();
        await reveal('provider.saved.a');
        await tester.tap(_key('provider.saved.a'));
        await tester.pumpAndSettle();
        expect(find.byType(ProviderDetailPage), findsOneWidget);
        expect(tester.takeException(), isNull);
      });
    }
  }
}

/// The key sheet's Save action in its navigation bar.
final _saveKey = find.descendant(
  of: find.byType(SheetHeader),
  matching: find.text('保存'),
);
