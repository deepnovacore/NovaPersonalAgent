// Whether the avatar look is offered at all, and the one-time hint about it.
// Only a phone with a redeemed experience code, whose gateway lists at least
// one character, sees any of it; everyone else's call screen is unchanged.
import 'package:flutter/foundation.dart';

import '../voice_provider.dart';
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

typedef PreparedCall = ({
  VoiceProvider provider,
  AvatarCallSetup? avatar,
  String? fallback,
});

/// The provider a call starts with. With no [character] it is plain voice.
/// An avatar that cannot start never fails the call: the call goes ahead on
/// [voice] and [PreparedCall.fallback] says why.
Future<PreparedCall> prepareAvatarCall({
  required AvatarCharacter? character,
  required VoiceProvider Function() voice,
  required Future<AvatarCallSetup> Function(
    AvatarCharacter character,
    VoiceProvider inner,
  )
  start,
}) async {
  final inner = voice();
  if (character == null) {
    return (provider: inner, avatar: null, fallback: null);
  }
  try {
    final setup = await start(character, inner);
    return (provider: setup.provider, avatar: setup, fallback: null);
  } on AvatarServiceFailure catch (error) {
    return (provider: inner, avatar: null, fallback: error.code);
  } catch (_) {
    return (provider: inner, avatar: null, fallback: 'avatar_unavailable');
  }
}

/// Lease refusals that mean the experience code no longer counts.
const avatarAuthCodes = {
  'enrollment_inactive',
  'unauthorized',
  'invalid_token',
};

/// The notice for a call that fell back to voice.
({String title, String detail}) avatarFallbackCopy(String code, String lang) {
  String t(String zh, String en) => lang == 'zh' ? zh : en;
  final detail = t(
    '通话照常进行，稍后可再换回',
    'Your call continues; switch back any time',
  );
  return switch (code) {
    'avatar_busy' || 'avatar_capacity' => (
      title: t('数字人正忙，已切回语音', 'Avatar is busy, using voice'),
      detail: detail,
    ),
    final String code when avatarAuthCodes.contains(code) => (
      title: t('体验码已失效，已切回语音', 'Experience code expired, using voice'),
      detail: t('通话照常进行', 'Your call continues'),
    ),
    'avatar_quota' || 'avatar_quota_exceeded' => (
      title: t('数字人体验时长已用完，已切回语音', 'Avatar time is used up, using voice'),
      detail: detail,
    ),
    _ => (
      title: t('数字人暂不可用，已切回语音', 'Avatar unavailable, using voice'),
      detail: detail,
    ),
  };
}

/// Why an avatar call that was under way ended: unlike [avatarFallbackCopy],
/// nothing goes on as voice, so nothing says it does.
String avatarEndedReason(String code, String lang) {
  String t(String zh, String en) => lang == 'zh' ? zh : en;
  return switch (code) {
    'avatar_busy' || 'avatar_capacity' => t('数字人正忙', 'The avatar is busy'),
    final String code when avatarAuthCodes.contains(code) => t(
      '体验码已失效',
      'The experience code has expired',
    ),
    'avatar_quota' ||
    'avatar_quota_exceeded' => t('数字人体验时长已用完', 'Avatar time is used up'),
    _ => t('连接断开了，可以重新拨打', 'The connection dropped; you can call again'),
  };
}
