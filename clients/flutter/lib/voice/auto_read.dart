import 'dart:async';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../ui/markdown_plain.dart';

/// Whether NearSide's chat replies are read aloud as soon as they finish. One
/// device-wide switch, off by default, set in voice settings.
class AutoRead {
  AutoRead._();
  static const prefsKey = 'nova.chat.autoRead.v1';

  /// Speech tag of an automatic reading, so only it is stopped by chat events.
  static const tag = 'auto-read';

  static final enabled = ValueNotifier<bool>(false);

  /// Left by the chat's old speaker key (gone 12-12): a reader who had
  /// muted it stays silent, so reading is switched off once instead.
  static const _oldMuteKey = 'nova.chat.autoRead.muted.v1';

  static Future<void>? _loading;

  /// A [set] has been made: whatever [load] read before it is stale.
  static bool _touched = false;

  /// Set once the first failed automatic reading was told to the user, so the
  /// notice shows at most once per app run.
  static bool failureNoticed = false;

  /// Reads the saved switch once; later calls reuse the first read. A [set]
  /// made before the read finishes wins over it.
  static Future<void> load() => _loading ??= () async {
    try {
      final prefs = await SharedPreferences.getInstance();
      if (prefs.getBool(_oldMuteKey) == true) {
        await prefs.setBool(prefsKey, false);
      }
      if (prefs.containsKey(_oldMuteKey)) await prefs.remove(_oldMuteKey);
      if (!_touched) enabled.value = prefs.getBool(prefsKey) ?? false;
    } catch (_) {}
  }();

  static Future<void> set(bool value) async {
    _touched = true;
    enabled.value = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(prefsKey, value);
    } catch (_) {}
  }

  @visibleForTesting
  static void reset() {
    _loading = null;
    _touched = false;
    failureNoticed = false;
    enabled.value = false;
  }

  /// What is worth saying out loud: markdown marks, code blocks and bare
  /// links are dropped, link text and list items are kept.
  static String spoken(String text) => markdownPlain(text);

  /// Splits [text] at sentence ends into pieces short enough to synthesize
  /// one at a time (a clip holds at most about 50 seconds). A '.' ends a
  /// sentence only before whitespace or the end, so numbers and addresses stay
  /// whole; an over-long sentence is cut by characters, never inside an emoji
  /// or other grapheme cluster.
  static List<String> pieces(String text, {int max = 160}) {
    final out = <String>[];
    var current = '';
    for (final m in _sentence.allMatches(text)) {
      var sentence = m.group(0)!.trim();
      if (sentence.isEmpty) continue;
      var chars = sentence.characters;
      while (chars.length > max) {
        if (current.isNotEmpty) {
          out.add(current);
          current = '';
        }
        out.add(chars.take(max).toString());
        chars = chars.skip(max);
      }
      sentence = chars.toString();
      if (current.isNotEmpty &&
          current.characters.length + 1 + chars.length > max) {
        out.add(current);
        current = '';
      }
      current = current.isEmpty ? sentence : '$current $sentence';
    }
    if (current.isNotEmpty) out.add(current);
    return out;
  }

  static final _sentence = RegExp(
    r'(?:[^。！？!?；;\n.]|\.(?!\s|$))+(?:[。！？!?；;\n]|\.(?=\s|$))*',
  );
}
