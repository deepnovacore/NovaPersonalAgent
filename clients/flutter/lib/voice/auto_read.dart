import 'dart:async';

import 'package:characters/characters.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether Nova's chat replies are read aloud as soon as they finish. One
/// device-wide switch, off by default, set in voice settings.
class AutoRead {
  AutoRead._();
  static const prefsKey = 'nova.chat.autoRead.v1';

  /// Speech tag of an automatic reading, so only it is stopped by chat events.
  static const tag = 'auto-read';

  static final enabled = ValueNotifier<bool>(false);

  /// Silenced from the speaker key on the main chat, without turning the
  /// setting off: replies are not read until it is lifted. Kept across runs.
  static final muted = ValueNotifier<bool>(false);
  static const mutedPrefsKey = 'nova.chat.autoRead.muted.v1';
  static bool _mutedTouched = false;

  /// Replies are read aloud now: switched on and not silenced.
  static bool get reading => enabled.value && !muted.value;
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
      if (!_touched) enabled.value = prefs.getBool(prefsKey) ?? false;
      if (!_mutedTouched) muted.value = prefs.getBool(mutedPrefsKey) ?? false;
    } catch (_) {}
  }();

  static Future<void> set(bool value) async {
    _touched = true;
    enabled.value = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(prefsKey, value);
    } catch (_) {}
  }

  static Future<void> setMuted(bool value) async {
    _mutedTouched = true;
    muted.value = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(
        mutedPrefsKey,
        value,
      );
    } catch (_) {}
  }

  @visibleForTesting
  static void reset() {
    _loading = null;
    _touched = false;
    _mutedTouched = false;
    muted.value = false;
    failureNoticed = false;
    enabled.value = false;
  }

  /// What is worth saying out loud: markdown marks, code blocks and bare
  /// links are dropped, link text and list items are kept.
  static String spoken(String text) {
    var s = text.replaceAll(RegExp(r'```[\s\S]*?```'), ' ');
    s = s.replaceAllMapped(
      RegExp(r'!?\[([^\]]*)\]\([^)]*\)'),
      (m) => m.group(1)!,
    );
    s = s.replaceAll(RegExp(r'https?://\S+'), '');
    s = s.replaceAllMapped(RegExp(r'`([^`]*)`'), (m) => m.group(1)!);
    s = s.replaceAll(
      RegExp(r'^\s{0,3}(#{1,6}|>|[-*+]|\d+[.)])\s+', multiLine: true),
      '',
    );
    s = s.replaceAll(RegExp(r'(\*\*|__|\*|~~)'), '');
    s = s.replaceAll(RegExp(r'^\s*\|?[-:| ]{3,}\|?\s*$', multiLine: true), '');
    s = s.replaceAll('|', ' ');
    return s
        .replaceAll(RegExp(r'[ \t]+'), ' ')
        .replaceAll(RegExp(r'\n{3,}'), '\n\n')
        .trim();
  }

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
