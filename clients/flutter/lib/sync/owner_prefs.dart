import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'background_owner.dart';

/// This device's copy of the Space's S7 owner choices, kept beside the
/// Space's other files as the desktop keeps them
/// (`runtime/src/ledger-v2/background-owner.ts`): `preference` for everything
/// but memory extraction, `extraction` for that alone; `auto` when unset.
/// The settings log carries both to the other devices.
class OwnerPrefsStore extends ChangeNotifier {
  OwnerPrefsStore._(this.directory) {
    _read();
  }

  static final _open = <String, OwnerPrefsStore>{};

  /// One store per Space directory, so the devices page and the settings
  /// log see the same values.
  factory OwnerPrefsStore.of(Directory directory) =>
      _open.putIfAbsent(directory.path, () => OwnerPrefsStore._(directory));

  final Directory directory;
  var _values = const <BackgroundWork, String>{};

  File get _file => File('${directory.path}/owner-preference.json');

  /// 'auto' or a member's device id.
  String of(BackgroundWork work) => _values[work] ?? 'auto';

  Map<BackgroundWork, String> get all => {
    for (final w in BackgroundWork.values) w: of(w),
  };

  void _read() {
    try {
      final v = jsonDecode(_file.readAsStringSync());
      if (v is! Map) return;
      _values = {
        if (v['preference'] case final String p) BackgroundWork.all: p,
        if (v['extraction'] case final String p) BackgroundWork.extraction: p,
      };
    } catch (_) {
      // None yet, or unreadable: automatic.
    }
  }

  /// Writes one after another: two quick choices never share a temporary
  /// file, and the file always ends with the last one.
  Future<void> _writing = Future.value();
  var _serial = 0;

  Future<void> set(BackgroundWork work, String preference) {
    if (of(work) == preference) return _writing;
    _values = {..._values, work: preference};
    notifyListeners();
    final text = jsonEncode({
      'preference': of(BackgroundWork.all),
      'extraction': of(BackgroundWork.extraction),
    });
    final serial = ++_serial;
    // A failed write does not stop the later ones.
    return _writing = _writing.catchError((_) {}).then((_) async {
      final temporary = File('${_file.path}.$serial.writing');
      await temporary.writeAsString(text, flush: true);
      await temporary.rename(_file.path);
    });
  }

  /// Leaving [directory]'s Space: its choices go with it, so a Space joined
  /// next starts from automatic instead of sending them on.
  static Future<void> forget(Directory directory) async {
    final store = _open.remove(directory.path);
    await store?._writing.catchError((_) {});
    final file = File('${directory.path}/owner-preference.json');
    if (file.existsSync()) await file.delete();
  }

  @visibleForTesting
  static void reset() => _open.clear();
}
