import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'skills.dart';

/// Why a custom skill was not saved.
enum SkillProblem {
  emptyName,
  nameTooLong,
  emptyBody,
  tooLong,
  tooMany,
  duplicate,
}

/// Longest name a skill takes: short enough for a catalog line and a
/// folder name on any phone's file system.
const skillNameLimit = 40;

/// Longest one line a skill keeps; it goes into every main-chat prompt.
const skillDescriptionLimit = 120;

String _clipLine(String text) => text.length <= skillDescriptionLimit
    ? text
    : '${text.substring(0, skillDescriptionLimit - 1)}…';

class SkillRejected implements Exception {
  const SkillRejected(this.problem);
  final SkillProblem problem;
  @override
  String toString() => 'SkillRejected(${problem.name})';
}

/// `---` frontmatter of a SKILL.md, read the way the desktop app reads it:
/// one `key: value` per line, one pair of surrounding quotes stripped.
({Map<String, String> meta, String body})? parseSkillMarkdown(String text) {
  final match = RegExp(
    r'^﻿?---\r?\n([\s\S]*?)\r?\n---[ \t]*(?:\r?\n|$)',
  ).firstMatch(text);
  if (match == null) return null;
  final meta = <String, String>{};
  for (final line in match.group(1)!.split(RegExp(r'\r?\n'))) {
    final colon = line.indexOf(':');
    if (colon <= 0) continue;
    var value = line.substring(colon + 1).trim();
    if (value.length >= 2 &&
        (value[0] == '"' || value[0] == "'") &&
        value[value.length - 1] == value[0]) {
      value = value.substring(1, value.length - 1);
    }
    meta[line.substring(0, colon).trim()] = value;
  }
  return (meta: meta, body: text.substring(match.end).trim());
}

String skillMarkdown(String name, String description, String body) =>
    '---\nname: ${name.replaceAll('\n', ' ')}\ndescription: ${description.replaceAll('\n', ' ')}\n---\n\n$body\n';

/// The id a skill named [name] is listed and loaded under.
String skillId(String name) => name
    .trim()
    .toLowerCase()
    .replaceAll(RegExp(r'[^\p{L}\p{N}]+', unicode: true), '-')
    .replaceAll(RegExp(r'^-+|-+$'), '');

/// The first sentence of [body], for a skill saved without its one line.
String firstSentence(String body) {
  // Headings name a section, not what the skill does; skip them.
  final text = body
      .split('\n')
      .where((l) => !l.trimLeft().startsWith('#'))
      .map((l) => l.replaceFirst(RegExp(r'^\s*([-*]|\d+[.)])\s*'), '').trim())
      .firstWhere((l) => l.isNotEmpty, orElse: () => '');
  final end = RegExp(r'[。！？!?；;：:]|\.(\s|$)').firstMatch(text);
  final sentence = end == null ? text : text.substring(0, end.start);
  return sentence.length <= 60 ? sentence : '${sentence.substring(0, 59)}…';
}

/// Relative file paths an imported text mentions (scripts, resources).
/// Only the text is imported, so the editor says these are left behind.
List<String> referencedFiles(String body) => {
  for (final m in RegExp(
    r'(?<![\w/:.@-])(?:\.{1,2}/)?[A-Za-z0-9_-]+(?:/[A-Za-z0-9_.-]+)+\.[A-Za-z0-9]{1,6}\b',
  ).allMatches(body))
    m.group(0)!,
}.toList();

/// What the editor opens with after a file is picked: frontmatter name and
/// description when it has them, else the file name and nothing (the one
/// line is filled in on save). Null when the file is not text.
({String name, String description, String body, List<String> files})?
skillDraft(List<int> bytes, String fileName) {
  final String text;
  try {
    text = utf8.decode(bytes);
  } on FormatException {
    return null;
  }
  if (text.contains('\u0000')) return null;
  final parsed = parseSkillMarkdown(text);
  final body = (parsed?.body ?? text).trim();
  if (body.isEmpty) return null;
  var name = (parsed?.meta['name'] ?? '').trim();
  if (name.isEmpty) {
    final stem = fileName.replaceFirst(
      RegExp(r'\.(md|markdown|txt)$', caseSensitive: false),
      '',
    );
    name = stem.toUpperCase() == 'SKILL' ? '' : stem;
  }
  return (
    name: name,
    description: (parsed?.meta['description'] ?? '').trim(),
    body: body,
    files: referencedFiles(body),
  );
}

/// The user's own skills and which skills are switched off. Custom skills
/// are SKILL.md folders under the app's support directory, the same layout
/// as the desktop app; they carry instructions only and never offer tools.
/// They keep the order they were added in.
class SkillStore extends ChangeNotifier {
  SkillStore({Future<Directory> Function()? root})
    : _root =
          root ??
          (() async => Directory(
            '${(await getApplicationSupportDirectory()).path}/skills',
          ));

  static SkillStore get shared => _shared ??= SkillStore()..load();
  static SkillStore? _shared;
  @visibleForTesting
  static set debugShared(SkillStore? value) => _shared = value;

  final Future<Directory> Function() _root;
  List<Skill> _custom = const [];
  Set<String> _disabled = const {};
  Future<void> _tail = Future.value();

  List<Skill> get custom => _custom;
  Set<String> get disabled => _disabled;
  bool isEnabled(String id) => !_disabled.contains(id);
  bool get full => _custom.length >= customSkillLimit;

  /// Problem with saving [name] and [body] now, for the editor to show as
  /// the user types; null when it can be saved. [replacing] is the id being
  /// edited.
  SkillProblem? check(String name, String body, {String? replacing}) {
    final id = skillId(name);
    if (id.isEmpty) return SkillProblem.emptyName;
    if (name.trim().length > skillNameLimit) return SkillProblem.nameTooLong;
    if (builtInSkills.any((s) => s.id == id) ||
        id.startsWith('mcp-') ||
        _custom.any((s) => s.id == id && s.id != replacing)) {
      return SkillProblem.duplicate;
    }
    if (body.trim().isEmpty) return SkillProblem.emptyBody;
    if (utf8.encode(body.trim()).length > customSkillBodyLimit) {
      return SkillProblem.tooLong;
    }
    if (replacing == null && full) return SkillProblem.tooMany;
    return null;
  }

  SkillCatalog get catalog =>
      SkillCatalog(custom: () => _custom, disabled: () => _disabled);

  Future<File> _stateFile() async => File('${(await _root()).path}/state.json');

  Future<void> _writeState() async {
    final file = await _stateFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(
      jsonEncode({
        'disabled': _disabled.toList()..sort(),
        'order': [for (final s in _custom) s.id],
      }),
    );
  }

  Future<void> load() => _serial(() async {
    final root = await _root();
    var disabled = <String>{};
    var order = <String>[];
    try {
      final state = jsonDecode(await (await _stateFile()).readAsString());
      if (state is Map) {
        if (state['disabled'] is List) {
          disabled = {...(state['disabled'] as List).whereType<String>()};
        }
        if (state['order'] is List) {
          order = [...(state['order'] as List).whereType<String>()];
        }
      }
    } catch (_) {}
    final skills = <Skill>[];
    if (await root.exists()) {
      final folders = await root
          .list()
          .where((e) => e is Directory)
          .cast<Directory>()
          .toList();
      for (final folder in folders) {
        final id = folder.uri.pathSegments.where((s) => s.isNotEmpty).last;
        if (id.startsWith('.')) continue;
        try {
          final parsed = parseSkillMarkdown(
            await File('${folder.path}/SKILL.md').readAsString(),
          );
          if (parsed == null || parsed.body.isEmpty) continue;
          skills.add(_skill(id, parsed.meta, parsed.body));
        } catch (_) {
          // A folder without a readable SKILL.md is not a skill.
        }
      }
    }
    // Known ones in the order they were added; ones copied in by hand last.
    int rank(Skill s) {
      final i = order.indexOf(s.id);
      return i < 0 ? order.length : i;
    }

    skills.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.id.compareTo(b.id);
    });
    _custom = List.unmodifiable(skills);
    _disabled = Set.unmodifiable(disabled);
    notifyListeners();
  });

  static Skill _skill(String id, Map<String, String> meta, String body) {
    final name = (meta['name'] ?? '').trim();
    final description = (meta['description'] ?? '').trim();
    return Skill(
      id: id,
      name: name.isEmpty ? id : name,
      description: _clipLine(
        description.isEmpty ? firstSentence(body) : description,
      ),
      body: body,
      custom: true,
    );
  }

  /// Saves a new skill at the end, or [replacing] (its id) in place when
  /// editing, or at [at] when restoring a deleted one. An empty one line is
  /// filled from the first sentence. Throws [SkillRejected] without touching
  /// anything when it cannot.
  Future<Skill> save({
    required String name,
    required String description,
    required String body,
    String? replacing,
    int? at,
  }) => _serial(() async {
    final problem = check(name, body, replacing: replacing);
    if (problem != null) throw SkillRejected(problem);
    name = name.trim();
    body = body.trim();
    description = description.trim().replaceAll('\n', ' ');
    if (description.isEmpty) description = firstSentence(body);
    description = _clipLine(description);
    final id = skillId(name);
    final root = await _root();
    final folder = Directory('${root.path}/$id');
    await folder.create(recursive: true);
    await File(
      '${folder.path}/SKILL.md',
    ).writeAsString(skillMarkdown(name, description, body));
    // Only once the new copy is written does a renamed one lose its old
    // folder, so a failed write never loses the instructions.
    if (replacing != null && replacing != id) {
      final old = Directory('${root.path}/$replacing');
      if (await old.exists()) await old.delete(recursive: true);
    }
    final skill = _skill(id, {'name': name, 'description': description}, body);
    final list = [..._custom];
    final index = replacing == null
        ? -1
        : list.indexWhere((s) => s.id == replacing);
    if (index >= 0) {
      list[index] = skill;
    } else {
      list.insert((at ?? list.length).clamp(0, list.length), skill);
    }
    _custom = List.unmodifiable(list);
    if (replacing != null && replacing != id && _disabled.contains(replacing)) {
      _disabled = Set.unmodifiable(
        {..._disabled}
          ..remove(replacing)
          ..add(id),
      );
    }
    await _writeState();
    notifyListeners();
    return skill;
  });

  /// Deletes a custom skill and returns it with its place, so the caller
  /// can undo with `save(..., at: index)`. Its switch state is kept.
  Future<(Skill, int)?> remove(String id) => _serial(() async {
    final index = _custom.indexWhere((s) => s.id == id);
    if (index < 0) return null;
    final skill = _custom[index];
    final folder = Directory('${(await _root()).path}/$id');
    if (await folder.exists()) await folder.delete(recursive: true);
    _custom = List.unmodifiable([..._custom]..removeAt(index));
    await _writeState();
    notifyListeners();
    return (skill, index);
  });

  Future<void> setEnabled(String id, bool enabled) => _serial(() async {
    final before = _disabled;
    _disabled = Set.unmodifiable(
      enabled ? ({..._disabled}..remove(id)) : {..._disabled, id},
    );
    // The switch answers at once; the file follows. If it cannot be
    // written the switch goes back, so it never shows a state that a
    // restart would undo.
    notifyListeners();
    try {
      await _writeState();
    } catch (error) {
      debugPrint('[NovaSkills] switch not saved: ${error.runtimeType}');
      _disabled = before;
      notifyListeners();
    }
  });

  Future<T> _serial<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }
}
