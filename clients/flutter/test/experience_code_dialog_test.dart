import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/experience/experience_code_dialog.dart';
import 'package:nova_mobile/experience/experience_session.dart';
import 'package:nova_mobile/space/space_storage.dart';

void main() {
  testWidgets(
    'experience code is shared between Spaces and survives reopening',
    (tester) async {
      FlutterSecureStorage.setMockInitialValues({'original-provider': 'keep'});
      const storage = FlutterSecureStorage();
      const space = SpaceRecord(
        id: 'first',
        name: 'First',
        mode: SpaceMode.standalone,
      );
      const other = SpaceRecord(
        id: 'second',
        name: 'Second',
        mode: SpaceMode.standalone,
        personaId: 'fixture-persona',
      );
      const id = 'test_install';
      var redemptions = 0;
      String? tokenFailure;
      final tokenScopes = <Object?>[];
      Future<Uint8List> request(
        Uri url,
        Map<String, Object>? body,
        String? bearer,
      ) async {
        final redeem = url.path.endsWith('/redeem');
        if (redeem) {
          redemptions++;
          if (body?['code'] == 'expired') {
            throw const ExperienceFailure('invite_expired');
          }
          if (body?['code'] != 'valid') {
            throw const ExperienceFailure('invalid_request');
          }
        } else {
          tokenScopes.add(body?['scope']);
          if (tokenFailure case final failure?) {
            throw ExperienceFailure(failure);
          }
        }
        return Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tester_id': id,
              'expires_at': DateTime.now()
                  .add(const Duration(minutes: 4))
                  .millisecondsSinceEpoch,
              if (!redeem) 'token': 'a' * 43,
            }),
          ),
        );
      }

      final session = ExperienceSession(request: request);
      addTearDown(session.dispose);
      Future<void> open(SpaceRecord space, ExperienceSession owner) async {
        await tester.pumpWidget(
          MaterialApp(
            home: Scaffold(
              body: Builder(
                builder: (context) => TextButton(
                  onPressed: () => SpaceStorage.runScoped(
                    space,
                    () => showExperienceCodeDialog(
                      context,
                      session: owner,
                      language: 'en',
                    ),
                  ),
                  child: const Text('Open'),
                ),
              ),
            ),
          ),
        );
        await tester.tap(find.text('Open'));
        await tester.pumpAndSettle();
      }

      await open(space, session);
      expect(
        find.text('Enter a code to try some cloud models for free.'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'expired');
      await tester.pump();
      await tester.tap(find.text('Redeem code'));
      await tester.pumpAndSettle();
      expect(find.text('This code has expired.'), findsOneWidget);
      expect(await session.resumeInvite(), isNull);

      await tester.enterText(find.byType(TextField), 'invalid');
      await tester.pump();
      await tester.tap(find.text('Redeem code'));
      await tester.pumpAndSettle();
      expect(find.text('Check the experience code.'), findsOneWidget);
      expect(await session.resumeInvite(), isNull);

      await tester.enterText(find.byType(TextField), 'valid');
      await tester.pump();
      final submit = tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Redeem code'),
          )
          .onPressed!;
      submit();
      submit();
      await tester.pumpAndSettle();
      expect(redemptions, 3);
      final restarted = ExperienceSession(request: request);
      addTearDown(restarted.dispose);
      await open(other, restarted);
      expect(find.text('Active on this device.'), findsOneWidget);
      expect(find.byType(TextField), findsNothing);
      expect(find.text('Enable'), findsNothing);
      expect((await restarted.model()).key, 'a' * 43);
      expect(tokenScopes, ['text']);
      expect(await storage.read(key: 'original-provider'), 'keep');
      await tester.tap(find.text('Done'));
      await tester.pumpAndSettle();

      final recovery = ExperienceSession(request: request);
      addTearDown(recovery.dispose);
      tokenFailure = 'unavailable';
      await open(other, recovery);
      expect(
        find.text(
          'Could not check access. Check your connection and try again.',
        ),
        findsOneWidget,
      );
      expect(find.byType(TextField), findsNothing);
      tokenFailure = 'enrollment_inactive';
      await tester.tap(find.text('Retry'));
      await tester.pumpAndSettle();
      expect(find.byType(TextField), findsOneWidget);
      // Title, field and buttons only: no explainer, no character counter.
      expect(find.textContaining('Redeem once'), findsNothing);
      expect(find.text('0/128'), findsNothing);
      expect(redemptions, 3);
      await tester.pumpWidget(const SizedBox.shrink());
    },
  );

  test('a redeemed code is announced to the whole app', () async {
    FlutterSecureStorage.setMockInitialValues({});
    final session = ExperienceSession(
      request: (url, body, bearer) async => Uint8List.fromList(
        utf8.encode(
          jsonEncode({
            'tester_id': 'test_install',
            'expires_at': DateTime.now()
                .add(const Duration(minutes: 4))
                .millisecondsSinceEpoch,
          }),
        ),
      ),
    );
    addTearDown(session.dispose);
    var heard = 0;
    final listening = ExperienceSession.redeemed.listen((_) => heard++);
    addTearDown(listening.cancel);
    await session.redeem('valid');
    await pumpEventQueue();
    expect(heard, 1);
  });

  test('a short code is tidied, an older one is sent as typed', () {
    expect(experienceCodeInput(' k7q-mx2 '), 'K7QMX2');
    expect(experienceCodeInput('k7q mx'), 'K7QMX');
    expect(experienceCodeInput('valid'), 'valid');
    final old = 'aB3_x-Yz9QwErTyUiOpAsDfG';
    expect(experienceCodeInput(old), old.replaceAll('-', ''));
  });

  testWidgets('six characters redeem by themselves', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    final sent = <Object?>[];
    Future<Uint8List> request(
      Uri url,
      Map<String, Object>? body,
      String? bearer,
    ) async {
      if (url.path.endsWith('/redeem')) {
        sent.add(body?['code']);
        if (body?['code'] != 'K7QMX2') {
          throw const ExperienceFailure('invalid_invite');
        }
        return Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tester_id': 'test_install',
              'expires_at': DateTime.now()
                  .add(const Duration(minutes: 4))
                  .millisecondsSinceEpoch,
            }),
          ),
        );
      }
      throw const ExperienceFailure('enrollment_inactive');
    }

    final session = ExperienceSession(request: request);
    addTearDown(session.dispose);
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showExperienceCodeDialog(
              context,
              session: session,
              language: 'zh',
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    expect(find.text('粘贴'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'k7q-mx3');
    await tester.pumpAndSettle();
    expect(sent, ['K7QMX3']);
    expect(find.text('请核对体验码。'), findsOneWidget);
    await tester.enterText(find.byType(TextField), 'k7qmx');
    await tester.pumpAndSettle();
    expect(find.text('请核对体验码。'), findsNothing);
    expect(sent, hasLength(1));
    await tester.enterText(find.byType(TextField), 'k7qmx2');
    await tester.pumpAndSettle();
    expect(sent.last, 'K7QMX2');
    expect(result, isTrue);
  });

  testWidgets('a code that failed on the network is sent again by Retry, '
      'and six boxes fit a 320-point phone', (tester) async {
    FlutterSecureStorage.setMockInitialValues({});
    tester.view.physicalSize = const Size(320, 640);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    var offline = true;
    final sent = <Object?>[];
    Future<Uint8List> request(
      Uri url,
      Map<String, Object>? body,
      String? bearer,
    ) async {
      if (url.path.endsWith('/redeem')) {
        sent.add(body?['code']);
        if (offline) throw const ExperienceFailure('network_error');
        return Uint8List.fromList(
          utf8.encode(
            jsonEncode({
              'tester_id': 'test_install',
              'expires_at': DateTime.now()
                  .add(const Duration(minutes: 4))
                  .millisecondsSinceEpoch,
            }),
          ),
        );
      }
      throw const ExperienceFailure('enrollment_inactive');
    }

    final session = ExperienceSession(request: request);
    addTearDown(session.dispose);
    bool? result;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => TextButton(
            onPressed: () async => result = await showExperienceCodeDialog(
              context,
              session: session,
              language: 'zh',
            ),
            child: const Text('Open'),
          ),
        ),
      ),
    );
    await tester.tap(find.text('Open'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField), 'k7qmx2');
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
    expect(sent, ['K7QMX2']);
    expect(find.text('粘贴'), findsNothing);
    offline = false;
    await tester.tap(find.byKey(const ValueKey('experienceCode.retry')));
    await tester.pumpAndSettle();
    expect(sent, ['K7QMX2', 'K7QMX2']);
    expect(result, isTrue);
  });
}
