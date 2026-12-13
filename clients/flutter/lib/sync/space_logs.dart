import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import '../context/evidence_source.dart';
import '../conversation/local_conversation_store.dart';
import '../ledger/replay.dart' show Json;
import '../agent_core/chatgpt_accounts.dart';
import '../connectors/feishu/auth.dart';
import 'background_owner.dart';
import 'conversation_sync.dart';
import 'credentials_log.dart';
import 'derived_log.dart';
import 'device_label.dart';
import 'op_log.dart';
import 'owner_prefs.dart';
import 'push_notice.dart';
import 'settings_sync.dart';
import 'sources_log.dart';
import '../usage/usage_share.dart';
import 'space_sync.dart';
import 'sync_crypto.dart' show unb64u;
import 'work_log.dart';

// 14 §4.1: the conversation, settings and work logs of one Space, their engine
// files beside the conversation store, rounds driven by [SpaceSync].

/// Whether this phone keeps a `sources` log (space-source-sync §1.3): while
/// a member, once a computer is among the others, or ever after it sent
/// records (its file exists), for the deletes of those, even as the last
/// member left.
bool sourcesLogWanted({
  required bool member,
  required bool computer,
  required bool sentBefore,
}) => member && (computer || sentBefore);

class SpaceLogs {
  SpaceLogs._(this.sync, this.store, this.logs, this.derived, this._detach);
  final SpaceSync sync;

  /// space-source-sync §3.3: the owner computer's Timeline and profile, read
  /// from the `derived` log once the Space is shared.
  final DerivedResults derived;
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
    // This device's copy of the owner choices (S7): what it decides with, so
    // a change not sent yet is not undone by the Space's older value.
    OwnerPrefsStore? owners,
    // space-source-sync §1.3: how the `sources` log reads the phone sources.
    SourcesRead readSources = readPhoneSources,
    // space-source-sync §2.2: the Feishu sign-in, whose single-use refresh
    // token the Space's devices share.
    FeishuAuth? feishu,
    // space-source-sync §3.3: where the `derived` log puts what the owner
    // computer published; the app keeps one across re-attaches.
    DerivedResults? derived,
  }) {
    final results = derived ?? DerivedResults();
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
    // space-source-sync §1.3: once the Space is shared, whoever owns it, the
    // phone's raw sources go to the computers; opened in the round that
    // first finds a computer among the other members, as a Space of phones
    // has nobody to work them up.
    OpLog? sources, derivedLog;
    bool openSources() {
      // Once records went out, the log stays open without a computer too,
      // even with this phone the last member left: deleting them later must
      // still reach whoever holds them, and only deletes go out then. A
      // Space that never had a computer opens none.
      if (sources != null ||
          !sourcesLogWanted(
            member: !sync.removed,
            computer: sync.hasComputer,
            sentBefore: File(
              '${directory.path}/sources-sync.json',
            ).existsSync(),
          )) {
        return false;
      }
      final log = open(
        'sources',
        'sources-sync.json',
        (state, _) => SourcesSyncModel(
          read: readSources,
          canSend: () => sync.hasComputer,
          state: state,
        ),
      );
      sources = log;
      // §3.3: what the computer made of them comes back in `derived`.
      final back = derivedLog = open(
        'derived',
        'derived-sync.json',
        (state, _) => DerivedResultsModel(results, state: state),
      );
      logs.addAll([log, back]);
      sync.logs.addAll([log, back]);
      EvidenceHub.changes.addListener(sync.nudge);
      return true;
    }

    openSources();
    final model = [
      for (final log in logs)
        if (log.model case final SettingsSyncModel m) m,
    ].firstOrNull;
    // "Use this device's settings", chosen before the logs were attached
    // (the join flow): the marker stays until a round has sent the values.
    final marker = File('${directory.path}/$_pushMarker');
    if (model != null) {
      if (_pushedKeys(directory) case final keys?) model.pushLocal(keys);
    }
    void adopt() {
      // Opened mid-round, or a backfill stopped at its cap once the hub took
      // what it sent: the next round right after this one.
      if (openSources() ||
          (sources != null &&
              (sources!.model as SourcesSyncModel).more &&
              !sources!.hasUnsent)) {
        sync.roundNow();
      }
      // After the sync: results of a member that left go with it.
      if (derivedLog case final log?
          when !sync.removed && results.forget(sync.chain.members.keys)) {
        unawaited(log.persist());
      }
      if (model == null) return;
      if (!model.pushPending && marker.existsSync()) marker.deleteSync();
      sync.ownerPreferences =
          owners?.all ??
          {
            BackgroundWork.all: model.backgroundOwner,
            BackgroundWork.extraction: model.extractionOwner,
          };
      sync.extractionOff = model.extractionOff;
      sync.extractionReasons = model.extractionReasons;
      sync.deviceNames = {
        for (final e in model.deviceNames.entries) e.key: e.value.name,
      };
      sync.feishuDevices = {
        for (final e in model.deviceNames.entries)
          if (e.value.feishu) e.key,
      };
      // Members only: a removed device's entries stay in the log.
      final members = sync.chain.members;
      UsageShare.instance.adopt(
        self: sync.device,
        names: {
          for (final e in sync.deviceNames.entries)
            if (members.containsKey(e.key)) e.key: e.value,
        },
        usage: model.deviceUsage,
      );
    }

    adopt();
    sync.afterLogs = adopt;
    // 12 §2.7.1: this phone's notification key, once the native side holds it.
    void noticeKey(String key) => model?.noticeKey = DevicePush(key);
    sync.noticeKeyListener = noticeKey;
    // docs/specs/usage-cross-device.md: this device's monthly totals.
    final usage = model == null
        ? null
        : (UsagePublisher(
            publish: (totals) {
              model.usage = totals;
              sync.nudge();
            },
            published: () => model.deviceUsage[sync.device],
            delivered: () =>
                !logs.any((l) => l.model is SettingsSyncModel && l.hasUnsent),
          )..start());
    // A first round right away: this device's entry and anything waiting.
    sync.nudge();
    late final SpaceLogs attached;
    // 17 §4: the refresh gate from the start, not only once the credentials
    // log is read: until then a decision waits instead of refreshing alone.
    Future<String> gate(String subject) async =>
        (await attached.refresher.decide(chatGptId(subject))).name;
    ChatGptAccounts.refreshGate = gate;
    ChatGptAccounts.afterRefresh = sync.roundNow;
    attached = SpaceLogs._(sync, store, logs, results, () {
      attached._detached = true;
      if (ChatGptAccounts.refreshGate == gate) {
        ChatGptAccounts.refreshGate = null;
        ChatGptAccounts.afterRefresh = null;
      }
      attached._gateFeishu(false);
      store.removeListener(sync.nudge);
      settingsChanges?.removeListener(sync.nudge);
      if (sources != null) EvidenceHub.changes.removeListener(sync.nudge);
      sources?.closed = true;
      for (final log in logs) {
        if (log.model is DerivedResultsModel) log.closed = true;
      }
      // Another Space's results never show under the next one.
      results.clear();
      if (sync.afterLogs == adopt) sync.afterLogs = null;
      if (sync.noticeKeyListener == noticeKey) sync.noticeKeyListener = null;
      usage?.stop();
      UsageShare.instance.clear();
      sync.logs.removeWhere(logs.contains);
      // A model kept after detach must not overwrite a later log's file.
      (work.model as WorkModel).onWrite = null;
      work.closed = true;
    });
    attached._feishu = feishu;
    attached._gateFeishu(true);
    return attached;
  }

  FeishuAuth? _feishu;
  Future<String> Function()? _feishuGate;

  /// 17 §4 for the Feishu token family: installed with the logs, so a
  /// refresh waits for the Space instead of rotating the token alone.
  void _gateFeishu(bool on) {
    final auth = _feishu;
    if (auth == null) return;
    if (on) {
      Future<String> gate() async =>
          (await refresher.decide(connectorId('feishu'))).name;
      auth
        ..refreshGate = _feishuGate = gate
        ..afterRefresh = sync.roundNow;
    } else if (auth.refreshGate == _feishuGate) {
      auth
        ..refreshGate = null
        ..afterRefresh = null;
      _feishuGate = null;
    }
  }

  static const _pushMarker = 'settings-push';

  /// 14 §3.3, for the join flow: the next settings round writes this
  /// device's values of [keys] (the ones the user chose to keep from here) to
  /// the Space instead of taking the Space's. Call it before the Space's logs
  /// are attached (or use [SpaceLogs.pushSettings] once they are). The marker
  /// stays until a round has sent them.
  static void useThisDeviceSettings(Directory directory, List<String> keys) {
    directory.createSync(recursive: true);
    File(
      '${directory.path}/$_pushMarker',
    ).writeAsStringSync(jsonEncode(keys), flush: true);
  }

  /// The keys the push marker names; null without a readable marker.
  static List<String>? _pushedKeys(Directory directory) {
    try {
      final keys = jsonDecode(
        File('${directory.path}/$_pushMarker').readAsStringSync(),
      );
      return keys is List ? [...keys.whereType<String>()] : null;
    } catch (_) {
      return null;
    }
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

  /// The same, for logs already attached ([keys]: all pushed keys when
  /// omitted); a round follows.
  void pushSettings([List<String>? keys]) {
    settings?.pushLocal(keys);
    sync.nudge();
  }

  /// What this device says about itself on the devices page.
  static DeviceInfo thisDevice() => DeviceInfo(
    name: DeviceLabel.current ?? _fallbackName(),
    model: Platform.isIOS
        ? 'iPhone'
        : Platform.isAndroid
        ? 'Android'
        : Platform.operatingSystem,
  );

  /// Before [DeviceLabel.load] answered: the model word on a phone, the host
  /// name elsewhere (it is `localhost` on iOS and Android).
  static String _fallbackName() => Platform.isIOS
      ? 'iPhone'
      : Platform.isAndroid
      ? 'Android'
      : Platform.localHostname;

  void detach() {
    _detachCredentials?.call();
    _detachCredentials = null;
    _detach();
  }

  // ---- 17: the credentials log ----

  void Function()? _detachCredentials;

  /// Removed from the Space: the credentials log stops, and with it the
  /// refresh gate that would wait for other devices.
  void _onRemoved() {
    _detachCredentials?.call();
    _detachCredentials = null;
  }

  bool _detached = false;

  /// The secure-storage key the credentials engine file is kept under: it
  /// holds the values themselves, so never a plain file (17 §5).
  static String credentialsStorageKey(String hubSpace, String device) =>
      SpaceSync.credentialsStorageKey(hubSpace, device);
  static const _secureOptions = IOSOptions(
    accessibility: KeychainAccessibility.unlocked_this_device,
  );

  /// 17 §4: whether this phone refreshes a rotating token or takes another
  /// device's; also installed as [ChatGptAccounts.refreshGate].
  late final refresher = CredentialRefresher(
    credentials: () => credentials,
    work: () => work,
    members: () => sync.chain.members.length,
    // Alone or removed (no longer a member: nobody refreshes with it, and
    // its credentials log never opens), it decides alone; otherwise both
    // logs read in this process.
    ready: () {
      if (sync.removed || sync.chain.members.length <= 1) return true;
      final read = {
        for (final log in logs)
          if (log.caughtUp) log.name,
      };
      return read.contains('credentials') && read.contains('work');
    },
  );

  /// The synced credentials, once [attachCredentials] finished.
  CredentialsModel? get credentials => [
    for (final log in logs)
      if (log.model case final CredentialsModel m) m,
  ].firstOrNull;

  /// Adds the credentials log to the rounds once its engine file is read
  /// from secure storage; [changes] asks for a round when local values move.
  Future<void> attachCredentials(
    CredentialBinding binding, {
    Stream<void>? changes,
    FlutterSecureStorage storage = const FlutterSecureStorage(),
  }) async {
    if (_detachCredentials != null || _detached || sync.removed) return;
    final key = credentialsStorageKey(sync.hubSpace, sync.device);
    Json? saved;
    try {
      final raw = await storage.read(key: key, iOptions: _secureOptions);
      if (raw != null) saved = jsonDecode(raw) as Json;
      if (saved?['space'] != sync.hubSpace) saved = null;
      // Baselines belong to the device that reconciled them: read as this
      // device's, every value not yet adopted here would go out as a removal.
      if (saved?['device'] != sync.device) saved = null;
    } catch (_) {
      saved = null;
    }
    if (_detachCredentials != null || _detached || sync.removed) return;
    var tail = Future<void>.value();
    var closed = false;
    void save(Json value) {
      final text = jsonEncode({...value, 'device': sync.device});
      tail = tail.then((_) async {
        if (closed) return;
        try {
          await storage.write(key: key, value: text, iOptions: _secureOptions);
        } catch (e) {
          debugPrint('credentials: engine file not saved ($e)');
        }
      });
    }

    final model = CredentialsModel(binding, state: saved?['model'] as Json?);
    final log = OpLog.open(
      name: 'credentials',
      space: sync.hubSpace,
      model: model,
      options: sync.logOptions(save),
      file: saved,
    );
    // 17 §3.1: baselines kept over a failed round's rollback are saved once
    // that round has ended.
    model.onLanded = () => unawaited(log.persist());
    logs.add(log);
    sync.logs.add(log);
    final listening = changes?.listen((_) => sync.nudge());
    ChatGptAccounts.refreshGate = (subject) async =>
        (await refresher.decide(chatGptId(subject))).name;
    // A round after any current one: a device waiting for these tokens.
    ChatGptAccounts.afterRefresh = sync.roundNow;
    _gateFeishu(true);
    _detachCredentials = () {
      closed = true;
      unawaited(listening?.cancel());
      sync.logs.remove(log);
      logs.remove(log);
      ChatGptAccounts.refreshGate = null;
      ChatGptAccounts.afterRefresh = null;
      _gateFeishu(false);
      if (sync.onRemoved == _onRemoved) sync.onRemoved = null;
    };
    sync.onRemoved = _onRemoved;
    sync.nudge();
  }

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
            'ciphertext': sealNotice(unb64u(e.value.key), notice.withTag(tag)),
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
