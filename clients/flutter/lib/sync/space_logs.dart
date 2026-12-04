import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import '../conversation/local_conversation_store.dart';
import '../ledger/replay.dart' show Json;
import 'conversation_sync.dart';
import 'op_log.dart';
import 'push_notice.dart';
import 'settings_sync.dart';
import 'space_sync.dart';
import 'sync_crypto.dart' show unb64u;
import 'work_log.dart';

// 14 §4.1: the conversation, settings and work logs of one Space, their engine
// files beside the conversation store, rounds driven by [SpaceSync].

class SpaceLogs {
  SpaceLogs._(this.sync, this.store, this.logs, this._detach);
  final SpaceSync sync;
  final ConversationStore store;
  final List<OpLog> logs;
  final void Function() _detach;

  /// Adds both logs to [sync]'s rounds; a store change asks for a round.
  static SpaceLogs attach(
    SpaceSync sync, {
    required ConversationStore store,
    required Directory directory,
    SettingsBinding? settings,
    Listenable? settingsChanges,
    DeviceInfo? self,
    // 15 §P3: what this phone lets the other devices call.
    DeviceTools? tools,
  }) {
    OpLog open(
      String name,
      String file,
      LogModel Function(Json?, OpLogOptions) model,
    ) {
      final path = File('${directory.path}/$file');
      Json? saved;
      try {
        if (path.existsSync()) {
          saved = jsonDecode(path.readAsStringSync()) as Json;
          if (saved['space'] != sync.hubSpace) saved = null;
        }
      } catch (_) {
        saved = null;
      }
      void save(Json value) {
        final temporary = File('${path.path}.writing');
        temporary.writeAsStringSync(jsonEncode(value), flush: true);
        temporary.renameSync(path.path);
      }

      final options = sync.logOptions(save);
      return OpLog.open(
        name: name,
        space: sync.hubSpace,
        model: model(saved?['model'] as Json?, options),
        options: options,
        file: saved,
      );
    }

    final logs = [
      open(
        'conversations',
        'conversation-sync.json',
        (state, o) =>
            ConversationSyncModel(store, state: state, opBudget: o.opBudget),
      ),
      if (settings != null)
        open(
          'settings',
          'settings-sync.json',
          (state, _) =>
              SettingsSyncModel(
                  settings,
                  state: state,
                  device: sync.device,
                  self: self,
                )
                ..tools = tools
                ..noticeKey = sync.noticeKey == null
                    ? null
                    : DevicePush(sync.noticeKey!),
        ),
      // 16: delegated tasks, approvals, scheduled runs, token refreshes.
      open(
        'work',
        'work-sync.json',
        (state, o) => WorkModel(sync.device, state: state, budget: o.opBudget),
      ),
    ];
    final work = logs.last;
    (work.model as WorkModel).onWrite = () {
      unawaited(work.persist());
      sync.roundNow();
    };
    sync.logs.addAll(logs);
    store.addListener(sync.nudge);
    settingsChanges?.addListener(sync.nudge);
    final model = [
      for (final log in logs)
        if (log.model case final SettingsSyncModel m) m,
    ].firstOrNull;
    // "Use this device's settings", chosen before the logs were attached
    // (the join flow): the marker stays until a round has sent the values.
    final marker = File('${directory.path}/$_pushMarker');
    if (model != null && marker.existsSync()) model.pushLocal();
    void adopt() {
      if (model == null) return;
      if (!model.pushPending && marker.existsSync()) marker.deleteSync();
      sync.ownerPreference = model.backgroundOwner;
      sync.deviceNames = {
        for (final e in model.deviceNames.entries) e.key: e.value.name,
      };
    }

    adopt();
    sync.afterLogs = adopt;
    // 12 §2.7.1: this phone's notification key, once the native side holds it.
    void noticeKey(String key) => model?.noticeKey = DevicePush(key);
    sync.noticeKeyListener = noticeKey;
    // A first round right away: this device's entry and anything waiting.
    sync.nudge();
    return SpaceLogs._(sync, store, logs, () {
      store.removeListener(sync.nudge);
      settingsChanges?.removeListener(sync.nudge);
      if (sync.afterLogs == adopt) sync.afterLogs = null;
      if (sync.noticeKeyListener == noticeKey) sync.noticeKeyListener = null;
      sync.logs.removeWhere(logs.contains);
      // A model kept after detach must not overwrite a later log's file.
      (work.model as WorkModel).onWrite = null;
      work.closed = true;
    });
  }

  static const _pushMarker = 'settings-push';

  /// 14 §3.3, for the join flow: the next settings round writes all of this
  /// device's settings to the Space instead of taking the Space's. Call it
  /// before the Space's logs are attached (or on [SpaceLogs.pushSettings]
  /// once they are).
  static void useThisDeviceSettings(Directory directory) {
    directory.createSync(recursive: true);
    File('${directory.path}/$_pushMarker').writeAsStringSync('1', flush: true);
  }

  /// The Space's synced settings, read without touching this device (the
  /// join flow compares them before the logs are attached; board C ③).
  static Future<Map<String, Object?>> peekSettings(SpaceSync sync) async {
    final model = SettingsSyncModel(const _NoSettings());
    final log = OpLog.open(
      name: 'settings',
      space: sync.hubSpace,
      model: model,
      options: sync.logOptions((_) {}),
    );
    await log.pull(sync.session.log('settings'));
    return model.values;
  }

  /// The same, for logs already attached; a round follows.
  void pushSettings() {
    settings?.pushLocal();
    sync.nudge();
  }

  /// What this device says about itself on the devices page.
  static DeviceInfo thisDevice() => DeviceInfo(
    name: Platform.localHostname,
    model: Platform.isIOS
        ? 'iPhone'
        : Platform.isAndroid
        ? 'Android'
        : Platform.operatingSystem,
  );

  void detach() => _detach();

  /// The settings log's model: `deviceNames`, `backgroundOwner`.
  SettingsSyncModel? get settings => [
    for (final log in logs)
      if (log.model case final SettingsSyncModel m) m,
  ].firstOrNull;

  /// Sends [notice] to every other member phone that published a
  /// notification key (12-hub-spec §2.7.1); best effort.
  Future<void> notifyPhones(Notice notice, String tag) async {
    final keys = settings?.devicePush ?? const <String, DevicePush>{};
    for (final e in keys.entries) {
      if (e.key == sync.device || !sync.chain.members.containsKey(e.key)) {
        continue;
      }
      try {
        await sync.session.call(
          'POST',
          '/v1/push/notify',
          body: {
            'device': e.key,
            'ciphertext': sealNotice(unb64u(e.value.key), notice),
            'tag': tag,
          },
        );
      } catch (_) {
        // The result is in the log; the notice only says so sooner.
      }
    }
  }

  /// The `work` log's model (16); after [WorkModel.write], call
  /// `sync.nudge()` to send it.
  WorkModel? get work => [
    for (final log in logs)
      if (log.model case final WorkModel m) m,
  ].firstOrNull;
}

class _NoSettings implements SettingsBinding {
  const _NoSettings();
  @override
  Map<String, Object?> read() => {};
  @override
  Future<void> write(Map<String, Object?> values) async {}
}
