import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

/// Board task-permission-1209: how the Space's delegated tasks treat a step,
/// on every device (the `task.mode` setting). Critical steps ask in every
/// mode but [readOnly], which refuses everything without asking.
enum TaskMode {
  /// Only a critical step asks (the default; null on the log).
  auto('auto'),

  /// Every step asks; "这个任务里都允许" covers the later ordinary ones.
  confirm('confirm'),

  /// Nothing changes, so nothing is asked: every step is refused.
  readOnly('read_only');

  const TaskMode(this.wire);
  final String wire;

  /// Null for anything but the three wire names.
  static TaskMode? parse(Object? value) =>
      values.where((m) => m.wire == value).firstOrNull;
}

/// The settings log key.
const taskModeKey = 'task.mode';

/// This device's copy of the Space's task mode, kept beside the Space's other
/// files as the desktop keeps it (`task-mode.json`); auto when unset.
class TaskModeStore extends ChangeNotifier
    implements ValueListenable<TaskMode> {
  TaskModeStore._(this.directory) {
    try {
      final v = jsonDecode(_file.readAsStringSync());
      if (v is Map) _mode = TaskMode.parse(v['mode']) ?? TaskMode.auto;
    } catch (_) {
      // None yet, or unreadable: auto.
    }
  }

  static final _open = <String, TaskModeStore>{};

  /// One store per Space directory, so the header, the executor and the
  /// settings log see the same value.
  factory TaskModeStore.of(Directory directory) =>
      _open.putIfAbsent(directory.path, () => TaskModeStore._(directory));

  final Directory directory;
  var _mode = TaskMode.auto;

  File get _file => File('${directory.path}/task-mode.json');

  @override
  TaskMode get value => _mode;

  /// Writes one after another, so the file ends with the last choice.
  Future<void> _writing = Future.value();
  var _serial = 0;

  Future<void> set(TaskMode mode) {
    if (_mode == mode) return _writing;
    _mode = mode;
    notifyListeners();
    final text = jsonEncode({'mode': mode.wire});
    final serial = ++_serial;
    return _writing = _writing.catchError((_) {}).then((_) async {
      final temporary = File('${_file.path}.$serial.writing');
      await temporary.writeAsString(text, flush: true);
      await temporary.rename(_file.path);
    });
  }

  /// Leaving [directory]'s Space: a Space joined next starts from auto.
  static Future<void> forget(Directory directory) async {
    final store = _open.remove(directory.path);
    await store?._writing.catchError((_) {});
    final file = File('${directory.path}/task-mode.json');
    if (file.existsSync()) await file.delete();
  }

  @visibleForTesting
  static void reset() => _open.clear();
}
