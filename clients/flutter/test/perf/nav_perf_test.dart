// Host benchmark for the two janks of 12-12: a bottom-bar tab switch and a
// Settings row's push. It counts the widgets rebuilt and times the frames of
// each gesture over a long main conversation. Debug-mode times are only
// comparable with each other; the rebuild counts are exact.
//
// Run: flutter test --run-skipped --tags perf test/perf/nav_perf_test.dart
// NAV_PERF_EACH=1 prints every sample and what it rebuilt; NAV_PERF_TRACE=1
// where a scrollable remounted.
@Tags(['perf'])
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/ui/app.dart';
import 'package:nova_mobile/ui/glass.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../agent_core_test.dart' show MemoryPersistence;
import '../support/fake_audio.dart';
import '../support/mobile_navigation.dart';

/// Messages in the main conversation: the chat panel's cost grows with them.
const _messages = 600;

/// NAV_PERF_EACH=1: every sample and the types rebuilt in it.
final _each = Platform.environment['NAV_PERF_EACH'] == '1';

/// NAV_PERF_TRACE=1: where each remount of a scrollable began.
final _trace = Platform.environment['NAV_PERF_TRACE'] == '1';

class _Gesture {
  _Gesture(this.name);
  final String name;
  final rebuilds = <int>[];
  final micros = <int>[];
  Map<String, Object> summary() {
    final r = [...rebuilds]..sort();
    final t = [...micros]..sort();
    int median(List<int> v) => v.isEmpty ? 0 : v[v.length ~/ 2];
    return {
      'gesture': name,
      'samples': rebuilds.length,
      'rebuilds_median': median(r),
      'rebuilds_max': r.isEmpty ? 0 : r.last,
      'ms_median': median(t) / 1000,
      'ms_max': (t.isEmpty ? 0 : t.last) / 1000,
    };
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  for (final glass in [false, true]) {
    testWidgets('navigation cost (glass: $glass)', (tester) async {
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(top: 47, bottom: 34);
      tester.view.viewPadding = const FakeViewPadding(top: 47, bottom: 34);
      addTearDown(tester.view.reset);
      debugNovaGlass = glass;
      addTearDown(() => debugNovaGlass = null);
      if (glass) {
        debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
        // The native glass needs a platform view; the host has none.
        tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(
          SystemChannels.platform_views,
          (call) async => null,
        );
      }
      SharedPreferences.setMockInitialValues({
        'language': 'en',
        'notifications_requested_v1': true,
      });
      // A long main conversation, written straight into the store's file.
      final persistence = MemoryPersistence();
      final main = <String, dynamic>{
        'id': ConversationStore.mainId,
        'backend': 'local',
        'title': 'NearSide',
      };
      final data = {
        'schema_version': 1,
        'conversations': [main],
      };
      final start = DateTime.utc(2026, 12, 1);
      main['messages'] = [
        for (var i = 0; i < _messages; i++)
          {
            'role': i.isEven ? 'user' : 'assistant',
            'content':
                'Message $i: a sentence long enough to wrap onto a '
                'second line in the chat, with https://example.com/$i.',
            'time': start.add(Duration(minutes: i)).toIso8601String(),
          },
      ];
      persistence.value = jsonEncode(data);
      final store = ConversationStore(persistence);
      await store.open();
      final host = AgentCoreHost(store: store, settings: ModelSettings());
      addTearDown(host.dispose);
      final preferences = Preferences(
        (await tester.runAsync(SharedPreferences.getInstance))!,
      );
      await tester.pumpWidget(
        NovaApp(
          audio: FakeAudio(),
          requestMicrophone: () async => false,
          agentCore: host,
          preferences: preferences,
        ),
      );
      for (var i = 0; i < 80; i++) {
        await tester.pump(const Duration(milliseconds: 100));
      }

      var rebuilt = 0;
      // Widget type -> rebuilds, per gesture sample ("tab switch #3").
      final byType = <String, Map<String, int>>{};
      // Elements mounted in the frame being pumped.
      final fresh = <Element>{};
      final seen = <Element>{};
      var current = '';
      debugOnRebuildDirtyWidget = (element, builtOnce) {
        rebuilt++;
        // builtOnce is only kept with debugPrintRebuildDirtyWidgets on.
        if (seen.add(element)) fresh.add(element);
        final types = byType.putIfAbsent(current, () => {});
        final name = element.widget.runtimeType.toString();
        types[name] = (types[name] ?? 0) + 1;
      };
      addTearDown(() => debugOnRebuildDirtyWidget = null);
      void visit(Element e) {
        seen.add(e);
        e.visitChildren(visit);
      }

      visit(tester.binding.rootElement!);

      /// With NAV_PERF_TRACE set: where a remount of a scrollable began.
      void traceRemounts(int frame) {
        if (!_trace) return;
        for (final e in fresh) {
          if (e.widget is! Scrollable || !e.mounted) continue;
          var top = '', depth = 0;
          final chain = <String>[];
          e.visitAncestorElements((a) {
            final isNew = fresh.contains(a);
            chain.add('${a.widget.runtimeType}${isNew ? '*' : ''}');
            if (isNew) top = '${a.widget.runtimeType}';
            return ++depth < 60;
          });
          // ignore: avoid_print
          print(
            'NAV_PERF_REMOUNT $current frame $frame top=$top\n'
            '  ${chain.join(' < ')}',
          );
        }
      }

      /// Rebuilds and time from [action] through [frames] frames of 16 ms,
      /// the length of a transition.
      Future<void> measure(
        _Gesture into,
        Future<void> Function() action, {
        int frames = 30,
      }) async {
        rebuilt = 0;
        current = '${into.name} #${into.rebuilds.length + 1}';
        final watch = Stopwatch()..start();
        await action();
        for (var i = 0; i < frames; i++) {
          fresh.clear();
          await tester.pump(const Duration(milliseconds: 16));
          traceRemounts(i);
        }
        watch.stop();
        into.rebuilds.add(rebuilt);
        into.micros.add(watch.elapsedMicroseconds);
        if (_each) {
          // ignore: avoid_print
          print('NAV_PERF_EACH $current $rebuilt');
        }
      }

      final tabs = _Gesture('tab switch');
      final settings = _Gesture('settings row push+pop');
      const order = ['Days', 'Tasks', 'Goals', 'Me'];
      for (var round = 0; round < 5; round++) {
        for (final label in order) {
          await measure(tabs, () => tester.tap(homeTab(label)));
        }
        await measure(
          tabs,
          () => tester.tap(find.byKey(const ValueKey('home-chat-badge'))),
        );
      }

      await openSettings(tester);
      // Settings may read its rows before the push.
      final list = find.byKey(const ValueKey('settings.list'));
      for (var i = 0; i < 100 && list.evaluate().isEmpty; i++) {
        await tester.runAsync(
          () => Future<void>.delayed(const Duration(milliseconds: 20)),
        );
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(list, findsOneWidget);
      for (var round = 0; round < 5; round++) {
        for (final row in ['Notifications', 'Language', 'Devices']) {
          await scrollSettingsTo(tester, row);
          await measure(settings, () async {
            await tester.tap(find.text(row));
            for (var i = 0; i < 30; i++) {
              await tester.pump(const Duration(milliseconds: 16));
            }
            tester.state<NavigatorState>(find.byType(Navigator).first).pop();
          });
        }
      }

      // ignore: avoid_print
      print(
        'NAV_PERF ${jsonEncode({
          'glass': glass,
          'messages': _messages,
          'results': [tabs.summary(), settings.summary()],
        })}',
      );
      if (_each) {
        for (final MapEntry(:key, :value) in byType.entries) {
          final top = value.entries.toList()
            ..sort((a, b) => b.value.compareTo(a.value));
          // ignore: avoid_print
          print(
            'NAV_PERF_TOP $key '
            '${top.take(30).map((e) => '${e.key}=${e.value}').join(' ')}',
          );
        }
      }
      debugOnRebuildDirtyWidget = null;
      debugDefaultTargetPlatformOverride = null;
      await tester.pumpWidget(const SizedBox());
      expect(tester.takeException(), isNull);
    });
  }
}
