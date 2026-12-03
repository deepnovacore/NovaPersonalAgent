import 'dart:convert';
import 'dart:io';

import '../conversation/local_conversation_store.dart';
import '../ledger/replay.dart' show Json;
import 'conversation_sync.dart';
import 'op_log.dart';
import 'settings_sync.dart';
import 'space_sync.dart';

// 14 §4.1: the conversation and settings logs of one Space, their engine
// files beside the conversation store, rounds driven by [SpaceSync].

class SpaceLogs {
  SpaceLogs._(this.sync, this.logs, this._detach);
  final SpaceSync sync;
  final List<OpLog> logs;
  final void Function() _detach;

  /// Adds both logs to [sync]'s rounds; a store change asks for a round.
  static SpaceLogs attach(
    SpaceSync sync, {
    required ConversationStore store,
    required Directory directory,
    SettingsBinding? settings,
    DeviceInfo? self,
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
          (state, _) => SettingsSyncModel(
            settings,
            state: state,
            device: sync.device,
            self: self,
          ),
        ),
    ];
    sync.logs.addAll(logs);
    store.addListener(sync.nudge);
    return SpaceLogs._(sync, logs, () {
      store.removeListener(sync.nudge);
      sync.logs.removeWhere(logs.contains);
    });
  }

  void detach() => _detach();

  /// The settings log's model: `deviceNames`, `backgroundOwner`.
  SettingsSyncModel? get settings => [
    for (final log in logs)
      if (log.model case final SettingsSyncModel m) m,
  ].firstOrNull;
}
