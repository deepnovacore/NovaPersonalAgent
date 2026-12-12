// The user can rename the assistant, so copy that calls it `NearSide` must go
// through `named()` (or `tr()`, which calls it). This test scans lib/ for
// string literals that say the standalone word NearSide outside such a call.
//
// Heuristic: a lexer walks each file, skipping comments and following string
// interpolation, and keeps a stack of open brackets. A literal passes when an
// enclosing `(` of `named(` or `tr(` is reached before the nearest enclosing
// `{` (a block, class body or map literal ends the search).

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Whole files whose NearSide literals are never UI copy.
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
    '登录好后 NearSide 再继续',
    'NearSide continues after that',
    'NearSide 未执行',
    'NearSide did not execute this',
  ],
  // The app being open, not the assistant: the Kimi sign-in renews only
  // in the foreground.
  'lib/conversation/local_chat_panel.dart': [
    '在打开 NearSide 时续期',
    'renews only while NearSide is open',
  ],
  // Model-facing: prompts, tool descriptions and tool results.
  'lib/agent_core/skills.dart': ["drive NearSide\\'s own browser"],
  'lib/agent_core/agent_core_host.dart': [
    'You are NearSide, a personal AI.',
    'A plain reminder is a NearSide',
    'Every reminder the user asks for',
  ],
  'lib/agent_core/workspace_browser.dart': ['X-Nova-Token', '#!/bin/sh'],
  'lib/agent_core/model_client.dart': ['under NearSide authority'],
  'lib/sync/peer_tools.dart': ['not the NearSide todo list'],
  'lib/location/location_connector.dart': ['Where the user is right now'],
  'lib/mcp/mcp_hub.dart': ['NearSide cannot order or cancel a ride'],
  'lib/browser/browser_session.dart': [
    'NearSide does not do this step',
    'an address NearSide does not open',
  ],
  'lib/agent/native_chat_task.dart': ['NearSide 的手机助手没在运行'],
  'lib/call/call_task.dart': [
    'Nothing was dialled.',
    'an AI assistant on a live phone call',
    'an AI assistant answering this phone',
  ],
  'lib/call/number_lookup.dart': ["NearSide\\'s phone control is not set up"],
  'lib/voice/phone_voice_session.dart': ['Current device local date and time'],
  // The product, not the assistant: sign-in return pages and client names
  // shown by other services, logs, a support report, the font's name, and
  // the NearSide preset's colour (named like the other presets' colours).
  'lib/connectors/oauth.dart': ['NearSide'],
  // The app, not the assistant: NearSide is also the product's name, and
  // these name the app (its icon, share target, accessibility service,
  // gateway, privacy policy), which stays NearSide after a rename.
  'lib/call/call_controller.dart': ['Open NearSide for the cal'],
  'lib/ui/app_settings.dart': ['分享到 NearSide', 'Share to NearSide'],
  'lib/ui/app.dart': [
    '有分享给 NearSide 的内容',
    's shared to NearSide',
    '权限。去系统设置里允许 NearSide 使用麦克风，再重新开始',
    'nied. Allow NearSide to use the ',
    ' to turn on NearSide in system a',
    '允许 NearSide 显示在其他应用上层后，',
    'Allow NearSide to display ',
  ],
  'lib/ui/connector_approval.dart': [
    '会离开 NearSide，打开音乐 App',
    'Leaves NearSide and opens t',
  ],
  'lib/ui/local_tasks.dart': [
    '需要开启 NearSide 无障碍服务',
    'Turn on NearSide’s accessibi',
  ],
  'lib/ui/map_apps.dart': ['NearSide'],
  'lib/ui/phone_setup_copy.dart': [
    'NearSide phone self-check',
    '打开 NearSide 的无障碍',
    'Turn on NearSide’s accessibi',
    '空间，自检没做完：确认 NearSide 的无障碍已打开，再查一',
    '. Make sure NearSide’s accessibi',
    '无障碍没开：在上面打开 NearSide 的无障碍，再查一次。',
    'ff: turn on NearSide’s accessibi',
    '刚才断开或没能切换：把 NearSide 的无障碍关掉再打开，然',
    'witch: turn NearSide’s accessibi',
    '读不到页面上的控件。把 NearSide 的无障碍关掉再打开，再',
    ' page. Turn NearSide’s accessibi',
    '点按被系统拒绝：把 NearSide 的无障碍关掉再打开，再',
    'e tap: turn NearSide’s accessibi',
    '打字没生效：把 NearSide 的无障碍关掉再打开，再',
    ' work: turn NearSide’s accessibi',
  ],
  'lib/ui/photo_settings_page.dart': [
    '回到 NearSide 时接着看。',
    '’re back in NearSide.',
  ],
  'lib/ui/privacy_data_page.dart': [
    'NearSide 开源，发送哪些字段、怎',
    'NearSide is open sou',
    '帮 NearSide 变得更好？',
    'elp improve NearSide?',
    '发送给 NearSide',
    'Sent to NearSide',
  ],
  'lib/ui/quick_entry_page.dart': [
    '一次：点「更多」，加上 NearSide',
    'ore and add NearSide',
    '选 NearSide，想说的写一句',
    'Choose NearSide and add a l',
    '」新建：截屏 → 发给 NearSide',
    't → Send to NearSide',
    '分享到 NearSide',
    'Share to NearSide',
    '在分享面板里选 NearSide',
    'Choose NearSide',
    '长按 NearSide 图标',
    'g-press the NearSide icon',
    '长按图标，点「发给 NearSide」',
    'tap Send to NearSide',
  ],
  'lib/ui/trial_status_card.dart': [
    '对话内容会经过 NearSide 网关。',
    'through the NearSide gateway.',
  ],
  'lib/voice/phone_voice_panel.dart': [
    '权限。去系统设置里允许 NearSide 使用麦克风，再重新开始',
    'nied. Allow NearSide to use the ',
  ],
  'lib/connectors/notion/notion_connector.dart': ['NearSide'],
  'lib/agent_core/openrouter_account.dart': ['NearSide'],
  'lib/agent_core/subscription_accounts.dart': ['NearSide'],
  'lib/agent_core/chatgpt_accounts.dart': ['NearSide'],
  'lib/ui/feishu_direct_page.dart': ['返回 NearSide', 'return to NearSide'],
  'lib/ui/document_font_license.dart': ['Nova Document Sans SC'],
  'lib/ui/appearance.dart': ['NearSide 蓝', 'NearSide blue'],
  'lib/space/push_client.dart': ['[NearSide] push wake'],
  'lib/main.dart': ['[NearSide] debug log started'],
};

final _nova = RegExp(
  r'(?<![A-Za-z0-9_])NearSide(?![A-Za-z0-9_])(?!\.[A-Za-z])',
);
const _namingCalls = {'named', 'tr'};

class Hit {
  Hit(this.line, this.text);
  final int line;
  final String text;
}

/// Bare NearSide literals in [src].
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
    expect(bareNovaLiterals("Text('和 NearSide 聊聊')"), hasLength(1));
    expect(
      bareNovaLiterals("Text(t('问 NearSide', 'Ask NearSide.'))"),
      hasLength(2),
    );
    expect(
      bareNovaLiterals("Text(named(t('问 NearSide', 'Ask \${x} NearSide')))"),
      isEmpty,
    );
    expect(bareNovaLiterals("tr(language, 'NearSide')"), isEmpty);
    expect(
      bareNovaLiterals("x('NearSideCore'); y('NearSide.app'); // 'NearSide'"),
      isEmpty,
    );
    expect(bareNovaLiterals("const m = {'k': 'NearSide'};"), hasLength(1));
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

  test('no copy hard-codes the retired Chinese name 诺诺', () {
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
