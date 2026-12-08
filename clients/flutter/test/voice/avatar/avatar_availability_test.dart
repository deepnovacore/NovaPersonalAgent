import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/voice/avatar/avatar_availability.dart';
import 'package:nova_mobile/voice/avatar/avatar_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _one = AvatarCharacter(
  id: 'look-a',
  names: {'zh': '形象 A', 'en': 'Look A'},
);

AvatarHttpResponse _reply(int status, Object body) =>
    (status: status, body: Uint8List.fromList(utf8.encode(jsonEncode(body))));

void main() {
  group('gate', () {
    test('a phone without an experience code never asks the gateway', () async {
      var fetched = 0;
      final gate = AvatarAvailability(
        enrolled: () async => false,
        fetch: () async {
          fetched++;
          return const [_one];
        },
      );
      await gate.refresh();
      expect(gate.available, isFalse);
      expect(fetched, 0);
    });

    test('an enrolled phone with characters sees the entry', () async {
      final gate = AvatarAvailability(
        enrolled: () async => true,
        fetch: () async => const [_one],
      );
      var changes = 0;
      gate.addListener(() => changes++);
      await gate.refresh();
      expect(gate.available, isTrue);
      expect(gate.byId('look-a'), same(_one));
      expect(gate.byId('missing'), isNull);
      expect(changes, 1);
      gate.clear();
      expect(gate.available, isFalse);
    });

    test('an empty or failing manifest hides the entry', () async {
      final empty = AvatarAvailability(
        enrolled: () async => true,
        fetch: () async => const [],
      );
      await empty.refresh();
      expect(empty.available, isFalse);
      final failing = AvatarAvailability(
        enrolled: () async => true,
        fetch: () => Future.error(const AvatarServiceFailure('avatar_busy')),
      );
      await failing.refresh();
      expect(failing.available, isFalse);
    });

    test('a stale refresh never overwrites a newer one', () async {
      final slow = Completer<List<AvatarCharacter>>();
      var calls = 0;
      final gate = AvatarAvailability(
        enrolled: () async => true,
        fetch: () => ++calls == 1 ? slow.future : Future.value(const []),
      );
      final first = gate.refresh();
      await gate.refresh();
      slow.complete(const [_one]);
      await first;
      expect(gate.available, isFalse);
    });
  });

  group('hint', () {
    test('shows once, then never again across launches', () async {
      SharedPreferences.setMockInitialValues({});
      final saved = Preferences(await SharedPreferences.getInstance());
      final hint = AvatarHint(
        seen: saved.avatarHintSeen,
        save: saved.saveAvatarHintSeen,
      );
      expect(hint.pending(false), isFalse);
      expect(hint.pending(true), isTrue);
      await hint.markSeen();
      expect(hint.pending(true), isFalse);
      final relaunched = AvatarHint(
        seen: Preferences(await SharedPreferences.getInstance()).avatarHintSeen,
        save: () async => fail('already seen'),
      );
      expect(relaunched.pending(true), isFalse);
    });

    test('the chosen look is remembered and voice clears it', () async {
      SharedPreferences.setMockInitialValues({});
      final saved = Preferences(await SharedPreferences.getInstance());
      expect(saved.avatarCharacter, isNull);
      await saved.saveAvatarCharacter('look-a');
      expect(saved.avatarCharacter, 'look-a');
      await saved.saveAvatarCharacter(null);
      expect(saved.avatarCharacter, isNull);
    });
  });

  group('fallback copy', () {
    test('a busy avatar says so and that the call goes on as voice', () {
      for (final code in ['avatar_capacity', 'avatar_busy']) {
        final copy = avatarFallbackCopy(code, 'zh');
        expect(copy.title, '视频通话有人在用，先语音聊着');
        expect(copy.detail, '过一会儿点右上角的形象，就能换回视频');
      }
    });

    test('a code that no longer counts is said so, not as unavailable', () {
      for (final code in avatarAuthCodes) {
        expect(avatarFallbackCopy(code, 'zh').title, '体验码过期了，先语音聊着');
      }
    });

    test('a 403 is not told as an expired code; a 401 is', () {
      expect(rtcFailureReason('unauthorized', 403), 'avatar_unavailable');
      expect(rtcFailureReason('http_403', 403), 'avatar_unavailable');
      expect(
        avatarFallbackCopy(rtcFailureReason('unauthorized', 403), 'zh').title,
        '视频没连上，先语音聊着',
      );
      expect(
        avatarEndedReason(rtcFailureReason('unauthorized', 403), 'zh'),
        isNot('体验码过期了'),
      );
      expect(rtcFailureReason('unauthorized', 401), 'unauthorized');
      expect(
        rtcFailureReason('enrollment_inactive', 401),
        'enrollment_inactive',
      );
      expect(rtcFailureReason('avatar_capacity', 429), 'avatar_capacity');
    });

    test('a 401 without a detail is still an expired code', () {
      final reason = rtcFailureReason('http_401', 401);
      expect(avatarAuthCodes, contains(reason));
      expect(avatarFallbackCopy(reason, 'zh').title, '体验码过期了，先语音聊着');
      expect(avatarEndedReason(reason, 'zh'), '体验码过期了');
    });

    test('anything else is unavailable', () {
      for (final code in ['call_in_progress', 'http_503', 'network']) {
        expect(
          avatarFallbackCopy(code, 'en').title,
          'Video didn’t connect, so this call is voice',
        );
      }
    });
  });

  group('portrait', () {
    test('a failed portrait download is tried again next time', () async {
      final directory = Directory.systemTemp.createTempSync('avatar-portrait-');
      addTearDown(() => directory.deleteSync(recursive: true));
      var status = 503;
      final service = AvatarService(
        token: () async => 'token',
        origin: Uri.parse('https://gateway.example'),
        cacheDirectory: () async => directory,
        http: (method, uri, bearer, {limit = 4096}) async =>
            (status: status, body: Uint8List.fromList([1, 2, 3])),
      );
      final look = AvatarCharacter(
        id: 'look-a',
        names: const {'en': 'A'},
        portrait: Uri.parse('https://gateway.example/a.png'),
      );
      expect(await service.portrait(look), isNull);
      status = 200;
      expect(await service.portrait(look), isNotNull);
    });

    test('a portrait on another port never receives the token', () async {
      final bearers = <String?>[];
      final directory = Directory.systemTemp.createTempSync('avatar-portrait-');
      addTearDown(() => directory.deleteSync(recursive: true));
      final service = AvatarService(
        token: () async => 'token',
        origin: Uri.parse('https://gateway.example'),
        cacheDirectory: () async => directory,
        http: (method, uri, bearer, {limit = 4096}) async {
          bearers.add(bearer);
          return (status: 200, body: Uint8List.fromList([1, 2, 3]));
        },
      );
      for (final url in [
        'https://gateway.example:8443/a.png',
        'https://gateway.example/b.png',
      ]) {
        await service.portrait(
          AvatarCharacter(
            id: 'look-a',
            names: const {'en': 'A'},
            portrait: Uri.parse(url),
          ),
        );
      }
      expect(bearers, [null, 'token']);
    });
  });

  group('manifest', () {
    test('keeps only well-formed characters and https portraits', () {
      final list = AvatarCharacter.parseManifest({
        'characters': [
          {
            'id': 'look-a',
            'display_name': {'zh': '形象 A', 'en': 'Look A'},
            'portrait_url': 'https://cdn.example/a.png',
          },
          {
            'id': 'look-b',
            'display_name': {'en': 'Look B'},
            'portrait_url': 'http://cdn.example/b.png',
          },
          {
            'id': 'look-a',
            'display_name': {'en': 'duplicate'},
          },
          {
            'id': 'Bad Id',
            'display_name': {'en': 'x'},
          },
          {'id': 'no-name'},
          'junk',
        ],
      });
      expect(list.map((c) => c.id), ['look-a', 'look-b']);
      expect(list[0].name('zh'), '形象 A');
      expect(list[1].name('zh'), 'Look B');
      expect(list[0].portrait, Uri.parse('https://cdn.example/a.png'));
      expect(list[1].portrait, isNull);
      expect(
        () => AvatarCharacter.parseManifest({'characters': 1}),
        throwsFormatException,
      );
    });

    test('characters come from the gateway with the avatar token', () async {
      Uri? asked;
      final service = AvatarService(
        token: () async => 'token',
        origin: Uri.parse('https://gateway.example'),
        http: (method, uri, bearer, {limit = 4096}) async {
          asked = uri;
          return _reply(200, {
            'characters': [
              {
                'id': 'look-a',
                'display_name': {'en': 'Look A'},
              },
            ],
          });
        },
      );
      final list = await service.characters();
      expect(
        asked.toString(),
        'https://gateway.example/nearside/beta/avatar/characters',
      );
      expect(list.single.id, 'look-a');
    });
  });
}
