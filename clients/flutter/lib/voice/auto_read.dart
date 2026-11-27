import 'dart:async';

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
  static Future<void>? _loading;

  /// Reads the saved switch once; later calls reuse the first read.
  static Future<void> load() => _loading ??= () async {
    try {
      final prefs = await SharedPreferences.getInstance();
      enabled.value = prefs.getBool(prefsKey) ?? false;
    } catch (_) {}
  }();

  static Future<void> set(bool value) async {
    enabled.value = value;
    try {
      await (await SharedPreferences.getInstance()).setBool(prefsKey, value);
    } catch (_) {}
  }

  @visibleForTesting
  static void reset() {
    _loading = null;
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
  /// one at a time (a clip holds at most about 50 seconds).
  static List<String> pieces(String text, {int max = 160}) {
    final out = <String>[];
    var current = '';
    for (final m in RegExp(r'[^。！？!?；;\n]+[。！？!?；;\n]*').allMatches(text)) {
      var sentence = m.group(0)!.trim();
      if (sentence.isEmpty) continue;
      while (sentence.length > max) {
        if (current.isNotEmpty) {
          out.add(current);
          current = '';
        }
        out.add(sentence.substring(0, max));
        sentence = sentence.substring(max);
      }
      if (current.isNotEmpty && current.length + 1 + sentence.length > max) {
        out.add(current);
        current = '';
      }
      current = current.isEmpty ? sentence : '$current $sentence';
    }
    if (current.isNotEmpty) out.add(current);
    return out;
  }
}
