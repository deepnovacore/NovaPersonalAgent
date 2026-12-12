

import '../persona/persona.dart';
import '../ui/pet_avatar.dart';

/// The call loops of the preset [presetId], while the portrait shown is that
/// preset's own built-in one. A portrait the user picked keeps playing
/// alone. No preset (a persona written by hand) counts as NearSide's.
Future<CallClips?> callClipsFor({
  required String? presetId,
  required PetAvatarStore avatar,
}) async {
  PersonaPreset? preset;
  for (final candidate in publicPersonaPresets) {
    if (candidate.id == (presetId ?? 'nova')) preset = candidate;
  }
  final clips = preset?.callClips;
  if (preset == null || clips == null) return null;
  if (avatar.hasCustom && avatar.customFileExists) return null;
  return avatar.defaultAsset == preset.avatar ? clips : null;
}
