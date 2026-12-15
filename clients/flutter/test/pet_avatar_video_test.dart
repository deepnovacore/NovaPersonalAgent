import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/pet_avatar_video.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:video_player_platform_interface/video_player_platform_interface.dart';

Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  Canvas(recorder).drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xff237c68),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

/// The start of an ISO media file with [brand], padded to [length] bytes.
Uint8List _iso(String brand, {int length = 64}) {
  final bytes = Uint8List(length);
  bytes.setRange(0, 4, [0, 0, 0, 24]);
  bytes.setRange(4, 8, ascii.encode('ftyp'));
  bytes.setRange(8, 12, ascii.encode(brand));
  return bytes;
}

Future<Map<String, dynamic>> _persisted() async {
  final preferences = await SharedPreferences.getInstance();
  return jsonDecode(preferences.getString(petAvatarPreferenceKey)!)
      as Map<String, dynamic>;
}

/// Answers the player like a device would, and records what it was told.
class _FakePlayer extends VideoPlayerPlatform {
  final calls = <String>[];
  final _events = <int, StreamController<VideoEvent>>{};
  var _next = 0;
  bool fail = false;

  @override
  Future<void> init() async {}

  @override
  Future<int?> createWithOptions(VideoCreationOptions options) async {
    final id = _next++;
    final events = _events[id] = StreamController<VideoEvent>();
    calls.add('create');
    scheduleMicrotask(() {
      if (fail) {
        events.addError(
          PlatformException(code: 'unplayable', message: 'unplayable'),
        );
      } else {
        events.add(
          VideoEvent(
            eventType: VideoEventType.initialized,
            duration: const Duration(seconds: 4),
            size: const Size(512, 512),
          ),
        );
      }
    });
    return id;
  }

  @override
  Stream<VideoEvent> videoEventsFor(int playerId) => _events[playerId]!.stream;

  @override
  Future<void> dispose(int playerId) async {
    calls.add('dispose');
    await _events.remove(playerId)?.close();
  }

  @override
  Future<void> play(int playerId) async => calls.add('play');

  @override
  Future<void> pause(int playerId) async => calls.add('pause');

  @override
  Future<void> setLooping(int playerId, bool looping) async {}

  @override
  Future<void> setVolume(int playerId, double volume) async =>
      calls.add('volume $volume');

  @override
  Future<void> setMixWithOthers(bool mixWithOthers) async =>
      calls.add('mix $mixWithOthers');

  @override
  Future<void> setPreventsDisplaySleepDuringVideoPlayback(
    int playerId,
    bool prevents,
  ) async => calls.add('awake $prevents');

  @override
  Future<void> setPlaybackSpeed(int playerId, double speed) async {}

  @override
  Future<void> seekTo(int playerId, Duration position) async {}

  @override
  Future<Duration> getPosition(int playerId) async => Duration.zero;

  @override
  Widget buildViewWithOptions(VideoViewOptions options) =>
      const SizedBox(key: ValueKey('fake.video'));
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;
  late Uint8List poster;

  setUpAll(() async {
    poster = await _png(64, 64);
  });

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp('nova-pet-video-');
  });

  tearDown(() async {
    if (support.existsSync()) await support.delete(recursive: true);
  });

  PetAvatarStore storeWith(
    Uint8List? Function() pick, {
    PetAvatarVideoInfo? info = (
      duration: const Duration(seconds: 6),
      size: const Size(720, 1280),
    ),
    bool posterWrites = true,
    Future<bool> Function(String video, String into)? shrink,
  }) => PetAvatarStore(
    supportDirectory: () async => support,
    pickImage: () async => pick(),
    probeVideo: (_) async => info,
    writePoster: (video, path) async {
      if (!posterWrites) return false;
      await File(path).writeAsBytes(poster);
      return true;
    },
    shrinkVideo: shrink,
  );

  List<String> names() =>
      support.listSync().map((e) => e.path.split('/').last).toList()..sort();

  group('petAvatarVideoExtension', () {
    test('reads MP4 and QuickTime, not HEIF or AVIF stills', () {
      expect(petAvatarVideoExtension(_iso('isom')), 'mp4');
      expect(petAvatarVideoExtension(_iso('mp42')), 'mp4');
      expect(petAvatarVideoExtension(_iso('qt  ')), 'mov');
      expect(petAvatarVideoExtension(_iso('heic')), isNull);
      expect(petAvatarVideoExtension(_iso('avif')), isNull);
      expect(petAvatarVideoExtension(Uint8List(8)), isNull);
    });
  });

  test('an idle MP4 is kept as it is, with a first-frame poster', () async {
    final store = storeWith(() => _iso('isom'));
    expect(await store.pickCustomImage(), isTrue);
    final path = store.customPath!;
    expect(path, endsWith('.mp4'));
    expect(store.isVideo, isTrue);
    expect(
      store.posterPath,
      '${path.substring(0, path.length - 4)}-poster.png',
    );
    expect(store.stillPath, store.posterPath);
    expect(File(store.posterPath!).existsSync(), isTrue);
    expect(await _persisted(), {
      'mode': 'custom',
      'path': path,
      'kind': 'video',
    });
    store.dispose();
  });

  test('a large video is shrunk to an MP4 and the original removed', () async {
    final shrunk = <String>[];
    final store = storeWith(
      () => _iso('qt  '),
      shrink: (video, into) async {
        shrunk.add(video);
        // The platform answers false for what it wrote itself.
        if (!video.endsWith('.mov')) return false;
        await File(into).writeAsBytes(_iso('isom'));
        return true;
      },
    );
    expect(await store.pickCustomImage(), isTrue);
    final path = store.customPath!;
    expect(path, endsWith('.mp4'));
    expect(shrunk.single, endsWith('.mov'));
    expect(
      names(),
      [path.split('/').last, store.posterPath!.split('/').last]..sort(),
    );
    expect((await _persisted())['path'], path);
    store.dispose();
  });

  test('a video that cannot be shrunk is kept as it is', () async {
    final store = storeWith(
      () => _iso('qt  '),
      shrink: (video, into) async {
        await File(into).writeAsBytes([1]);
        throw PlatformException(code: 'avatar_video_shrink_failed');
      },
    );
    expect(await store.pickCustomImage(), isTrue);
    expect(store.customPath, endsWith('.mov'));
    expect(names(), hasLength(2));
    store.dispose();
  });

  test('a video stored whole before is shrunk once on load', () async {
    final first = storeWith(() => _iso('qt  '));
    expect(await first.pickCustomImage(), isTrue);
    final old = first.customPath!;
    first.dispose();

    final calls = <String>[];
    final second = storeWith(
      () => null,
      shrink: (video, into) async {
        calls.add(video);
        if (!video.endsWith('.mov')) return false;
        await File(into).writeAsBytes(_iso('isom'));
        return true;
      },
    );
    await second.load();
    for (var i = 0; i < 20 && second.customPath == old; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(second.customPath, endsWith('.mp4'));
    expect(second.error, isNull);
    expect(File(old).existsSync(), isFalse);
    expect(names().where((n) => n.startsWith('.shrink')), isEmpty);
    expect((await _persisted())['path'], second.customPath);
    second.dispose();
  });

  test('a reset during the stored video\'s migration wins, and the '
      'migrated copy is removed', () async {
    final first = storeWith(() => _iso('qt  '));
    expect(await first.pickCustomImage(), isTrue);
    first.dispose();

    final probing = Completer<void>(), release = Completer<void>();
    final second = PetAvatarStore(
      supportDirectory: () async => support,
      pickImage: () async => null,
      probeVideo: (path) async {
        if (path.endsWith('.mp4')) {
          probing.complete();
          await release.future;
        }
        return (
          duration: const Duration(seconds: 6),
          size: const Size(720, 1280),
        );
      },
      writePoster: (video, path) async {
        await File(path).writeAsBytes(poster);
        return true;
      },
      shrinkVideo: (video, into) async {
        if (!video.endsWith('.mov')) return false;
        await File(into).writeAsBytes(_iso('isom'));
        return true;
      },
    );
    await second.load();
    await probing.future;
    await second.resetToDefault();
    release.complete();
    for (var i = 0; i < 20 && names().isNotEmpty; i++) {
      await Future<void>.delayed(const Duration(milliseconds: 10));
    }
    expect(second.customPath, isNull);
    expect(second.error, isNull);
    expect((await _persisted())['mode'], isNot('custom'));
    expect(names(), isEmpty);
    second.dispose();
  });

  test('a QuickTime video from the photo library is kept as .mov', () async {
    final store = storeWith(() => _iso('qt  '));
    expect(await store.pickCustomImage(), isTrue);
    expect(store.customPath, endsWith('.mov'));
    expect(store.isVideo, isTrue);
    store.dispose();
  });

  test('a still portrait is persisted as kind image', () async {
    final png = await _png(40, 40);
    final store = storeWith(() => png);
    expect(await store.pickCustomImage(), isTrue);
    expect(store.isVideo, isFalse);
    expect(store.posterPath, isNull);
    expect(store.stillPath, store.customPath);
    expect((await _persisted())['kind'], 'image');
    store.dispose();
  });

  for (final (name, info, code) in [
    (
      'longer than 15 s',
      (duration: const Duration(seconds: 16), size: const Size(720, 720)),
      'video_too_long',
    ),
    (
      'smaller than 256 on its short side',
      (duration: const Duration(seconds: 5), size: const Size(200, 640)),
      'video_too_small',
    ),
    ('that does not play', null, 'video_decode_failed'),
  ]) {
    test('a video $name is refused and leaves nothing behind', () async {
      final png = await _png(40, 40);
      Uint8List next = png;
      final store = storeWith(() => next, info: info);
      expect(await store.pickCustomImage(), isTrue);
      final before = store.customPath;
      next = _iso('isom');
      expect(await store.pickCustomImage(), isFalse);
      expect(store.error, code);
      expect(store.customPath, before);
      expect(names(), [before!.split('/').last]);
      store.dispose();
    });
  }

  test('a video whose poster cannot be written is refused', () async {
    final store = storeWith(() => _iso('isom'), posterWrites: false);
    expect(await store.pickCustomImage(), isFalse);
    expect(store.error, 'video_decode_failed');
    expect(names(), isEmpty);
    store.dispose();
  });

  test('a video over 8 MB is refused as a video', () async {
    final store = storeWith(
      () => _iso('isom', length: petAvatarMaxInputBytes + 1),
    );
    expect(await store.pickCustomImage(), isFalse);
    expect(store.error, 'video_too_large');
    store.dispose();
  });

  test('replacing or resetting a video removes its poster too', () async {
    final png = await _png(40, 40);
    Uint8List next = _iso('isom');
    final store = storeWith(() => next);
    expect(await store.pickCustomImage(), isTrue);
    next = png;
    expect(await store.pickCustomImage(), isTrue);
    expect(names(), [store.customPath!.split('/').last]);
    next = _iso('isom');
    expect(await store.pickCustomImage(), isTrue);
    await store.resetToDefault();
    expect(names(), isEmpty);
    store.dispose();
  });

  test(
    'undo sets a video aside with its poster and brings both back',
    () async {
      final store = storeWith(() => _iso('isom'));
      expect(await store.pickCustomImage(), isTrue);
      final undo = await store.installImage(await _png(40, 40));
      expect(undo, isNotNull);
      expect(names().where((n) => n.endsWith('-poster.png')), hasLength(1));
      expect(await store.restore(undo!), isTrue);
      expect(store.isVideo, isTrue);
      expect(File(store.posterPath!).existsSync(), isTrue);
      expect(names(), hasLength(2));
      store.dispose();
    },
  );

  test('a stored video loads with its poster as the still', () async {
    final video = File('${support.path}/pet-avatar-1.mp4')
      ..writeAsBytesSync(_iso('isom'));
    File(petAvatarPosterOf(video.path)).writeAsBytesSync(poster);
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({
        'mode': 'custom',
        'path': video.path,
        'kind': 'video',
      }),
    });
    final store = storeWith(() => null);
    await store.load();
    expect(store.isVideo, isTrue);
    expect(store.stillPath, petAvatarPosterOf(video.path));
    store.dispose();
  });

  group('PetAvatar with an idle video', () {
    late _FakePlayer player;
    late PetAvatarStore store;

    setUp(() {
      player = _FakePlayer();
      VideoPlayerPlatform.instance = player;
    });

    // The player's teardown finishes outside the fake clock.
    Future<void> settle(WidgetTester tester) async {
      await tester.runAsync(
        () => Future<void>.delayed(const Duration(milliseconds: 20)),
      );
      await tester.pump();
    }

    Future<void> install(WidgetTester tester) async {
      store = storeWith(() => _iso('isom'));
      await tester.runAsync(store.pickCustomImage);
      addTearDown(store.dispose);
    }

    Widget host(double size, {bool reduceMotion = false, bool shown = true}) =>
        MaterialApp(
          home: MediaQuery(
            data: MediaQueryData(disableAnimations: reduceMotion),
            child: TickerMode(
              enabled: shown,
              child: Center(
                child: PetAvatar(store: store, size: size),
              ),
            ),
          ),
        );

    testWidgets('small sizes show the poster and open no player', (
      tester,
    ) async {
      await install(tester);
      await tester.pumpWidget(host(36));
      expect(find.byType(PetAvatarVideo), findsNothing);
      final image = tester.widget<Image>(find.byType(Image));
      expect((image.image as ResizeImage).imageProvider, isA<FileImage>());
      expect(
        ((image.image as ResizeImage).imageProvider as FileImage).file.path,
        store.posterPath,
      );
      expect(player.calls, isEmpty);
    });

    testWidgets('reduced motion shows the poster', (tester) async {
      await install(tester);
      await tester.pumpWidget(host(96, reduceMotion: true));
      expect(find.byType(PetAvatarVideo), findsNothing);
      expect(player.calls, isEmpty);
    });

    testWidgets('plays muted, never keeps the screen awake, and pauses in '
        'the background and when covered', (tester) async {
      await install(tester);
      await tester.pumpWidget(host(96));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fake.video')), findsOneWidget);
      expect(player.calls, contains('mix true'));
      expect(player.calls, contains('awake false'));
      expect(player.calls, contains('volume 0.0'));
      expect(player.calls.last, 'play');

      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      await tester.pump();
      expect(player.calls.last, 'pause');
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pump();
      expect(player.calls.last, 'play');

      await tester.pumpWidget(host(96, shown: false));
      await tester.pump();
      expect(player.calls.last, 'pause');

      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(player.calls.last, 'dispose');
    });

    testWidgets('avatars of one video share one player', (tester) async {
      await install(tester);
      Widget both({bool second = true, bool firstShown = true}) => MaterialApp(
        home: Column(
          children: [
            TickerMode(
              enabled: firstShown,
              child: PetAvatar(store: store, size: 96),
            ),
            if (second) PetAvatar(store: store, size: 116),
          ],
        ),
      );
      await tester.pumpWidget(both());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fake.video')), findsNWidgets(2));
      expect(player.calls.where((c) => c == 'create'), hasLength(1));
      expect(player.calls.last, 'play');

      // One still shown keeps it playing; none shown pauses it.
      await tester.pumpWidget(both(firstShown: false));
      await tester.pump();
      expect(player.calls.last, 'play');
      await tester.pumpWidget(both(second: false, firstShown: false));
      await tester.pump();
      expect(player.calls.last, 'pause');
      expect(player.calls, isNot(contains('dispose')));

      await tester.pumpWidget(const SizedBox());
      await settle(tester);
      expect(player.calls.where((c) => c == 'create'), hasLength(1));
      expect(player.calls.last, 'dispose');
    });

    testWidgets('a newly shown avatar tries a failed video again', (
      tester,
    ) async {
      await install(tester);
      player.fail = true;
      Widget both({bool second = false}) => MaterialApp(
        home: Column(
          children: [
            PetAvatar(store: store, size: 96),
            if (second) PetAvatar(store: store, size: 116),
          ],
        ),
      );
      await tester.pumpWidget(both());
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fake.video')), findsNothing);
      // The file plays now: a second avatar of it opens a new player that
      // both show.
      player.fail = false;
      await tester.pumpWidget(both(second: true));
      await tester.pumpAndSettle();
      expect(player.calls.where((c) => c == 'create'), hasLength(2));
      expect(find.byKey(const ValueKey('fake.video')), findsNWidgets(2));
      await tester.pumpWidget(const SizedBox());
      await settle(tester);
    });

    testWidgets('a video that cannot play keeps the poster', (tester) async {
      await install(tester);
      player.fail = true;
      await tester.pumpWidget(host(96));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('fake.video')), findsNothing);
      expect(find.byType(Image), findsOneWidget);
      await settle(tester);
      expect(player.calls, contains('dispose'));
    });
  });
}
