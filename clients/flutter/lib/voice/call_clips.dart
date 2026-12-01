import 'dart:io';

import 'package:flutter/services.dart';

import '../persona/persona.dart';
import '../ui/pet_avatar.dart';

/// The call loops of the preset [presetId], while the portrait is still that
/// preset's own: Nova's built-in default, or the untouched copy another
/// preset installed. A portrait the user picked keeps playing alone. No
/// preset (a persona written by hand) still shows Nova's portrait unless one
/// was picked, so it is Nova's.
Future<CallClips?> callClipsFor({
  required String? presetId,
  required PetAvatarStore avatar,
  AssetBundle? bundle,
}) async {
    PersonaPreset? preset;
  for (final candidate in publicPersonaPresets) {
    if (candidate.id == (presetId ?? 'nova')) preset = candidate;
  }
  final clips = preset?.callClips;
  if (preset == null || clips == null) return null;
  if (preset.id == 'nova') return avatar.hasCustom ? null : clips;
  final path = avatar.customPath;
  if (path == null || !avatar.customFileExists) return null;
  try {
    // Installed byte for byte (animated portraits are not re-encoded), so
    // the same length means the preset's portrait is still the one shown.
    final asset = await (bundle ?? rootBundle).load(preset.avatar);
    return await File(path).length() == asset.lengthInBytes ? clips : null;
  } catch (_) {
    return null;
  }
}
