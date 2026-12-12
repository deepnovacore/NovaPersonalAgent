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
      '1777fa2ae789791d43f9fe5546a6cbc2d0d3aa4a1096b605607bde92ea7b6a46',
  'assets/personas/calls/nova-speaking.webp':
      '53e4b9427a6b70d6fbc538ca667f5ac6fd0d7f8a6317505c673684b865f63328',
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
    final sprig = publicPersonaPresets.singleWhere((p) => p.id == 'sprig');
    final nova = publicPersonaPresets.first.callClips;
    await tester.runAsync(() async {
      final persona = PersonaStore();
      await persona.load();
      await persona.apply(name: '芽芽', style: '', preset: 'sprig');
      final avatar = PetAvatarStore(
        persona: persona,
        supportDirectory: () async => support,
      );
      addTearDown(avatar.dispose);
      await avatar.load();
      // No portrait of the user's own: 芽芽's built-in one shows.
      expect(
        await callClipsFor(presetId: 'sprig', avatar: avatar),
        sprig.callClips,
      );
      // NearSide's loops never play over 芽芽's portrait.
      expect(await callClipsFor(presetId: 'nova', avatar: avatar), isNull);
      // A portrait of the user's own replaces it: no clips.
      await avatar.installImage(
        File('assets/personas/pip.webp').readAsBytesSync(),
      );
      expect(await callClipsFor(presetId: 'sprig', avatar: avatar), isNull);
      await avatar.resetToDefault();
      await persona.apply(name: 'NearSide', style: '', preset: 'nova');
      expect(await callClipsFor(presetId: 'nova', avatar: avatar), nova);
      // A persona written by hand counts as NearSide's.
      await persona.apply(name: 'Hand', style: 'x');
      expect(await callClipsFor(presetId: null, avatar: avatar), nova);
    });
  });
}
