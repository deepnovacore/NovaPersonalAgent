/// Presentation-layer safety net: removes roleplay stage directions such as
/// 「（笑了笑，轻轻晃了晃手里的虚拟水杯）」 that a model wrote despite the prompt.
///
/// Removed: a parenthetical (full-width or ASCII) that is a whole line, and
/// parentheticals that open a line and are followed by text. Never touched:
/// inline parentheses inside a sentence (「周五（11/29）」), list markers
/// (「(1) 第一步」), and anything inside a fenced code block.
String stripStageDirections(String text) {
  if (!text.contains('（') && !text.contains('(')) return text;
  final lines = text.split('\n');
  final out = <String>[];
  var fenced = false;
  var changed = false;
  for (final line in lines) {
    if (line.trimLeft().startsWith('```') ||
        line.trimLeft().startsWith('~~~')) {
      fenced = !fenced;
      out.add(line);
      continue;
    }
    if (fenced) {
      out.add(line);
      continue;
    }
    final stripped = _stripLine(line);
    if (stripped == null) {
      changed = true; // the whole line was a stage direction
    } else {
      if (stripped != line) changed = true;
      out.add(stripped);
    }
  }
  if (!changed) return text;
  // Dropping a line must not leave a gap of blank lines behind.
  return out.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

/// [line] without leading stage directions, or null when nothing else is left.
String? _stripLine(String line) {
  var rest = line.trimLeft();
  var removed = false;
  while (true) {
    final match = _leading.matchAsPrefix(rest);
    if (match == null) break;
    final inner = match.group(1) ?? match.group(2) ?? '';
    final after = rest.substring(match.end);
    final whole = after.trim().isEmpty;
    if (!_looksLikeDirection(inner, whole: whole)) break;
    rest = after.trimLeft();
    removed = true;
  }
  if (!removed) return line;
  return rest.isEmpty ? null : rest;
}

// A parenthetical with no nested brackets, short enough to be an action.
final _leading = RegExp(r'（([^（）()\n]{1,80})）|\(([^()（）\n]{1,80})\)');

final _marker = RegExp(r'^\s*[A-Za-z0-9一二三四五六七八九十]{1,3}\s*[.、]?\s*$');

final _aside = RegExp(
  r'^(?:note|see|e\.g\.|i\.e\.|cf\.|p\.|pp\.|注|备注|见|参见|例如|比如|即|如|图|表)',
  caseSensitive: false,
);

// Chinese narration: 「笑了笑，轻轻晃了晃手里的水杯」.
final _cjk = RegExp(r'[\u4e00-\u9fff]');

// An English action in lowercase words only: 「(smiles softly)」.
final _englishAction = RegExp(r"^[a-z][a-z ,'’-]{1,60}$");

bool _looksLikeDirection(String inner, {required bool whole}) {
  final text = inner.trim();
  if (text.isEmpty || _marker.hasMatch(text)) return false;
  // Asides that carry information stay: 「(see below)」「（注：…）」.
  if (_aside.hasMatch(text)) return false;
  // Figures, formulas and code read as content, never as an action.
  if (RegExp(r'[0-9０-９+*/=<>{}\[\]_#@%$&|\\]').hasMatch(text)) return false;
  if (_cjk.hasMatch(text)) return true;
  // English is removed only in its plainest form, so a sentence such as
  // 「(see Appendix A)」 or 「(x + y) * z」 is never cut.
  return _englishAction.hasMatch(text) && text.split(' ').length <= 6;
}
