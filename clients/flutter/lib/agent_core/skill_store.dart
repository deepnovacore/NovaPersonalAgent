import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';

import 'skills.dart';

/// Why a custom skill was not saved.
enum SkillProblem {
  emptyName,
  emptyBody,
  tooLong,
  tooMany,
  duplicate,
  noFrontmatter,
}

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

/// The user's own skills and which skills are switched off. Custom skills
/// are SKILL.md folders under the app's support directory, the same layout
/// as the desktop app; they carry instructions only and never offer tools.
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

  SkillCatalog get catalog =>
      SkillCatalog(custom: () => _custom, disabled: () => _disabled);

  Future<File> _stateFile() async => File('${(await _root()).path}/state.json');

  Future<void> load() => _serial(() async {
    final root = await _root();
    final skills = <Skill>[];
    if (await root.exists()) {
      final folders = await root
          .list()
          .where((e) => e is Directory)
          .cast<Directory>()
          .toList();
      folders.sort((a, b) => a.path.compareTo(b.path));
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
    var disabled = <String>{};
    try {
      final state = jsonDecode(await (await _stateFile()).readAsString());
      if (state is Map && state['disabled'] is List) {
        disabled = {...(state['disabled'] as List).whereType<String>()};
      }
    } catch (_) {}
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
      description: description.isEmpty
          ? (name.isEmpty ? id : name)
          : description,
      body: body,
      custom: true,
    );
  }

  /// Saves a new skill, or replaces [replacing] (its id) when editing.
  /// Throws [SkillRejected] without touching anything when it cannot.
  Future<Skill> save({
    required String name,
    required String description,
    required String body,
    String? replacing,
  }) => _serial(() async {
    name = name.trim();
    body = body.trim();
    final id = skillId(name);
    if (id.isEmpty) throw const SkillRejected(SkillProblem.emptyName);
    if (body.isEmpty) throw const SkillRejected(SkillProblem.emptyBody);
    if (utf8.encode(body).length > customSkillBodyLimit) {
      throw const SkillRejected(SkillProblem.tooLong);
    }
    final others = _custom.where((s) => s.id != replacing).toList();
    if (replacing == null && _custom.length >= customSkillLimit) {
      throw const SkillRejected(SkillProblem.tooMany);
    }
    if (builtInSkills.any((s) => s.id == id) ||
        id.startsWith('mcp-') ||
        others.any((s) => s.id == id)) {
      throw const SkillRejected(SkillProblem.duplicate);
    }
    final root = await _root();
    if (replacing != null && replacing != id) {
      final old = Directory('${root.path}/$replacing');
      if (await old.exists()) await old.delete(recursive: true);
    }
    final folder = Directory('${root.path}/$id');
    await folder.create(recursive: true);
    await File(
      '${folder.path}/SKILL.md',
    ).writeAsString(skillMarkdown(name, description.trim(), body));
    final skill = _skill(id, {'name': name, 'description': description}, body);
    _custom = List.unmodifiable(
      [...others, skill]..sort((a, b) => a.id.compareTo(b.id)),
    );
    notifyListeners();
    return skill;
  });

  /// Imports a SKILL.md (or any markdown with `name` frontmatter).
  Future<Skill> import(String markdown) async {
    final parsed = parseSkillMarkdown(markdown);
    if (parsed == null || (parsed.meta['name'] ?? '').trim().isEmpty) {
      throw const SkillRejected(SkillProblem.noFrontmatter);
    }
    return save(
      name: parsed.meta['name']!,
      description: parsed.meta['description'] ?? '',
      body: parsed.body,
    );
  }

  /// Deletes a custom skill and returns it, so the caller can offer undo
  /// by saving it again.
  Future<Skill?> remove(String id) => _serial(() async {
    final skill = _custom.where((s) => s.id == id).firstOrNull;
    if (skill == null) return null;
    final folder = Directory('${(await _root()).path}/$id');
    if (await folder.exists()) await folder.delete(recursive: true);
    _custom = List.unmodifiable(_custom.where((s) => s.id != id));
    notifyListeners();
    return skill;
  });

  Future<void> setEnabled(String id, bool enabled) => _serial(() async {
    final next = {..._disabled};
    enabled ? next.remove(id) : next.add(id);
    final file = await _stateFile();
    await file.parent.create(recursive: true);
    await file.writeAsString(jsonEncode({'disabled': next.toList()..sort()}));
    _disabled = Set.unmodifiable(next);
    notifyListeners();
  });

  Future<T> _serial<T>(Future<T> Function() action) {
    final run = _tail.then((_) => action());
    _tail = run.then((_) {}, onError: (_) {});
    return run;
  }
}
