// Whether the avatar look is offered at all, and the one-time hint about it.
// Only a phone with a redeemed experience code, whose gateway lists at least
// one character, sees any of it; everyone else's call screen is unchanged.
import 'package:flutter/foundation.dart';

import 'avatar_service.dart';

class AvatarAvailability extends ChangeNotifier {
  AvatarAvailability({required this.enrolled, required this.fetch});

  final Future<bool> Function() enrolled;
  final Future<List<AvatarCharacter>> Function() fetch;

  List<AvatarCharacter> _characters = const [];
  int _generation = 0;
  bool _disposed = false;

  List<AvatarCharacter> get characters => _characters;
  bool get available => _characters.isNotEmpty;

  AvatarCharacter? byId(String? id) {
    for (final character in _characters) {
      if (character.id == id) return character;
    }
    return null;
  }

  /// Reads enrolment and the manifest again. Any failure hides the entry.
  Future<void> refresh() async {
    final generation = ++_generation;
    List<AvatarCharacter> next;
    try {
      next = await enrolled() ? await fetch() : const [];
    } catch (_) {
      next = const [];
    }
    if (_disposed || generation != _generation) return;
    if (listEquals(
      next.map((c) => c.id).toList(),
      _characters.map((c) => c.id).toList(),
    )) {
      _characters = next;
      return;
    }
    _characters = List.unmodifiable(next);
    notifyListeners();
  }

  /// The gateway no longer honours this phone: hide the entry at once.
  void clear() {
    ++_generation;
    if (_characters.isEmpty) return;
    _characters = const [];
    notifyListeners();
  }

  @override
  void dispose() {
    _disposed = true;
    super.dispose();
  }
}

/// The one-time hint: shown once the look is available and never again after
/// it was shown or the look button was used.
class AvatarHint {
  AvatarHint({required this.seen, required this.save});

  bool seen;
  final Future<void> Function() save;

  bool pending(bool available) => available && !seen;

  Future<void> markSeen() async {
    if (seen) return;
    seen = true;
    try {
      await save();
    } catch (_) {
      // At worst the hint shows once more on another launch.
    }
  }
}

/// Refusals that mean the experience code no longer counts.
const avatarAuthCodes = {
  'enrollment_inactive',
  'unauthorized',
  'invalid_token',
};

/// What a refused TRTC request means, for a dial that falls back to voice and
/// for a call under way that ends alike. The HTTP status decides, not the
/// body: a 401 says the code is gone even when it carries no `detail` (so the
/// look is hidden), while a 403 means only this identity may not use the
/// avatar (the code still counts), so it is never told as an expired code and
/// the look stays on offer, whatever `detail` it carries.
String rtcFailureReason(String code, int? status) => switch (status) {
  401 => avatarAuthCodes.contains(code) ? code : 'unauthorized',
  403 => 'avatar_unavailable',
  _ => code,
};

/// The notice for a call that fell back to voice: what happened in plain
/// words, and how to get video back where there is a way.
({String title, String detail}) avatarFallbackCopy(String code, String lang) {
  String t(String zh, String en) => lang == 'zh' ? zh : en;
  final later = t(
    '过一会儿点右上角的形象，就能换回视频',
    'Tap the look at the top right in a while to switch back to video',
  );
  return switch (code) {
    'avatar_busy' || 'avatar_capacity' => (
      title: t('视频通话有人在用，先语音聊着', 'Video is in use, so this call is voice'),
      detail: later,
    ),
    final String code when avatarAuthCodes.contains(code) => (
      title: t('体验码过期了，先语音聊着', 'Your code has expired, so this call is voice'),
      detail: t('换个新的体验码就能继续视频', 'Redeem a new code to use video again'),
    ),
    'avatar_quota' || 'avatar_quota_exceeded' => (
      title: t('视频时长用完了，先语音聊着', 'Video time is used up, so this call is voice'),
      detail: t('语音通话不受影响', 'Voice calls are not affected'),
    ),
    _ => (
      title: t('视频没连上，先语音聊着', 'Video didn’t connect, so this call is voice'),
      detail: later,
    ),
  };
}

/// Why an avatar call that was under way ended: unlike [avatarFallbackCopy],
/// nothing goes on as voice, so nothing says it does.
String avatarEndedReason(String code, String lang) {
  String t(String zh, String en) => lang == 'zh' ? zh : en;
  return switch (code) {
    'avatar_busy' || 'avatar_capacity' => t('视频通话有人在用', 'Video is in use'),
    final String code when avatarAuthCodes.contains(code) => t(
      '体验码过期了',
      'Your code has expired',
    ),
    'avatar_quota' ||
    'avatar_quota_exceeded' => t('视频时长用完了', 'Video time is used up'),
    _ => t('连接断开了，可以重新拨打', 'The connection dropped; you can call again'),
  };
}
