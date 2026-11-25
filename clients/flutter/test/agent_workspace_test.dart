import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/agent_workspace.dart';

class SwappingWorkspace extends AgentWorkspace {
  SwappingWorkspace(super.root, this.outside);
  final Directory outside;
  bool swapped = false;
  @override
  Future<File> resolve(String path) async {
    final checked = await super.resolve(path);
    if (!swapped && path.contains('folder/')) {
      swapped = true;
      await Directory('${root.path}/folder').rename('${root.path}/original');
      await Link('${root.path}/folder').create(outside.path);
    }
    return checked;
  }
}

class YieldingWorkspace extends AgentWorkspace {
  YieldingWorkspace(super.root, this.onRead);
  final void Function() onRead;
  @override
  Future<File> resolve(String path) async {
    final checked = await super.resolve(path);
    Timer.run(onRead);
    return checked;
  }
}

void main() {
  late Directory root;
  late AgentWorkspace workspace;
  setUp(() async {
    root = await Directory.systemTemp.createTemp('workspace-test-');
    workspace = AgentWorkspace(root);
    await workspace.initialize();
  });
  tearDown(() async => root.delete(recursive: true));

  for (final action in ['read', 'write', 'edit']) {
    test(
      'concurrent symlink replacement cannot escape during $action',
      () async {
        final outside = await Directory.systemTemp.createTemp(
          'private-workspace-test-',
        );
        addTearDown(() => outside.delete(recursive: true));
        await Directory('${root.path}/folder').create();
        await File(
          '${root.path}/folder/secret',
        ).writeAsString('workspace-value');
        await File('${outside.path}/secret').writeAsString('private-value');
        final racing = SwappingWorkspace(root, outside);
        await expectLater(switch (action) {
          'read' => racing.read('folder/secret'),
          'write' => racing.write('folder/secret', 'overwritten'),
          _ => racing.edit('folder/secret', 'private-value', 'overwritten'),
        }, throwsA(anything));
        expect(
          await File('${outside.path}/secret').readAsString(),
          'private-value',
        );
      },
    );
  }
  test('workspace root itself must not be a symbolic link', () async {
    final real = Directory('${root.path}-real');
    await root.rename(real.path);
    await Link(root.path).create(real.path);
    addTearDown(() => real.delete(recursive: true));
    await expectLater(workspace.write('secret', 'bad'), throwsA(anything));
    expect(await File('${real.path}/secret').exists(), false);
  });
  test(
    'large offset scans yield without reopening a replaced file path',
    () async {
      final original = File('${root.path}/large.txt');
      await original.writeAsString('${'x\n' * 200000}safe\n');
      var yielded = false;
      final reader = YieldingWorkspace(root, () {
        yielded = true;
        original.renameSync('${root.path}/old.txt');
        original.writeAsStringSync('replacement');
      });
      final result = await reader.read('large.txt', offset: 200001, limit: 1);
      expect(yielded, true);
      expect(result['content'], 'safe\n');
    },
  );
  test(
    'real files survive reopening and are directly visible to native tools',
    () async {
      final result = await workspace.write(
        '/workspace/项目 🎧/hello.py',
        'print("hello")\n',
      );
      expect(
        await File('${root.path}/项目 🎧/hello.py').readAsString(),
        'print("hello")\n',
      );
      expect(
        result['url'],
        'nova-file:///workspace/%E9%A1%B9%E7%9B%AE%20%F0%9F%8E%A7/hello.py',
      );
      final other = AgentWorkspace(root);
      await other.initialize();
      expect(
        (await other.read('项目 🎧/hello.py'))['content'],
        'print("hello")\n',
      );
    },
  );
  test(
    'exact edits fail without changes on missing or ambiguous text',
    () async {
      await workspace.write('a.txt', 'one\none\n');
      await expectLater(
        workspace.edit('a.txt', 'one', 'two'),
        throwsA(anything),
      );
      await expectLater(
        workspace.edit('a.txt', 'absent', 'two'),
        throwsA(anything),
      );
      expect((await workspace.read('a.txt'))['content'], 'one\none\n');
      expect(
        (await workspace.edit(
          'a.txt',
          'one',
          'two',
          replaceAll: true,
        ))['replacements'],
        2,
      );
      expect((await workspace.read('a.txt'))['content'], 'two\ntwo\n');
    },
  );
  test(
    'empty writes, directory listings and line pagination are supported',
    () async {
      await workspace.write('empty.txt', '');
      await workspace.write('lines.txt', 'alpha\nbeta\ngamma\n');
      final page = await workspace.read('lines.txt', offset: 2, limit: 1);
      expect(page['content'], 'beta\n');
      expect(page['truncated'], true);
      expect(
        (await workspace.read('/workspace'))['entries'],
        contains(containsPair('name', 'empty.txt')),
      );
      expect((await workspace.read('empty.txt'))['content'], '');
    },
  );
  test('binary files are identified and large reads are bounded', () async {
    await File('${root.path}/binary').writeAsBytes([0, 255, 1]);
    expect((await workspace.read('binary'))['binary'], true);
    await File('${root.path}/large.txt').writeAsString('x' * 100000);
    final result = await workspace.read('large.txt');
    expect(
      utf8.encode(result['content'] as String).length,
      lessThanOrEqualTo(65536),
    );
    expect(result['truncated'], true);
  });
  test(
    'host paths, traversal and links outside workspace are rejected',
    () async {
      for (final path in [
        '/etc/passwd',
        '../outside',
        '/workspace/../../outside',
        'bad\u0000name',
      ]) {
        await expectLater(workspace.write(path, 'bad'), throwsA(anything));
      }
      final outside = await Directory.systemTemp.createTemp(
        'outside-workspace-',
      );
      try {
        await File('${outside.path}/secret').writeAsString('private');
        await Link('${root.path}/escape').create(outside.path);
        await expectLater(workspace.read('escape/secret'), throwsA(anything));
        await expectLater(
          workspace.write('escape/new', 'bad'),
          throwsA(anything),
        );
        expect(await File('${outside.path}/new').exists(), false);
      } finally {
        await outside.delete(recursive: true);
      }
    },
  );
  test(
    'legacy migration is idempotent, preserves edited files and old links',
    () async {
      final legacy = File('${root.path}/legacy.json');
      await legacy.writeAsString(
        jsonEncode({
          'schema_version': 1,
          'items': {
            'fixture': {
              'id': 'fixture',
              'title': 'Old',
              'html': '<html>original</html>',
              'version': 1,
            },
          },
          'receipts': {},
        }),
      );
      await workspace.migrateLegacy(legacy);
      expect(
        (await workspace.read(
          '/workspace/artifacts/fixture/index.html',
        ))['content'],
        '<html>original</html>',
      );
      await workspace.write(
        '/workspace/artifacts/fixture/index.html',
        '<html>edited</html>',
      );
      await workspace.migrateLegacy(legacy);
      expect(
        (await workspace.read(
          '/workspace/artifacts/fixture/index.html',
        ))['content'],
        '<html>edited</html>',
      );
      expect(
        workspace.previewPath('nova-artifact://fixture'),
        '/workspace/artifacts/fixture/index.html',
      );
      expect(
        workspace.previewPath('nova-file:///workspace/a.html'),
        '/workspace/a.html',
      );
      expect(await legacy.exists(), true);
    },
  );
  test(
    'successful migration stays complete after users delete or move files',
    () async {
      final legacy = File(
        '${root.parent.path}/${root.uri.pathSegments.where((s) => s.isNotEmpty).last}-legacy.json',
      );
      final checkpoint = File('${legacy.path}.migration-v1.json');
      addTearDown(() async {
        if (await legacy.exists()) await legacy.delete();
        if (await checkpoint.exists()) await checkpoint.delete();
      });
      await legacy.writeAsString(
        jsonEncode({
          'schema_version': 1,
          'items': {
            'deleted': {'html': '<html>delete me</html>'},
            'moved': {'html': '<html>move me</html>'},
          },
        }),
      );
      await workspace.migrateLegacy(legacy);
      await File('${root.path}/artifacts/deleted/index.html').delete();
      await File(
        '${root.path}/artifacts/moved/index.html',
      ).rename('${root.path}/moved.html');
      await AgentWorkspace(root).migrateLegacy(legacy);
      expect(
        await File('${root.path}/artifacts/deleted/index.html').exists(),
        false,
      );
      expect(
        await File('${root.path}/artifacts/moved/index.html').exists(),
        false,
      );
      expect(
        await File('${root.path}/moved.html').readAsString(),
        '<html>move me</html>',
      );
      expect(await checkpoint.exists(), true);
      expect(await legacy.exists(), true);
    },
  );
  test(
    'preview and browser checks load the saved file, including subsequent edits',
    () async {
      String? seen;
      final browser = AgentWorkspace(
        root,
        inspect: (html, script) async {
          seen = html;
          return {'loaded': true, 'result': script};
        },
        present: (_, html) async {
          seen = html;
        },
      );
      await browser.write('index.html', '<html>A</html>');
      await browser.write('check.js', 'return document.title;');
      expect(
        (await browser.inspectFiles(
          '/workspace/index.html',
          '/workspace/check.js',
        ))['result'],
        'return document.title;',
      );
      expect(seen, '<html>A</html>');
      await browser.write('index.html', '<html>B</html>');
      await browser.openPreview('nova-file:///workspace/index.html');
      expect(seen, '<html>B</html>');
    },
  );

  group('artifacts', () {
    Future<File> put(String path, [String content = 'x']) async {
      final file = File('${root.path}/$path');
      await file.parent.create(recursive: true);
      return file.writeAsString(content);
    }

    Future<List<String>> paths() async =>
        [for (final item in await workspace.listArtifacts()) item.path]..sort();

    test(
      'lists outputs of known types and HTML anywhere, nothing else',
      () async {
        for (final path in [
          'outputs/report.pdf',
          'outputs/deep/data.XLSX',
          'outputs/claude-guide.html',
          'outputs/agents.pptx',
          'game/index.html',
          'top.htm',
          // Not finished work:
          'game/notes.md',
          'game/photo.png',
          'outputs/script.py',
          'outputs/noextension',
          'outputs/README.md',
          'outputs/CHANGELOG.txt',
          'outputs/LICENSE.txt',
          'outputs/AGENTS.md',
          'outputs/claude.local.md',
          'outputs/.hidden.html',
          '.nova/log.html',
          'game/.cache/page.html',
          'game/node_modules/lib/demo.html',
          'inbox/request/saved.html',
          'inbox/request/saved.pdf',
        ]) {
          await put(path);
        }
        expect(await paths(), [
          '/workspace/game/index.html',
          '/workspace/outputs/agents.pptx',
          '/workspace/outputs/claude-guide.html',
          '/workspace/outputs/deep/data.XLSX',
          '/workspace/outputs/report.pdf',
          '/workspace/top.htm',
        ]);
      },
    );

    test('reports type, size, title and the modification time', () async {
      final page = await put('outputs/tide clock/index.html', 'hello');
      final sheet = await put('outputs/预算.csv', 'a,b\n');
      final newer = DateTime.utc(2026, 3, 2, 10, 20, 30);
      final older = DateTime.utc(2021, 7, 8, 9, 10, 11);
      await page.setLastModified(older);
      await sheet.setLastModified(newer);
      final [first, second] = await workspace.listArtifacts();
      expect(first.title, '预算');
      expect(first.type, ArtifactType.sheet);
      expect(first.bytes, 4);
      expect(first.modified.toUtc(), newer);
      expect(second.title, 'tide clock');
      expect(second.type, ArtifactType.web);
      expect(second.modified.toUtc(), older);
      expect(second.modified, await page.lastModified());
      // A root page has no project directory to be named after.
      await put('index.html');
      expect(
        (await workspace.listArtifacts())
            .singleWhere((item) => item.path == '/workspace/index.html')
            .title,
        'index',
      );
    });

    test('never follows symbolic links', () async {
      final outside = await Directory.systemTemp.createTemp(
        'artifact-outside-',
      );
      addTearDown(() => outside.delete(recursive: true));
      await File('${outside.path}/secret.html').writeAsString('private');
      await put('outputs/real.html');
      await Link('${root.path}/linked').create(outside.path);
      await Link('${root.path}/outputs/linked').create(outside.path);
      await Link(
        '${root.path}/outputs/secret.html',
      ).create('${outside.path}/secret.html');
      expect(await paths(), ['/workspace/outputs/real.html']);
      final real = Directory('${root.path}-real');
      await root.rename(real.path);
      await Link(root.path).create(real.path);
      addTearDown(() => real.delete(recursive: true));
      await expectLater(workspace.listArtifacts(), throwsA(anything));
    });

    test('bounds depth, entries and results, newest first', () async {
      await put('1/2/3/4/5/6/edge.html');
      await put('1/2/3/4/5/6/7/beyond.html');
      expect(await paths(), ['/workspace/1/2/3/4/5/6/edge.html']);
      final epoch = DateTime.utc(2025);
      for (var i = 0; i < 205; i++) {
        final file = await put('outputs/$i.html');
        await file.setLastModified(epoch.add(Duration(minutes: i)));
      }
      final items = await workspace.listArtifacts();
      expect(items, hasLength(200));
      // The nested page was written just now.
      expect(items[0].name, 'edge.html');
      expect(items[1].name, '204.html');
      expect(items.last.name, '6.html');
    });

    test('a huge project cannot crowd out the outputs directory', () async {
      for (var i = 0; i < 5200; i++) {
        File('${root.path}/a$i').createSync();
      }
      expect(await workspace.listArtifacts(), isEmpty);
      for (var i = 0; i < 5200; i++) {
        File('${root.path}/a$i').deleteSync();
      }
      final project = Directory('${root.path}/aaa')..createSync();
      for (var i = 0; i < 5200; i++) {
        File('${project.path}/$i.txt').createSync();
      }
      await put('outputs/kept.pdf');
      expect(await paths(), ['/workspace/outputs/kept.pdf']);
    });

    test('files that cannot be opened are not listed', () async {
      await put('big.html', 'x' * (AgentWorkspace.htmlBytes + 1));
      await put('fits.html', 'x' * AgentWorkspace.htmlBytes);
      final large = await File(
        '${root.path}/outputs/film.mp4',
      ).create(recursive: true);
      final handle = await large.open(mode: FileMode.write);
      await handle.truncate(AgentWorkspace.documentBytes + 1);
      await handle.close();
      expect(await paths(), ['/workspace/fits.html']);
    });

    test('a browser check is visible to thumbnail rendering', () async {
      final release = Completer<Map<String, dynamic>>();
      final checked = AgentWorkspace(root, inspect: (_, _) => release.future);
      await checked.write('page.html', '<p>x</p>');
      await checked.write('check.js', 'return {};');
      await checked.inspectionsIdle;
      final running = checked.inspectFiles('page.html', 'check.js');
      var idle = false;
      await Future<void>.delayed(const Duration(milliseconds: 50));
      unawaited(checked.inspectionsIdle.then((_) => idle = true));
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(idle, false);
      release.complete({'loaded': true, 'errors': []});
      await running;
      await Future<void>.delayed(Duration.zero);
      expect(idle, true);
    });
  });
}
