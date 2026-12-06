import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/experience/experience_code_dialog.dart';
import 'package:nova_mobile/experience/experience_session.dart';

Uint8List _body(Object json) =>
    Uint8List.fromList(utf8.encode(jsonEncode(json)));

void main() {
  group('joinWaitlist', () {
    late List<(Uri, Map<String, Object>?, String?)> sent;
    ExperienceSession answering(Future<Uint8List> Function() reply) {
      sent = [];
      return ExperienceSession(
        request: (uri, body, bearer) {
          sent.add((uri, body, bearer));
          return reply();
        },
      );
    }

    test('joined: anonymous, trimmed, to the waitlist path', () async {
      final session = answering(() async => _body({'status': 'joined'}));
      addTearDown(session.dispose);
      expect(
        await session.joinWaitlist('  a@b.co ', locale: 'zh'),
        WaitlistResult.joined,
      );
      final (uri, body, bearer) = sent.single;
      expect(uri.origin, ExperienceSession.origin.origin);
      expect(uri.path, ExperienceSession.waitlistPath);
      expect(bearer, isNull);
      expect(body!['email'], 'a@b.co');
      expect(body['locale'], 'zh');
      expect(body['source'], 'experience_code');
      expect(body['platform'], isA<String>());
      expect(body.containsKey('installation_secret'), isFalse);
    });

    test('already joined', () async {
      final session = answering(
        () async => _body({'status': 'already_joined'}),
      );
      addTearDown(session.dispose);
      expect(
        await session.joinWaitlist('a@b.co'),
        WaitlistResult.alreadyJoined,
      );
    });

    test('400 is an invalid email', () async {
      final session = answering(
        () async => throw const ExperienceFailure('invalid_request'),
      );
      addTearDown(session.dispose);
      expect(await session.joinWaitlist('a@b.co'), WaitlistResult.invalidEmail);
    });

    test('429 is rate limited', () async {
      final session = answering(
        () async => throw const ExperienceFailure('rate_limited'),
      );
      addTearDown(session.dispose);
      expect(await session.joinWaitlist('a@b.co'), WaitlistResult.rateLimited);
    });

    test('5xx and the network are unavailable', () async {
      for (final failure in <Object>[
        const ExperienceFailure('unavailable'),
        Exception('socket closed'),
      ]) {
        final session = answering(() async => throw failure);
        addTearDown(session.dispose);
        expect(
          await session.joinWaitlist('a@b.co'),
          WaitlistResult.unavailable,
        );
      }
      final odd = answering(() async => _body({'status': 'maybe'}));
      addTearDown(odd.dispose);
      expect(await odd.joinWaitlist('a@b.co'), WaitlistResult.unavailable);
    });

    test('a malformed address is never sent', () async {
      final session = answering(() async => _body({'status': 'joined'}));
      addTearDown(session.dispose);
      for (final email in ['', 'azhe@example', 'no-at.com', 'a b@c.d']) {
        expect(
          await session.joinWaitlist(email),
          WaitlistResult.invalidEmail,
          reason: email,
        );
      }
      expect(sent, isEmpty);
    });
  });

  group('the experience code page', () {
    setUp(() => FlutterSecureStorage.setMockInitialValues({}));

    Future<List<Map<String, Object>?>> open(
      WidgetTester tester,
      Future<Uint8List> Function(Map<String, Object>? body) waitlist,
    ) async {
      final bodies = <Map<String, Object>?>[];
      final session = ExperienceSession(
        request: (uri, body, bearer) {
          if (uri.path == ExperienceSession.waitlistPath) {
            bodies.add(body);
            return waitlist(body);
          }
          throw const ExperienceFailure('enrollment_inactive');
        },
      );
      addTearDown(session.dispose);
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => showExperienceCodeDialog(
                context,
                session: session,
                language: 'en',
              ),
              child: const Text('open'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
      return bodies;
    }

    testWidgets('opens in place, joins, and can change the email', (
      tester,
    ) async {
      final bodies = await open(
        tester,
        (_) async => _body({'status': 'joined'}),
      );
      expect(find.byKey(const ValueKey('waitlist.form')), findsNothing);
      await tester.tap(find.text('No code yet? Join the waitlist'));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('waitlist.form')), findsOneWidget);
      expect(
        find.text(
          "We'll email you as soon as a spot opens. Used for nothing else.",
        ),
        findsOneWidget,
      );
      final field = tester.widget<TextField>(
        find.byKey(const ValueKey('waitlist.email')),
      );
      expect(field.keyboardType, TextInputType.emailAddress);
      expect(field.autofillHints, [AutofillHints.email]);
      expect(field.textInputAction, TextInputAction.done);

      await tester.enterText(
        find.byKey(const ValueKey('waitlist.email')),
        'azhe@example.com',
      );
      await tester.tap(find.byKey(const ValueKey('waitlist.join')));
      await tester.pumpAndSettle();
      expect(bodies.single!['email'], 'azhe@example.com');
      expect(bodies.single!['locale'], 'en');
      expect(find.byKey(const ValueKey('waitlist.joined')), findsOneWidget);
      expect(find.text("You're on the waitlist"), findsOneWidget);
      expect(find.text("We'll email azhe@example.com."), findsOneWidget);

      await tester.tap(find.byKey(const ValueKey('waitlist.change')));
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('waitlist.form')), findsOneWidget);
      expect(find.text('azhe@example.com'), findsOneWidget);
    });

    testWidgets('already on the list reads as success', (tester) async {
      await open(tester, (_) async => _body({'status': 'already_joined'}));
      await tester.tap(find.text('No code yet? Join the waitlist'));
      await tester.pumpAndSettle();
      await tester.enterText(
        find.byKey(const ValueKey('waitlist.email')),
        'a@b.co',
      );
      await tester.tap(find.byKey(const ValueKey('waitlist.join')));
      await tester.pumpAndSettle();
      expect(
        find.text('This email is already on the waitlist'),
        findsOneWidget,
      );
    });

    testWidgets('errors show under the field', (tester) async {
      var answer = const ExperienceFailure('rate_limited');
      final bodies = await open(tester, (_) async => throw answer);
      await tester.tap(find.text('No code yet? Join the waitlist'));
      await tester.pumpAndSettle();
      final email = find.byKey(const ValueKey('waitlist.email'));

      await tester.enterText(email, 'azhe@example');
      await tester.tap(find.byKey(const ValueKey('waitlist.join')));
      await tester.pumpAndSettle();
      expect(find.text("That email doesn't look right"), findsOneWidget);
      expect(bodies, isEmpty);

      await tester.enterText(email, 'azhe@example.com');
      await tester.pump();
      expect(find.byKey(const ValueKey('waitlist.error')), findsNothing);
      await tester.tap(find.byKey(const ValueKey('waitlist.join')));
      await tester.pumpAndSettle();
      expect(find.text('Too many tries. Try again later'), findsOneWidget);

      answer = const ExperienceFailure('unavailable');
      await tester.tap(find.byKey(const ValueKey('waitlist.join')));
      await tester.pumpAndSettle();
      expect(
        find.text("Can't connect right now. Try again later"),
        findsOneWidget,
      );
      expect(bodies, hasLength(2));
    });
  });
}
