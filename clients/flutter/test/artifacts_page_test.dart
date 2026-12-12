import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart' show CupertinoSliverRefreshControl;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:nova_mobile/agent_core/agent_core_host.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';
import 'package:nova_mobile/agent_core/artifact_thumbnails.dart';
import 'package:nova_mobile/agent_core/model_settings.dart';
import 'package:nova_mobile/conversation/local_conversation_store.dart';
import 'package:nova_mobile/ui/artifacts_page.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'local_life_test.dart' show MemoryLifePersistence;

WorkspaceArtifact _item(
  String path,
  ArtifactType type, {
  Duration age = const Duration(minutes: 5),
  int bytes = 10,
}) => WorkspaceArtifact(
  path: '/workspace/$path',
  type: type,
  bytes: bytes,
  modified: DateTime.now().subtract(age),
);

class _Workspace extends AgentWorkspace {
  _Workspace(this.items, {this.failToOpen = false, super.snapshot})
    : super(Directory('/unused-artifact-workspace'));
  List<WorkspaceArtifact> items;
  bool failToOpen, failToList = false;
  var listed = 0;
  final opened = <String>[];
  @override
  Future<List<WorkspaceArtifact>> listArtifacts() async {
    listed++;
    if (failToList) throw const FileSystemException('unreadable');
    return items;
  }

  @override
  Future<void> openFile(String pathOrUrl) async {
    opened.add(pathOrUrl);
    if (failToOpen) throw StateError('unavailable');
  }

  @override
  Future<String> previewSource(String pathOrUrl) async => pathOrUrl;
}

Map<String, dynamic> _tool(
  String path, {
  String name = 'file_write',
  String status = 'completed',
  String time = '2026-11-01T00:00:00.000Z',
}) => {
  'role': 'tool',
  'tool_name': name,
  'content': jsonEncode({
    'status': status,
    'data': {'path': path},
  }),
  'time': time,
};

Widget _app(
  AgentWorkspace workspace, {
  AgentCoreHost? host,
  String language = 'zh',
  Brightness brightness = Brightness.light,
  ValueChanged<String>? onOpenTask,
  ValueChanged<String>? onCreate,
  ArtifactThumbnails? thumbnails,
  double textScale = 1,
  ValueNotifier<bool>? search,
}) => MaterialApp(
  theme: novaTheme(brightness),
  home: NovaBrightness(
    brightness: brightness,
    child: MediaQuery(
      data: MediaQueryData(textScaler: TextScaler.linear(textScale)),
      child: Scaffold(
        body: ArtifactsPage(
          workspace: workspace,
          host: host,
          language: language,
          onOpenTask: onOpenTask,
          onCreate: onCreate ?? (_) {},
          thumbnails: thumbnails,
          search: search,
        ),
      ),
    ),
  ),
);

Future<Uint8List> _picture({bool blank = false}) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)..drawColor(Colors.white, BlendMode.src);
  if (!blank) {
    canvas.drawRect(
      const Rect.fromLTWH(2, 2, 4, 4),
      Paint()..color = Colors.indigo,
    );
  }
  final image = await recorder.endRecording().toImage(39, 43);
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

void main() {
  tearDown(() => Nova.dark = false);

  testWidgets('an empty gallery explains itself in both languages', (
    tester,
  ) async {
    await tester.pumpWidget(_app(_Workspace([])));
    await tester.pumpAndSettle();
    expect(find.text('NearSide 做好的网页和文档会出现在这里'), findsOneWidget);
    expect(find.byType(TextField), findsNothing);
    await tester.pumpWidget(_app(_Workspace([]), language: 'en'));
    await tester.pumpAndSettle();
    expect(
      find.text('Pages and documents NearSide makes will appear here'),
      findsOneWidget,
    );
  });

  testWidgets('a kind NearSide cannot make offers nothing', (tester) async {
    final drafts = <String>[];
    await tester.pumpWidget(_app(_Workspace([]), onCreate: drafts.add));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('artifact-type-image')));
    await tester.pumpAndSettle();
    expect(find.text('还没有图片'), findsOneWidget);
    expect(find.text('让 NearSide 做一个'), findsNothing);
  });

  testWidgets('a kind with nothing yet offers to make one', (tester) async {
    final drafts = <String>[];
    await tester.pumpWidget(_app(_Workspace([]), onCreate: drafts.add));
    await tester.pumpAndSettle();
    // Tapping a kind filters; it never jumps to making one.
    await tester.tap(find.byKey(const ValueKey('artifact-type-web')));
    await tester.pumpAndSettle();
    expect(drafts, isEmpty);
    expect(find.text('还没有网页'), findsOneWidget);
    await tester.tap(find.text('让 NearSide 做一个'));
    await tester.tap(find.byKey(const ValueKey('artifact-type-sheet')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('让 NearSide 做一个'));
    expect(drafts, ['帮我做一个网页：', '帮我做一个表格：']);
    // A second tap on the chosen kind shows everything again.
    await tester.tap(find.byKey(const ValueKey('artifact-type-sheet')));
    await tester.pumpAndSettle();
    expect(find.text('还没有表格'), findsNothing);
  });

  testWidgets('the bar\'s search key opens and closes the field', (
    tester,
  ) async {
    final search = ValueNotifier(false);
    addTearDown(search.dispose);
    await tester.pumpWidget(
      _app(
        _Workspace([
          _item('outputs/潮汐.pdf', ArtifactType.document),
          _item('clock/index.html', ArtifactType.web),
        ]),
        search: search,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.byType(TextField), findsNothing);
    search.value = true;
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'clock');
    await tester.pumpAndSettle();
    expect(find.text('潮汐'), findsNothing);
    await tester.tap(find.byKey(const ValueKey('artifact-search-close')));
    await tester.pumpAndSettle();
    expect(search.value, isFalse);
    expect(find.byType(TextField), findsNothing);
    // Closing the field drops its filter.
    expect(find.text('潮汐'), findsOneWidget);
  });

  testWidgets('search and the kind tiles filter the gallery', (tester) async {
    final workspace = _Workspace([
      _item('outputs/潮汐.pdf', ArtifactType.document),
      _item('clock/index.html', ArtifactType.web),
      _item('outputs/budget.csv', ArtifactType.sheet),
    ]);
    await tester.pumpWidget(_app(workspace));
    await tester.pumpAndSettle();
    expect(find.text('clock'), findsOneWidget);
    expect(find.text('HTML · 5 分钟前'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('潮汐')).dy,
      tester.getTopLeft(find.text('clock')).dy,
    );
    expect(find.byType(ChoiceChip), findsNothing);
    final documents = find.byKey(const ValueKey('artifact-type-document'));
    expect(
      tester.getSemantics(documents.first),
      matchesSemantics(
        label: '文档，1 个',
        isButton: true,
        hasTapAction: true,
        hasSelectedState: true,
      ),
    );
    await tester.tap(documents);
    await tester.pumpAndSettle();
    expect(find.text('潮汐'), findsOneWidget);
    expect(find.text('clock'), findsNothing);
    await tester.tap(documents);
    await tester.enterText(find.byType(TextField), 'BUDG');
    await tester.pumpAndSettle();
    expect(find.text('budget'), findsOneWidget);
    expect(find.text('潮汐'), findsNothing);
    await tester.enterText(find.byType(TextField), 'missing');
    await tester.pumpAndSettle();
    expect(find.text('没有找到作品'), findsOneWidget);
  });

  for (final brightness in Brightness.values) {
    testWidgets(
      'phones show two columns without overflow at large text in $brightness',
      (tester) async {
        tester.view.physicalSize = const Size(360, 780);
        tester.view.devicePixelRatio = 1;
        addTearDown(tester.view.reset);
        await tester.pumpWidget(
          _app(
            _Workspace([
              for (final type in ArtifactType.values)
                _item('outputs/${'long name ' * 8}${type.name}.x', type),
            ]),
            brightness: brightness,
            language: 'en',
            textScale: 1.6,
          ),
        );
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull);
        final cards = find.byIcon(LucideIcons.appWindow);
        expect(tester.getSize(find.byType(CustomScrollView)).width, 360);
        // One starter card and one tile.
        expect(cards, findsNWidgets(2));
        expect(
          tester.widget<Icon>(cards.last).color,
          Color(brightness == Brightness.dark ? 0xff6b9cff : 0xff2f62de),
        );
        final first = tester.getTopLeft(find.textContaining('long name').at(0));
        final second = tester.getTopLeft(
          find.textContaining('long name').at(1),
        );
        expect(first.dy, second.dy);
        expect(second.dx, greaterThan(180));
      },
    );
  }

  testWidgets('opening reuses the workspace and its shared failure notice', (
    tester,
  ) async {
    final workspace = _Workspace([
      _item('outputs/report.pdf', ArtifactType.document),
    ], failToOpen: true);
    await tester.pumpWidget(_app(workspace, language: 'en'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('report'));
    await tester.pumpAndSettle();
    expect(workspace.opened, ['/workspace/outputs/report.pdf']);
    expect(
      find.text('Could not open this artifact. Try again.'),
      findsOneWidget,
    );
  });

  testWidgets('pull to refresh lists new files and recovers from errors', (
    tester,
  ) async {
    final workspace = _Workspace([])..failToList = true;
    await tester.pumpWidget(_app(workspace));
    await tester.pumpAndSettle();
    expect(find.text('暂时无法读取作品，下拉重试'), findsOneWidget);
    workspace
      ..failToList = false
      ..items = [_item('page.html', ArtifactType.web)];
    await tester.fling(
      find.byType(CustomScrollView),
      const Offset(0, 400),
      1000,
    );
    await tester.pumpAndSettle();
    expect(find.text('page'), findsOneWidget);
    expect(workspace.listed, 2);
  });

  testWidgets('source tasks come from saved tool results only', (tester) async {
    final persistence = MemoryLifePersistence()
      ..value = jsonEncode({
        'schema_version': 1,
        'conversations': [
          {
            'id': ConversationStore.mainId,
            'backend': 'local',
            'title': 'Main chat',
            'messages': [_tool('/workspace/main.html')],
          },
          {
            'id': 'chat:a',
            'backend': 'local',
            'title': 'Build a clock',
            'messages': [
              _tool('clock/index.html'),
              _tool('/workspace/read.html', name: 'file_read'),
              _tool('/workspace/failed.html', status: 'failed'),
            ],
          },
        ],
      });
    final store = ConversationStore(persistence);
    await store.open();
    final host = AgentCoreHost(store: store, settings: ModelSettings());
    addTearDown(host.dispose);
    final workspace = _Workspace([
      for (final name in ['clock/index', 'main', 'read', 'failed'])
        _item('$name.html', ArtifactType.web),
    ]);
    final tasks = <String>[];
    await tester.pumpWidget(_app(workspace, host: host, onOpenTask: tasks.add));
    await tester.pumpAndSettle();
    expect(find.text('Build a clock'), findsOneWidget);
    expect(find.text('Main chat'), findsNothing);
    await tester.tap(find.text('Build a clock'));
    expect(tasks, ['chat:a']);
    expect(workspace.opened, isEmpty);
    // A later run refreshes the gallery by itself.
    await store.append('chat:a', _tool('/workspace/failed.html'));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();
    expect(workspace.listed, 2);
    expect(find.text('Build a clock'), findsNWidgets(2));
    await tester.pumpWidget(const SizedBox());
  });

  test('the latest writer of a path is its source', () {
    Map<String, dynamic> row(String id, String time) => {
      'id': id,
      'title': id,
      'messages': [_tool('/workspace/x.html', time: time)],
    };
    final sources = artifactSources(AgentWorkspace(Directory('/unused')), [
      row('chat:new', '2026-11-02T00:00:00.000Z'),
      row('chat:old', '2026-11-01T00:00:00.000Z'),
      {
        'id': 'chat:bad',
        'title': 'bad',
        'messages': [
          _tool('/etc/passwd'),
          {'role': 'tool', 'content': 'not json', 'time': ''},
        ],
      },
    ]);
    expect(sources.keys, ['/workspace/x.html']);
    expect(sources.values.single.conversationId, 'chat:new');
  });

  group('thumbnails', () {
    late Directory cache;
    setUp(() async => cache = await Directory.systemTemp.createTemp('thumbs-'));
    tearDown(() => cache.delete(recursive: true));
    ArtifactThumbnails service(AgentWorkspace workspace) => ArtifactThumbnails(
      workspace,
      cache: () async => cache,
      isBlank: (_) async => false,
      retryDelay: Duration.zero,
    );

    test('render serially and stay cached per path, time and size', () async {
      var active = 0, peak = 0;
      final rendered = <String>[];
      final workspace = _Workspace(
        [],
        snapshot: (html) async {
          peak = ++active > peak ? active : peak;
          rendered.add(html);
          await Future<void>.delayed(const Duration(milliseconds: 5));
          active--;
          return Uint8List.fromList([1]);
        },
      );
      final thumbs = service(workspace);
      final a = _item('a.html', ArtifactType.web);
      final b = _item('b.html', ArtifactType.web);
      await Future.wait([thumbs.load(a), thumbs.load(b), thumbs.load(a)]);
      expect(peak, 1);
      expect(
        rendered,
        unorderedEquals(['/workspace/a.html', '/workspace/b.html']),
      );
      // A fresh service (next launch) reads the cache.
      expect(await service(workspace).load(a), [1]);
      expect(rendered, hasLength(2));
      await service(workspace).load(
        WorkspaceArtifact(
          path: a.path,
          type: a.type,
          bytes: a.bytes + 1,
          modified: a.modified,
        ),
      );
      expect(rendered, hasLength(3));
    });

    test('a busy or preempting browser check only postpones', () async {
      var calls = 0;
      final workspace = _Workspace(
        [],
        snapshot: (_) async {
          if (++calls == 1) {
            throw PlatformException(code: 'artifact_snapshot_preempted');
          }
          return Uint8List.fromList([2]);
        },
      );
      expect(await service(workspace).load(_item('a.html', ArtifactType.web)), [
        2,
      ]);
      expect(calls, 2);
    });

    test(
      'unsupported, failed, blank and unwanted pictures fall back',
      () async {
        var calls = 0;
        final failing = _Workspace(
          [],
          snapshot: (_) async {
            calls++;
            throw MissingPluginException();
          },
        );
        final page = _item('a.html', ArtifactType.web);
        final thumbs = service(failing);
        expect(await thumbs.load(page), isNull);
        expect(await thumbs.load(page), isNull);
        expect(calls, 1);
        expect(
          await thumbs.load(
            _item('b.html', ArtifactType.web),
            wanted: () => false,
          ),
          isNull,
        );
        expect(calls, 1);
        expect(
          await thumbs.load(_item('outputs/a.pdf', ArtifactType.document)),
          isNull,
        );
        final blank = ArtifactThumbnails(
          _Workspace([], snapshot: (_) async => Uint8List.fromList([1])),
          cache: () async => cache,
          isBlank: (_) async => true,
        );
        expect(await blank.load(page), isNull);
        expect(cache.listSync(recursive: true).whereType<File>(), isEmpty);
      },
    );

    test('images are read through the workspace, without rendering', () async {
      final root = await Directory.systemTemp.createTemp('thumb-workspace-');
      addTearDown(() => root.delete(recursive: true));
      final rendered = <String>[];
      final workspace = AgentWorkspace(
        root,
        snapshot: (html) async {
          rendered.add(html);
          return Uint8List.fromList([3]);
        },
      );
      await workspace.write('outputs/photo.png', 'pixels');
      await workspace.write('outputs/logo.svg', '<svg/>');
      final items = {
        for (final item in await workspace.listArtifacts()) item.name: item,
      };
      final thumbs = service(workspace);
      expect(await thumbs.load(items['photo.png']!), utf8.encode('pixels'));
      expect(rendered, isEmpty);
      expect(await thumbs.load(items['logo.svg']!), [3]);
      expect(
        rendered.single,
        contains(
          'data:image/svg+xml;base64,${base64Encode(utf8.encode('<svg/>'))}',
        ),
      );
    });

    testWidgets('a listing refresh keeps a picture that is still rendering', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final drawn = await _picture();
        final release = Completer<Uint8List>();
        final time = DateTime.utc(2026, 11, 1);
        List<WorkspaceArtifact> listing() => [
          WorkspaceArtifact(
            path: '/workspace/page.html',
            type: ArtifactType.web,
            bytes: 1,
            modified: time,
          ),
        ];
        final workspace = _Workspace(
          listing(),
          snapshot: (_) => release.future,
        );
        await tester.pumpWidget(
          _app(
            workspace,
            thumbnails: ArtifactThumbnails(workspace, cache: () async => cache),
          ),
        );
        await Future<void>.delayed(const Duration(milliseconds: 50));
        await tester.pump();
        workspace.items = listing();
        final refresh = tester
            .widget<CupertinoSliverRefreshControl>(
              find.byType(CupertinoSliverRefreshControl, skipOffstage: false),
            )
            .onRefresh!;
        await refresh();
        await tester.pump();
        release.complete(drawn);
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      expect(find.byKey(const ValueKey('artifact-thumbnail')), findsOneWidget);
    });

    testWidgets('a drawn page replaces its icon; a blank one does not', (
      tester,
    ) async {
      await tester.runAsync(() async {
        final drawn = await _picture(), blank = await _picture(blank: true);
        final workspace = _Workspace([
          _item('drawn.html', ArtifactType.web),
          _item('blank.html', ArtifactType.web),
        ], snapshot: (html) async => html.contains('drawn') ? drawn : blank);
        await tester.pumpWidget(
          _app(
            workspace,
            thumbnails: ArtifactThumbnails(workspace, cache: () async => cache),
          ),
        );
        for (var i = 0; i < 20; i++) {
          await Future<void>.delayed(const Duration(milliseconds: 20));
          await tester.pump();
        }
      });
      expect(find.byKey(const ValueKey('artifact-thumbnail')), findsOneWidget);
    });
  });
}
