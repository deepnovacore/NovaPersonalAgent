import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/persona/persona.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/voice/call_clips.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// The exact bytes the owner approved (docs/ASSET_PUBLICATION.md).
const _approved = {
  'assets/personas/calls/nova-listening.webp':
      '891e6f8d9dc98e854ad7cfdef78eefc18aca64cc94b3aaa95fc0dccf278366b7',
  'assets/personas/calls/nova-speaking.webp':
      '731706085db6bea08760a22ba5f07a922deff83656f501bce7665602808810a3',
  'assets/personas/sprig.webp':
      'ad4a9e58ff11583c08c1d5b080e5dfb93ac5adfec11cd4b8f898ff13a9b5b5d8',
  'assets/personas/calls/sprig-listening.webp':
      '3449bdeaa7d81a4aab1ad8a334b6aed683e12d867b46791b01e143005e30c3d7',
  'assets/personas/calls/sprig-speaking.webp':
      '9ddf88999e46a38a9a32a5b4b18b5a327761b5ccfe261c69b54d08cb73fb347e',
  'assets/personas/calls/mallow-listening.webp':
      '9d7998864355e7ec3fac5f6140c51789583d00995e88ee1cab080dbdf31c7fec',
  'assets/personas/calls/mallow-speaking.webp':
      'a25f8e9b97383c0645d7dbd74116c425cd90f5d59183fce6ed6ea05f7d59e529',
  'assets/personas/calls/pip-listening.webp':
      'b4317b556d179e4ada60d7b7dcfd88a2d447bc38e92d823ba87a4ac6266886ae',
  'assets/personas/calls/pip-speaking.webp':
      'db6a39b49895cb17ab3bde6bc7a5abe006009ccb42987a1a20ef9bb59a88a744',
};

void main() {
  test('every bundled call clip is an approved file, and small', () {
    final bundled = [
      for (final preset in publicPersonaPresets)
        if (preset.callClips case final clips?) ...[
          clips.listening,
          clips.speaking,
        ],
    ];
    expect(bundled, isNotEmpty);
    for (final path in [...bundled, 'assets/personas/sprig.webp']) {
      final bytes = File(path).readAsBytesSync();
      expect(sha256.convert(bytes).toString(), _approved[path], reason: path);
      expect(bytes.length, lessThan(300 * 1000), reason: path);
    }
    // Nothing on disk under calls/ that a preset does not use.
    final onDisk = Directory(
      'assets/personas/calls',
    ).listSync().map((f) => f.path.replaceAll('\\', '/')).toSet();
    expect(onDisk, bundled.toSet());
  });

  testWidgets('a preset plays its clips only while its own portrait shows', (
    tester,
  ) async {
    SharedPreferences.setMockInitialValues({});
    final support = Directory.systemTemp.createTempSync('nova-call-clips-');
    addTearDown(() => support.deleteSync(recursive: true));
    final avatar = PetAvatarStore(supportDirectory: () async => support);
    addTearDown(avatar.dispose);
    final sprig = publicPersonaPresets.singleWhere((p) => p.id == 'sprig');
    await tester.runAsync(() async {
      await avatar.load();
      // No portrait installed yet: the default shows, not 芽芽's.
      expect(await callClipsFor(presetId: 'sprig', avatar: avatar), isNull);
      await avatar.installImage(File(sprig.avatar).readAsBytesSync());
      expect(
        await callClipsFor(presetId: 'sprig', avatar: avatar),
        sprig.callClips,
      );
      expect(await callClipsFor(presetId: null, avatar: avatar), isNull);
      // A portrait of the user's own replaces it: no clips.
      await avatar.installImage(
        File('assets/personas/pip.webp').readAsBytesSync(),
      );
      expect(await callClipsFor(presetId: 'sprig', avatar: avatar), isNull);
      // Nova's clips go with the built-in portrait only.
      final nova = publicPersonaPresets.first.callClips;
      expect(await callClipsFor(presetId: 'nova', avatar: avatar), isNull);
      await avatar.resetToDefault();
            expect(await callClipsFor(presetId: 'nova', avatar: avatar), nova);
      expect(await callClipsFor(presetId: null, avatar: avatar), nova);
    });
  });
}
