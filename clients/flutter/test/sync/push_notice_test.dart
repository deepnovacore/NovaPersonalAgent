import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/push_notice.dart';
import 'package:nova_mobile/sync/settings_sync.dart';
import 'package:nova_mobile/sync/sync_crypto.dart' show unb64u;

// 12-hub-spec §2.7.1 on the phone: the shared notice vectors (the desktop
// runs the same file), and the `device.<id>.push` settings entry.

void main() {
  final fixture =
      jsonDecode(
            File(
              '../../tests/fixtures/push-notice/v1/vectors.json',
            ).readAsStringSync(),
          )
          as Map;
  final key = unb64u(fixture['key'] as String);

  test('shared vectors: same notice and iv, same JWE; it opens', () {
    final vectors = (fixture['vectors'] as List).cast<Map>();
    expect(vectors.length, greaterThanOrEqualTo(5));
    for (final v in vectors) {
      final n = v['notice'] as Map;
      final notice = Notice(
        NoticeKind.values.byName(n['kind'] as String),
        n['title'] as String,
        n['body'] as String,
        tag: n['tag'] as String?,
        conversation: n['conversation'] as String?,
        message: n['message'] as String?,
      );
      expect(noticePlaintext(notice), v['plaintext'], reason: '${v['name']}');
      expect(
        sealNotice(key, notice, iv: unb64u(v['iv'] as String)),
        v['compact'],
        reason: '${v['name']}',
      );
      final plain = jsonDecode(v['plaintext'] as String) as Map;
      expect(
        openNotice(key, v['compact'] as String),
        Notice(
          NoticeKind.values.byName(plain['kind'] as String),
          plain['title'] as String,
          plain['body'] as String,
          tag: plain['tag'] as String?,
          conversation: plain['conversation'] as String?,
          message: plain['message'] as String?,
        ),
        reason: '${v['name']}',
      );
    }
    for (final r in (fixture['rejects'] as List).cast<Map>()) {
      final k = r['key'] == null ? key : unb64u(r['key'] as String);
      expect(
        openNotice(k, r['compact'] as String),
        isNull,
        reason: '${r['name']}',
      );
    }
  });

  test('fresh iv each time; the longest content fits the gateway', () {
    final k = unb64u(newNoticeKey());
    expect(k.length, 32);
    final notice = Notice(NoticeKind.approval, '需' * 500, '😀' * 3000);
    final a = sealNotice(k, notice), b = sealNotice(k, notice);
    expect(a, isNot(b));
    expect(a.length, lessThanOrEqualTo(noticeMaxBytes));
    expect(clipNotice('😀😀😀', 4, 100), '😀…');
    expect(clipNotice('长长长长', 10, 9), '长长…');
    for (final body in ['\n' * 1024, '\u0001' * 1024, '"' * 1024]) {
      expect(
        sealNotice(k, Notice(NoticeKind.result, 'x' * 120, body)).length,
        lessThanOrEqualTo(noticeMaxBytes),
      );
    }
    // Every optional field at its longest still fits, on the longest kind.
    final id = '~' * 128;
    final full = Notice(
      NoticeKind.approval,
      notice.title,
      notice.body,
      tag: 'x' * 64,
      conversation: id,
      message: id,
    );
    final sealed = sealNotice(k, full);
    expect(sealed.length, lessThanOrEqualTo(noticeMaxBytes));
    final opened = openNotice(k, sealed)!;
    expect(
      [opened.tag, opened.conversation, opened.message],
      [full.tag, id, id],
    );
    for (final bad in ['', 'x' * 129, 'a"b', r'a\b', 'a b', 'é']) {
      expect(
        () => noticePlaintext(
          Notice(NoticeKind.message, 't', 'b', conversation: bad),
        ),
        throwsArgumentError,
      );
      expect(
        () =>
            noticePlaintext(Notice(NoticeKind.message, 't', 'b', message: bad)),
        throwsArgumentError,
      );
    }
  });

  test('device.<id>.push: shape, and only that device writes it', () async {
    expect(devicePushKey('device.p1.push'), 'p1');
    expect(devicePushKey('device.p.1.push'), isNull);
    expect(devicePushKey('device.push'), isNull);
    expect(deviceKey('device.p1.push'), isNull);
    final value = DevicePush(newNoticeKey()).toJson();
    expect(
      validSettingOp({
        'type': 'setting.set',
        'key': 'device.p1.push',
        'value': value,
      }),
      isTrue,
    );
    for (final bad in [
      {'v': 1, 'key': 'short'},
      {'v': 2, 'key': value['key']},
      {...value, 'extra': 1},
    ]) {
      expect(
        validSettingOp({
          'type': 'setting.set',
          'key': 'device.p1.push',
          'value': bad,
        }),
        isFalse,
      );
    }
  });
}
