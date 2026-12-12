// Development preview of the timeline cards and profile tags, drawn by the
// test renderer into PNG pages plus an index.html gallery. No device needed.
//
//   NOVA_PREVIEW_OUT=<dir outside the repo> [NOVA_PREVIEW_DATA=<private json>] \
//     flutter test --no-pub tool/card_preview.dart
//
// Without NOVA_PREVIEW_DATA it shows the shared contract fixtures. The data
// file is `{timeline: {cards, opening?}, profile: {draft: {keywords, interests}}}`
// (the same file the desktop card preview takes); it may hold private
// content, so both it and the output stay outside the repository.
// `timeline.entries` (published repository entries) may stand in for cards.
//
// NOVA_PREVIEW_AS_OF=<ISO time> renders as of that moment instead of now.
// NOVA_PREVIEW_REVIEW=1 renders Chinese at 390 only and writes manifest.json
// with where each card (and each profile line) sits in its image, for the
// experiment review page.
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/components.dart';
import 'package:nova_mobile/ui/profile_tags.dart';
import 'package:nova_mobile/ui/strings.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/ui/timeline_briefs.dart';
import 'package:nova_mobile/ui/timeline_page.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _contract = '../../tests/fixtures/personal-agent/v1/contract/valid';
const _pageSize = 8;
const _widths = [390.0, 320.0];
// A system face with both Latin and CJK glyphs; the test renderer has no fallback fonts.
const _fonts = [
  '/System/Library/Fonts/Hiragino Sans GB.ttc',
  '/System/Library/Fonts/Supplemental/Arial Unicode.ttf',
  '/usr/share/fonts/opentype/noto/NotoSansCJK-Regular.ttc',
];

Map<String, dynamic> _json(String path) =>
    Map<String, dynamic>.from(jsonDecode(File(path).readAsStringSync()) as Map);

Map<String, dynamic> _entry(Map card, int index) => {
  'key': card['id'] ?? 'card-$index',
  'kind': 'timeline',
  'text': card['title'],
  'observed_at': card['observed_at'],
  'time': card['time'],
  'evidence_ids': <String>[],
  if (card['historical'] is bool) 'historical': card['historical'],
  'brief': {
    for (final field in card.keys)
      if (!const {'time', 'observed_at'}.contains(field)) field: card[field],
  },
};

({List<Map> cards, List<Map> entries, Object? opening, Map profile}) _load() {
  final path = Platform.environment['NOVA_PREVIEW_DATA'];
  if (path != null && path.isNotEmpty) {
    final data = _json(path);
    final timeline = data['timeline'] is Map ? data['timeline'] as Map : {};
    final profile = data['profile'] is Map ? data['profile'] as Map : {};
    return (
      cards: [
        for (final card in timeline['cards'] is List ? timeline['cards'] : [])
          if (card is Map) card,
      ],
      entries: [
        for (final entry
            in timeline['entries'] is List ? timeline['entries'] : [])
          if (entry is Map) entry,
      ],
      opening: timeline['opening'],
      profile: profile['draft'] is Map ? profile['draft'] as Map : profile,
    );
  }
  final files = Directory(_contract).listSync().whereType<File>().toList()
    ..sort((a, b) => a.path.compareTo(b.path));
  String name(File file) => file.uri.pathSegments.last;
  return (
    cards: [
      for (final file in files)
        if (name(file).startsWith('card-')) _json(file.path),
    ],
    entries: const [],
    opening: _json('$_contract/feed-with-opening.json')['opening'],
    profile: _json('$_contract/profile-full.json'),
  );
}

/// The profile sections as the workbench page lays them out (its `_profile`
/// is private to a store-bound page): about, recent work, then the tags.
Widget _profilePage(Map profile, String language, DateTime now) {
  String t(String text) => tr(language, text);
  final raw = profile['about'];
  final about = '${raw is Map ? raw['text'] ?? '' : raw ?? ''}'.trim();
  final work = [
    for (final item in profile['work'] is List ? profile['work'] as List : [])
      if (item is Map) item,
  ];
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      NovaSection(
        header: t('About me'),
        footer: t(
          about.isNotEmpty || work.isNotEmpty
              ? 'Drafted by NearSide from your recent work.'
              : 'NearSide will draft one after reading your sources.',
        ),
        margin: const EdgeInsets.only(bottom: 10),
        children: [
          Container(
            width: double.infinity,
            padding: const EdgeInsets.fromLTRB(16, 13, 16, 13),
            child: Text(
              about.isEmpty ? t('Tell NearSide about yourself') : about,
              style: TextStyle(
                fontSize: 15,
                height: 1.5,
                color: about.isEmpty ? Nova.tertiary : Nova.text,
              ),
            ),
          ),
        ],
      ),
      if (work.isNotEmpty)
        NovaSection(
          header: t('Recently working on'),
          margin: const EdgeInsets.only(bottom: 10),
          children: [
            for (final item in work)
              NovaTile(
                title: '${item['title'] ?? ''}',
                titleLines: 1,
                subtitle: Text('${item['text'] ?? ''}'),
              ),
          ],
        ),
      NovaSection(
        margin: EdgeInsets.zero,
        children: [
          Padding(
            padding: const EdgeInsets.all(16),
            child: Align(
              alignment: Alignment.centerLeft,
              child: ProfileTags(
                key: UniqueKey(),
                scope: 'preview',
                now: now,
                keywords: profileKeywordItems(profile['keywords']),
                interests: profileInterestItems(
                  profile['interest_items'] is List &&
                          (profile['interest_items'] as List).isNotEmpty
                      ? profile['interest_items']
                      : profile['interests'],
                ),
                language: language,
              ),
            ),
          ),
        ],
      ),
    ],
  );
}

/// The lines of the profile page the review page can point at.
List<String> _profileTexts(Map profile) {
  String text(Object? value) => '${value ?? ''}'.trim();
  List items(String key) => profile[key] is List ? profile[key] as List : [];
  return [
    for (final item in items('work'))
      if (item is Map && text(item['title']).isNotEmpty) text(item['title']),
    for (final item in items('keywords'))
      if (item is Map && text(item['text']).isNotEmpty) text(item['text']),
    for (final item in items('interests'))
      if (item is Map && text(item['label']).isNotEmpty) text(item['label']),
  ];
}

void main() {
  final out = Platform.environment['NOVA_PREVIEW_OUT'] ?? '';
  final review = Platform.environment['NOVA_PREVIEW_REVIEW'] == '1';
  final asOf = DateTime.tryParse(
    Platform.environment['NOVA_PREVIEW_AS_OF'] ?? '',
  );
  final now = asOf ?? DateTime.now();
  final shots = <({String file, String page, String language, double width})>[];
  final manifest = <Map<String, Object?>>[];

  setUpAll(() async {
    final face = _fonts.map(File.new).firstWhere((file) => file.existsSync());
    final bytes = ByteData.sublistView(await face.readAsBytes());
    for (final family in [
      'Roboto',
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
      '.SF Pro Text',
      '.SF Pro Display',
    ]) {
      await (FontLoader(family)..addFont(Future.value(bytes))).load();
    }
    final packages =
        jsonDecode(
              await File('.dart_tool/package_config.json').readAsString(),
            )['packages']
            as List;
    final config = File('.dart_tool/package_config.json').absolute.uri;
    Uri root(String package) => config.resolve(
      '${packages.singleWhere((p) => p['name'] == package)['rootUri']}/',
    );
    Future<void> icons(String family, File file) async => (FontLoader(
      family,
    )..addFont(file.readAsBytes().then(ByteData.sublistView))).load();
    await icons(
      'MaterialIcons',
      File.fromUri(
        root('flutter').resolve(
          '../../bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
        ),
      ),
    );
    await icons(
      'packages/cupertino_icons/CupertinoIcons',
      File.fromUri(
        root('cupertino_icons').resolve('assets/CupertinoIcons.ttf'),
      ),
    );
    await icons(
      'packages/lucide_icons_flutter/Lucide',
      File.fromUri(root('lucide_icons_flutter').resolve('assets/lucide.ttf')),
    );
  });

  Future<void> shoot(
    WidgetTester tester,
    Widget child, {
    required String page,
    required String language,
    required double width,
    List<String> cardKeys = const [],
    List<String> texts = const [],
  }) async {
    final boundary = GlobalKey();
    tester.view.devicePixelRatio = 2;
    tester.view.physicalSize = Size(width * 2, 40000);
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
      MaterialApp(
        debugShowCheckedModeBanner: false,
        theme: novaTheme(),
        home: Scaffold(
          body: SingleChildScrollView(
            child: RepaintBoundary(
              key: boundary,
              child: ColoredBox(
                color: Nova.page,
                child: Padding(padding: const EdgeInsets.all(16), child: child),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final render =
        boundary.currentContext!.findRenderObject()! as RenderRepaintBoundary;
    final file = '$page-$language-${width.toInt()}.png';
    if (review) {
      Map<String, double>? rect(Finder finder) {
        if (finder.evaluate().isEmpty) return null;
        final box = tester.renderObject<RenderBox>(finder.first);
        final at = render.globalToLocal(box.localToGlobal(Offset.zero));
        return {
          'top': at.dy,
          'left': at.dx,
          'width': box.size.width,
          'height': box.size.height,
        };
      }

      manifest.add({
        'file': file,
        'page': page,
        'width': render.size.width,
        'height': render.size.height,
        'cards': [
          for (final key in cardKeys)
            if (rect(find.byKey(ValueKey('timeline-card-$key'))) case final r?)
              {'key': key, ...r},
        ],
        'texts': [
          for (final text in texts)
            if (rect(find.textContaining(text, findRichText: true))
                case final r?)
              {'text': text, ...r},
        ],
      });
    }
    await tester.runAsync(() async {
      final image = await render.toImage(pixelRatio: 2);
      final png = await image.toByteData(format: ui.ImageByteFormat.png);
      await File('$out/$file').writeAsBytes(png!.buffer.asUint8List());
    });
    shots.add((file: file, page: page, language: language, width: width));
  }

  testWidgets('card preview', (tester) async {
    if (out.isEmpty) {
      fail('Set NOVA_PREVIEW_OUT to a directory outside the repository.');
    }
    // Private content never lands in the working tree, symlinks included:
    // the nearest existing ancestor of the output is resolved before creating it.
    final repo = Directory('../..').resolveSymbolicLinksSync();
    bool inRepo(FileSystemEntity entity) {
      var at = entity.absolute, rest = '';
      while (!at.existsSync()) {
        rest = '/${at.uri.pathSegments.lastWhere((s) => s.isNotEmpty)}$rest';
        at = at.parent;
      }
      return '${at.resolveSymbolicLinksSync()}$rest/'.startsWith('$repo/');
    }

    final source = Platform.environment['NOVA_PREVIEW_DATA'] ?? '';
    if (inRepo(Directory(out)) || source.isNotEmpty && inRepo(File(source))) {
      fail(
        'NOVA_PREVIEW_OUT and NOVA_PREVIEW_DATA must be outside the repository.',
      );
    }
    Directory(out).createSync(recursive: true);
    // ignore: invalid_use_of_visible_for_testing_member
    SharedPreferences.setMockInitialValues({});
    final data = _load();
    // Ordered as the page orders them, then paged for the screenshots.
    final entries = TimelineBriefs.order([
      ...data.entries,
      for (final (index, card) in data.cards.indexed) _entry(card, index),
    ], now);
    for (final language in review ? ['zh'] : ['zh', 'en']) {
      for (final width in review ? [390.0] : _widths) {
        for (var start = 0; start < entries.length; start += _pageSize) {
          final page = entries.skip(start).take(_pageSize).toList();
          await shoot(
            tester,
            // The page's own clock hook: today, ordering and countdowns.
            TimelineTodos(
              rows: const [],
              now: now,
              card: (context, row, {past = false}) => const SizedBox.shrink(),
              folded: (context, row) => const SizedBox.shrink(),
              child: TimelineBriefs(
                key: UniqueKey(),
                entries: page,
                language: language,
                opening: start == 0 ? data.opening : null,
                onAction: (_) {},
              ),
            ),
            cardKeys: [for (final entry in page) '${entry['key']}'],
            page:
                'timeline-${(start ~/ _pageSize + 1).toString().padLeft(2, '0')}',
            language: language,
            width: width,
          );
        }
        await shoot(
          tester,
          _profilePage(data.profile, language, now),
          texts: review ? _profileTexts(data.profile) : const [],
          page: 'profile',
          language: language,
          width: width,
        );
      }
    }
    if (review) {
      File('$out/manifest.json').writeAsStringSync(jsonEncode(manifest));
    }
    final list = jsonEncode([
      for (final shot in shots)
        {
          'file': shot.file,
          'page': shot.page,
          'language': shot.language,
          'width': shot.width,
        },
    ]);
    File('$out/index.html').writeAsStringSync('''
<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<title>Mobile card preview</title>
<style>
body{margin:0;font:14px system-ui;background:#e9ebee;color:#222}
header{position:sticky;top:0;display:flex;gap:12px;flex-wrap:wrap;align-items:center;padding:10px 16px;background:#fff;border-bottom:1px solid #d5d8dc}
main{display:flex;flex-direction:column;align-items:center;gap:16px;padding:16px}
img{display:block;max-width:100%;border-radius:12px;box-shadow:0 1px 6px #0002}
figure{margin:0}figcaption{margin:0 0 6px;color:#667}
@media(prefers-color-scheme:dark){body{background:#17191c;color:#ddd}header{background:#22252a;border-color:#333}}
</style>
<header><b>Mobile card preview</b>
<label>Page <select id="page"></select></label><label>Language <select id="language"></select></label><label>Width <select id="width"></select></label>
<span id="count"></span></header><main id="main"></main>
<script>
const shots=$list,pick={};
for(const key of ['page','language','width']){
 const select=document.getElementById(key),values=[...new Set(shots.map(s=>key==='page'?s.page.replace(/-\\d+\$/,''):String(s[key])))];
 select.innerHTML=values.map(v=>'<option>'+v+'</option>').join('');select.onchange=draw;pick[key]=select;
}
function draw(){
 const shown=shots.filter(s=>s.page.startsWith(pick.page.value)&&s.language===pick.language.value&&String(s.width)===pick.width.value);
 document.getElementById('count').textContent=shown.length+' image(s)';
 document.getElementById('main').innerHTML=shown.map(s=>'<figure><figcaption>'+s.page+'</figcaption><img src="'+s.file+'?'+Date.now()+'" style="width:'+s.width+'px"></figure>').join('');
}
draw();
</script>
''');
  });
}
