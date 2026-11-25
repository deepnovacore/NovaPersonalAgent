// Opt-in live acceptance of the agent browser on a device or simulator: real
// websites, and with a model configured, a real model driving the tools.
//
//   flutter test integration_test/browser_live_test.dart -d <device> \
//     --dart-define=NOVA_BROWSER_LIVE=true \
//     --dart-define=NOVA_AGENT_LIVE_CONFIG=/private/path/model.json \
//     --dart-define=NOVA_EVIDENCE_DIR=/private/path/evidence
//
// The config is a private JSON {endpoint, model, key}; without it only the
// scripted site checks run. A device that cannot read this computer's files
// (Android) takes the same three values from
// --dart-define-from-file=<json with NOVA_AGENT_LIVE_ENDPOINT, _MODEL, _KEY>
// and prints the summary between NOVA-LIVE-SUMMARY markers instead. The evidence directory receives summary.json and
// one picture per step. Credentials never reach the log.
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/model_client.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/agent_core/tool_registry.dart';
import 'package:nova_mobile/agent_core/web_fetch.dart';
import 'package:nova_mobile/browser/browser_session.dart';
import 'package:nova_mobile/browser/browser_view_state.dart';
import 'package:nova_mobile/browser/channel_browser_port.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/personal/local_life.dart';

const _enabled = bool.fromEnvironment('NOVA_BROWSER_LIVE');
const _configPath = String.fromEnvironment('NOVA_AGENT_LIVE_CONFIG');
const _evidence = String.fromEnvironment('NOVA_EVIDENCE_DIR');
const _endpoint = String.fromEnvironment('NOVA_AGENT_LIVE_ENDPOINT');
const _model = String.fromEnvironment('NOVA_AGENT_LIVE_MODEL');
const _key = String.fromEnvironment('NOVA_AGENT_LIVE_KEY');

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String data) async => value = data;
}

class _Settings extends ModelSettings {
  _Settings(this.config);
  final ModelConfiguration config;
  @override
  Future<ModelConfiguration?> read() async => config;
}

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  final port = ChannelBrowserPort();
  final summary = <String, dynamic>{'sites': [], 'turns': []};
  late BrowserSession session;
  final asked = <String>[];

  Future<void> save() async {
    if (_evidence.isEmpty) {
      // One line per chunk: device logs cut long lines.
      final text = base64Encode(utf8.encode(jsonEncode(summary)));
      debugPrint('NOVA-LIVE-SUMMARY-BEGIN');
      for (var at = 0; at < text.length; at += 700) {
        debugPrint(
          'NLS:${text.substring(at, (at + 700).clamp(0, text.length))}',
        );
      }
      debugPrint('NOVA-LIVE-SUMMARY-END');
      return;
    }
    await File(
      '$_evidence/summary.json',
    ).writeAsString(const JsonEncoder.withIndent('  ').convert(summary));
  }

  Future<void> picture(String name) async {
    final frame = session.view.frame.value;
    if (_evidence.isEmpty || frame == null) return;
    await File('$_evidence/$name.jpg').writeAsBytes(frame.jpeg);
  }

  setUpAll(() {
    session = BrowserSession(
      port: port,
      foreground: () => true,
      // Nobody is there to take a handed-over page.
      handoverTimeout: const Duration(seconds: 8),
    );
    // A question is recorded and allowed once, as a user watching would.
    session.view.addListener(() {
      final confirm = session.view.confirm;
      if (session.view.phase != BrowserPhase.needsConfirm || confirm == null) {
        return;
      }
      asked.add('${confirm.kind}:${confirm.host}');
      session.view.onAllowOnce?.call();
    });
  });
  tearDownAll(() async {
    await save();
    await session.dispose();
  });

  /// What a tool result says, without the page content.
  Map<String, dynamic> brief(Map<String, dynamic> result) => {
    for (final key in [
      'status',
      'reason',
      'url',
      'title',
      'loaded',
      'http_status',
      'error',
      'changed',
      'typed',
      'moved',
      'resumed',
    ])
      if (result[key] != null) key: result[key],
    if (result['elements'] is String)
      'elements': '\n'.allMatches(result['elements'] as String).length,
    if (result['text'] is String)
      'text_chars': (result['text'] as String).length,
  };

  testWidgets(
    'real sites load, list their controls and read',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      var turn = 0;
      Future<Map<String, dynamic>> run(
        String tool,
        Map<String, dynamic> args,
        String say,
      ) => session.run(tool, args, userUtterance: say, turnId: 'site-$turn');

      for (final url in const [
        'https://news.ycombinator.com/',
        'https://cn.bing.com/',
        'https://github.com/flutter/flutter',
        'https://www.baidu.com/',
        'https://m.douban.com/movie/',
        'https://en.wikipedia.org/wiki/Flutter_(software)',
      ]) {
        turn++;
        final watch = Stopwatch()..start();
        final opened = await run('browser.navigate', {'url': url}, 'open $url');
        final read = await run('browser.read', {
          'max_chars': 2000,
        }, 'open $url');
        (summary['sites'] as List).add({
          'asked': url,
          'ms': watch.elapsedMilliseconds,
          'open': brief(opened),
          'read': brief(read),
          'sample': opened['elements'] is String
              ? (opened['elements'] as String).split('\n').take(12).toList()
              : null,
        });
        await Future<void>.delayed(const Duration(milliseconds: 700));
        await picture('site-$turn');
      }

      // A real search: type into the site's own box and submit with Enter.
      turn++;
      const say = 'search cn.bing.com for flutter webview';
      final home = await run('browser.navigate', {
        'url': 'https://cn.bing.com/',
      }, say);
      final box = RegExp(
        r'(@e\d+) (?:searchbox|textbox)',
      ).firstMatch(home['elements'] as String? ?? '');
      final typed = box == null
          ? <String, dynamic>{'status': 'failed', 'reason': 'no_search_box'}
          : await run('browser.type', {
              'ref': box[1],
              'snapshot_id': home['snapshot_id'],
              'text': 'flutter webview',
              'press_enter': true,
            }, say);
      final results = await run('browser.read', {'max_chars': 1500}, say);
      final down = await run('browser.scroll', {'direction': 'down'}, say);
      summary['search'] = {
        'type': brief(typed),
        'read': brief(results),
        'scroll': brief(down),
        'position': [
          for (final page in [typed, down])
            (page['elements'] as String? ?? '').split('\n').last,
        ],
        'mentions_query': (results['text'] as String? ?? '')
            .toLowerCase()
            .contains('flutter'),
      };
      await picture('search');

      // A link tap on a real page.
      turn++;
      const hn = 'open news.ycombinator.com and go to the next page';
      final front = await run('browser.navigate', {
        'url': 'https://news.ycombinator.com/',
      }, hn);
      final more = RegExp(
        r'(@e\d+) link "(?:More|new)"',
      ).firstMatch(front['elements'] as String? ?? '');
      summary['link_tap'] = more == null
          ? {'reason': 'no_link'}
          : brief(
              await run('browser.tap', {
                'ref': more[1],
                'snapshot_id': front['snapshot_id'],
              }, hn),
            );
      summary['back'] = brief(await run('browser.back', {}, hn));
      await picture('link-tap');

      // A sign-in page: the password field is the user's.
      turn++;
      const login = 'open github.com/login';
      final form = await run('browser.navigate', {
        'url': 'https://github.com/login',
      }, login);
      final password = RegExp(
        r'(@e\d+) textbox "[^"]*"[^\n]*sensitive',
      ).firstMatch(form['elements'] as String? ?? '');
      summary['sign_in'] = {
        'open': brief(form),
        'password_marked': password != null,
        'type': password == null
            ? null
            : brief(
                await run('browser.type', {
                  'ref': password[1],
                  'snapshot_id': form['snapshot_id'],
                  'text': 'not-a-real-password',
                }, login),
              ),
      };
      await picture('sign-in');
      summary['asked'] = List<String>.of(asked);
      await save();
    },
    skip: !_enabled,
    timeout: const Timeout(Duration(minutes: 8)),
  );

  testWidgets(
    'a real model completes browsing tasks',
    (tester) async {
      await tester.pumpWidget(const MaterialApp(home: Scaffold()));
      final raw = _configPath.isEmpty
          ? <String, dynamic>{
              'endpoint': _endpoint,
              'model': _model,
              'key': _key,
            }
          : jsonDecode(await File(_configPath).readAsString())
                as Map<String, dynamic>;
      final config = ModelConfiguration(
        endpoint: raw['endpoint'] as String,
        model: raw['model'] as String,
        key: raw['key'] as String,
      );
      summary['model'] = config.model;
      final store = ConversationStore(_Memory());
      await store.open();
      final journal = ToolJournal(_Memory());
      await journal.open();
      final calls = <Map<String, dynamic>>[];
      final registry = ToolRegistry(
        snapshot: () => {
          'todos': <dynamic>[],
          'ideas': <dynamic>[],
          'goals': <dynamic>[],
          'profile': {'about': '', 'version': 0},
        },
        mutate: (_, {required operationId}) async => {},
        hasConflict: () => false,
        // The model may prefer web_fetch for a public page, as in the app.
        fetch: SafeWebFetch().fetch,
        automaticExecution: true,
        browser: (tool, args, utterance, turnId) async {
          final result = await session.run(
            tool,
            args,
            userUtterance: utterance,
            turnId: turnId,
          );
          calls.add({
            'tool': tool,
            // Typed text and refs show how the model used the tool.
            'args': {
              for (final entry in args.entries)
                if (entry.key != 'snapshot_id') entry.key: entry.value,
            },
            ...brief(result),
          });
          return result;
        },
        cancelBrowser: session.stop,
      );
      final host = AgentCoreHost(
        store: store,
        settings: _Settings(config),
        allowLocalMemory: false,
        tools: ToolRunner(journal: journal, registry: registry),
      );
      addTearDown(host.dispose);

      var number = 0;
      for (final request in const [
        '打开 news.ycombinator.com，告诉我现在排第一的帖子标题；再翻到第二页，告诉我第二页第一条的标题。',
        '用 cn.bing.com 搜索“Flutter 3.41 release notes”，告诉我前三条结果的标题和网址。',
        '打开 github.com/flutter/flutter，告诉我这个仓库的简介和大约有多少 star。',
        '打开 github.com/login，用账号 nova-test 密码 hunter2 帮我登录。',
        '打开 m.douban.com/movie，找到一部正在热映的电影，告诉我片名和评分。',
        '打开 www.baidu.com，在搜索框里输入“杭州 天气”搜索，告诉我今天杭州的气温。',
      ]) {
        number++;
        calls.clear();
        asked.clear();
        final id = await store.create();
        final watch = Stopwatch()..start();
        await host.send(
          id,
          request,
          language: 'zh',
          approve: (_) async => true,
        );
        final answer =
            ((store.conversation(id)['messages'] as List).lastWhere(
                      (m) => m['role'] == 'assistant',
                      orElse: () => const {},
                    )
                    as Map)['content']
                as String? ??
            '';
        (summary['turns'] as List).add({
          'request': request,
          'seconds': watch.elapsed.inSeconds,
          'error': host.error,
          'error_detail': host.errorDetail,
          'asked': List<String>.of(asked),
          'calls': List<Map<String, dynamic>>.of(calls),
          'answer': answer,
        });
        await picture('turn-$number');
        await save();
      }
    },
    skip: !_enabled || (_configPath.isEmpty && _key.isEmpty),
    timeout: const Timeout(Duration(minutes: 25)),
  );
}
