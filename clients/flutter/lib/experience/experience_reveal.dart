import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Whether this phone shows the way to redeem an experience code.
///
/// The way in is hidden until someone holds 「接一个模型」 or Settings'
/// 「模型」 heading for [LongHold.duration]; from then on it shows on this
/// phone for good. A redeemed code shows its own row whatever this says.
abstract final class ExperienceReveal {
  static const _key = 'experience_revealed';
  static final revealed = ValueNotifier<bool>(false);
  static Future<void>? _loading;

  /// Reads the saved answer once; later calls wait on the same read.
  static Future<void> load() => _loading ??= () async {
    try {
      final saved = (await SharedPreferences.getInstance()).getBool(_key);
      if (saved == true) revealed.value = true;
    } catch (_) {}
  }();

  static Future<void> reveal() async {
    revealed.value = true;
    try {
      await (await SharedPreferences.getInstance()).setBool(_key, true);
    } catch (_) {}
  }

  @visibleForTesting
  static void reset({bool value = false}) {
    revealed.value = value;
    _loading = null;
  }
}
