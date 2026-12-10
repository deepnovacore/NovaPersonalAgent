import 'dart:async';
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

/// One frontmatter value, written so both readers get back exactly [value]:
/// on one line, and wrapped in quotes when either end is a quote (this
/// parser strips a matching pair, the desktop one a quote at each end).
String _frontmatterValue(String value) {
  final line = skillLine(value);
  bool quote(String c) => c == '"' || c == "'";
  return line.isNotEmpty && (quote(line[0]) || quote(line[line.length - 1]))
      ? '"$line"'
      : line;
}

/// [text] as one line: line breaks of any kind become one space.
String skillLine(String text) =>
    text.replaceAll(RegExp(r'\s*[\r\n]+\s*'), ' ').trim();

String skillMarkdown(String name, String description, String body) =>
    '---\nname: ${_frontmatterValue(name)}\ndescription: ${_frontmatterValue(description)}\n---\n\n$body\n';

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

  static SkillStore get shared {
    final existing = _shared;
    if (existing != null) return existing;
    final store = SkillStore();
    unawaited(store.ready);
    return _shared = store;
  }

  static SkillStore? _shared;
  @visibleForTesting
  static set debugShared(SkillStore? value) => _shared = value;

  final Future<Directory> Function() _root;
  List<Skill> _custom = const [];
  Set<String> _disabled = const {};
  // Every skill folder id seen on disk, usable or not, so a new skill never
  // overwrites one that load did not keep.
  Set<String> _onDisk = const {};
  List<String> _hidden = const [];
  bool _quarantined = false;
  Future<void> _tail = Future.value();
  Future<void>? _loading;

  /// Valid skills beyond [customSkillLimit] that load left out of the list,
  /// still on disk; the Settings page can say how many.
  int get hiddenCount => _hidden.length;

  /// True when load found a state file it could not use and set it aside
  /// (`state.json.corrupt-<time>`): custom skills then start switched off.
  bool get stateQuarantined => _quarantined;

  List<Skill> get custom => _custom;
  Set<String> get disabled => _disabled;
  bool isEnabled(String id) => !_disabled.contains(id);
  bool get full => _custom.length >= customSkillLimit;

  /// Problem with saving [name] and [body] now, for the editor to show as
  /// the user types; null when it can be saved. [replacing] is the id being
  /// edited.
  SkillProblem? check(
    String name,
    String body, {
    String? replacing,
    String? asId,
  }) {
    final id = asId ?? _idFor(name, replacing);
    final problem = _problemWith(id, name, body);
    if (problem != null) return problem;
    if (id != replacing &&
        (_custom.any((s) => s.id == id) || _onDisk.contains(id))) {
      return SkillProblem.duplicate;
    }
    if (replacing == null && full) return SkillProblem.tooMany;
    return null;
  }

  /// The id a save of [name] lands in. Editing keeps the skill's own folder
  /// unless its name changed, so a body edit never renames anything.
  String _idFor(String name, String? replacing) {
    final current = replacing == null
        ? null
        : _custom.where((s) => s.id == replacing).firstOrNull;
    return current != null && current.name == name.trim()
        ? current.id
        : skillId(name);
  }

  /// The rules every custom skill meets, whether it is being saved or read
  /// back from disk: a usable id that is not reserved, a name and a body
  /// within their limits.
  static SkillProblem? _problemWith(String id, String name, String body) {
    if (id.isEmpty) return SkillProblem.emptyName;
    if (name.trim().length > skillNameLimit) return SkillProblem.nameTooLong;
    if (builtInSkills.any((s) => s.id == id) || id.startsWith('mcp-')) {
      return SkillProblem.duplicate;
    }
    if (body.trim().isEmpty) return SkillProblem.emptyBody;
    if (utf8.encode(body.trim()).length > customSkillBodyLimit) {
      return SkillProblem.tooLong;
    }
    return null;
  }

  SkillCatalog get catalog => SkillCatalog(
    custom: () => _custom,
    disabled: () => _disabled,
    isReady: () => _loaded,
    whenReady: () => ready,
  );

  Future<File> _stateFile() async => File('${(await _root()).path}/state.json');

  /// Writes [file] whole or not at all: a temp file beside it, then a
  /// rename, so a crash or a full disk never leaves half a file.
  static Future<void> _atomicWrite(File file, String text) async {
    final temp = File('${file.path}.tmp');
    await temp.writeAsString(text, flush: true);
    await temp.rename(file.path);
  }

  /// state.json is only a hint (which skills are off, and their order); the
  /// SKILL.md folders decide which skills exist.
  Future<void> _writeState(List<Skill> custom, Set<String> disabled) async {
    final file = await _stateFile();
    await file.parent.create(recursive: true);
    await _atomicWrite(
      file,
      jsonEncode({
        'disabled': disabled.toList()..sort(),
        'order': [for (final s in custom) s.id],
      }),
    );
  }

  /// Resolves once the skills are loaded; concurrent callers share one load.
  Future<void> get ready => _loaded
      ? Future.value()
      : (_loading ??= load().whenComplete(() => _loading = null));
  bool _loaded = false;
  bool get loaded => _loaded;

  Future<void> load() => _serial(_load);

  Future<void> _load() async {
    try {
      await _loadFromDisk();
    } catch (error) {
      // Not loaded: consumers keep failing closed (skills off, ordinary
      // tools still offered); the next ready retries.
      debugPrint('[NovaSkills] not loaded: ${error.runtimeType}');
    }
  }

  /// Reads the folders; deletes nothing but skills already deleted and set
  /// aside for undo.
  Future<void> _loadFromDisk() async {
    final root = await _root();
    var disabled = <String>{};
    var order = <String>[];
    var quarantined = false;
    final stateFile = File('${root.path}/state.json');
    final type = await FileSystemEntity.type(stateFile.path);
    if (type != FileSystemEntityType.notFound) {
      // A read failure is not a verdict on the content: it propagates, the
      // store stays not loaded and the next ready retries.
      final List<int>? bytes = type == FileSystemEntityType.file
          ? await stateFile.readAsBytes()
          : null;
      try {
        if (bytes == null) throw const FormatException();
        final state = jsonDecode(utf8.decode(bytes));
        if (state is! Map ||
            state['disabled'] is! List ||
            state['order'] is! List ||
            (state['disabled'] as List).any((e) => e is! String) ||
            (state['order'] as List).any((e) => e is! String)) {
          throw const FormatException();
        }
        disabled = {...(state['disabled'] as List).cast<String>()};
        order = [...(state['order'] as List).cast<String>()];
      } catch (error) {
        // An unusable state file is kept aside for repair and the app goes on
        // with defaults, so switching and saving work again. Built-in
        // switches reset to on in this rare case; custom skills start off.
        debugPrint('[NovaSkills] state unusable: ${error.runtimeType}');
        quarantined = true;
        try {
          await stateFile.rename(
            '${stateFile.path}.corrupt-${DateTime.now().millisecondsSinceEpoch}',
          );
        } catch (_) {}
      }
    }
    var skills = <Skill>[];
    final onDisk = <String>{};
    final hidden = <String>[];
    if (await root.exists()) {
      var invalid = 0;
      final entries = await root.list().toList();
      String nameOf(FileSystemEntity e) =>
          e.uri.pathSegments.where((s) => s.isNotEmpty).last;
      // An id the state still names is not free either: a skill that takes
      // it would inherit that place and switch.
      final taken = {for (final e in entries) nameOf(e), ...order, ...disabled};
      for (var folder in entries) {
        if (folder is! Directory) continue;
        var id = nameOf(folder);
        // A custom skill saved before a built-in took its id moves to a free
        // one, keeping its place and switch. Only a skill the order knows
        // takes the switch with it: the order never names a built-in, so a
        // switched-off built-in stays off.
        if (_idsTakenByBuiltIns.contains(id)) {
          final moved = await _freeIdOffBuiltIn(folder, id, taken);
          if (moved == null) {
            invalid++;
            continue;
          }
          final at = order.indexOf(id);
          final newOrder = [...order];
          final newDisabled = {...disabled};
          if (at >= 0) {
            newOrder[at] = moved;
            if (newDisabled.remove(id)) newDisabled.add(moved);
          }
          // The state first, then the folder: an interruption between them
          // leaves the old folder, which the next load moves to a fresh id
          // as an unknown skill, switched off, never handing the built-in
          // the custom skill's switch.
          try {
            if (at >= 0) {
              await _atomicWrite(stateFile, _stateJson(newDisabled, newOrder));
            }
            try {
              await folder.rename('${root.path}/$moved');
            } catch (_) {
              if (at >= 0) {
                await _atomicWrite(stateFile, _stateJson(disabled, order));
              }
              rethrow;
            }
          } catch (_) {
            invalid++;
            continue;
          }
          debugPrint('[NovaSkills] moved a custom skill off a built-in id');
          taken.add(moved);
          order = newOrder;
          disabled = newDisabled;
          folder = Directory('${root.path}/$moved');
          id = moved;
        }
        if (id.startsWith('.deleted-')) {
          // A deletion whose undo window passed with the app.
          try {
            await folder.delete(recursive: true);
          } catch (_) {}
          continue;
        }
        if (id.startsWith('.')) continue;
        // Taken even when its SKILL.md is unreadable: the editor says so up
        // front instead of a save failing on it.
        onDisk.add(id);
        try {
          final parsed = parseSkillMarkdown(
            await File('${folder.path}/SKILL.md').readAsString(),
          );
          if (parsed == null || parsed.body.isEmpty) continue;
          // The folder name is the id; hand-copied folders meet the same
          // rules as saved ones.
          final name = (parsed.meta['name'] ?? '').trim();
          if (skillId(id) != id ||
              _problemWith(id, name.isEmpty ? id : name, parsed.body) != null) {
            invalid++;
            continue;
          }
          skills.add(_skill(id, parsed.meta, parsed.body));
        } catch (_) {
          // A folder without a readable SKILL.md is not a skill.
        }
      }
      if (invalid > 0) {
        debugPrint('[NovaSkills] skipped $invalid invalid skill folders');
      }
    }
    // Known ones in the order they were added; others last. Names in the
    // order without a folder are dropped.
    int rank(Skill s) {
      final i = order.indexOf(s.id);
      return i < 0 ? order.length : i;
    }

    skills.sort((a, b) {
      final r = rank(a).compareTo(rank(b));
      return r != 0 ? r : a.id.compareTo(b.id);
    });
    if (skills.length > customSkillLimit) {
      hidden.addAll(skills.skip(customSkillLimit).map((s) => s.id));
      debugPrint('[NovaSkills] ${hidden.length} skills over the limit hidden');
      skills = skills.sublist(0, customSkillLimit);
    }
    // A skill the state does not know (copied in, left over from an
    // interrupted change, or the state was lost) starts switched off.
    for (final skill in skills) {
      if (!order.contains(skill.id)) disabled.add(skill.id);
    }
    _custom = List.unmodifiable(skills);
    _disabled = Set.unmodifiable(disabled);
    _onDisk = onDisk;
    _hidden = hidden;
    _quarantined = quarantined;
    _loaded = true;
    notifyListeners();
  }

  /// Built-in ids that custom skills could be saved under before: photos,
  /// device and phone became built-in skills later. Others were always
  /// reserved, so a folder under one was copied in by hand and is skipped.
  static const _idsTakenByBuiltIns = {'photos', 'device', 'phone'};

  static String _stateJson(Set<String> disabled, List<String> order) =>
      jsonEncode({'disabled': disabled.toList()..sort(), 'order': order});

  /// The first free `<id>-custom`, `<id>-custom-2`, … for [folder], whose
  /// id [id] is now a built-in's, when it holds a skill that would be valid
  /// there; null when it does not.
  static Future<String?> _freeIdOffBuiltIn(
    Directory folder,
    String id,
    Set<String> taken,
  ) async {
    try {
      final parsed = parseSkillMarkdown(
        await File('${folder.path}/SKILL.md').readAsString(),
      );
      if (parsed == null || parsed.body.isEmpty) return null;
      final name = (parsed.meta['name'] ?? '').trim();
      // Only the id changes between candidates, and none of them is empty
      // or reserved, so one check decides for all.
      final first = '$id-custom';
      if (_problemWith(first, name.isEmpty ? first : name, parsed.body) !=
          null) {
        return null;
      }
      bool free(String c) =>
          !taken.contains(c) && !taken.contains('.deleted-$c');
      var candidate = first;
      for (var n = 2; !free(candidate); n++) {
        candidate = '$id-custom-$n';
      }
      return candidate;
    } catch (_) {
      return null;
    }
  }

  static Skill _skill(String id, Map<String, String> meta, String body) {
    final name = (meta['name'] ?? '').trim();
    final description = (meta['description'] ?? '').trim();
    return Skill(
      id: id,
      name: name.isEmpty ? id : name,
      description: _clipLine(
        description.isEmpty ? skillLine(firstSentence(body)) : description,
      ),
      body: body,
      custom: true,
    );
  }

  /// Saves a new skill at the end, or [replacing] (its id) in place when
  /// editing, or at [at] when restoring a deleted one, under its old folder
  /// id [asId] and switch [enabled]. A new skill starts on. An empty one line is
  /// filled from the first sentence. Throws [SkillRejected] without touching
  /// anything when it cannot.
  ///
  /// Order: the new folder first, then the state, then the old folder last.
  /// An interruption leaves at worst a duplicate that the next load shows
  /// switched off.
  Future<Skill> save({
    required String name,
    required String description,
    required String body,
    String? replacing,
    int? at,
    String? asId,
    bool? enabled,
  }) => _serial(() async {
    if (!_loaded) await _load();
    if (!_loaded) throw StateError('skills_not_loaded');
    final problem = check(name, body, replacing: replacing, asId: asId);
    if (problem != null) throw SkillRejected(problem);
    final id = asId ?? _idFor(name, replacing);
    name = skillLine(name);
    body = body.trim();
    description = skillLine(description);
    if (description.isEmpty) description = skillLine(firstSentence(body));
    description = _clipLine(description);
    final root = await _root();
    final folder = Directory('${root.path}/$id');
    final file = File('${folder.path}/SKILL.md');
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
    final renaming = replacing != null && replacing != id;
    final disabled = {..._disabled};
    if (renaming && disabled.remove(replacing)) disabled.add(id);
    if (enabled != null || replacing == null) {
      if (enabled ?? true) {
        disabled.remove(id);
      } else {
        disabled.add(id);
      }
    }
    final existed = await folder.exists();
    final previous = await file.exists() ? await file.readAsString() : null;
    // Never onto a skill the list does not hold (invalid or hidden one).
    if (id != replacing && previous != null) {
      throw SkillRejected(SkillProblem.duplicate);
    }
    // Undoing a delete: the folder set aside comes back whole, in one
    // rename (links and all), before SKILL.md is written over it.
    final trash = Directory(_trashPath(root, id));
    final restored = asId != null && !existed && await trash.exists();
    try {
      if (restored) await trash.rename(folder.path);
      await folder.create(recursive: true);
      await _atomicWrite(file, skillMarkdown(name, description, body));
      // A hand-copied skill may carry more than SKILL.md; the rename takes
      // all of it, and the old folder goes only after the state commits.
      if (renaming) {
        await _copyCompanions(Directory('${root.path}/$replacing'), folder);
      }
      await _writeState(list, disabled);
    } catch (_) {
      try {
        if (restored) {
          // Set aside again as it was, so a later load clears it.
          await folder.rename(trash.path);
        } else if (previous != null) {
          await _atomicWrite(file, previous);
        } else {
          if (!existed) {
            await folder.delete(recursive: true);
          } else {
            await file.delete();
          }
        }
      } catch (_) {}
      rethrow;
    }
    _custom = List.unmodifiable(list);
    _disabled = Set.unmodifiable(disabled);
    _onDisk = {..._onDisk, id};
    if (renaming) {
      try {
        await Directory('${root.path}/$replacing').delete(recursive: true);
        _onDisk = {..._onDisk}..remove(replacing);
      } catch (_) {
        // Left behind: the next load shows it switched off.
      }
    }
    notifyListeners();
    return skill;
  });

  static String _trashPath(Directory root, String id) =>
      '${root.path}/.deleted-$id';

  static Future<void> _copyCompanions(Directory from, Directory to) async {
    if (!await from.exists()) return;
    await for (final entry in from.list(recursive: true, followLinks: false)) {
      final rel = entry.path.substring(from.path.length + 1);
      if (rel == 'SKILL.md') continue;
      if (entry is Directory) {
        await Directory('${to.path}/$rel').create(recursive: true);
      } else if (entry is File) {
        await Directory('${to.path}/$rel').parent.create(recursive: true);
        await entry.copy('${to.path}/$rel');
      }
    }
  }

  /// Deletes a custom skill and returns it with its place and switch, so the
  /// caller can undo with `save(..., at: index, enabled: enabled)`. Its id
  /// leaves the switched-off set: a later skill of the same name starts on.
  /// The state is committed first and the folder removed after, so a
  /// failure of the first changes nothing.
  Future<(Skill, int, bool)?> remove(String id) => _serial(() async {
    if (!_loaded) await _load();
    if (!_loaded) throw StateError('skills_not_loaded');
    final index = _custom.indexWhere((s) => s.id == id);
    if (index < 0) return null;
    final skill = _custom[index];
    final root = await _root();
    final list = [..._custom]..removeAt(index);
    final enabled = !_disabled.contains(id);
    final disabled = {..._disabled}..remove(id);
    await _writeState(list, disabled);
    _custom = List.unmodifiable(list);
    _disabled = Set.unmodifiable(disabled);
    try {
      // Set aside, not deleted: undo brings back what the folder held
      // beside SKILL.md (references, scripts). Hidden folders are never
      // listed; the next load clears it away.
      final trash = Directory(_trashPath(root, id));
      if (await trash.exists()) await trash.delete(recursive: true);
      await Directory('${root.path}/$id').rename(trash.path);
      _onDisk = {..._onDisk}..remove(id);
    } catch (error) {
      // Stays in _onDisk so nothing is saved over it; the next load shows
      // it switched off.
      debugPrint('[NovaSkills] folder not removed: ${error.runtimeType}');
    }
    notifyListeners();
    return (skill, index, enabled);
  });

  Future<void> setEnabled(String id, bool enabled) => _serial(() async {
    if (!_loaded) await _load();
    if (!_loaded) return;
    final before = _disabled;
    _disabled = Set.unmodifiable(
      enabled ? ({..._disabled}..remove(id)) : {..._disabled, id},
    );
    // The switch answers at once; the file follows. If it cannot be
    // written the switch goes back, so it never shows a state that a
    // restart would undo.
    notifyListeners();
    try {
      await _writeState(_custom, _disabled);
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
