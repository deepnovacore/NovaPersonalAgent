import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/agent_core/background_execution.dart';
import 'package:nova_mobile/context/host_cards.dart';
import 'package:nova_mobile/context/profile_stage_events.dart';
import 'package:nova_mobile/permissions/system_permissions.dart';
import 'package:nova_mobile/personal/local_life.dart';
import 'package:nova_mobile/photos/photo_evidence_source.dart';
import 'package:nova_mobile/photos/photo_index.dart';
import 'package:nova_mobile/photos/photo_insight.dart';
import 'package:nova_mobile/photos/photo_summary.dart';
import 'package:nova_mobile/ui/connector_row.dart';
import 'package:nova_mobile/ui/connectors_page.dart';
import 'package:nova_mobile/ui/profile/photo_bubbles.dart';
import 'package:nova_mobile/ui/profile/profile_page.dart';
import 'package:nova_mobile/ui/profile/profile_view.dart';
import 'package:nova_mobile/ui/progress_phrases.dart';

class _Memory implements LifePersistence {
  String? value;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String value) async => this.value = value;
}

class _Lease extends BackgroundExecution {
  int begun = 0, ended = 0;
  @override
  Future<void> begin(void Function() onExpired) async => begun++;
  @override
  Future<void> progress(int units, String phase) async {}
  @override
  Future<void> end({required bool success}) async => ended++;
}

/// A photo library of [assets] (id → millis), all tagged alike.
class _Native implements PhotoNative {
  _Native(this.assets, {this.access = 'granted'});
  final Map<String, int> assets;
  String access;
  String? stopAfterFirst;
  Future<void> Function()? beforeAnswer;
  final analyzed = <List<String>>[];
  final tokens = <String?>[];
  final owners = <String>[];
  bool? places;

  @override
  Future<Map<String, dynamic>> status() async => {'access': access};
  @override
  Future<Map<String, dynamic>> pending({String? token, int days = 90}) async {
    tokens.add(token);
    return {
      'ids': assets.keys.toList(),
      'updated': const [],
      'token': 'token-${tokens.length}',
    };
  }

  @override
  Future<Map<String, dynamic>> analyze(
    List<String> ids, {
    required bool places,
    required String language,
    String owner = '',
  }) async {
    analyzed.add(ids);
    owners.add(owner);
    this.places = places;
    final before = beforeAnswer;
    beforeAnswer = null;
    await before?.call();
    return {
      'items': [
        for (final id in ids)
          if (assets[id] case final at?)
            {
              'id': id,
              'at': at,
              'labels': ['lake', 'sunset_sunrise', 'structure'],
              'faces': id.hashCode.isEven ? 2 : 0,
              'pets': 0,
              if (places) 'place': '西湖',
            }
          else
            {'id': id, 'missing': true},
      ],
      'stopped': analyzed.length == 1 ? stopAfterFirst : null,
    };
  }

  @override
  Future<bool> openPhotos() async => true;
  @override
  Future<bool> manageLimited() async => true;
  void Function()? changed;
  @override
  void listen(void Function() onChanged) => changed = onChanged;
  bool placesAllowed = true;
  final placesBy = <String, bool>{};
  @override
  Future<void> setPlaces(bool allowed, {String owner = ''}) async {
    placesAllowed = allowed;
    placesBy[owner] = allowed;
  }
}

class _FailingNative extends _Native {
  _FailingNative(super.assets);
  bool failPending = true;
  @override
  Future<Map<String, dynamic>> pending({String? token, int days = 90}) async {
    if (failPending) throw StateError('pending failed');
    return super.pending(token: token, days: days);
  }
}

class _ResetNative extends _Native {
  _ResetNative(super.assets);
  bool resetNext = false;
  @override
  Future<Map<String, dynamic>> pending({String? token, int days = 90}) async {
    final reply = await super.pending(token: token, days: days);
    if (!resetNext) return reply;
    resetNext = false;
    return {...reply, 'reset': true};
  }
}

final _now = DateTime(2026, 11, 27, 10);
int _at(int day, [int hour = 15]) =>
    DateTime(2026, 11, day, hour).millisecondsSinceEpoch;

PhotoIndexer _indexer(
  _Native native, {
  _Memory? memory,
  bool Function()? foreground,
  int batch = 2,
}) => PhotoIndexer(
  // Connected in this Space.
  index: PhotoIndex((memory ?? _Memory())..value ??= '{"v":1,"enabled":true}'),
  native: native,
  batch: batch,
  isForeground: foreground ?? () => true,
  lease: _Lease.new,
);

final _coordinate = RegExp(r'\d+\.\d{3,}');

void main() {
  connectorRows();
  profileSection();
  group('PhotoIndexer', () {
    test(
      'tags everything in batches and moves the token on when done',
      () async {
        final native = _Native({
          'a': _at(20),
          'b': _at(20, 16),
          'c': _at(21),
          'd': _at(25),
          'e': _at(26),
        });
        final memory = _Memory();
        final photos = _indexer(native, memory: memory);
        final growth = <int>[];
        photos.addListener(() {
          final count = photos.index
              .labelCounts(DateTime(2026, 8), _now)
              .fold<int>(0, (sum, c) => sum + c.count);
          if (growth.isEmpty || growth.last != count) growth.add(count);
        });
        await photos.run();
        expect(native.analyzed, [
          ['a', 'b'],
          ['c', 'd'],
          ['e'],
        ]);
        expect(photos.total, 5);
        expect(photos.done, isTrue);
        expect(photos.index.token, 'token-1');
        // The cloud grows with each batch.
        expect(growth, [0, 4, 8, 10]);
        // A second run only asks what changed.
        await photos.run();
        expect(native.tokens.last, 'token-1');
        expect(native.analyzed, hasLength(3));
        // Stored: dates, labels, place, counts; nothing else.
        final stored = jsonDecode(memory.value!) as Map;
        for (final row in (stored['assets'] as Map).values) {
          expect(
            (row as Map).keys.toSet().difference({'t', 'l', 'p', 'f', 'a'}),
            isEmpty,
          );
        }
      },
    );

    test('reads nothing without access', () async {
      final native = _Native({'a': _at(20)}, access: 'denied');
      final photos = _indexer(native);
      await photos.run();
      expect(native.tokens, isEmpty);
      expect(photos.index.length, 0);
      expect(photos.readable, isFalse);
    });

    test('limited access indexes only the selected photos', () async {
      // iOS hands out only the selected assets under limited access.
      final native = _Native({'picked': _at(22)}, access: 'limited');
      final photos = _indexer(native);
      await photos.run();
      expect(photos.access, PhotoAccess.limited);
      expect(photos.index.ids, ['picked']);
      expect(photos.total, 1);
    });

    test(
      'stops on low power; the next run starts from the first token',
      () async {
        final native = _Native({'a': _at(20), 'b': _at(21), 'c': _at(22)})
          ..stopAfterFirst = 'low_power';
        final photos = _indexer(native);
        await photos.run();
        expect(photos.paused, PhotoPause.lowPower);
        expect(photos.remaining, 1);
        // The token the first run started from, so edits to the photos
        // tagged so far reach the next run.
        expect(photos.index.token, 'token-1');
        await photos.run();
        expect(native.tokens, [null, 'token-1']);
        expect(photos.done, isTrue);
      },
    );

    test('leaving the screen finishes the batch under way and stops', () async {
      var onScreen = true;
      final native = _Native({'a': _at(20), 'b': _at(21), 'c': _at(22)});
      final photos = _indexer(native, foreground: () => onScreen);
      photos.addListener(() {
        if (photos.seen > 0) onScreen = false;
      });
      await photos.run();
      expect(native.analyzed, hasLength(1));
      expect(photos.paused, PhotoPause.background);
    });

    test('photos gone from the library leave the index', () async {
      final native = _Native({'a': _at(20), 'b': _at(21)});
      final photos = _indexer(native);
      await photos.run();
      native.assets.remove('a');
      await photos.run();
      expect(photos.index.ids, ['b']);
    });

    test('place names off: none asked for, none kept', () async {
      final native = _Native({'a': _at(20)});
      final photos = _indexer(native);
      await photos.index.open();
      await photos.index.setUsePlaces(false);
      await photos.run();
      expect(native.places, isFalse);
      expect(photos.index.records.single.place, isNull);
    });

    test('disconnect clears the index and stops tagging', () async {
      final native = _Native({'a': _at(20)});
      final memory = _Memory();
      final photos = _indexer(native, memory: memory);
      await photos.run();
      await photos.clear();
      expect(photos.index.length, 0);
      await photos.run();
      expect(native.analyzed, hasLength(1));
      final reopened = PhotoIndex(memory);
      await reopened.open();
      expect(reopened.enabled, isFalse);
    });
  });

  group('PhotoIndexer after review', () {
    test('a new Space tags nothing until Photos is connected there', () async {
      final native = _Native({'a': _at(20)});
      final photos = PhotoIndexer(
        index: PhotoIndex(_Memory()),
        native: native,
        isForeground: () => true,
        lease: _Lease.new,
      );
      await photos.run();
      expect(native.tokens, isEmpty);
      await photos.enable();
      await photos.run();
      expect(photos.index.ids, ['a']);
    });

    test('an incomplete change history tags everything again', () async {
      final native = _ResetNative({'a': _at(20), 'b': _at(21)});
      final photos = _indexer(native, batch: 10);
      await photos.run();
      native.resetNext = true;
      await photos.run();
      expect(native.analyzed.last, ['a', 'b']);
    });

    test('place names switched off mid-batch are not kept', () async {
      final native = _Native({'a': _at(20)});
      final photos = _indexer(native);
      native.beforeAnswer = () => photos.setUsePlaces(false);
      await photos.run();
      expect(native.places, isTrue);
      expect(native.placesAllowed, isFalse);
      expect(photos.index.records.single.place, isNull);
    });

    test(
      'place names turned back on are looked up for tagged photos',
      () async {
        final native = _Native({'a': _at(20)});
        final photos = _indexer(native);
        await photos.index.open();
        await photos.setUsePlaces(false);
        await photos.run();
        await photos.setUsePlaces(true);
        await photos.run();
        expect(native.analyzed, hasLength(2));
        expect(photos.index.records.single.place, '西湖');
        expect(photos.index.refill, isFalse);
      },
    );

    test('readers wait until a library change is reconciled', () async {
      final native = _Native({'a': _at(20), 'b': _at(21)});
      final photos = _indexer(native, batch: 1);
      await photos.run();
      native.assets.remove('b');
      native.beforeAnswer = () async {};
      photos.stop();
      // A change while idle starts a run; until it prunes, not reconciled.
      native.changed!();
      expect(photos.reconciled, isFalse);
      while (photos.running) {
        await pumpEventQueue();
      }
      expect(photos.reconciled, isTrue);
      expect(photos.index.ids, ['a']);
    });

    test('an index loaded from disk is unread until checked again', () async {
      // Tagged earlier; the selection may have shrunk while NearSide was closed.
      final memory = _Memory();
      final first = _indexer(
        _Native({'a': _at(20), 'b': _at(21)}),
        memory: memory,
      );
      await first.run();
      expect(first.index.length, 2);

      final native = _FailingNative({'a': _at(20)});
      final photos = _indexer(native, memory: memory);
      await photos.index.open();
      await photos.refreshAccess();
      expect(photos.readable, isTrue);
      expect(photos.reconciled, isFalse);
      // The check fails: the old index stays unread.
      await photos.run();
      expect(photos.reconciled, isFalse);
      native.failPending = false;
      await photos.run();
      expect(photos.reconciled, isTrue);
      expect(photos.index.ids, ['a']);
    });

    test('back on screen, the index is unread until checked again', () async {
      final native = _FailingNative({'a': _at(20), 'b': _at(21)})
        ..failPending = false;
      final photos = _indexer(native);
      await photos.run();
      expect(photos.reconciled, isTrue);
      // The selection shrank while NearSide was away; the check fails this time.
      native
        ..assets.remove('b')
        ..failPending = true;
      photos.recheck();
      expect(photos.reconciled, isFalse);
      while (photos.running) {
        await pumpEventQueue();
      }
      expect(photos.reconciled, isFalse);
      native.failPending = false;
      photos.recheck();
      while (photos.running) {
        await pumpEventQueue();
      }
      expect(photos.reconciled, isTrue);
      expect(photos.index.ids, ['a']);
    });

    test('each indexer has its own place switch on the native side', () async {
      final native = _Native({'a': _at(20)});
      final spaceA = _indexer(native);
      final spaceB = _indexer(native);
      await spaceA.index.open();
      await spaceA.setUsePlaces(false);
      await spaceB.run();
      expect(native.owners.toSet(), hasLength(1));
      final owner = native.owners.single;
      // B asks under its own name, which A's switch does not cover.
      expect(native.placesBy.keys, isNot(contains(owner)));
      expect(native.places, isTrue);
      expect(spaceB.index.records.single.place, '西湖');
    });

    test(
      'places turned back on mid-run are looked up by one more run',
      () async {
        final native = _Native({'a': _at(20), 'b': _at(21)});
        final photos = _indexer(native, batch: 1);
        await photos.index.open();
        await photos.setUsePlaces(false);
        native.beforeAnswer = () async {
          await photos.setUsePlaces(true);
        };
        await photos.run();
        while (photos.running) {
          await pumpEventQueue();
        }
        expect(photos.index.refill, isFalse);
        expect(photos.index.records.map((r) => r.place), everyElement('西湖'));
      },
    );

    test('disconnect waits for a queued follow-up run', () async {
      final native = _Native({'a': _at(20), 'b': _at(21)});
      final photos = _indexer(native, batch: 1);
      native.beforeAnswer = () async => native.changed!();
      final first = photos.run();
      await pumpEventQueue();
      await photos.clear();
      await first;
      await pumpEventQueue();
      expect(photos.index.length, 0);
      expect(photos.running, isFalse);
    });

    test('a library change during a run is picked up after it', () async {
      final native = _Native({'a': _at(20)});
      final photos = _indexer(native);
      native.beforeAnswer = () async {
        native.assets['b'] = _at(21);
        native.changed!();
      };
      await photos.run();
      // The follow-up run starts on its own.
      while (photos.running || photos.index.length < 2) {
        await pumpEventQueue();
      }
      expect(photos.index.ids.toSet(), {'a', 'b'});
      expect(photos.reconciled, isTrue);
    });
  });

  group('PhotoEvidenceSource', () {
    Future<PhotoIndex> indexed(Map<String, PhotoRecord> records) async {
      final index = PhotoIndex(_Memory());
      await index.open();
      await index.apply(records: records);
      return index;
    }

    test('one record per day, only whitelisted fields', () async {
      final index = await indexed({
        'a': PhotoRecord(
          at: DateTime(2026, 11, 20, 15),
          labels: const ['lake', 'sunset_sunrise', 'structure'],
          place: '西湖',
          faces: 3,
        ),
        'b': PhotoRecord(
          at: DateTime(2026, 11, 20, 17),
          labels: const ['lake', 'cat'],
          place: '西湖',
          pets: 1,
        ),
        'c': PhotoRecord(
          at: DateTime(2026, 10, 1, 9),
          labels: const ['mountain'],
          place: '千岛湖',
        ),
      });
      final source = PhotoEvidenceSource(() => index);
      expect(source.ready, isTrue);
      final rows = await source.read(DateTime(2026, 9, 1), _now);
      expect(rows, hasLength(2));
      final day = rows.last;
      expect(day['evidence_id'], 'local:photos:day:2026-11-20');
      expect(day['local_date'], '2026-11-20');
      expect(day['text'], '2026-11-20 · 西湖 · 2 张 · 湖、日落、猫 · 有人物 1 张 · 有宠物 1 张');
      for (final row in rows) {
        expect(row.keys.toSet().difference(photoRecordFields), isEmpty);
        expect(row['card'], isNull);
        final text = jsonEncode(row);
        expect(_coordinate.hasMatch(text), isFalse);
        expect(text, isNot(contains('"a"')));
        expect(text, isNot(contains('structure')));
      }
      expect(
        source.byIds(['local:photos:day:2026-11-20']).single['text'],
        day['text'],
      );
    });

    test('not ready and empty before the index opens', () async {
      final source = PhotoEvidenceSource(() => null);
      expect(source.ready, isFalse);
      expect(await source.read(DateTime(2026, 9), _now), isEmpty);
    });

    test('days write no timeline cards', () async {
      final index = await indexed({
        'a': PhotoRecord(
          at: DateTime(2026, 11, 20, 15),
          labels: const ['lake'],
          place: '西湖',
        ),
      });
      final source = PhotoEvidenceSource(() => index);
      final rows = await source.read(DateTime(2026, 11), _now);
      expect(rows, hasLength(1));
      expect(hostTimelineCards(rows, now: _now), isEmpty);
    });

    test('a timeline card resting on photos alone stays off the timeline', () {
      Map entry(List ids, {String kind = 'timeline'}) => {
        'kind': kind,
        'evidence_ids': ids,
      };
      expect(
        photoOnlyTimelineEntry(entry(['local:photos:day:2026-11-20'])),
        isTrue,
      );
      expect(
        photoOnlyTimelineEntry(
          entry(['local:photos:day:2026-11-20', 'local:calendar:e1']),
        ),
        isFalse,
      );
      expect(
        photoOnlyTimelineEntry(
          entry(['local:photos:day:2026-11-20'], kind: 'profile'),
        ),
        isFalse,
      );
      expect(photoOnlyTimelineEntry(entry([])), isFalse);
    });
  });

  test('photos.summary holds names, dates and counts only', () async {
    final index = PhotoIndex(_Memory());
    await index.open();
    await index.apply(
      records: {
        'asset-1': PhotoRecord(
          at: DateTime(2026, 11, 20, 15),
          labels: const ['lake', 'sunset_sunrise'],
          place: '西湖',
          faces: 1,
        ),
        'asset-2': PhotoRecord(
          at: DateTime(2026, 6, 1),
          labels: const ['beach'],
        ),
      },
    );
    final summary = photoSummary(index, {'start': '2026-01-01'}, now: _now);
    final text = jsonEncode(summary);
    expect(summary['photos'], 1); // Clamped to the 90 days indexed.
    expect(summary['labels'], [
      {'name': '日落', 'count': 1},
      {'name': '湖', 'count': 1},
    ]);
    expect(text, isNot(contains('asset-')));
    expect(_coordinate.hasMatch(text), isFalse);
    expect(photoSummary(null, const {}, now: _now)['available'], isFalse);
  });

  test('indexing phrase names the day and its count', () {
    expect(
      progressPhrase(
        const ProfileStageEvent('indexing', date: '2026-11-20', count: 23),
        'zh',
      ),
      '翻到 11月20日，那天拍了 23 张',
    );
    expect(
      progressPhrase(
        const ProfileStageEvent('indexing', date: '2026-11-20', count: 1),
        'en',
      ),
      'Up to Nov 20: 1 photo that day',
    );
  });

  test('bubbles never overlap and stay in the field', () {
    final bubbles = [
      for (var i = 0; i < 14; i++) (name: 'l$i', count: 140 - i * 9),
    ];
    const size = Size(326, 292);
    final placed = packBubbles(bubbles, size);
    expect(placed.length, greaterThanOrEqualTo(12));
    expect(placed.first.name, 'l0');
    for (final (i, a) in placed.indexed) {
      expect(a.center.dx - a.radius, greaterThanOrEqualTo(0));
      expect(a.center.dy - a.radius, greaterThanOrEqualTo(0));
      expect(a.center.dx + a.radius, lessThanOrEqualTo(size.width));
      expect(a.center.dy + a.radius, lessThanOrEqualTo(size.height));
      for (final b in placed.skip(i + 1)) {
        expect(
          (a.center - b.center).distance,
          greaterThanOrEqualTo(a.radius + b.radius),
        );
      }
    }
    // Same counts, same layout.
    expect(
      packBubbles(bubbles, size).map((b) => b.center),
      placed.map((b) => b.center),
    );
  });

  test('forgetting profile items keeps the photo labels', () {
    const photos = ProfilePhotos(
      labels: [
        PhotoCount('湖', 3, [(day: '2026-11-20', count: 3)]),
      ],
    );
    const view = ProfileView(photos: photos);
    expect(view.without({'interests:x'}).photos, same(photos));
    expect(view.hasContent, isTrue);
    // People alone, without any named label, still show.
    expect(const ProfilePhotos(people: 3).isEmpty, isFalse);
  });
}

class _Permissions implements PermissionBackend {
  _Permissions(this.current);
  final Map<PermissionPart, PermissionStatus> current;
  @override
  Future<Map<PermissionPart, PermissionStatus>> statuses() async =>
      Map.of(current);
  @override
  Future<Map<PermissionPart, PermissionStatus>> request(
    SystemPermission permission,
  ) async => Map.of(current);
}

void connectorRows() {
  test('Connectors: photos row asks first, then shows progress', () async {
    final photos = _indexer(_Native({'a': _at(20), 'b': _at(21)}));
    final undecided = PermissionCoordinator(
      backend: _Permissions({
        PermissionPart.photos: PermissionStatus.notDetermined,
      }),
      isForeground: () => true,
    );
    await undecided.refresh();
    final asking = systemConnectorItems(
      undecided,
      language: 'zh',
      photos: photos,
    ).single;
    expect(asking.id, 'photos');
    expect(asking.access, ConnectorAccess.notRequested);

    final granted = PermissionCoordinator(
      backend: _Permissions({PermissionPart.photos: PermissionStatus.granted}),
      isForeground: () => true,
    );
    await granted.refresh();
    await photos.run();
    final row = systemConnectorItems(
      granted,
      language: 'zh',
      photos: photos,
      onOpenPhotos: () {},
    ).single;
    expect(row.access, ConnectorAccess.connected);
    expect((row.end! as ConnectorState).text, '已连接');
    expect(row.onTap, isNotNull);

    // Without a tagger on this phone there is no row.
    expect(systemConnectorItems(granted, language: 'zh'), isEmpty);
  });
}

void profileSection() {
  testWidgets('profile: photo bubbles open the days they appear on', (
    tester,
  ) async {
    var opened = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ProfilePage(
            view: const ProfileView(
              local: true,
              photos: ProfilePhotos(
                labels: [
                  PhotoCount('湖', 28, [
                    (day: '2026-11-20', count: 23),
                    (day: '2026-11-02', count: 5),
                  ]),
                  PhotoCount('日落', 17, [(day: '2026-11-20', count: 17)]),
                ],
                places: [
                  PhotoCount('西湖', 23, [(day: '2026-11-20', count: 23)]),
                ],
                people: 8,
                seen: 640,
                total: 1820,
                indexing: true,
              ),
            ),
            photoProgress: const Text('翻到 11月20日，那天拍了 23 张'),
            onOpenPhotos: () => opened++,
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('照片里的你'), findsOneWidget);
    expect(find.bySemanticsLabel('已看 640 / 1,820 张'), findsOneWidget);
    expect(find.text('翻到 11月20日，那天拍了 23 张'), findsOneWidget);
    expect(find.text('西湖'), findsOneWidget);
    await tester.tap(find.bySemanticsLabel('湖，28 张'));
    await tester.pumpAndSettle();
    expect(find.text('近 90 天 28 张，在 2 天里'), findsOneWidget);
    expect(find.text('11月20日 周五'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('profile-photos-open')));
    await tester.pumpAndSettle();
    expect(opened, 1);
  });

  testWidgets('profile: an open photo sheet closes once photos are hidden', (
    tester,
  ) async {
    const shown = ProfileView(
      local: true,
      photos: ProfilePhotos(
        labels: [
          PhotoCount('湖', 28, [(day: '2026-11-20', count: 28)]),
        ],
      ),
    );
    final view = ValueNotifier<ProfileView>(shown);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ValueListenableBuilder<ProfileView>(
            valueListenable: view,
            builder: (_, value, _) => ProfilePage(view: value),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('湖'));
    await tester.pumpAndSettle();
    expect(find.text('近 90 天 28 张，在 1 天里'), findsOneWidget);
    // Another label changing leaves the sheet open.
    view.value = const ProfileView(
      local: true,
      photos: ProfilePhotos(
        labels: [
          PhotoCount('湖', 28, [(day: '2026-11-20', count: 28)]),
          PhotoCount('猫', 3, [(day: '2026-11-21', count: 3)]),
        ],
        people: 8,
        seen: 640,
        total: 1820,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('近 90 天 28 张，在 1 天里'), findsOneWidget);
    // Its own label shrinking (photos deselected) closes it.
    view.value = const ProfileView(
      local: true,
      photos: ProfilePhotos(
        labels: [
          PhotoCount('猫', 3, [(day: '2026-11-21', count: 3)]),
        ],
        people: 8,
        seen: 640,
        total: 1820,
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('近 90 天 28 张，在 1 天里'), findsNothing);
    await tester.tap(find.text('猫'));
    await tester.pumpAndSettle();
    expect(find.text('近 90 天 3 张，在 1 天里'), findsOneWidget);
    // Access revoked: the page drops the photos.
    view.value = const ProfileView(local: true);
    await tester.pumpAndSettle();
    expect(find.text('近 90 天 3 张，在 1 天里'), findsNothing);
    expect(find.text('照片里的你'), findsNothing);
  });
}
