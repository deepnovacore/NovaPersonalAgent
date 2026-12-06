import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/experience/experience_session.dart';
import 'package:nova_mobile/services/preferences.dart';
import 'package:nova_mobile/voice/avatar/avatar_availability.dart';
import 'package:nova_mobile/voice/avatar/avatar_service.dart';
import 'package:nova_mobile/voice/avatar/ws_avatar_relay.dart';
import 'package:nova_mobile/voice/voice_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';

const _one = AvatarCharacter(
  id: 'look-a',
  names: {'zh': '形象 A', 'en': 'Look A'},
);

class _Voice implements VoiceProvider {
  int closes = 0;
  @override
  Future<void> close() async => closes++;
  @override
  dynamic noSuchMethod(Invocation invocation) => super.noSuchMethod(invocation);
}

class _Controls extends ChangeNotifier implements AvatarSessionControls {
  @override
  bool muted = false;
  @override
  Listenable get changes => this;
  @override
  Future<void> stop() async {}
  @override
  Future<void> toggleMute() async => muted = !muted;
}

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

  group('fallback', () {
    test('no character is a plain voice call', () async {
      final voice = _Voice();
      final call = await prepareAvatarCall(
        character: null,
        voice: () => voice,
        start: (_, _) => fail('no avatar'),
      );
      expect(call.provider, same(voice));
      expect(call.avatar, isNull);
      expect(call.fallback, isNull);
    });

    test('a busy avatar falls back to the same voice provider', () async {
      final voice = _Voice();
      final service = AvatarService(
        token: () async => 'token',
        origin: Uri.parse('https://gateway.example'),
        http: (method, uri, bearer, {limit = 4096}) async => _reply(503, {
          'error': {'code': 'avatar_busy'},
        }),
      );
      final call = await prepareAvatarCall(
        character: _one,
        voice: () => voice,
        start: (character, inner) => service.start(
          character: character,
          inner: inner,
          session: _Controls(),
          language: 'zh',
        ),
      );
      expect(call.provider, same(voice));
      expect(call.avatar, isNull);
      expect(call.fallback, 'avatar_busy');
      expect(voice.closes, 0);
      expect(avatarFallbackCopy('avatar_busy', 'zh').title, '数字人正忙，已切回语音');
    });

    test(
      'a code that no longer counts is said so, not as unavailable',
      () async {
        for (final (thrown, said) in [
          ('enrollment_inactive', 'enrollment_inactive'),
          ('invalid_installation', 'enrollment_inactive'),
          ('unauthorized', 'unauthorized'),
          ('unavailable', 'avatar_unavailable'),
        ]) {
          final voice = _Voice();
          var asked = 0;
          final service = AvatarService(
            token: () async => throw ExperienceFailure(thrown),
            origin: Uri.parse('https://gateway.example'),
            http: (method, uri, bearer, {limit = 4096}) async {
              asked++;
              return _reply(200, const {});
            },
          );
          final call = await prepareAvatarCall(
            character: _one,
            voice: () => voice,
            start: (character, inner) => service.start(
              character: character,
              inner: inner,
              session: _Controls(),
              language: 'zh',
            ),
          );
          expect(call.fallback, said, reason: thrown);
          expect(asked, 0);
        }
      },
    );

    test(
      'an unexpected failure still falls back with a fixed reason',
      () async {
        final voice = _Voice();
        final call = await prepareAvatarCall(
          character: _one,
          voice: () => voice,
          start: (_, _) => Future.error(StateError('offline')),
        );
        expect(call.provider, same(voice));
        expect(call.fallback, 'avatar_unavailable');
        expect(
          avatarFallbackCopy('avatar_unavailable', 'en').title,
          'Avatar unavailable, using voice',
        );
        for (final code in ['enrollment_inactive', 'unauthorized']) {
          expect(avatarFallbackCopy(code, 'zh').title, '体验码已失效，已切回语音');
        }
      },
    );

    test('a granted lease wraps the voice and releases on close', () async {
      final voice = _Voice();
      final requests = <String>[];
      final service = AvatarService(
        token: () async => 'token',
        origin: Uri.parse('https://gateway.example'),
        http: (method, uri, bearer, {limit = 4096}) async {
          requests.add(
            '$method ${uri.path}${uri.hasQuery ? '?${uri.query}' : ''} $bearer',
          );
          if (uri.path.endsWith('/release')) return _reply(204, const {});
          return _reply(200, {
            'id': 'a' * 32,
            'expires_at': DateTime.now()
                .add(const Duration(minutes: 5))
                .millisecondsSinceEpoch,
          });
        },
        dial: (uri, bearer) => Future.error(StateError('offline')),
      );
      final call = await prepareAvatarCall(
        character: _one,
        voice: () => voice,
        start: (character, inner) => service.start(
          character: character,
          inner: inner,
          session: _Controls(),
          language: 'en',
        ),
      );
      expect(call.fallback, isNull);
      expect(call.avatar!.provider.inner, same(voice));
      expect(call.avatar!.controller.look.name, 'Look A');
      await call.provider.close();
      expect(voice.closes, 1);
      expect(requests, [
        'POST /nearside/beta/avatar/lease?character=look-a token',
        'POST /nearside/beta/avatar/${'a' * 32}/release token',
      ]);
      call.avatar!.controller.dispose();
    });
  });

  group('session', () {
    AvatarService leasing(List<String> requests) => AvatarService(
      token: () async => 'token',
      origin: Uri.parse('https://gateway.example'),
      http: (method, uri, bearer, {limit = 4096}) async {
        requests.add(uri.path);
        if (uri.path.endsWith('/release')) return _reply(204, const {});
        final n = requests.where((r) => r.endsWith('/lease')).length;
        return _reply(200, {
          'id': '$n' * 32,
          'expires_at': DateTime.now()
              .add(const Duration(minutes: 5))
              .millisecondsSinceEpoch,
        });
      },
      dial: (uri, bearer) => Future.error(StateError('offline')),
    );

    test('the avatar mute follows the session it wraps', () async {
      final controls = _Controls();
      final setup = await leasing([]).start(
        character: _one,
        inner: _Voice(),
        session: controls,
        language: 'en',
      );
      expect(setup.controller.micMuted.value, isFalse);
      controls
        ..muted = true
        ..notifyListeners();
      expect(setup.controller.micMuted.value, isTrue);
      setup.controller.dispose();
      await setup.provider.close();
    });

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

    test('a refused relay upgrade is told apart from a dropped one', () async {
      for (final refusal in [401, 403]) {
        final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
        server.listen((request) {
          request.response.statusCode = refusal;
          unawaited(request.response.close());
        });
        await expectLater(
          AvatarService.defaultDial(
            Uri.parse('ws://127.0.0.1:${server.port}/relay'),
            'token',
          ),
          throwsA(isA<AvatarRelayRefused>()),
          reason: '$refusal',
        );
        await server.close(force: true);
      }
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      server.listen((request) {
        request.response.statusCode = 502;
        unawaited(request.response.close());
      });
      await expectLater(
        AvatarService.defaultDial(
          Uri.parse('ws://127.0.0.1:${server.port}/relay'),
          'token',
        ),
        throwsA(isA<WebSocketException>()),
      );
      await server.close(force: true);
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
