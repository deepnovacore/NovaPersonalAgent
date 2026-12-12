import 'dart:convert';
import 'dart:typed_data';

import '../context/profile_text.dart';
import 'persona.dart';

/// Port of the desktop's `parsePersonaFile`
/// (clients/desktop/src/renderer/persona-file.mjs).
const personaFileFormat = 'nova-persona';
const personaFileMaxBytes = 2200000;

/// A shared persona read as untrusted data.
typedef PersonaFile = ({String name, String style, Uint8List? avatar});

final _avatar = RegExp(
  r'^data:image/(?:png|jpeg|webp);base64,([A-Za-z0-9+/]+={0,2})$',
);

/// Unknown fields are dropped and limits enforced; the style is only ever
/// sent to a model as tone-only background. Throws `FormatException` with
/// `persona_file_too_large` or `persona_file_invalid`.
PersonaFile parsePersonaFile(List<int> bytes, String language) {
  if (bytes.length > personaFileMaxBytes) {
    throw const FormatException('persona_file_too_large');
  }
  Object? raw;
  try {
    raw = jsonDecode(utf8.decode(bytes));
  } catch (_) {
    throw const FormatException('persona_file_invalid');
  }
  if (raw is! Map ||
      raw['format'] != personaFileFormat ||
      raw['version'] != 1) {
    throw const FormatException('persona_file_invalid');
  }
  final name = raw['name'] is String ? (raw['name'] as String).trim() : '';
  // A name that looks like a secret would reach every chat and diary.
  if (!personaNameValid(name) ||
      name.contains('<!--') ||
      profileSafeText(name) != name) {
    throw const FormatException('persona_file_invalid');
  }
  final field = raw['style'];
  final key = language == 'zh' ? 'zh-CN' : 'en';
  final style = field is String
      ? field
      : field is Map
      ? field[key] ?? field['zh-CN'] ?? field['en'] ?? ''
      : '';
  if (style is! String ||
      style.length > personaStyleMax ||
      style.contains('<!--')) {
    throw const FormatException('persona_file_invalid');
  }
  // An avatar that is present but unusable makes the file unusable, rather
  // than silently importing without it.
  Uint8List? avatar;
  if (raw.containsKey('avatar')) {
    final match = raw['avatar'] is String
        ? _avatar.firstMatch(raw['avatar'] as String)
        : null;
    if (match == null) throw const FormatException('persona_file_invalid');
    try {
      avatar = base64Decode(match.group(1)!);
    } catch (_) {
      throw const FormatException('persona_file_invalid');
    }
  }
  return (
    name: assistantNameIn(name, ''),
    style: style.trim(),
    avatar: avatar,
  );
}
