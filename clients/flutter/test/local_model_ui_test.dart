import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/local_models/local_model_catalog.dart';
import 'package:nova_mobile/local_models/local_model_manager.dart';
import 'package:nova_mobile/local_models/offline_voice_auto_enable.dart';
import 'package:nova_mobile/local_models/local_model_selections.dart';
import 'package:nova_mobile/settings/model_settings_backend.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/ui/local_chat_models_page.dart';
import 'package:nova_mobile/ui/local_model_row.dart';
import 'package:nova_mobile/ui/model_settings_editor.dart';
import 'package:nova_mobile/voice/voice_settings.dart';
import 'package:nova_mobile/voice/voice_settings_sheet.dart';
import 'package:nova_mobile/ui/nova_notice.dart';

final _catalog = LocalModelCatalog.parse(
  File('assets/local_models/catalog.json').readAsStringSync(),
);

class _NoTransport implements LocalModelTransport {
  @override
  dynamic noSuchMethod(Invocation invocation) =>
      throw UnsupportedError('transport');
}

/// A manager whose state the test sets; it records what the UI asks of it.
class _FakeManager extends LocalModelManager {
  /// [android]: the Android manager; with [androidChat] false it runs
  /// offline voice only, as a phone without the chat engine does.
  _FakeManager({int ramGB = 8, bool android = false, bool androidChat = true})
    : super(
        root: '/nonexistent-local-models',
        catalog: _catalog,
        transport: _NoTransport(),
        ramBytes: ramGB << 30,
        runsHere: android
            ? (model) =>
                  model.runsOnAndroid && (androidChat || model.stage != 'llm')
            : null,
        target: android ? LocalModelTarget.android : LocalModelTarget.ios,
      );

  final states = <String, LocalModelStatus>{};

  /// Ids with an earlier version on disk (see [LocalModelManager.outdated]).
  final older = <String>{};

  @override
  bool outdated(String id) => older.contains(id) && !installed(id);
  final _out = StreamController<LocalModelEvent>.broadcast();
  final calls = <String>[];

  /// The phase a running download reports; transferring when unset.
  final phases = <String, LocalModelPhase>{};

  /// Measured installed sizes; a null entry is a failed measurement.
  final sizes = <String, int?>{};
  final _pending = <String, Completer<Map<String, String>>>{};

  /// Completes [id]'s download as installed.
  void finish(String id) {
    phases.remove(id);
    put(id, LocalModelState.installed);
    _pending.remove(id)?.complete(const {});
  }

  @override
  LocalModelPhase? phase(String id) =>
      phases[id] ??
      (states[id]?.state == LocalModelState.downloading
          ? LocalModelPhase.transferring
          : null);

  @override
  Future<int?> installedBytes(String id) async =>
      installed(id) ? (sizes.containsKey(id) ? sizes[id] : total(id)) : null;

  int total(String id) => downloadBytes(model(id));

  void put(
    String id,
    LocalModelState state, {
    int received = 0,
    String? code,
    String? message,
  }) {
    states[id] = LocalModelStatus(
      id,
      state,
      state == LocalModelState.installed ? total(id) : received,
      total(id),
      code,
    );
    _out.add(LocalModelStateEvent(id, state, message));
  }

  void progress(String id, int received) {
    states[id] = LocalModelStatus(
      id,
      LocalModelState.downloading,
      received,
      total(id),
    );
    _out.add(LocalModelProgressEvent(id, received, total(id)));
  }

  @override
  Stream<LocalModelEvent> get events => _out.stream;

  @override
  bool installed(String id) => states[id]?.state == LocalModelState.installed;

  @override
  Future<LocalModelStatus> status(String id) async =>
      states[id] ?? LocalModelStatus(id, LocalModelState.absent, 0, total(id));

  /// What [onExpensiveNetwork] answers: cellular or a hotspot when true.
  bool expensive = false;
  final policies = <bool>[];
  final arrivals = <String, void Function()>{};

  @override
  Future<bool> onExpensiveNetwork() async => expensive;

  @override
  Future<Map<String, String>> download(
    String id, {
    bool allowExpensive = true,
    void Function()? onArrived,
  }) {
    calls.add('download $id');
    policies.add(allowExpensive);
    if (onArrived != null) arrivals[id] = onArrived;
    put(
      id,
      LocalModelState.downloading,
      received: states[id]?.receivedBytes ?? 0,
    );
    return (_pending[id] ??= Completer<Map<String, String>>()).future;
  }

  @override
  Future<void> cancel(String id) async => calls.add('cancel $id');

  @override
  Future<void> remove(String id, {bool partialOnly = false}) async {
    calls.add(partialOnly ? 'remove part $id' : 'remove $id');
    put(id, LocalModelState.absent);
  }
}

/// Records into the manager's call log, so the order against `remove` shows.
class _FakeSelections implements LocalModelSelections {
  _FakeSelections(this.log, [this.result = const LocalModelUsage({})]);
  final List<String> log;
  LocalModelUsage result;
  Object? releaseError;

  @override
  Future<LocalModelUsage> usage(List<String> ids) async => result;

  @override
  Future<void> release(List<String> ids) async {
    log.add('release ${ids.join(',')}');
    if (releaseError case final error?) throw error;
  }
}

LocalModelStatus _installed(String id) =>
    LocalModelStatus(id, LocalModelState.installed, 1, 1);

Future<void> _pumpRow(WidgetTester tester, Widget row) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Scaffold(body: ListView(children: [row])),
    ),
  );
  await tester.pumpAndSettle();
}

Finder _key(String key) => find.byKey(ValueKey(key));

class _LocalBackend extends ModelSettingsBackend {
  _LocalBackend({this.localModel});
  final String? localModel;
  final usedLocal = <String>[];

  @override
  Future<ModelSettingsView> load() async => ModelSettingsView(
    providerId: null,
    endpoint: '',
    model: '',
    providers: const [],
    customEndpoint: false,
    modelDiscovery: false,
    localModel: localModel,
  );

  @override
  Future<bool> hasCredential(String? providerId, String endpoint) async =>
      false;

  @override
  Future<void> save(ModelSettingsInput input) async {}

  @override
  Future<void> useLocal(String modelId) async => usedLocal.add(modelId);
}

Future<void> _openEditor(
  WidgetTester tester,
  ModelSettingsBackend backend, {
  LocalModelManager? localModels,
  AccountPanelBuilder? chatGpt,
  AccountRoute? accountInUse,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Builder(
        builder: (context) => TextButton(
          onPressed: () => showModelSettingsEditor(
            context,
            backend,
            language: 'en',
            localModels: localModels,
            accounts: chatGpt,
            accountInUse: accountInUse,
          ),
          child: const Text('Open'),
        ),
      ),
    ),
  );
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
}

void main() {
  group('chat models page', _localChatModelsPageTests);
  final llmSize = localModelSize(
    _catalog.find(iosLocalLlmId)!.iosDownloadBytes,
  );

  group('download row', () {
    testWidgets('not downloaded offers Download with the real size', (
      tester,
    ) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.chat(manager));
      expect(find.text('Qwen3.5 2B'), findsOneWidget);
      expect(find.text(llmSize), findsOneWidget);
      expect(llmSize, '2.21 GB');
      await tester.tap(_key('localModels.chat.download'));
      await tester.pump();
      expect(manager.calls, ['download $iosLocalLlmId']);
    });

    testWidgets('voice pack sums both models and downloads them in turn', (
      tester,
    ) async {
      final manager = _FakeManager();
      final size = localModelSize(
        manager.total(iosDefaultAsrId) + manager.total(iosDefaultTtsId),
      );
      await _pumpRow(tester, LocalModelRow.voicePack(manager));
      expect(find.text('没网也能语音输入和朗读 · $size'), findsOneWidget);
      await tester.tap(_key('localModels.voicePack.download'));
      await tester.pump();
      expect(manager.calls, ['download $iosDefaultAsrId']);
    });

    testWidgets('on Wi-Fi Download starts at once, kept off cellular', (
      tester,
    ) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.chat(manager));
      await tester.tap(_key('localModels.chat.download'));
      await tester.pumpAndSettle();
      expect(_key('localModels.cellularSheet'), findsNothing);
      expect(manager.policies, [false]);
      expect(_key('localModels.chat.waiting'), findsNothing);
    });

    testWidgets('on cellular Download asks; waiting for Wi-Fi hands it over', (
      tester,
    ) async {
      final manager = _FakeManager()..expensive = true;
      await _pumpRow(tester, LocalModelRow.chat(manager));
      await tester.tap(_key('localModels.chat.download'));
      await tester.pumpAndSettle();
      expect(_key('localModels.cellularSheet'), findsOneWidget);
      expect(find.text('现在用的是蜂窝网络'), findsOneWidget);
      expect(
        find.text('Qwen3.5 2B 约 $llmSize，用流量下载会用掉这么多。可以等连上 Wi-Fi 再自动下载。'),
        findsOneWidget,
      );
      await tester.tap(_key('localModels.cellular.wait'));
      await tester.pumpAndSettle();
      expect(manager.calls, ['download $iosLocalLlmId']);
      expect(manager.policies, [false]);
      expect(_key('localModels.chat.waiting'), findsOneWidget);
      expect(find.text('等连上 Wi-Fi 自动开始 · $llmSize'), findsOneWidget);
      // The first bytes mean the system found Wi-Fi.
      manager.arrivals[iosLocalLlmId]!();
      manager.progress(iosLocalLlmId, 1000000);
      await tester.pumpAndSettle();
      expect(_key('localModels.chat.waiting'), findsNothing);
      expect(_key('localModels.chat.progress'), findsOneWidget);
    });

    testWidgets('a waiting download can switch to cellular', (tester) async {
      final manager = _FakeManager()..expensive = true;
      await _pumpRow(tester, LocalModelRow.chat(manager));
      await tester.tap(_key('localModels.chat.download'));
      await tester.pumpAndSettle();
      await tester.tap(_key('localModels.cellular.wait'));
      await tester.pumpAndSettle();
      await tester.tap(_key('localModels.chat.useCellular'));
      await tester.pumpAndSettle();
      expect(manager.calls.last, 'cancel $iosLocalLlmId');
      // The paused attempt ends; the pack starts again allowed on cellular.
      manager._pending
          .remove(iosLocalLlmId)!
          .completeError(const LocalModelException('cancelled', ''));
      await tester.pumpAndSettle();
      expect(manager.policies, [false, true]);
      expect(_key('localModels.chat.waiting'), findsNothing);
    });

    testWidgets('a waiting download can be paused and stays paused', (
      tester,
    ) async {
      final manager = _FakeManager()..expensive = true;
      await _pumpRow(tester, LocalModelRow.chat(manager));
      await tester.tap(_key('localModels.chat.download'));
      await tester.pumpAndSettle();
      await tester.tap(_key('localModels.cellular.wait'));
      await tester.pumpAndSettle();
      expect(_key('localModels.chat.pause'), findsOneWidget);
      await tester.tap(_key('localModels.chat.pause'));
      await tester.pumpAndSettle();
      expect(manager.calls.last, 'cancel $iosLocalLlmId');
      manager._pending
          .remove(iosLocalLlmId)!
          .completeError(const LocalModelException('cancelled', ''));
      await tester.pumpAndSettle();
      // Wi-Fi coming later starts nothing: no second attempt was made.
      expect(manager.policies, [false]);
      expect(
        manager.calls.where((c) => c == 'download $iosLocalLlmId'),
        hasLength(1),
      );
      expect(_key('localModels.chat.waiting'), findsNothing);
    });

    testWidgets('on cellular, choosing cellular downloads right away', (
      tester,
    ) async {
      final manager = _FakeManager()..expensive = true;
      await _pumpRow(tester, LocalModelRow.voicePack(manager));
      await tester.tap(_key('localModels.voicePack.download'));
      await tester.pumpAndSettle();
      expect(find.textContaining('离线语音约'), findsOneWidget);
      await tester.tap(_key('localModels.cellular.use'));
      await tester.pumpAndSettle();
      expect(manager.policies, [true]);
      expect(_key('localModels.voicePack.waiting'), findsNothing);
      expect(_key('localModels.voicePack.progress'), findsOneWidget);
    });

    testWidgets('dismissing the cellular sheet downloads nothing', (
      tester,
    ) async {
      final manager = _FakeManager()..expensive = true;
      await _pumpRow(tester, LocalModelRow.chat(manager));
      await tester.tap(_key('localModels.chat.download'));
      await tester.pumpAndSettle();
      await tester.tapAt(const Offset(10, 10));
      await tester.pumpAndSettle();
      expect(_key('localModels.cellularSheet'), findsNothing);
      expect(manager.calls, isEmpty);
    });

    testWidgets('progress updates live and Pause cancels', (tester) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.chat(manager));
      manager.progress(iosLocalLlmId, 806000000);
      await tester.pumpAndSettle();
      expect(find.text('806 MB / 2.21 GB'), findsOneWidget);
      expect(find.text('可以离开这个页面'), findsOneWidget);
      expect(_key('localModels.chat.progress'), findsOneWidget);
      manager.progress(iosLocalLlmId, 1200000000);
      await tester.pumpAndSettle();
      expect(find.text('1.20 GB / 2.21 GB'), findsOneWidget);
      await tester.tap(_key('localModels.chat.pause'));
      await tester.pump();
      expect(manager.calls, ['cancel $iosLocalLlmId']);
    });

    testWidgets(
      'the manager phase decides the caption and whether Pause shows',
      (tester) async {
        final manager = _FakeManager();
        await _pumpRow(tester, LocalModelRow.chat(manager));
        // Verifying still honours a pause (after the hash), so Pause stays.
        manager.phases[iosLocalLlmId] = LocalModelPhase.verifying;
        manager.progress(iosLocalLlmId, manager.total(iosLocalLlmId));
        await tester.pumpAndSettle();
        expect(find.text('正在校验…'), findsOneWidget);
        expect(_key('localModels.chat.pause'), findsOneWidget);
        // A commit runs to the end: no Pause that would do nothing.
        manager.phases[iosLocalLlmId] = LocalModelPhase.committing;
        manager.progress(iosLocalLlmId, manager.total(iosLocalLlmId));
        await tester.pumpAndSettle();
        expect(find.text('正在安装…'), findsOneWidget);
        expect(_key('localModels.chat.pause'), findsNothing);
        // Bytes alone never mean verifying.
        manager.phases.remove(iosLocalLlmId);
        manager.progress(iosLocalLlmId, manager.total(iosLocalLlmId));
        await tester.pumpAndSettle();
        expect(find.text('正在校验…'), findsNothing);
        expect(_key('localModels.chat.pause'), findsOneWidget);
      },
    );

    testWidgets(
      'pausing the pack while the first model commits keeps the second from starting',
      (tester) async {
        final manager = _FakeManager();
        await _pumpRow(tester, LocalModelRow.voicePack(manager));
        await tester.tap(_key('localModels.voicePack.download'));
        await tester.pump();
        manager.phases[iosDefaultAsrId] = LocalModelPhase.committing;
        manager.progress(iosDefaultAsrId, manager.total(iosDefaultAsrId));
        await tester.pumpAndSettle();
        // The second model has not started, so pausing still stops something.
        await tester.tap(_key('localModels.voicePack.pause'));
        await tester.pump();
        expect(manager.calls, [
          'download $iosDefaultAsrId',
          'cancel $iosDefaultAsrId',
          'cancel $iosDefaultTtsId',
        ]);
        expect(_key('localModels.voicePack.pause'), findsNothing);
        manager.finish(iosDefaultAsrId);
        await tester.pumpAndSettle();
        expect(manager.calls, isNot(contains('download $iosDefaultTtsId')));
        expect(_key('localModels.voicePack.resume'), findsOneWidget);
      },
    );

    testWidgets('an earlier speech model beside an installed voice offers '
        'an update, not a paused download', (tester) async {
      final manager = _FakeManager()
        ..put(iosDefaultTtsId, LocalModelState.installed)
        ..older.add(iosDefaultAsrId);
      await _pumpRow(tester, LocalModelRow.voicePack(manager));
      expect(_key('localModels.voicePack.resume'), findsNothing);
      expect(find.text('更新'), findsOneWidget);
      expect(find.textContaining('有新版本'), findsOneWidget);
    });

    testWidgets('swiping a paused pack update keeps the members in use', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..put(iosDefaultTtsId, LocalModelState.installed)
        ..older.add(iosDefaultAsrId)
        ..states[iosDefaultAsrId] = LocalModelStatus(
          iosDefaultAsrId,
          LocalModelState.paused,
          120000,
          _catalog.find(iosDefaultAsrId)!.iosDownloadBytes,
        );
      final selections = _FakeSelections(
        manager.calls,
        const LocalModelUsage({LocalModelUse.dictation}),
      );
      await _pumpRow(
        tester,
        LocalModelRow.voicePack(manager, selections: selections),
      );
      await tester.drag(
        _key('localModels.voicePack.swipe'),
        const Offset(-600, 0),
      );
      await tester.pumpAndSettle();
      expect(find.textContaining('删除已下载的部分'), findsOneWidget);
      await tester.tap(find.text('删除').last);
      await tester.pumpAndSettle();
      // Nothing released, nothing installed removed.
      expect(manager.calls, [
        'remove part $iosDefaultAsrId',
        'remove part $iosDefaultTtsId',
      ]);
    });

    testWidgets('closing the page mid-download still installs the whole pack', (
      tester,
    ) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.voicePack(manager));
      await tester.tap(_key('localModels.voicePack.download'));
      await tester.pump();
      manager.progress(iosDefaultAsrId, 1000);
      await tester.pump();
      await tester.pumpWidget(const SizedBox());
      manager.finish(iosDefaultAsrId);
      await tester.pumpAndSettle();
      expect(manager.calls, [
        'download $iosDefaultAsrId',
        'download $iosDefaultTtsId',
      ]);
      manager.finish(iosDefaultTtsId);
      await tester.pumpAndSettle();
      expect(manager.installed(iosDefaultAsrId), isTrue);
      expect(manager.installed(iosDefaultTtsId), isTrue);
      expect(
        manager.runningPack(const [iosDefaultAsrId, iosDefaultTtsId]),
        isNull,
      );
      expect(tester.takeException(), isNull);
    });

    testWidgets('paused keeps the bytes and Resume continues', (tester) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = LocalModelStatus(
          iosLocalLlmId,
          LocalModelState.paused,
          806000000,
          _catalog.find(iosLocalLlmId)!.iosDownloadBytes,
        );
      await _pumpRow(tester, LocalModelRow.chat(manager));
      expect(find.text('已暂停，已保留 806 MB'), findsOneWidget);
      await tester.tap(_key('localModels.chat.resume'));
      await tester.pump();
      expect(manager.calls, ['download $iosLocalLlmId']);
    });

    testWidgets('a dropped connection keeps the bytes and offers Resume', (
      tester,
    ) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.chat(manager));
      manager.put(
        iosLocalLlmId,
        LocalModelState.error,
        received: 806000000,
        code: 'download_failed',
        message: '模型下载失败',
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('网络断了，已保留 806 MB'), findsOneWidget);
      await tester.tap(_key('localModels.chat.resume'));
      await tester.pump();
      expect(manager.calls, ['download $iosLocalLlmId']);
    });

    testWidgets('failures say what happened and offer Retry', (tester) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.chat(manager));
      manager.put(
        iosLocalLlmId,
        LocalModelState.error,
        code: 'insufficient_space',
        message: '磁盘空间不足：还需要约 3 GB',
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('手机空间不够，还需要约 3 GB'), findsOneWidget);
      manager.put(
        iosLocalLlmId,
        LocalModelState.error,
        code: 'checksum_mismatch',
        message: '模型文件校验失败，已删除，请重新下载',
      );
      await tester.pump();
      await tester.pump();
      expect(find.text('下载的文件没通过校验，已删掉，重试会重新下载'), findsOneWidget);
      await tester.tap(_key('localModels.chat.retry'));
      await tester.pump();
      expect(manager.calls, ['download $iosLocalLlmId']);
    });

    testWidgets(
      'installed: deleting is behind a tap and names the space it frees',
      (tester) async {
        final manager = _FakeManager()
          ..states[iosLocalLlmId] = _installed(iosLocalLlmId)
          // Unpacked size on disk, not the download size.
          ..sizes[iosLocalLlmId] = 2100000000;
        final selections = _FakeSelections(manager.calls);
        await _pumpRow(
          tester,
          LocalModelRow.chat(manager, selections: selections),
        );
        expect(find.text('已安装'), findsOneWidget);
        expect(find.textContaining('删除'), findsNothing);
        await tester.tap(_key('localModels.chat.installed'));
        await tester.pumpAndSettle();
        expect(find.text('删除后需要重新下载才能再用。'), findsOneWidget);
        expect(find.text('删除，释放 2.10 GB'), findsOneWidget);
        expect(find.text('删除，释放 $llmSize'), findsNothing);
        // Cancelling leaves the model alone.
        await tester.tap(find.text('取消'));
        await tester.pumpAndSettle();
        expect(manager.calls, isEmpty);
        await tester.tap(_key('localModels.chat.installed'));
        await tester.pumpAndSettle();
        await tester.tap(find.text('删除，释放 2.10 GB'));
        await tester.pumpAndSettle();
        // Choices are undone before any file goes.
        expect(manager.calls, [
          'release $iosLocalLlmId',
          'remove $iosLocalLlmId',
        ]);
        expect(_key('localModels.chat.download'), findsOneWidget);
      },
    );

    testWidgets('while a chat or call runs, deleting waits and says why', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = _installed(iosLocalLlmId)
        ..sizes[iosLocalLlmId] = 2100000000;
      var busy = true;
      await _pumpRow(
        tester,
        LocalModelRow.chat(
          manager,
          selections: _FakeSelections(manager.calls),
          canDelete: () => !busy,
        ),
      );
      await tester.tap(_key('localModels.chat.installed'));
      await tester.pumpAndSettle();
      expect(find.text('先结束当前的对话或通话，再删除。'), findsOneWidget);
      expect(find.textContaining('释放'), findsNothing);
      expect(manager.calls, isEmpty);
      busy = false;
      NovaFloatingNotice.dismiss();
      await tester.pumpAndSettle();
      await tester.tap(_key('localModels.chat.installed'));
      await tester.pumpAndSettle();
      expect(find.text('删除，释放 2.10 GB'), findsOneWidget);
      // A call that starts while the sheet is up still stops the deletion.
      busy = true;
      await tester.tap(find.text('删除，释放 2.10 GB'));
      await tester.pumpAndSettle();
      expect(manager.calls, isEmpty);
      expect(find.text('先结束当前的对话或通话，再删除。'), findsOneWidget);
    });

    testWidgets('a size that cannot be measured is left out of the button', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = _installed(iosLocalLlmId)
        ..sizes[iosLocalLlmId] = null;
      await _pumpRow(
        tester,
        LocalModelRow.chat(manager, selections: _FakeSelections(manager.calls)),
      );
      await tester.tap(_key('localModels.chat.installed'));
      await tester.pumpAndSettle();
      expect(find.text('删除'), findsOneWidget);
      expect(find.textContaining('释放'), findsNothing);
    });

    testWidgets('the confirmation says what deleting changes for this person', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = _installed(iosLocalLlmId)
        ..states[iosDefaultAsrId] = _installed(iosDefaultAsrId)
        ..states[iosDefaultTtsId] = _installed(iosDefaultTtsId);
      final selections = _FakeSelections(
        manager.calls,
        const LocalModelUsage({LocalModelUse.conversation}),
      );
      Future<void> ask(Widget row, String key) async {
        await _pumpRow(tester, row);
        await tester.tap(_key('localModels.$key.installed'));
        await tester.pumpAndSettle();
      }

      await ask(LocalModelRow.chat(manager, selections: selections), 'chat');
      expect(find.text('对话正在用这个模型。删除后对话会停用本地模型，需要重新选择模型。'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      selections.result = const LocalModelUsage({
        LocalModelUse.dictation,
        LocalModelUse.readAloud,
      });
      await ask(
        LocalModelRow.voicePack(manager, selections: selections),
        'voicePack',
      );
      expect(
        find.text('听写和朗读正在用它。删除后要先在语音服务里配好云端语音，才能再用听写和朗读。'),
        findsOneWidget,
      );
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();

      selections.result = const LocalModelUsage({
        LocalModelUse.readAloud,
      }, cloudVoiceReady: true);
      await ask(
        LocalModelRow.voicePack(manager, selections: selections),
        'voicePack',
      );
      expect(find.text('朗读正在用它。删除后朗读改用云端语音（Gemini）。'), findsOneWidget);
      await tester.tap(find.text('取消'));
      await tester.pumpAndSettle();
      expect(manager.calls, isEmpty);
    });

    testWidgets('choices that cannot be undone keep the files and say so', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = _installed(iosLocalLlmId);
      final selections = _FakeSelections(manager.calls)
        ..releaseError = StateError('storage_unavailable');
      await _pumpRow(
        tester,
        LocalModelRow.chat(manager, selections: selections),
      );
      await tester.tap(_key('localModels.chat.installed'));
      await tester.pumpAndSettle();
      await tester.tap(find.textContaining('删除，释放'));
      await tester.pumpAndSettle();
      expect(manager.calls, ['release $iosLocalLlmId']);
      expect(find.text('没能删除，请重试'), findsOneWidget);
      expect(_key('localModels.chat.installed'), findsOneWidget);
    });

    testWidgets('without the saved choices there is no delete to tap', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = _installed(iosLocalLlmId);
      await _pumpRow(tester, LocalModelRow.chat(manager));
      await tester.tap(_key('localModels.chat.installed'));
      await tester.pumpAndSettle();
      expect(find.textContaining('删除'), findsNothing);
    });

    testWidgets('a phone with too little memory gets a greyed row, no action', (
      tester,
    ) async {
      final manager = _FakeManager(ramGB: 4);
      await _pumpRow(tester, LocalModelRow.chat(manager));
      expect(find.text('这台手机内存不够'), findsOneWidget);
      expect(find.text('本地对话需要 6 GB 内存，离线语音仍可用'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
      // Offline voice needs less and stays available.
      await _pumpRow(tester, LocalModelRow.voicePack(manager));
      expect(_key('localModels.voicePack.download'), findsOneWidget);
    });

    testWidgets('Android lists its two chat models; the slow one says so', (
      tester,
    ) async {
      final manager = _FakeManager(android: true);
      expect(localChatModelRows(manager), androidLocalLlmIds);
      String size(String id) =>
          localModelSize(_catalog.find(id)!.androidDownloadBytes);
      await _pumpRow(
        tester,
        LocalModelRow.chat(manager, id: androidLocalLlmId),
      );
      expect(_key('localModels.chat.download'), findsOneWidget);
      expect(find.text('Qwen3.5 0.8B'), findsOneWidget);
      expect(find.text(size(androidLocalLlmId)), findsOneWidget);
      expect(find.textContaining('看图较慢'), findsNothing);
      await _pumpRow(
        tester,
        LocalModelRow.chat(manager, id: androidMiniCpmLlmId),
      );
      expect(_key('localModels.chat.$androidMiniCpmLlmId.download'), findsOne);
      expect(find.text('${size(androidMiniCpmLlmId)} · 看图较慢'), findsOne);
      await _pumpRow(
        tester,
        LocalModelRow.chat(manager, id: androidMiniCpmLlmId, language: 'en'),
      );
      expect(
        find.text('${size(androidMiniCpmLlmId)} · Slow with pictures'),
        findsOne,
      );
    });

    testWidgets('Android memory decides which chat models are offered', (
      tester,
    ) async {
      expect(localChatModelRows(_FakeManager(android: true, ramGB: 4)), [
        androidLocalLlmId,
      ]);
      final small = _FakeManager(android: true, ramGB: 3);
      expect(localChatModelRows(small), [androidLocalLlmId]);
      await _pumpRow(tester, LocalModelRow.chat(small, id: androidLocalLlmId));
      expect(find.text('本地对话需要 4 GB 内存，离线语音仍可用'), findsOneWidget);
      expect(find.byType(FilledButton), findsNothing);
    });

    testWidgets('English wording', (tester) async {
      final manager = _FakeManager();
      await _pumpRow(tester, LocalModelRow.chat(manager, language: 'en'));
      expect(find.text('Qwen3.5 2B'), findsOneWidget);
      expect(find.text('2.21 GB'), findsOneWidget);
      expect(find.text('Download'), findsOneWidget);
    });
  });

  group('conversation model page', () {
    testWidgets('no On-device segment without a supported device', (
      tester,
    ) async {
      await _openEditor(tester, _LocalBackend());
      expect(_key('model.segments'), findsNothing);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await _openEditor(
        tester,
        _LocalBackend(),
        localModels: _FakeManager(ramGB: 4),
      );
      expect(find.text('On-device'), findsNothing);
    });

    testWidgets('Android without the chat engine offers no on-device chat', (
      tester,
    ) async {
      await _openEditor(
        tester,
        _LocalBackend(),
        localModels: _FakeManager(android: true, androidChat: false),
      );
      expect(_key('model.segments'), findsNothing);
      expect(find.text('On-device'), findsNothing);
      expect(_key('localModels.chat.download'), findsNothing);
    });

    testWidgets('Android offers both chat models and selects the default', (
      tester,
    ) async {
      final manager = _FakeManager(android: true);
      final backend = _LocalBackend();
      await _openEditor(tester, backend, localModels: manager);
      await tester.tap(find.text('On-device'));
      await tester.pumpAndSettle();
      expect(_key('localModels.chat.download'), findsOneWidget);
      expect(_key('localModels.chat.$androidMiniCpmLlmId.download'), findsOne);
      manager
        ..put(androidLocalLlmId, LocalModelState.installed)
        ..put(androidMiniCpmLlmId, LocalModelState.installed);
      await tester.pumpAndSettle();
      expect(
        find.descendant(
          of: _key('model.local.select.$androidMiniCpmLlmId'),
          matching: find.textContaining('Slow with pictures'),
        ),
        findsOneWidget,
      );
      await tester.tap(_key('model.local.select'));
      await tester.pumpAndSettle();
      expect(backend.usedLocal, [androidLocalLlmId]);
    });

    testWidgets('not installed: the same download row, then selectable', (
      tester,
    ) async {
      final manager = _FakeManager();
      final backend = _LocalBackend();
      await _openEditor(tester, backend, localModels: manager);
      expect(_key('model.segments'), findsOneWidget);
      await tester.tap(find.text('On-device'));
      await tester.pumpAndSettle();
      expect(_key('localModels.chat.download'), findsOneWidget);
      expect(_key('model.save'), findsNothing);
      expect(
        find.text('Chat only. For things to get done, use a cloud model.'),
        findsOneWidget,
      );
      manager.put(iosLocalLlmId, LocalModelState.installed);
      await tester.pumpAndSettle();
      expect(_key('localModels.chat.download'), findsNothing);
      await tester.tap(_key('model.local.select'));
      await tester.pumpAndSettle();
      expect(backend.usedLocal, [iosLocalLlmId]);
      expect(
        find.descendant(
          of: _key('model.local.select'),
          matching: find.byIcon(LucideIcons.check),
        ),
        findsOneWidget,
      );
    });

    testWidgets('three models, one row each, and one is in use', (
      tester,
    ) async {
      final manager = _FakeManager();
      for (final id in iosLocalLlmIds) {
        manager.put(id, LocalModelState.installed);
      }
      final backend = _LocalBackend(localModel: iosSmallLlmId);
      await _openEditor(tester, backend, localModels: manager);
      Finder row(String id) => _key(
        id == iosLocalLlmId ? 'model.local.select' : 'model.local.select.$id',
      );
      Finder check(String id) => find.descendant(
        of: row(id),
        matching: find.byIcon(LucideIcons.check),
      );
      expect(find.text('2.19 GB'), findsOneWidget);
      expect(check(iosSmallLlmId), findsOneWidget);
      expect(check(iosLocalLlmId), findsNothing);
      await tester.tap(row(iosMiniCpmLlmId));
      await tester.pumpAndSettle();
      expect(backend.usedLocal, [iosMiniCpmLlmId]);
      expect(check(iosMiniCpmLlmId), findsOneWidget);
      expect(check(iosSmallLlmId), findsNothing);
    });

    testWidgets('opens on the on-device model when it is in use', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = LocalModelStatus(
          iosLocalLlmId,
          LocalModelState.installed,
          1,
          1,
        );
      final backend = _LocalBackend(localModel: iosLocalLlmId);
      await _openEditor(tester, backend, localModels: manager);
      expect(_key('model.local.select'), findsOneWidget);
      await tester.tap(_key('model.local.select'));
      await tester.pumpAndSettle();
      expect(backend.usedLocal, isEmpty);
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'The on-device model is in use now; saving switches to this API key.',
        ),
        findsOneWidget,
      );
    });

    Finder localCheck() => find.descendant(
      of: _key('model.local.select'),
      matching: find.byIcon(LucideIcons.check),
    );

    // Stands in for the ChatGPT account panel: one button makes an account
    // the one in use, as signing in or switching to it does.
    AccountPanelBuilder accountPanel() =>
        (context, onActiveChanged) => TextButton(
          key: const ValueKey('test.activateChatGpt'),
          onPressed: () => onActiveChanged(AccountRoute.chatGpt),
          child: const Text('Use account'),
        );

    testWidgets('local, then a ChatGPT account, then local again in one visit', (
      tester,
    ) async {
      final manager = _FakeManager()
        ..states[iosLocalLlmId] = _installed(iosLocalLlmId);
      final backend = _LocalBackend(localModel: iosLocalLlmId);
      await _openEditor(
        tester,
        backend,
        localModels: manager,
        chatGpt: accountPanel(),
      );
      expect(localCheck(), findsOneWidget);
      await tester.tap(find.text('Account'));
      await tester.pumpAndSettle();
      await tester.tap(_key('test.activateChatGpt'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On-device'));
      await tester.pumpAndSettle();
      // The account is what conversations use now; local is selectable.
      expect(localCheck(), findsNothing);
      await tester.tap(_key('model.local.select'));
      await tester.pumpAndSettle();
      expect(backend.usedLocal, [iosLocalLlmId]);
      expect(localCheck(), findsOneWidget);
      await tester.tap(find.text('API key'));
      await tester.pumpAndSettle();
      expect(
        find.text(
          'The on-device model is in use now; saving switches to this API key.',
        ),
        findsOneWidget,
      );
    });

    testWidgets(
      'reopening with an active account opens on it, local unchecked and selectable',
      (tester) async {
        final manager = _FakeManager()
          ..states[iosLocalLlmId] = _installed(iosLocalLlmId);
        // The stored record still names the local model; the account wins.
        final backend = _LocalBackend(localModel: iosLocalLlmId);
        await _openEditor(
          tester,
          backend,
          localModels: manager,
          chatGpt: accountPanel(),
          accountInUse: AccountRoute.chatGpt,
        );
        expect(_key('test.activateChatGpt'), findsOneWidget);
        expect(_key('model.local.select'), findsNothing);
        await tester.tap(find.text('On-device'));
        await tester.pumpAndSettle();
        expect(localCheck(), findsNothing);
        await tester.tap(_key('model.local.select'));
        await tester.pumpAndSettle();
        expect(backend.usedLocal, [iosLocalLlmId]);
        expect(localCheck(), findsOneWidget);
      },
    );
  });

  group('voice settings', () {
    setUp(() {
      FlutterSecureStorage.setMockInitialValues({});
      SharedPreferences.setMockInitialValues({});
    });

    Future<void> openSheet(
      WidgetTester tester,
      _FakeManager manager, {
      VoiceSettings? settings,
      VoiceConfiguration? initial,
      bool dictationOnly = true,
      bool speechOnly = false,
    }) async {
      tester.view.physicalSize = const Size(1000, 2400);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => Navigator.of(context).push(
                MaterialPageRoute<bool>(
                  builder: (_) => VoiceSettingsSheet(
                    settings: settings ?? VoiceSettings(),
                    initial: initial,
                    dictationOnly: dictationOnly,
                    speechOnly: speechOnly,
                    language: 'en',
                    localModels: manager,
                  ),
                ),
              ),
              child: const Text('Open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Open'));
      await tester.pumpAndSettle();
    }

    testWidgets('on-device is offered only once the pack is installed', (
      tester,
    ) async {
      final manager = _FakeManager();
      await openSheet(tester, manager);
      await tester.tap(_key('asr.provider'));
      await tester.pumpAndSettle();
      expect(find.text('On-device'), findsNothing);
      await tester.tapAt(const Offset(4, 4));
      await tester.pumpAndSettle();
      expect(_key('localModels.voicePack.download'), findsOneWidget);

      manager
        ..put(iosDefaultAsrId, LocalModelState.installed)
        ..put(iosDefaultTtsId, LocalModelState.installed);
      await tester.pumpAndSettle();
      expect(_key('localModels.voicePack'), findsNothing);
      expect(_key('ASR.advanced'), findsOneWidget);
      await tester.tap(_key('asr.provider'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On-device').last);
      await tester.pumpAndSettle();
      expect(_key('ASR.local'), findsNothing);
      expect(_key('ASR.endpoint'), findsNothing);
      expect(_key('ASR.model'), findsNothing);
      expect(_key('ASR.credentials'), findsNothing);
    });

    testWidgets('Android offers the offline voice pack, then on-device', (
      tester,
    ) async {
      final manager = _FakeManager(android: true);
      await openSheet(tester, manager);
      expect(_key('localModels.voicePack.download'), findsOneWidget);
      manager
        ..put(iosDefaultAsrId, LocalModelState.installed)
        ..put(iosDefaultTtsId, LocalModelState.installed);
      await tester.pumpAndSettle();
      await tester.tap(_key('asr.provider'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On-device').last);
      await tester.pumpAndSettle();
      expect(_key('ASR.local'), findsNothing);
    });

    _FakeManager packInstalled() => _FakeManager()
      ..put(iosDefaultAsrId, LocalModelState.installed)
      ..put(iosDefaultTtsId, LocalModelState.installed);

    testWidgets(
      'calls offer on-device as a mode, and step by step comes back',
      (tester) async {
        await openSheet(
          tester,
          packInstalled(),
          dictationOnly: false,
          initial: const VoiceConfiguration().copyWith(
            pipeline: VoicePipeline.cascaded,
          ),
        );
        expect(_key('pipeline.tab.offline'), findsOneWidget);
        await tester.tap(_key('pipeline.tab.offline'));
        await tester.pumpAndSettle();
        expect(_key('ASR.local'), findsNothing);
        expect(_key('TTS.local'), findsNothing);
        expect(_key('asr.provider'), findsNothing);
        // Switching on-device off: the cloud recognition chosen before returns.
        await tester.tap(_key('pipeline.tab.offline'));
        await tester.pumpAndSettle();
        expect(_key('asr.provider'), findsOneWidget);
        expect(_key('ASR.local'), findsNothing);
        expect(find.text('Gemini'), findsWidgets);
      },
    );

    group('thinking on 「本地离线」', () {
      const offline = VoiceConfiguration(
        pipeline: VoicePipeline.cascaded,
        asrProvider: SpeechProvider.local,
        asr: VoiceServiceConfiguration(model: iosDefaultAsrId),
        ttsProvider: SpeechProvider.local,
        tts: VoiceServiceConfiguration(model: iosDefaultTtsId),
      );
      bool checked(String key) => find
          .descendant(of: _key(key), matching: find.byIcon(LucideIcons.check))
          .evaluate()
          .isNotEmpty;

      testWidgets('until the model is downloaded its row is the download, '
          'and it is picked the moment it lands', (tester) async {
        final manager = packInstalled();
        await openSheet(
          tester,
          manager,
          dictationOnly: false,
          initial: offline,
        );
        expect(_key('localModels.chat.download'), findsOneWidget);
        expect(_key('call.think.phone'), findsNothing);
        expect(checked('call.think.cloud'), isTrue);
        expect(_key('fastLlm.provider'), findsOneWidget);

        manager.put(iosLocalLlmId, LocalModelState.installed);
        await tester.pumpAndSettle();
        expect(checked('call.think.phone'), isTrue);
        expect(_key('fastLlm.provider'), findsNothing);
        expect(_key('call.think.phoneNote'), findsOneWidget);
        expect(find.textContaining('without a network'), findsOneWidget);

        await tester.tap(_key('voice.save'));
        await tester.pumpAndSettle();
        final saved = (await VoiceSettings().readDraft())!;
        expect(saved.fastLlmProtocol, FastLlmProtocol.local);
        expect(saved.fastLlm.model, iosLocalLlmId);
        expect(saved.fastLlm.endpoint, isEmpty);
      });

      testWidgets('a smaller model alone is what thinks: no second download', (
        tester,
      ) async {
        await openSheet(
          tester,
          packInstalled()..put(iosSmallLlmId, LocalModelState.installed),
          dictationOnly: false,
          initial: offline,
        );
        expect(_key('localModels.chat.download'), findsNothing);
        await tester.tap(_key('call.think.phone'));
        await tester.pumpAndSettle();
        expect(find.text('Qwen3.5 0.8B'), findsOneWidget);
        await tester.tap(_key('voice.save'));
        await tester.pumpAndSettle();
        expect((await VoiceSettings().readDraft())!.localFastLlm, isTrue);
      });

      testWidgets('with nothing installed, the download offered is the chat '
          'model', (tester) async {
        await const FlutterSecureStorage().write(
          key: ModelSettings.storageKey,
          value: jsonEncode({'protocol': 'local', 'model': iosSmallLlmId}),
        );
        await openSheet(
          tester,
          packInstalled(),
          dictationOnly: false,
          initial: offline,
        );
        expect(
          _key('localModels.chat.$iosSmallLlmId.download'),
          findsOneWidget,
        );
        expect(_key('localModels.chat.download'), findsNothing);
      });

      testWidgets('the phone row names the model the chat runs on', (
        tester,
      ) async {
        await const FlutterSecureStorage().write(
          key: ModelSettings.storageKey,
          value: jsonEncode({'protocol': 'local', 'model': iosMiniCpmLlmId}),
        );
        await openSheet(
          tester,
          packInstalled()
            ..put(iosLocalLlmId, LocalModelState.installed)
            ..put(iosMiniCpmLlmId, LocalModelState.installed),
          dictationOnly: false,
          initial: offline.copyWith(
            fastLlmProtocol: FastLlmProtocol.local,
            fastLlm: VoiceConfiguration.localFastLlmService,
          ),
        );
        expect(find.text('MiniCPM-V 4.7 1B'), findsOneWidget);
      });

      testWidgets('cloud and phone switch back and forth within one edit', (
        tester,
      ) async {
        await openSheet(
          tester,
          packInstalled()..put(iosLocalLlmId, LocalModelState.installed),
          dictationOnly: false,
          initial: offline.copyWith(
            fastLlm: const VoiceServiceConfiguration(
              endpoint: 'https://llm.example/v1',
              model: 'fast',
            ),
          ),
        );
        expect(checked('call.think.cloud'), isTrue);
        await tester.tap(_key('call.think.phone'));
        await tester.pumpAndSettle();
        expect(checked('call.think.phone'), isTrue);
        expect(_key('fastLlm.provider'), findsNothing);
        await tester.tap(_key('call.think.cloud'));
        await tester.pumpAndSettle();
        expect(_key('fastLlm.provider'), findsOneWidget);
        expect(find.text('https://llm.example/v1'), findsOneWidget);
        // Leaving 「本地离线」 never carries the phone into step by step.
        await tester.tap(_key('call.think.phone'));
        await tester.pumpAndSettle();
        await tester.tap(_key('pipeline.tab.offline'));
        await tester.pumpAndSettle();
        expect(_key('fastLlm.provider'), findsOneWidget);
        expect(_key('call.think.phone'), findsNothing);
      });

      testWidgets('a call left thinking on the phone with a cloud reading '
          'voice shows that choice in step by step and saves as it is', (
        tester,
      ) async {
        await VoiceSettings().save(
          offline.copyWith(
            fastLlmProtocol: FastLlmProtocol.local,
            fastLlm: VoiceConfiguration.localFastLlmService,
          ),
        );
        await VoiceSettings().saveTts(
          provider: SpeechProvider.gemini,
          tts: const VoiceConfiguration().tts.copyWith(key: 'speech-key'),
        );
        await openSheet(
          tester,
          packInstalled()..put(iosLocalLlmId, LocalModelState.installed),
          dictationOnly: false,
          initial: await VoiceSettings().readDraft(),
        );
        expect(checked('call.think.phone'), isTrue);
        expect(_key('fastLlm.provider'), findsNothing);
        await tester.tap(_key('voice.save'));
        await tester.pumpAndSettle();
        expect(
          (await VoiceSettings().readDraft())!.fastLlmProtocol,
          FastLlmProtocol.local,
        );
      });

      testWidgets('with the model manager unavailable, a phone choice still '
          'renders and cloud can be picked', (tester) async {
        tester.view.physicalSize = const Size(1000, 2400);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.resetPhysicalSize);
        addTearDown(tester.view.resetDevicePixelRatio);
        await tester.pumpWidget(
          MaterialApp(
            home: VoiceSettingsSheet(
              settings: VoiceSettings(),
              initial: offline.copyWith(
                fastLlmProtocol: FastLlmProtocol.local,
                fastLlm: VoiceConfiguration.localFastLlmService,
              ),
              language: 'en',
            ),
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        expect(checked('call.think.phone'), isTrue);
        await tester.tap(_key('call.think.cloud'));
        await tester.pumpAndSettle();
        expect(_key('fastLlm.provider'), findsOneWidget);
      });

      testWidgets('after an undone automatic switch, a finished download is '
          'not picked by itself', (tester) async {
        SharedPreferences.setMockInitialValues({});
        await OfflineVoiceAutoEnable.markDeclined();
        addTearDown(OfflineVoiceAutoEnable.resetDeclined);
        final manager = packInstalled();
        await openSheet(
          tester,
          manager,
          dictationOnly: false,
          initial: offline,
        );
        manager.put(iosLocalLlmId, LocalModelState.installed);
        await tester.pumpAndSettle();
        expect(checked('call.think.cloud'), isTrue);
        expect(checked('call.think.phone'), isFalse);
      });

      testWidgets('a phone that cannot run the model is not offered it', (
        tester,
      ) async {
        await openSheet(
          tester,
          _FakeManager(ramGB: 4)
            ..put(iosDefaultAsrId, LocalModelState.installed)
            ..put(iosDefaultTtsId, LocalModelState.installed),
          dictationOnly: false,
          initial: offline,
        );
        expect(_key('call.think.phone'), findsNothing);
        expect(_key('localModels.chat'), findsNothing);
        expect(_key('fastLlm.provider'), findsOneWidget);
      });
    });

    testWidgets('trying on-device, then saving realtime, keeps the cloud '
        'recognition and reading voice', (tester) async {
      await VoiceSettings().save(
        const VoiceConfiguration().copyWith(
          integrated: const VoiceConfiguration().integrated.copyWith(
            key: 'realtime-key',
          ),
          asr: const VoiceConfiguration().asr.copyWith(key: 'speech-key'),
          tts: const VoiceConfiguration().tts.copyWith(key: 'speech-key'),
        ),
      );
      final initial = await VoiceSettings().readDraft();
      // The pack fits this phone but is not downloaded yet.
      await openSheet(
        tester,
        _FakeManager(),
        dictationOnly: false,
        initial: initial,
      );
      // On-device is a switch under 分步.
      await tester.tap(_key('pipeline.tab.cascaded'));
      await tester.pumpAndSettle();
      await tester.tap(_key('pipeline.tab.offline'));
      await tester.pumpAndSettle();
      await tester.tap(_key('pipeline.tab.integrated'));
      await tester.pumpAndSettle();
      await tester.tap(_key('voice.save'));
      await tester.pumpAndSettle();
      final saved = (await VoiceSettings().readDraft())!;
      expect(saved.pipeline, VoicePipeline.integrated);
      expect(saved.asrProvider, initial!.asrProvider);
      expect(saved.ttsProvider, initial.ttsProvider);
      expect(saved.asrProvider, isNot(SpeechProvider.local));
    });

    testWidgets(
      'on-device, realtime, then step by step lands on step by step',
      (tester) async {
        await openSheet(
          tester,
          packInstalled(),
          dictationOnly: false,
          initial: const VoiceConfiguration().copyWith(
            pipeline: VoicePipeline.cascaded,
          ),
        );
        await tester.tap(_key('pipeline.tab.offline'));
        await tester.pumpAndSettle();
        await tester.tap(_key('pipeline.tab.integrated'));
        await tester.pumpAndSettle();
        await tester.tap(_key('pipeline.tab.cascaded'));
        await tester.pumpAndSettle();
        expect(_key('asr.provider'), findsOneWidget);
        expect(_key('ASR.local'), findsNothing);
      },
    );

    testWidgets('a saved on-device reading voice keeps the way to the cloud', (
      tester,
    ) async {
      // A phone that cannot run the pack, with on-device speech saved.
      await openSheet(
        tester,
        _FakeManager(ramGB: 2),
        dictationOnly: false,
        speechOnly: true,
        initial: const VoiceConfiguration().copyWith(
          ttsProvider: SpeechProvider.local,
          tts: VoiceConfiguration.speechDefaults(
            SpeechProvider.local,
            asr: false,
          ),
        ),
      );
      expect(_key('TTS.localMissing'), findsOneWidget);
      await tester.tap(_key('tts.source.cloud'));
      await tester.pumpAndSettle();
      expect(_key('tts.provider'), findsOneWidget);
    });

    testWidgets('calls hide the on-device mode until the phone can use it', (
      tester,
    ) async {
      await openSheet(tester, _FakeManager(ramGB: 2), dictationOnly: false);
      expect(_key('pipeline.tab.offline'), findsNothing);
    });

    testWidgets('the reading page: auto-read first, then the voice source', (
      tester,
    ) async {
      await openSheet(
        tester,
        packInstalled(),
        dictationOnly: false,
        speechOnly: true,
        initial: const VoiceConfiguration().copyWith(
          ttsProvider: SpeechProvider.local,
          tts: VoiceConfiguration.speechDefaults(
            SpeechProvider.local,
            asr: false,
          ),
        ),
      );
      expect(find.text('Read aloud'), findsOneWidget);
      expect(_key('TTS.autoRead'), findsOneWidget);
      expect(
        tester.getTopLeft(_key('TTS.autoRead')).dy,
        lessThan(tester.getTopLeft(_key('tts.source.local')).dy),
      );
      expect(_key('TTS.local'), findsNothing);
      expect(_key('tts.provider'), findsNothing);
      expect(find.textContaining('use this voice too'), findsOneWidget);
      // A cloud voice without a key says the phone's own voice reads meanwhile.
      await tester.tap(_key('tts.source.cloud'));
      await tester.pumpAndSettle();
      expect(_key('tts.provider'), findsOneWidget);
      expect(_key('TTS.fallback'), findsOneWidget);
      expect(_key('TTS.endpoint'), findsNothing);
      await tester.tap(_key('tts.source.local'));
      await tester.pumpAndSettle();
      expect(_key('TTS.local'), findsNothing);
    });

    testWidgets('a phone that cannot run the pack is not offered it', (
      tester,
    ) async {
      await openSheet(tester, _FakeManager(ramGB: 2));
      expect(_key('localModels.voicePack'), findsNothing);
    });

    testWidgets('choosing on-device saves no address or key', (tester) async {
      final manager = _FakeManager()
        ..states[iosDefaultAsrId] = LocalModelStatus(
          iosDefaultAsrId,
          LocalModelState.installed,
          1,
          1,
        )
        ..states[iosDefaultTtsId] = LocalModelStatus(
          iosDefaultTtsId,
          LocalModelState.installed,
          1,
          1,
        );
      await openSheet(tester, manager);
      await tester.tap(_key('asr.provider'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('On-device').last);
      await tester.pumpAndSettle();
      await tester.tap(_key('voice.save'));
      await tester.pumpAndSettle();
      final saved = (await VoiceSettings().readDraft())!;
      expect(saved.asrProvider, SpeechProvider.local);
      expect(saved.asr.endpoint, isEmpty);
      expect(saved.asr.model, iosDefaultAsrId);
    });

    testWidgets(
      'a deleted pack shows as missing and is not saved until downloaded',
      (tester) async {
        await VoiceSettings().saveAsr(
          provider: SpeechProvider.local,
          asr: VoiceConfiguration.speechDefaults(
            SpeechProvider.local,
            asr: true,
          ),
        );
        final settings = _CountingVoiceSettings();
        final manager = _FakeManager();
        await openSheet(
          tester,
          manager,
          settings: settings,
          initial: await settings.readDraft(),
        );
        expect(_key('ASR.localMissing'), findsOneWidget);
        expect(_key('localModels.voicePack.download'), findsOneWidget);
        await tester.tap(_key('voice.save'));
        await tester.pumpAndSettle();
        expect(settings.asrSaves, 0);
        expect(
          find.text(
            'The offline voice is not on this phone yet. Download it before saving, or choose another service.',
          ),
          findsOneWidget,
        );
        manager
          ..put(iosDefaultAsrId, LocalModelState.installed)
          ..put(iosDefaultTtsId, LocalModelState.installed);
        await tester.pumpAndSettle();
        expect(_key('ASR.localMissing'), findsNothing);
        expect(_key('ASR.local'), findsNothing);
        expect(find.textContaining('not on this phone yet'), findsNothing);
        await tester.tap(_key('voice.save'));
        await tester.pumpAndSettle();
        expect(settings.asrSaves, 1);
      },
    );
  });
}

class _CountingVoiceSettings extends VoiceSettings {
  var asrSaves = 0;
  @override
  Future<VoiceConfiguration> saveAsr({
    required SpeechProvider provider,
    required VoiceServiceConfiguration asr,
  }) {
    asrSaves++;
    return super.saveAsr(provider: provider, asr: asr);
  }
}

/// Records [useLocal] instead of writing settings.
class _PickSettings extends ModelSettings {
  String? local;
  final picks = <String>[];

  @override
  Future<ModelConfiguration?> read() async => local == null
      ? null
      : ModelConfiguration(
          endpoint: localModelEndpoint,
          model: local!,
          key: '',
          protocol: ModelProtocol.local,
        );

  @override
  Future<void> useLocal(String modelId) async {
    picks.add(modelId);
    local = modelId;
  }
}

void _localChatModelsPageTests() {
  Future<(_FakeManager, _PickSettings)> pumpPage(
    WidgetTester tester, {
    int ramGB = 8,
    String? Function()? blocked,
  }) async {
    final manager = _FakeManager(ramGB: ramGB);
    final settings = _PickSettings();
    manager.states[iosLocalLlmId] = _installed(iosLocalLlmId);
    manager.states[iosSmallLlmId] = _installed(iosSmallLlmId);
    settings.local = iosLocalLlmId;
    await tester.pumpWidget(
      MaterialApp(
        home: LocalChatModelsPage(
          manager: manager,
          settings: settings,
          selections: _FakeSelections(manager.calls),
          blocked: blocked,
        ),
      ),
    );
    await tester.pumpAndSettle();
    return (manager, settings);
  }

  testWidgets('the chat models page: a tap switches, the one in use is '
      'marked', (tester) async {
    final (manager, settings) = await pumpPage(tester);
    expect(find.text('Qwen3.5 2B'), findsOneWidget);
    expect(find.text('Qwen3.5 0.8B'), findsOneWidget);
    expect(find.text('MiniCPM-V 4.7 1B'), findsOneWidget);
    expect(find.textContaining('推荐 · 回答更好'), findsOneWidget);
    expect(find.textContaining('看图更强'), findsOneWidget);
    expect(_key('localModels.chat.inUse'), findsOneWidget);
    await tester.tap(find.text('Qwen3.5 0.8B'));
    await tester.pumpAndSettle();
    expect(settings.picks, [iosSmallLlmId]);
    expect(_key('localModels.chat.$iosSmallLlmId.inUse'), findsOneWidget);
    // The 2B is no longer in use, so it can be swiped to delete.
    await tester.drag(_key('localModels.chat.swipe'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.textContaining('删除，释放'), findsOneWidget);
    expect(manager.calls.where((c) => c.startsWith('remove')), isEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the only model, in use, can still be swiped away', (
    tester,
  ) async {
    final manager = _FakeManager();
    final settings = _PickSettings()..local = iosLocalLlmId;
    manager.states[iosLocalLlmId] = _installed(iosLocalLlmId);
    final selections = _FakeSelections(
      manager.calls,
      const LocalModelUsage({LocalModelUse.conversation}),
    );
    await tester.pumpWidget(
      MaterialApp(
        home: LocalChatModelsPage(
          manager: manager,
          settings: settings,
          selections: selections,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(_key('localModels.chat.inUse'), findsOneWidget);
    expect(find.textContaining('正在用的要先换掉'), findsNothing);
    await tester.drag(_key('localModels.chat.swipe'), const Offset(-600, 0));
    await tester.pumpAndSettle();
    expect(find.textContaining('对话正在用这个模型'), findsOneWidget);
    await tester.tap(find.textContaining('删除，释放'));
    await tester.pumpAndSettle();
    expect(manager.calls, containsAllInOrder(['release $iosLocalLlmId']));
    expect(manager.calls.where((c) => c.startsWith('remove')), isNotEmpty);
    expect(tester.takeException(), isNull);
  });

  testWidgets('a paused download can be swiped away', (tester) async {
    final manager = _FakeManager()
      ..states[iosSmallLlmId] = LocalModelStatus(
        iosSmallLlmId,
        LocalModelState.paused,
        120000,
        _catalog.find(iosSmallLlmId)!.iosDownloadBytes,
      );
    await _pumpRow(
      tester,
      LocalModelRow.chat(
        manager,
        id: iosSmallLlmId,
        selections: _FakeSelections(manager.calls),
        onUse: () {},
      ),
    );
    expect(find.text('已暂停，已保留 <1 MB'), findsOneWidget);
    await tester.drag(
      _key('localModels.chat.$iosSmallLlmId.swipe'),
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('删除已下载的部分'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    // Only the unfinished part goes: no choice is undone, no engine unloaded.
    expect(manager.calls, ['remove part $iosSmallLlmId']);
  });

  testWidgets('a paused update keeps the earlier version that is in use', (
    tester,
  ) async {
    final manager = _FakeManager()
      ..older.add(iosSmallLlmId)
      ..states[iosSmallLlmId] = LocalModelStatus(
        iosSmallLlmId,
        LocalModelState.paused,
        120000,
        _catalog.find(iosSmallLlmId)!.iosDownloadBytes,
      );
    final selections = _FakeSelections(
      manager.calls,
      const LocalModelUsage({LocalModelUse.conversation}),
    );
    await _pumpRow(
      tester,
      LocalModelRow.chat(
        manager,
        id: iosSmallLlmId,
        selections: selections,
        onUse: () {},
      ),
    );
    await tester.drag(
      _key('localModels.chat.$iosSmallLlmId.swipe'),
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('删除已下载的部分'), findsOneWidget);
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    expect(manager.calls, ['remove part $iosSmallLlmId']);
  });

  testWidgets('what a failed download kept can be swiped away', (tester) async {
    final manager = _FakeManager();
    await _pumpRow(
      tester,
      LocalModelRow.chat(
        manager,
        id: iosSmallLlmId,
        selections: _FakeSelections(manager.calls),
        onUse: () {},
      ),
    );
    manager.put(
      iosSmallLlmId,
      LocalModelState.error,
      received: 120000,
      code: 'download_failed',
      message: '模型下载失败',
    );
    await tester.pump();
    await tester.pump();
    await tester.drag(
      _key('localModels.chat.$iosSmallLlmId.swipe'),
      const Offset(-600, 0),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('删除').last);
    await tester.pumpAndSettle();
    expect(manager.calls, ['remove part $iosSmallLlmId']);
    // The failure goes with what it kept: the row offers a fresh download.
    expect(find.text('重试'), findsNothing);
    expect(_key('localModels.chat.$iosSmallLlmId.download'), findsOneWidget);
  });

  testWidgets('a model not downloaded yet is used once it is installed', (
    tester,
  ) async {
    final (manager, settings) = await pumpPage(tester);
    await tester.tap(find.text('MiniCPM-V 4.7 1B'));
    await tester.pumpAndSettle();
    expect(manager.calls, contains('download $iosMiniCpmLlmId'));
    expect(settings.picks, isEmpty);
    manager.finish(iosMiniCpmLlmId);
    await tester.pumpAndSettle();
    expect(settings.picks, [iosMiniCpmLlmId]);
  });

  testWidgets('a model chosen while another downloads is kept', (tester) async {
    final (manager, settings) = await pumpPage(tester);
    await tester.tap(find.text('MiniCPM-V 4.7 1B'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Qwen3.5 0.8B'));
    await tester.pumpAndSettle();
    manager.finish(iosMiniCpmLlmId);
    await tester.pumpAndSettle();
    expect(settings.picks, [iosSmallLlmId]);
  });

  testWidgets('mid-reply the page says why it cannot switch', (tester) async {
    final (_, settings) = await pumpPage(tester, blocked: () => '正在回复，结束后再改');
    await tester.tap(find.text('Qwen3.5 0.8B'));
    await tester.pump();
    expect(find.text('正在回复，结束后再改'), findsOneWidget);
    expect(settings.picks, isEmpty);
  });

  testWidgets('a 6 GB phone hears the larger models are tight', (tester) async {
    await pumpPage(tester, ramGB: 6);
    expect(find.textContaining('内存偏紧'), findsNWidgets(2));
    expect(find.textContaining('这台手机 6 GB 内存'), findsOneWidget);
  });

  test('the services row says which model is in use', () {
    final manager = _FakeManager();
    expect(localChatModelsSummary(manager, null, 'zh'), '3 个可选');
    manager.states[iosSmallLlmId] = _installed(iosSmallLlmId);
    expect(localChatModelsSummary(manager, null, 'zh'), '已下载 1 个 · 没在用');
    expect(
      localChatModelsSummary(manager, iosSmallLlmId, 'zh'),
      '使用中 · Qwen3.5 0.8B',
    );
  });
}
