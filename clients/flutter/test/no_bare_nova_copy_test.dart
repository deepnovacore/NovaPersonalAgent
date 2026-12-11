// The user can rename the assistant, so copy that calls it `Nova` must go
// through `named()` (or `tr()`, which calls it). This test scans lib/ for
// string literals that say the standalone word Nova outside such a call.
//
// Heuristic: a lexer walks each file, skipping comments and following string
// interpolation, and keeps a stack of open brackets. A literal passes when an
// enclosing `(` of `named(` or `tr(` is reached before the nearest enclosing
// `{` (a block, class body or map literal ends the search).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Whole files whose Nova literals are never UI copy.
const _allowedFiles = <String, String>{
  // Values reach the UI only through tr(), which calls named().
  'lib/ui/strings.dart': 'tr() table',
  // Defines named(), the default name and the persona prompt.
  'lib/persona/persona.dart': 'the name itself',
  // Model-facing: system prompt and tool descriptions.
  'lib/agent_core/system_prompt.dart': 'model prompt',
  'lib/agent_core/tool_registry.dart': 'tool descriptions',
  'lib/agent_core/apple_tools.dart': 'tool descriptions',
  'lib/agent_core/schedule_tools.dart': 'tool descriptions',
};

/// Single literals that are legitimately bare, as `file: [substring]`.
const _allowedLiterals = <String, List<String>>{
  // Read through reasonCopy(), which applies named() to the looked-up copy.
  'lib/ui/reason_copy.dart': [
    '登录好后 Nova 再继续',
    'Nova continues after that',
    'Nova 未执行',
    'Nova did not execute this',
    '请更新 Nova 后再试',
    'update Nova and try again',
  ],
  // The app being open, not the assistant: the Kimi sign-in renews only
  // in the foreground.
  'lib/conversation/local_chat_panel.dart': [
    '在打开 Nova 时续期',
    'renews only while Nova is open',
  ],
  // Model-facing: prompts, tool descriptions and tool results.
  'lib/agent_core/skills.dart': ["drive Nova\\'s own browser"],
  'lib/agent_core/agent_core_host.dart': [
    'You are Nova, a personal AI.',
    'A plain reminder is a Nova',
    'Every reminder the user asks for',
  ],
  'lib/agent_core/workspace_browser.dart': ['X-Nova-Token', '#!/bin/sh'],
  'lib/agent_core/model_client.dart': ['under Nova authority'],
  'lib/sync/peer_tools.dart': ['not the Nova todo list'],
  'lib/location/location_connector.dart': ['Where the user is right now'],
  'lib/mcp/mcp_hub.dart': ['Nova cannot order or cancel a ride'],
  'lib/browser/browser_session.dart': [
    'Nova does not do this step',
    'an address Nova does not open',
  ],
  'lib/agent/native_chat_task.dart': ['Nova 的手机助手没在运行'],
  'lib/call/call_task.dart': [
    'Nothing was dialled.',
    'an AI assistant on a live phone call',
    'an AI assistant answering this phone',
  ],
  'lib/call/number_lookup.dart': ["Nova\\'s phone control is not set up"],
  'lib/voice/phone_voice_session.dart': ['Current device local date and time'],
  // The product, not the assistant: sign-in return pages and client names
  // shown by other services, logs, a support report, the font's name, and
  // the Nova preset's colour (named like the other presets' colours).
  'lib/connectors/oauth.dart': ['Nova'],
  'lib/connectors/notion/notion_connector.dart': ['Nova Personal Agent'],
  'lib/agent_core/openrouter_account.dart': ['Nova Personal Agent'],
  'lib/agent_core/subscription_accounts.dart': ['Nova Personal Agent'],
  'lib/agent_core/chatgpt_accounts.dart': ['Nova Personal Agent'],
  'lib/ui/feishu_direct_page.dart': ['返回 Nova', 'return to Nova'],
  'lib/ui/phone_setup_copy.dart': ['Nova phone self-check'],
  'lib/ui/document_font_license.dart': ['Nova Document Sans SC'],
  'lib/ui/appearance.dart': ['Nova 蓝', 'Nova blue'],
  'lib/space/push_client.dart': ['[Nova] push wake'],
  'lib/main.dart': ['[Nova] debug log started'],
};

final _nova = RegExp(r'(?<![A-Za-z0-9_])Nova(?![A-Za-z0-9_])(?!\.[A-Za-z])');
const _namingCalls = {'named', 'tr'};

class Hit {
  Hit(this.line, this.text);
  final int line;
  final String text;
}

/// Bare Nova literals in [src].
List<Hit> bareNovaLiterals(String src) {
  final hits = <Hit>[];
  // Each entry: '{', '[' or '(name' for a `(` preceded by identifier name.
  final stack = <String>[];
  final n = src.length;

  int lineAt(int at) => '\n'.allMatches(src.substring(0, at)).length + 1;

  bool isIdent(int c) =>
      (c >= 48 && c <= 57) ||
      (c >= 65 && c <= 90) ||
      (c >= 97 && c <= 122) ||
      c == 95 ||
      c == 36;

  String identBefore(int at) {
    var j = at - 1;
    while (j >= 0 && (src[j] == ' ' || src[j] == '\n' || src[j] == '\t')) {
      j--;
    }
    final end = j + 1;
    while (j >= 0 && isIdent(src.codeUnitAt(j))) {
      j--;
    }
    return src.substring(j + 1, end);
  }

  bool wrapped() {
    for (final entry in stack.reversed) {
      if (entry == '{') return false;
      if (entry.startsWith('(') && _namingCalls.contains(entry.substring(1))) {
        return true;
      }
    }
    return false;
  }

  late int Function(int, bool) code;

  // Lexes a string literal starting at [start] (at the prefix or quote).
  int string(int start) {
    var j = start;
    var raw = false;
    if (src[j] == 'r') {
      raw = true;
      j++;
    }
    final q = src[j];
    final triple = src.startsWith('$q$q$q', j);
    final close = triple ? '$q$q$q' : q;
    j += close.length;
    final text = StringBuffer();
    while (j < n) {
      if (src.startsWith(close, j)) {
        j += close.length;
        break;
      }
      final c = src[j];
      if (!raw && c == r'\') {
        text.write(src.substring(j, j + 2));
        j += 2;
        continue;
      }
      if (!raw && c == r'$' && j + 1 < n && src[j + 1] == '{') {
        stack.add('{');
        j = code(j + 2, true);
        stack.removeLast();
        text.write(r'${}');
        continue;
      }
      text.write(c);
      j++;
    }
    final s = text.toString();
    if (_nova.hasMatch(s) && !wrapped()) hits.add(Hit(lineAt(start), s));
    return j;
  }

  // Lexes code from [at]; with [interp], returns after the `}` that closes
  // an interpolation.
  code = (int at, bool interp) {
    var j = at;
    var depth = 0;
    while (j < n) {
      final c = src[j];
      if (src.startsWith('//', j)) {
        j = src.indexOf('\n', j);
        if (j < 0) return n;
        continue;
      }
      if (src.startsWith('/*', j)) {
        var nest = 1;
        j += 2;
        while (j < n && nest > 0) {
          if (src.startsWith('/*', j)) {
            nest++;
            j += 2;
          } else if (src.startsWith('*/', j)) {
            nest--;
            j += 2;
          } else {
            j++;
          }
        }
        continue;
      }
      final prevIdent = j > 0 && isIdent(src.codeUnitAt(j - 1));
      if (c == "'" ||
          c == '"' ||
          (c == 'r' &&
              !prevIdent &&
              j + 1 < n &&
              (src[j + 1] == "'" || src[j + 1] == '"'))) {
        j = string(j);
        continue;
      }
      if (c == '{') {
        depth++;
        stack.add('{');
      } else if (c == '}') {
        if (interp && depth == 0) return j + 1;
        depth--;
        if (stack.isNotEmpty) stack.removeLast();
      } else if (c == '(') {
        stack.add('(${identBefore(j)}');
      } else if (c == '[') {
        stack.add('[');
      } else if (c == ')' || c == ']') {
        if (stack.isNotEmpty) stack.removeLast();
      }
      j++;
    }
    return n;
  };

  code(0, false);
  return hits;
}

void main() {
  test('the scanner catches bare copy and passes named copy', () {
    expect(bareNovaLiterals("Text('和 Nova 聊聊')"), hasLength(1));
    expect(bareNovaLiterals("Text(t('问 Nova', 'Ask Nova.'))"), hasLength(2));
    expect(
      bareNovaLiterals("Text(named(t('问 Nova', 'Ask \${x} Nova')))"),
      isEmpty,
    );
    expect(bareNovaLiterals("tr(language, 'Nova')"), isEmpty);
    expect(
      bareNovaLiterals("x('NovaCore'); y('Nova.app'); // 'Nova'"),
      isEmpty,
    );
    expect(bareNovaLiterals("const m = {'k': 'Nova'};"), hasLength(1));
  });

  test('user-visible copy names the assistant through named()', () {
    final offenders = <String>[];
    final files = Directory('lib')
        .listSync(recursive: true)
        .whereType<File>()
        .where((f) => f.path.endsWith('.dart'));
    for (final file in files) {
      final path = file.path.replaceAll(r'\', '/');
      if (_allowedFiles.containsKey(path)) continue;
      final allowed = _allowedLiterals[path] ?? const <String>[];
      for (final hit in bareNovaLiterals(file.readAsStringSync())) {
        if (allowed.any(hit.text.contains)) continue;
        offenders.add('$path:${hit.line}: ${hit.text}');
      }
    }
    expect(
      offenders,
      isEmpty,
      reason:
          'Wrap copy that names the assistant in named(...) so a renamed '
          'assistant reads its own name, or allowlist model-facing text in '
          'test/no_bare_nova_copy_test.dart.\n${offenders.join('\n')}',
    );
  });

  test('no copy hard-codes 诺诺; it comes from assistantNameIn', () {
    final offenders = <String>[];
    for (final file in Directory('lib').listSync(recursive: true)) {
      if (file is! File || !file.path.endsWith('.dart')) continue;
      final path = file.path.replaceAll(r'\', '/');
      if (path == 'lib/persona/persona.dart') continue;
      final lines = file.readAsLinesSync();
      for (var i = 0; i < lines.length; i++) {
        final code = lines[i].split('//').first;
        if (code.contains('诺诺')) offenders.add('$path:${i + 1}');
      }
    }
    expect(offenders, isEmpty, reason: offenders.join('\n'));
  });
}
