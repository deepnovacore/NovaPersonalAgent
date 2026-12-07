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

  Future<void> set(BackgroundWork work, String preference) async {
    if (of(work) == preference) return;
    _values = {..._values, work: preference};
    final temporary = File('${_file.path}.writing');
    await temporary.writeAsString(
      jsonEncode({
        'preference': of(BackgroundWork.all),
        'extraction': of(BackgroundWork.extraction),
      }),
      flush: true,
    );
    await temporary.rename(_file.path);
    notifyListeners();
  }

  @visibleForTesting
  static void reset() => _open.clear();
}
