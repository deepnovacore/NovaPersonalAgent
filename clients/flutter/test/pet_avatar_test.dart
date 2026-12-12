import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/space/space_storage.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _approvedSha256 =
    '46c56d8662338416c4bebd2917e1e05e4e44fa7a106447d3cc97c72e09b8bb46';
const _approvedIOSAsset =
    'packages/nova_audio/ios/nova_audio/Sources/nova_audio/Resources/nova_orb_avatar.png';

/// Creates a solid synthetic PNG so decode/resize tests do not depend on
/// checked-in photo fixtures.
Future<Uint8List> _png(int width, int height) async {
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder);
  canvas.drawRect(
    Rect.fromLTWH(0, 0, width.toDouble(), height.toDouble()),
    Paint()..color = const Color(0xff237c68),
  );
  canvas.drawCircle(
    Offset(width / 2, height / 2),
    math.min(width, height) / 3,
    Paint()..color = const Color(0xffffcc00),
  );
  final picture = recorder.endRecording();
  final image = await picture.toImage(width, height);
  picture.dispose();
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return data!.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
}

Future<(int, int)> _pngSize(Uint8List bytes) async {
  final codec = await ui.instantiateImageCodec(bytes);
  final frame = await codec.getNextFrame();
  final size = (frame.image.width, frame.image.height);
  frame.image.dispose();
  codec.dispose();
  return size;
}

Future<Map<String, dynamic>> _persisted() async {
  final preferences = await SharedPreferences.getInstance();
  return jsonDecode(preferences.getString(petAvatarPreferenceKey)!)
      as Map<String, dynamic>;
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory support;

  setUp(() async {
    SharedPreferences.setMockInitialValues({});
    support = await Directory.systemTemp.createTemp('nova-pet-avatar-');
  });

  tearDown(() async {
    if (support.existsSync()) await support.delete(recursive: true);
  });

  PetAvatarStore storeWith({
    Future<Uint8List?> Function()? pickImage,
    Future<bool> Function(String value)? writePreference,
  }) => PetAvatarStore(
    supportDirectory: () async => support,
    pickImage: pickImage,
    writePreference: writePreference,
  );

  test('bundled default avatar is the approved byte-identical copy', () async {
    final bundled = await File(petAvatarAsset).readAsBytes();
    final approved = await File(_approvedIOSAsset).readAsBytes();
    expect(bundled, equals(approved));
    expect(sha256.convert(bundled).toString(), _approvedSha256);
  });

  test('starts on the default avatar when nothing is stored', () async {
    final store = storeWith();
    await store.load();
    expect(store.loaded, isTrue);
    expect(store.mode, 'default');
    expect(store.hasCustom, isFalse);
    expect(store.customPath, isNull);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString(petAvatarPreferenceKey), isNull);
  });

  test(
    'installs a picked image as a bounded PNG and persists the path',
    () async {
      final source = await _png(1200, 600);
      final store = storeWith(pickImage: () async => source);
      await store.load();
      expect(await store.pickCustomImage(), isTrue);
      expect(store.mode, 'custom');
      expect(store.hasCustom, isTrue);
      expect(store.error, isNull);
      final path = store.customPath!;
      expect(path, startsWith('${support.path}/$petAvatarFilePrefix'));
      expect(path, endsWith('.png'));
      expect(File(path).existsSync(), isTrue);
      expect(await _pngSize(await File(path).readAsBytes()), (512, 256));
      final preferences = await SharedPreferences.getInstance();
      expect(jsonDecode(preferences.getString(petAvatarPreferenceKey)!), {
        'mode': 'custom',
        'path': path,
        'kind': 'image',
      });
    },
  );

  test('does not upscale images already within the bound', () async {
    final store = storeWith(pickImage: () async => _png(128, 128));
    await store.load();
    expect(await store.pickCustomImage(), isTrue);
    expect(await _pngSize(await File(store.customPath!).readAsBytes()), (
      128,
      128,
    ));
  });

  test(
    'replacing a photo installs a new versioned file and deletes the old one',
    () async {
      var image = await _png(120, 60);
      final store = storeWith(pickImage: () async => image);
      await store.load();
      expect(await store.pickCustomImage(), isTrue);
      final first = store.customPath!;
      image = await _png(80, 80);
      expect(await store.pickCustomImage(), isTrue);
      final second = store.customPath!;
      expect(second, isNot(first));
      expect(File(first).existsSync(), isFalse);
      expect(File(second).existsSync(), isTrue);
      expect(await _pngSize(await File(second).readAsBytes()), (80, 80));
    },
  );

  test('a failed replacement keeps the previous file and path', () async {
    var directory = support;
    final store = PetAvatarStore(
      supportDirectory: () async => directory,
      pickImage: () async => _png(64, 64),
    );
    await store.load();
    expect(await store.pickCustomImage(), isTrue);
    final previous = store.customPath!;
    // Force the next write to fail before it can touch the old file.
    final blocker = File('${support.path}/blocker')..writeAsStringSync('x');
    directory = Directory('${blocker.path}/nested');
    expect(await store.pickCustomImage(), isFalse);
    expect(store.error, 'image_failed');
    expect(store.customPath, previous);
    expect(File(previous).existsSync(), isTrue);
  });

  for (final rollbackSucceeds in [true, false]) {
    test(
      'a failed preference write restores its cache (rollback=$rollbackSucceeds)',
      () async {
        final preferences = await SharedPreferences.getInstance();
        var writes = 0;
        final store = storeWith(
          pickImage: () async => _png(64, 64),
          writePreference: (value) async {
            // SharedPreferences updates its cache even when the platform write fails.
            await preferences.setString(petAvatarPreferenceKey, value);
            writes++;
            return writes == 1 || (writes > 2 && rollbackSucceeds);
          },
        );
        await store.load();
        expect(await store.pickCustomImage(), isTrue);
        final previous = store.customPath!;
        expect(await store.pickCustomImage(), isFalse);
        expect(store.error, 'image_failed');
        expect(store.customPath, previous);
        expect(File(previous).existsSync(), isTrue);
        expect((await _persisted())['path'], previous);
        final reloaded = storeWith();
        await reloaded.load();
        expect(reloaded.customPath, previous);
        expect(
          support.listSync().whereType<File>().length,
          rollbackSucceeds ? 1 : 2,
          reason:
              'an unconfirmed rollback must keep the file it might still reference',
        );
      },
    );
  }

  test('a failed reset restores the cached custom avatar preference', () async {
    final preferences = await SharedPreferences.getInstance();
    var writes = 0;
    final store = storeWith(
      pickImage: () async => _png(64, 64),
      writePreference: (value) async {
        await preferences.setString(petAvatarPreferenceKey, value);
        return ++writes != 2;
      },
    );
    await store.load();
    expect(await store.pickCustomImage(), isTrue);
    final previous = store.customPath!;
    await store.resetToDefault();
    expect(store.error, 'image_failed');
    expect(store.customPath, previous);
    expect(File(previous).existsSync(), isTrue);
    expect((await _persisted())['path'], previous);
    final reloaded = storeWith();
    await reloaded.load();
    expect(reloaded.customPath, previous);
  });

  test('rejects gallery images larger than 8 MB', () async {
    final store = storeWith(
      pickImage: () async => Uint8List(petAvatarMaxInputBytes + 1),
    );
    await store.load();
    expect(await store.pickCustomImage(), isFalse);
    expect(store.error, 'image_too_large');
    expect(store.hasCustom, isFalse);
    expect(
      support.listSync().whereType<File>().where(
        (file) => file.path.split('/').last.startsWith(petAvatarFilePrefix),
      ),
      isEmpty,
    );
  });

  test('cancelling the picker keeps the current avatar', () async {
    final store = storeWith(pickImage: () async => null);
    await store.load();
    expect(await store.pickCustomImage(), isFalse);
    expect(store.error, isNull);
    expect(store.mode, 'default');
  });

  test('a corrupt image fails without changing the avatar', () async {
    final store = storeWith(
      pickImage: () async => Uint8List.fromList([1, 2, 3, 4]),
    );
    await store.load();
    expect(await store.pickCustomImage(), isFalse);
    expect(store.error, 'image_decode_failed');
    expect(store.mode, 'default');
  });

  test(
    'reset deletes the custom file and restores default preferences',
    () async {
      final store = storeWith(pickImage: () async => _png(300, 300));
      await store.load();
      expect(await store.pickCustomImage(), isTrue);
      final path = store.customPath!;
      await store.resetToDefault();
      expect(store.mode, 'default');
      expect(store.customPath, isNull);
      expect(File(path).existsSync(), isFalse);
      expect(await _persisted(), {'mode': 'default', 'path': null});
      // Resetting twice is safe.
      await store.resetToDefault();
      expect(store.mode, 'default');
    },
  );

  test('loads a stored custom path from preferences', () async {
    final file = File('${support.path}/${petAvatarFilePrefix}seed.png')
      ..writeAsBytesSync(await _png(64, 64));
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({'mode': 'custom', 'path': file.path}),
    });
    final store = storeWith();
    await store.load();
    expect(store.mode, 'custom');
    expect(store.customPath, file.path);
  });

  for (final raw in [
    'not json',
    '[]',
    '"custom"',
    '{"mode":"something"}',
    '{"mode":"custom"}',
    '{"mode":"custom","path":42}',
    '{"mode":"custom","path":""}',
  ]) {
    test('malformed preferences $raw fall back to default', () async {
      SharedPreferences.setMockInitialValues({petAvatarPreferenceKey: raw});
      final store = storeWith();
      await store.load();
      expect(store.mode, 'default');
      expect(store.loaded, isTrue);
    });
  }

  test('a stored path that no longer exists falls back to default', () async {
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({
        'mode': 'custom',
        'path': '${support.path}/missing.png',
      }),
    });
    final store = storeWith();
    await store.load();
    expect(store.mode, 'default');
    expect(store.customPath, isNull);
  });

  testWidgets(
    'PetAvatar renders the default asset with rounded decode bounds',
    (tester) async {
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetDevicePixelRatio);
      final store = storeWith();
      await store.load();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Center(child: PetAvatar(store: store, size: 64)),
          ),
        ),
      );
      final image = tester.widget<Image>(find.byType(Image));
      final resized = image.image as ResizeImage;
      expect(
        (resized.imageProvider as AssetImage).assetName,
        petAvatarAnimatedAsset,
      );
      expect(resized.width, 64);
      expect(image.width, 64);
      expect(image.height, 64);
      final clip = tester.widget<ClipRRect>(
        find.descendant(
          of: find.byType(PetAvatar),
          matching: find.byType(ClipRRect),
        ),
      );
      expect(clip.borderRadius, BorderRadius.circular(64 * .28));
    },
  );

  testWidgets('PetAvatar uses the installed custom file', (tester) async {
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetDevicePixelRatio);
    final store = storeWith(pickImage: () async => _png(200, 200));
    await store.load();
    // Image decode is real asynchronous engine work, so it must run outside
    // the fake-async test zone.
    expect(await tester.runAsync(store.pickCustomImage), isTrue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PetAvatar(store: store, size: 96)),
        ),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    final resized = image.image as ResizeImage;
    expect((resized.imageProvider as FileImage).file.path, store.customPath);
    // Test device pixel ratio is 1.
    expect(resized.width, 96);
  });

  testWidgets('PetAvatar falls back to the default asset for a corrupt file', (
    tester,
  ) async {
    final corrupt = File('${support.path}/${petAvatarFilePrefix}corrupt.png')
      ..writeAsBytesSync([1, 2, 3, 4]);
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({
        'mode': 'custom',
        'path': corrupt.path,
      }),
    });
    final store = storeWith();
    await tester.runAsync(store.load);
    expect(store.hasCustom, isTrue);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PetAvatar(store: store, size: 64)),
        ),
      ),
    );
    // The file exists but cannot decode; the error builder owns the fallback.
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as ResizeImage).imageProvider, isA<FileImage>());
    expect(image.errorBuilder, isNotNull);
    await tester.pump();
    expect(tester.takeException(), isNull);
  });

  testWidgets('PetAvatar falls back to the default asset for a missing file', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({
        'mode': 'custom',
        'path': '${support.path}/missing-${petAvatarFilePrefix}old.png',
      }),
    });
    final store = storeWith();
    await tester.runAsync(store.load);
    expect(store.hasCustom, isFalse);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: Center(child: PetAvatar(store: store, size: 64)),
        ),
      ),
    );
    final image = tester.widget<Image>(find.byType(Image));
    expect((image.image as ResizeImage).imageProvider, isA<AssetImage>());
  });

  test(
    'going back to the default sets the portrait aside and undoes',
    () async {
      final store = storeWith(pickImage: () async => _png(64, 64));
      await store.load();
      // Already the default: nothing to set aside.
      expect(await store.installDefault(), (installed: null, kept: null));
      expect(await store.pickCustomImage(), isTrue);
      final custom = store.customPath!;
      final undo = (await store.installDefault())!;
      expect(store.hasCustom, isFalse);
      expect(undo.installed, isNull);
      expect(File(custom).existsSync(), isFalse);
      expect(File(undo.kept!).existsSync(), isTrue);
      expect((await _persisted())['mode'], 'default');
      expect(await store.restore(undo), isTrue);
      expect(store.hasCustom, isTrue);
      expect(await _pngSize(await File(store.customPath!).readAsBytes()), (
        64,
        64,
      ));
      expect(await store.restore(undo), isFalse);
    },
  );

  test('another store of the Space loading keeps this one\'s undo', () async {
    final store = storeWith(pickImage: () async => _png(64, 64));
    await store.load();
    expect(await store.pickCustomImage(), isTrue);
    final undo = (await store.installDefault())!;
    // A second store of the same Space opens (another page, a call) and
    // tidies the folder on load.
    final other = PetAvatarStore(supportDirectory: () async => support);
    addTearDown(other.dispose);
    await other.load();
    // Its tidy runs unawaited after load.
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(File(undo.kept!).existsSync(), isTrue);
    expect(await store.restore(undo), isTrue);
    expect(store.hasCustom, isTrue);
  });

  test(
    'a pick saved while load checks an old preset copy is not undone',
    () async {
      // An old preset copy stored, so load reads the bundle to recognise it.
      final copy = File('${support.path}/${petAvatarFilePrefix}copy.webp')
        ..writeAsBytesSync(File('assets/pets/nova.webp').readAsBytesSync());
      final raw = jsonEncode({'mode': 'custom', 'path': copy.path});
      SharedPreferences.setMockInitialValues({petAvatarPreferenceKey: raw});
      final messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      final checking = Completer<void>(), gate = Completer<void>();
      messenger.setMockMessageHandler('flutter/assets', (message) async {
        if (!checking.isCompleted) checking.complete();
        await gate.future;
        final key = utf8.decode(message!.buffer.asUint8List());
        final bytes = File(Uri.decodeFull(key)).readAsBytesSync();
        return ByteData.sublistView(bytes);
      });
      addTearDown(
        () => messenger.setMockMessageHandler('flutter/assets', null),
      );
      final store = storeWith(pickImage: () async => _png(64, 64));
      final loading = store.load();
      await checking.future;
      // A pick asked for while load is still checking waits for it, so load's
      // cleanup can never undo the new portrait.
      final picking = store.pickCustomImage();
      gate.complete();
      await loading;
      expect(await picking, isTrue);
      expect(store.customPath, isNotNull);
      expect(store.customPath, isNot(copy.path));
      final preferences = await SharedPreferences.getInstance();
      expect(
        preferences.getString(petAvatarPreferenceKey),
        contains(store.customPath!),
      );
      expect(store.loaded, isTrue);
    },
  );

  test('going back to the default before load finishes sets aside the '
      'stored portrait', () async {
    final file = File('${support.path}/${petAvatarFilePrefix}seed.png')
      ..writeAsBytesSync(await _png(64, 64));
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({'mode': 'custom', 'path': file.path}),
    });
    final store = storeWith();
    final undo = (await store.installDefault())!;
    expect(store.hasCustom, isFalse);
    expect(undo.kept, isNotNull);
    expect((await _persisted())['mode'], 'default');
  });

  test(
    'two undos at once: the second is refused before it touches anything',
    () async {
      final store = storeWith(pickImage: () async => _png(64, 64));
      await store.load();
      expect(await store.pickCustomImage(), isTrue);
      final undo = (await store.installImage(await _png(32, 32)))!;
      final both = await Future.wait([
        store.restore(undo),
        store.restore(undo),
      ]);
      expect(both, [true, false]);
      expect(store.error, isNull);
      expect(await _pngSize(await File(store.customPath!).readAsBytes()), (
        64,
        64,
      ));
    },
  );

  test('an installed portrait undoes only while it is still showing, and '
      'set-aside files never outlive their undo', () async {
    final store = storeWith(pickImage: () async => _png(64, 64));
    await store.load();
    expect(await store.pickCustomImage(), isTrue);
    final first = store.customPath!;
    final undo = (await store.installImage(await _png(32, 32)))!;
    expect(undo.installed, store.customPath);
    // Set aside under the undo prefix, not deleted.
    expect(File(first).existsSync(), isFalse);
    expect(File(undo.kept!).existsSync(), isTrue);
    expect(undo.kept, contains(petAvatarUndoPrefix));
    expect(await store.restore(undo), isTrue);
    final restored = store.customPath!;
    expect(restored, isNot(contains(petAvatarUndoPrefix)));
    expect(await _pngSize(await File(restored).readAsBytes()), (64, 64));
    expect((await _persisted())['path'], restored);
    expect(File(undo.installed!).existsSync(), isFalse);
    // Once used, it is spent.
    expect(await store.restore(undo), isFalse);

    // A portrait chosen since wins: the older undo leaves it alone.
    final second = (await store.installImage(await _png(16, 16)))!;
    expect(await store.pickCustomImage(), isTrue);
    final newest = store.customPath!;
    expect(await store.restore(second), isFalse);
    expect(store.customPath, newest);
    expect(File(newest).existsSync(), isTrue);
    await store.discard(second);
    expect(File(second.kept!).existsSync(), isFalse);

    // Over the default, undo goes back to the default.
    await store.resetToDefault();
    final fromDefault = (await store.installImage(await _png(8, 8)))!;
    expect(fromDefault.kept, isNull);
    expect(await store.restore(fromDefault), isTrue);
    expect(store.hasCustom, isFalse);

    // A current file the store did not write is never moved or deleted.
    final foreign = File('${support.path}/someone-else.png')
      ..writeAsBytesSync(await _png(4, 4));
    SharedPreferences.setMockInitialValues({
      petAvatarPreferenceKey: jsonEncode({
        'mode': 'custom',
        'path': foreign.path,
      }),
    });
    final adopted = storeWith();
    await adopted.load();
    final over = (await adopted.installImage(await _png(8, 8)))!;
    expect(over.kept, foreign.path);
    await adopted.discard(over);
    expect(foreign.existsSync(), isTrue);

    // A set-aside file from an app that closed mid-undo goes on next load.
    final stray = File('${support.path}/${petAvatarUndoPrefix}1.png')
      ..writeAsBytesSync(await _png(4, 4));
    final reopened = storeWith();
    await reopened.load();
    await Future<void>.delayed(const Duration(milliseconds: 50));
    expect(stray.existsSync(), isFalse);
  });

  group('animated portraits', () {
    final gif = base64Decode(
      'R0lGODlhBAAEAIEAAP8AAAAAAAAAAAAAACH/C05FVFNDQVBFMi4wAwEAAAAh+QQACgAAACwAAAAABAAEAAAICQABCBxIsCCAgAAh+QQBCgABACwAAAAABAAEAIEAAP8AAAAAAAAAAAAICQABCBxIsCCAgAA7',
    );
    final webp = base64Decode(
      'UklGRoQAAABXRUJQVlA4WAoAAAACAAAAAwAAAwAAQU5JTQYAAAAAAAAAAABBTk1GKAAAAAAAAAAAAAMAAAMAAGQAAAJWUDhMDwAAAC8DwAAABxD9j/4HIqL/AQBBTk1GKAAAAAAAAAAAAAMAAAMAAGQAAABWUDhMDwAAAC8DwAAABxDR//4HIqL/AQA=',
    );

    test('are recognised by format and frame count', () async {
      expect(await petAvatarAnimatedExtension(webp), 'webp');
      expect(await petAvatarAnimatedExtension(gif), 'gif');
      expect(await petAvatarAnimatedExtension(await _png(8, 8)), isNull);
    });

    test('are kept byte for byte, while stills still become PNG', () async {
      final store = storeWith();
      await store.load();
      expect(await store.installImage(webp), isNotNull);
      final path = store.customPath!;
      expect(path, endsWith('.webp'));
      expect(await File(path).readAsBytes(), webp);
      await store.installImage(await _png(8, 8));
      expect(store.customPath, endsWith('.png'));
    });

    test('keep their extension through undo', () async {
      final store = storeWith();
      await store.load();
      await store.installImage(gif);
      final undo = (await store.installImage(await _png(8, 8)))!;
      expect(undo.kept, endsWith('.gif'));
      expect(await store.restore(undo), isTrue);
      expect(store.customPath, endsWith('.gif'));
      expect(await File(store.customPath!).readAsBytes(), gif);
    });
  });

  testWidgets('small avatars hold the first frame; larger ones play', (
    tester,
  ) async {
    final store = storeWith();
    await store.load();
    Future<bool> playing(double size) async {
      await tester.pumpWidget(
        MaterialApp(
          home: Center(
            child: PetAvatar(store: store, size: size),
          ),
        ),
      );
      return TickerMode.valuesOf(tester.element(find.byType(Image))).enabled;
    }

    expect(await playing(24), isFalse);
    expect(await playing(36), isFalse);
    expect(await playing(52), isTrue);
    expect(await playing(148), isTrue);
  });

  group('the chosen assistant\'s portrait', () {
    final sprig = publicPersonaPresets.singleWhere((p) => p.id == 'sprig');
    final mallow = publicPersonaPresets.singleWhere((p) => p.id == 'mallow');

    Future<PersonaStore> personaAs(String preset) async {
      final persona = PersonaStore();
      await persona.load();
      await persona.apply(name: preset, style: '', preset: preset);
      return persona;
    }

    String shownAsset(WidgetTester tester) {
      final image = tester.widget<Image>(find.byType(Image));
      return switch (image.image) {
        final ResizeImage resized =>
          (resized.imageProvider as AssetImage).assetName,
        final AssetImage asset => asset.assetName,
        final other => '$other',
      };
    }

    testWidgets('shows the preset before its copy is installed', (
      tester,
    ) async {
      final persona = await tester.runAsync(() => personaAs('sprig'));
      final store = PetAvatarStore(
        persona: persona,
        supportDirectory: () async => support,
      );
      addTearDown(store.dispose);
      await tester.runAsync(store.load);
      expect(store.hasCustom, isFalse);
      expect(store.defaultAsset, sprig.avatar);
      await tester.pumpWidget(
        MaterialApp(home: PetAvatar(store: store, size: 64)),
      );
      expect(shownAsset(tester), sprig.avatar);

      expect(find.bySemanticsLabel('sprig'), findsOneWidget);
      // Choosing another assistant follows at once.
      await tester.runAsync(
        () => persona!.apply(name: 'm', style: '', preset: 'mallow'),
      );
      await tester.pump();
      expect(shownAsset(tester), mallow.avatar);
      expect(find.bySemanticsLabel('m'), findsOneWidget);
    });

    testWidgets('the user\'s own portrait always wins', (tester) async {
      final persona = await tester.runAsync(() => personaAs('sprig'));
      final store = PetAvatarStore(
        persona: persona,
        supportDirectory: () async => support,
      );
      addTearDown(store.dispose);
      await tester.runAsync(() async {
        await store.load();
        expect(await store.installImage(await _png(8, 8)), isNotNull);
      });
      await tester.pumpWidget(
        MaterialApp(home: PetAvatar(store: store, size: 64)),
      );
      final image = tester.widget<Image>(find.byType(Image)).image;
      expect((image as ResizeImage).imageProvider, isA<FileImage>());
    });

    testWidgets('another Space without a portrait shows the shared assistant', (
      tester,
    ) async {
      // The assistant is shared by every Space while portraits are kept per
      // Space: a Space joined later installs none, yet must not show NearSide
      // beside 芽芽's name.
      final persona = await tester.runAsync(() => personaAs('sprig'));
      final first = PetAvatarStore(
        space: const SpaceRecord(
          id: 'first',
          name: 'First',
          mode: SpaceMode.standalone,
        ),
        persona: persona,
        supportDirectory: () async => support,
      );
      addTearDown(first.dispose);
      await tester.runAsync(() async {
        await first.load();
        await first.installImage(File(sprig.avatar).readAsBytesSync());
      });
      final other = await tester.runAsync(() async {
        final directory = await Directory.systemTemp.createTemp('nova-other-');
        addTearDown(() => directory.delete(recursive: true));
        return PetAvatarStore(
          space: const SpaceRecord(
            id: 'joined',
            name: 'Joined',
            mode: SpaceMode.standalone,
          ),
          persona: persona,
          supportDirectory: () async => directory,
        );
      });
      addTearDown(other!.dispose);
      await tester.runAsync(other.load);
      await tester.pumpWidget(
        MaterialApp(home: PetAvatar(store: other, size: 64)),
      );
      expect(shownAsset(tester), sprig.avatar);
    });

    testWidgets('an old copy of a preset portrait counts as none', (
      tester,
    ) async {
      // 芽芽 was copied in by an earlier version; 棉棉 was chosen since.
      final copy = File('${support.path}/${petAvatarFilePrefix}1.webp')
        ..writeAsBytesSync(File(sprig.avatar).readAsBytesSync());
      SharedPreferences.setMockInitialValues({
        petAvatarPreferenceKey: jsonEncode({
          'mode': 'custom',
          'path': copy.path,
        }),
      });
      final persona = await tester.runAsync(() => personaAs('mallow'));
      final store = PetAvatarStore(
        persona: persona,
        supportDirectory: () async => support,
      );
      addTearDown(store.dispose);
      await tester.runAsync(store.load);
      expect(store.hasCustom, isFalse);
      expect(copy.existsSync(), isFalse);
      await tester.pumpWidget(
        MaterialApp(home: PetAvatar(store: store, size: 64)),
      );
      expect(shownAsset(tester), mallow.avatar);
      // A portrait of the user's own is kept.
      final own = File('${support.path}/${petAvatarFilePrefix}2.png');
      await tester.runAsync(() async {
        own.writeAsBytesSync(await _png(8, 8));
        expect(await isPetAvatarPresetCopy(own.path), isFalse);
      });
    });

    testWidgets('a store without the user\'s assistant keeps NearSide', (
      tester,
    ) async {
      // An experience Space passes no persona even though the user's own
      // assistant is 芽芽.
      await tester.runAsync(() => personaAs('sprig'));
      final store = storeWith();
      addTearDown(store.dispose);
      await tester.runAsync(store.load);
      expect(store.defaultAsset, petAvatarAnimatedAsset);
      await tester.pumpWidget(
        MaterialApp(home: PetAvatar(store: store, size: 64)),
      );
      expect(shownAsset(tester), petAvatarAnimatedAsset);
    });
  });

  test('a write shows in the other open stores of the shared slot', () async {
    final shown = PetAvatarStore(supportDirectory: () async => support);
    final writer = PetAvatarStore(supportDirectory: () async => support);
    addTearDown(shown.dispose);
    addTearDown(writer.dispose);
    await shown.load();
    await writer.load();
    expect(await writer.installImage(await _png(8, 8)), isNotNull);
    expect(shown.customPath, writer.customPath);
    expect(shown.hasCustom, isTrue);
  });
}
