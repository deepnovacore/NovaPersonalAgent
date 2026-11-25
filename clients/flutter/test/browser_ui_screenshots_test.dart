// Golden captures only, for reviewing the agent-browser UI. The goldens are
// intentionally untracked (docs/ASSET_PUBLICATION.md), so this file is
// excluded from the default run; behaviour lives in browser_ui_test.dart.
@Tags(['golden'])
library;

import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/browser/browser_port.dart';
import 'package:nova_mobile/browser/browser_takeover_page.dart';
import 'package:nova_mobile/browser/browser_view_state.dart';
import 'package:nova_mobile/browser/fake_browser_port.dart';
import 'package:nova_mobile/ui/browser_confirm_strip.dart';
import 'package:nova_mobile/ui/browser_logins_page.dart';
import 'package:nova_mobile/ui/browser_pip.dart';
import 'package:nova_mobile/ui/chat_activity.dart';
import 'package:nova_mobile/ui/pet_avatar.dart';
import 'package:nova_mobile/ui/theme.dart';
import 'package:nova_mobile/voice/phone_voice_panel.dart' show VoicePetVisual;

/// A neutral page wireframe: header bar, grey text lines and one button.
/// [signIn] draws two fields instead of the listing. No real site content.
Future<Uint8List> _wireframe({bool signIn = false}) async {
  const w = 360.0, h = 720.0;
  final recorder = ui.PictureRecorder();
  final c = Canvas(recorder);
  final grey = Paint()..color = const Color(0xffdfe3e7);
  final light = Paint()..color = const Color(0xffeef1f4);
  RRect r(
    double x,
    double y,
    double width,
    double height, [
    double radius = 4,
  ]) => RRect.fromRectAndRadius(
    Rect.fromLTWH(x, y, width, height),
    Radius.circular(radius),
  );
  c.drawRect(const Rect.fromLTWH(0, 0, w, h), Paint()..color = Colors.white);
  c.drawRect(
    const Rect.fromLTWH(0, 0, w, 56),
    Paint()..color = const Color(0xff3c4650),
  );
  c.drawRRect(r(16, 18, 72, 20), Paint()..color = const Color(0xff8a96a2));
  for (var i = 0; i < 3; i++) {
    c.drawRect(
      Rect.fromLTWH(w - 40, 20.0 + i * 7, 22, 3),
      Paint()..color = Colors.white70,
    );
  }
  final button = Paint()..color = const Color(0xff3c4650);
  if (signIn) {
    c.drawRRect(r(32, 110, 180, 22), grey);
    c.drawRRect(r(32, 144, 260, 12), light);
    for (final y in [190.0, 270.0]) {
      c.drawRRect(r(32, y, 90, 10), grey);
      c.drawRRect(
        r(32, y + 20, w - 64, 44, 8),
        Paint()
          ..color = const Color(0xffc9d0d6)
          ..style = PaintingStyle.stroke
          ..strokeWidth = 1.5,
      );
    }
    c.drawRRect(r(32, 370, w - 64, 48, 24), button);
    c.drawRRect(r(w / 2 - 40, 388, 80, 12), Paint()..color = Colors.white70);
    c.drawRRect(r(110, 444, 140, 10), light);
  } else {
    c.drawRRect(r(16, 72, w - 32, 40, 20), light);
    c.drawRRect(r(16, 128, w - 32, 150, 10), grey);
    c.drawRRect(r(16, 294, 220, 18), grey);
    for (var i = 0; i < 5; i++) {
      c.drawRRect(r(16, 326.0 + i * 20, i == 4 ? 180 : w - 32, 10), light);
    }
    c.drawRRect(r(16, 440, 150, 44, 22), button);
    c.drawRRect(r(46, 457, 90, 10), Paint()..color = Colors.white70);
    c.drawRRect(r(16, 508, w - 32, 120, 10), grey);
    for (var i = 0; i < 3; i++) {
      c.drawRRect(r(16, 644.0 + i * 20, w - 80, 10), light);
    }
  }
  final image = await recorder.endRecording().toImage(w.toInt(), h.toInt());
  final data = await image.toByteData(format: ui.ImageByteFormat.png);
  return data!.buffer.asUint8List();
}

BrowserViewState _state(
  BrowserPhase phase, {
  BrowserFrame? frame,
  BrowserConfirm? confirm,
  String? reason,
}) => BrowserViewState()
  ..onAllowOnce = () {}
  ..onDeny = () {}
  ..onTakeOver = () {}
  ..onFinishTakeover = () {}
  ..onStop = () {}
  ..update(
    phase: phase,
    host: 'example.com',
    confirm: confirm,
    handoverReason: reason,
  )
  ..frame.value = frame;

class _Copy {
  const _Copy(this.language);
  final String language;
  String t(String zh, String en) => language == 'zh' ? zh : en;
}

/// A plain chat page in the app's look: title row, messages, composer.
Widget _chat(
  BrowserViewState state,
  PetAvatarStore avatar,
  String language, {
  bool strip = false,
}) {
  final copy = _Copy(language);
  return Scaffold(
    backgroundColor: Nova.page,
    body: SafeArea(
      child: Column(
        children: [
          SizedBox(
            height: 56,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                PetAvatar(store: avatar, size: 30),
                const SizedBox(width: 8),
                const Text(
                  'Nova',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                ListView(
                  padding: const EdgeInsets.fromLTRB(20, 12, 20, 12),
                  children: [
                    Align(
                      alignment: Alignment.centerRight,
                      child: ConstrainedBox(
                        constraints: const BoxConstraints(maxWidth: 300),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            color: Nova.cell,
                            borderRadius: BorderRadius.circular(22),
                          ),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 17,
                              vertical: 13,
                            ),
                            child: Text(
                              copy.t(
                                '帮我在 example.com 找一家早上 8 点前开门的咖啡店，看看能不能订座。',
                                'Find a café on example.com that opens before 8 and see if I can book a table.',
                              ),
                              style: const TextStyle(fontSize: 16, height: 1.5),
                            ),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 22),
                    Text(
                      copy.t(
                        '好的，我去 example.com 看看。只浏览，不会替你下单；要提交时会先问你。',
                        'Sure, I’ll look on example.com. It browses; it does not order. I’ll ask before anything is submitted.',
                      ),
                      style: const TextStyle(fontSize: 16, height: 1.6),
                    ),
                    ChatActivity(
                      label: copy.t('正在浏览网页', 'Browsing the web'),
                      summary: 'example.com',
                      startedAt: DateTime.now().subtract(
                        const Duration(seconds: 14),
                      ),
                      language: language,
                    ),
                  ],
                ),
                Positioned.fill(
                  child: BrowserPip(
                    state: state,
                    language: language,
                    bottomInset: 10,
                  ),
                ),
              ],
            ),
          ),
          if (strip) BrowserAttentionStrip(state: state, language: language),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Row(
              children: [
                Expanded(
                  child: Container(
                    height: 46,
                    padding: const EdgeInsets.symmetric(horizontal: 18),
                    alignment: Alignment.centerLeft,
                    decoration: BoxDecoration(
                      color: Nova.cell,
                      borderRadius: BorderRadius.circular(23),
                    ),
                    child: Text(
                      copy.t('给 Nova 发消息', 'Message Nova'),
                      style: TextStyle(color: Nova.tertiary, fontSize: 16),
                    ),
                  ),
                ),
                const SizedBox(width: 10),
                DecoratedBox(
                  decoration: BoxDecoration(
                    color: Nova.accent,
                    shape: BoxShape.circle,
                  ),
                  child: SizedBox(
                    width: 44,
                    height: 44,
                    child: Icon(
                      CupertinoIcons.arrow_up,
                      color: Nova.page,
                      size: 20,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

/// The call page's narrow layout: avatar stage, picture, captions, task strip.
Widget _call(BrowserViewState state, PetAvatarStore avatar, String language) {
  final copy = _Copy(language);
  Widget control(IconData icon, String label, {bool end = false}) => Expanded(
    child: Column(
      children: [
        DecoratedBox(
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            color: end ? Nova.red : Nova.cell,
            border: end ? null : Border.all(color: Nova.separator),
          ),
          child: SizedBox(
            width: 50,
            height: 50,
            child: Icon(icon, size: 22, color: end ? Colors.white : Nova.text),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: TextStyle(fontSize: 11, color: Nova.secondary)),
      ],
    ),
  );
  return Material(
    color: Nova.page,
    child: SafeArea(
      child: Column(
        children: [
          const SizedBox(
            height: 48,
            child: Center(child: Text('Nova', style: TextStyle(fontSize: 17))),
          ),
          Expanded(
            child: SingleChildScrollView(
              padding: const EdgeInsets.symmetric(horizontal: 32),
              child: Column(
                children: [
                  SizedBox(
                    height: 88,
                    width: double.infinity,
                    child: VoicePetVisual(
                      petAvatar: avatar,
                      status: 'thinking',
                      inputLevel: 0,
                      isUserSpeaking: false,
                      isPlaying: false,
                    ),
                  ),
                  Text(
                    copy.t('思考中', 'Thinking'),
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 13,
                      letterSpacing: .6,
                    ),
                  ),
                  const SizedBox(height: 8),
                  BrowserPictureView(
                    state: state,
                    language: language,
                    maxWidth: 150,
                    maxHeight: 230,
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    height: 96,
                    child: Column(
                      children: [
                        Text(
                          'Nova',
                          style: TextStyle(color: Nova.secondary, fontSize: 12),
                        ),
                        const SizedBox(height: 8),
                        Text(
                          copy.t(
                            '找到一家，订座要先登录。',
                            'Found one. Booking needs you to sign in.',
                          ),
                          textAlign: TextAlign.center,
                          style: const TextStyle(fontSize: 20, height: 1.65),
                        ),
                      ],
                    ),
                  ),
                  BrowserAttentionStrip(
                    state: state,
                    language: language,
                    margin: const EdgeInsets.only(bottom: 12),
                  ),
                ],
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(36, 12, 36, 18),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                control(CupertinoIcons.mic, copy.t('静音', 'Mute')),
                control(CupertinoIcons.speaker_2, copy.t('扬声器', 'Speaker')),
                control(
                  CupertinoIcons.phone_down_fill,
                  copy.t('结束通话', 'End call'),
                  end: true,
                ),
              ],
            ),
          ),
        ],
      ),
    ),
  );
}

void main() {
  setUpAll(() async {
    final config = File('.dart_tool/package_config.json');
    final packages =
        jsonDecode(await config.readAsString())['packages'] as List;
    final flutter = packages.singleWhere((p) => p['name'] == 'flutter');
    final sdk = Directory.fromUri(
      config.absolute.uri.resolve(flutter['rootUri'] as String),
    ).parent.parent.path;
    // Previews only: a local CJK-capable font so zh renders as glyphs.
    final cjk = File('/System/Library/Fonts/Supplemental/Arial Unicode.ttf');
    final text = cjk.existsSync()
        ? cjk
        : File('$sdk/bin/cache/artifacts/material_fonts/Roboto-Regular.ttf');
    for (final family in [
      'Roboto',
      'CupertinoSystemText',
      'CupertinoSystemDisplay',
    ]) {
      await (FontLoader(family)
            ..addFont(text.readAsBytes().then((b) => ByteData.sublistView(b))))
          .load();
    }
    await (FontLoader('MaterialIcons')..addFont(
          File(
            '$sdk/bin/cache/artifacts/material_fonts/MaterialIcons-Regular.otf',
          ).readAsBytes().then((b) => ByteData.sublistView(b)),
        ))
        .load();
    final lucide = packages.singleWhere(
      (p) => p['name'] == 'lucide_icons_flutter',
    );
    for (final (family, asset) in [
      ('Lucide', 'assets/lucide.ttf'),
      for (final weight in [100, 200, 300, 400, 500, 600])
        ('Lucide$weight', 'assets/build_font/LucideVariable-w$weight.ttf'),
    ]) {
      final font = File.fromUri(
        config.absolute.uri.resolve('${lucide['rootUri']}/$asset'),
      );
      if (!font.existsSync()) continue;
      await (FontLoader('packages/lucide_icons_flutter/$family')
            ..addFont(font.readAsBytes().then((b) => ByteData.sublistView(b))))
          .load();
    }
    final icons = packages.singleWhere((p) => p['name'] == 'cupertino_icons');
    await (FontLoader('packages/cupertino_icons/CupertinoIcons')..addFont(
          File.fromUri(
            config.absolute.uri.resolve(
              '${icons['rootUri']}/assets/CupertinoIcons.ttf',
            ),
          ).readAsBytes().then((b) => ByteData.sublistView(b)),
        ))
        .load();
  });

  for (final (language, dark) in [('en', false), ('zh', false), ('zh', true)]) {
    testWidgets('agent browser screens ($language${dark ? ', dark' : ''})', (
      tester,
    ) async {
      Nova.dark = dark;
      addTearDown(() => Nova.dark = false);
      tester.view.physicalSize = const Size(390, 844);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final avatar = PetAvatarStore();
      final (listing, signIn) = (await tester.runAsync(
        () async => (await _wireframe(), await _wireframe(signIn: true)),
      ))!;
      final page = BrowserFrame(listing, 360, 720);
      final login = BrowserFrame(signIn, 360, 720);

      Future<void> show(
        Widget home,
        String name, {
        Future<void> Function()? before,
      }) async {
        await tester.pumpWidget(
          MaterialApp(
            debugShowCheckedModeBanner: false,
            theme: novaTheme(dark ? Brightness.dark : Brightness.light),
            home: home,
          ),
        );
        final context = tester.element(find.byWidget(home));
        await tester.runAsync(() async {
          for (final bytes in [listing, signIn]) {
            await precacheImage(MemoryImage(bytes), context);
          }
          for (final width in [30, 88, 148]) {
            await precacheImage(
              ResizeImage.resizeIfNeeded(
                width,
                null,
                const AssetImage(petAvatarAsset),
              ),
              context,
            );
          }
        });
        await tester.pump();
        if (before != null) await before();
        // Breathing borders never settle; a fixed pump keeps captures stable.
        await tester.pump(const Duration(milliseconds: 400));
        await tester.pump(const Duration(milliseconds: 400));
        await expectLater(
          find.byWidget(home),
          matchesGoldenFile(
            'goldens/browser-$name-$language${dark ? '-dark' : ''}.png',
          ),
        );
      }

      final working = _state(BrowserPhase.working, frame: page);
      await show(_chat(working, avatar, language), 'a-chat-pip-collapsed');
      await show(
        _chat(working, avatar, language),
        'b-chat-pip-expanded',
        before: () async {
          await tester.tap(find.byKey(const ValueKey('browser-pip-working')));
          await tester.pump(const Duration(milliseconds: 300));
        },
      );
      final confirm = _state(
        BrowserPhase.needsConfirm,
        frame: page,
        confirm: const BrowserConfirm(
          kind: 'submit',
          host: 'example.com',
          label: 'Book a table',
        ),
      );
      await show(
        _chat(confirm, avatar, language, strip: true),
        'c-confirm-strip',
      );
      final handover = _state(
        BrowserPhase.needsUser,
        frame: login,
        reason: 'sign_in',
      );
      await show(
        _chat(handover, avatar, language, strip: true),
        'd-handover-strip',
      );
      final held = _state(
        BrowserPhase.takenOver,
        frame: login,
        reason: 'sign_in',
      );
      await show(
        BrowserTakeoverPage(
          state: held,
          language: language,
          webView: SizedBox.expand(
            child: Image.memory(
              signIn,
              fit: BoxFit.cover,
              alignment: Alignment.topCenter,
            ),
          ),
        ),
        'e-takeover',
      );
      await show(
        BrowserLoginsPage(
          port: FakeBrowserPort(
            sites: ['example.com', 'example.net', 'example.org'],
          ),
          language: language,
        ),
        'f-logins',
      );
      await show(_call(handover, avatar, language), 'g-voice-call');
      await tester.pumpWidget(const SizedBox());
    });
  }
}
