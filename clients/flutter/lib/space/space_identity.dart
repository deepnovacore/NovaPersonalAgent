import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../persona/user_name.dart';
import '../ui/pet_avatar.dart';
import 'space_storage.dart';

/// The preference [key] that belongs to [space]; the bare key without one
/// (legacy unit fixtures).
String spaceIdentityKey(String key, SpaceRecord? space) =>
    space == null ? key : '$key.space.${space.id}';

const _migratedKey = 'nova.identity.space_scoped.v1';
Future<void>? _migration;

/// Moves the name and portrait that were once shared by every Space into
/// [space], the first one opened after the update, once. Other Spaces start
/// without them. An experience Space is never the one: the old name and
/// portrait stay for the first personal Space. Never throws; a move that
/// fails is tried again next time.
Future<void> migrateIdentityToSpace(SpaceRecord? space) {
  if (space == null || space.personaId != null) return Future.value();
  return _migration ??= _migrate(space).then((done) {
    if (!done) _migration = null;
  });
}

@visibleForTesting
void debugResetIdentityMigration() => _migration = null;

Future<bool> _migrate(SpaceRecord space) async {
  try {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_migratedKey) == true) return true;
    final name = preferences.getString(userNamePreferenceKey);
    final nameKey = spaceIdentityKey(userNamePreferenceKey, space);
    if (name != null &&
        preferences.getString(nameKey) == null &&
        !await preferences.setString(nameKey, name)) {
      return false;
    }
    final avatarKey = spaceIdentityKey(petAvatarPreferenceKey, space);
    String? moved;
    if (preferences.getString(petAvatarPreferenceKey) case final raw?
        when preferences.getString(avatarKey) == null) {
      final value = await _intoSpace(raw, space, (path) => moved = path);
      if (!await preferences.setString(avatarKey, value)) return false;
    }
    await preferences.remove(userNamePreferenceKey);
    await preferences.remove(petAvatarPreferenceKey);
    if (moved case final old?) {
      try {
        await File(old).delete();
      } catch (_) {}
    }
    return await preferences.setBool(_migratedKey, true);
  } catch (_) {
    return false;
  }
}

/// [raw] with a custom portrait copied into [space]'s directory, so it
/// keeps that directory's protection; [moved] gets the old file to remove
/// once the new value is saved.
Future<String> _intoSpace(
  String raw,
  SpaceRecord space,
  void Function(String path) moved,
) async {
  final decoded = jsonDecode(raw);
  if (decoded is! Map || decoded['mode'] != 'custom') return raw;
  final path = decoded['path'];
  if (path is! String || !await File(path).exists()) return raw;
  final directory = await SpaceStorage.directory(space: space);
  final target = '${directory.path}/${path.split(Platform.pathSeparator).last}';
  if (target != path) {
    await File(path).copy(target);
    moved(path);
  }
  return jsonEncode({...decoded, 'path': target});
}
