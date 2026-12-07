import 'dart:convert';
import 'dart:typed_data';

import 'package:cryptography/cryptography.dart'
    show SecretBox, SecretKeyData, Mac;
import 'package:cryptography/dart.dart';

import 'sync_crypto.dart' show b64u, randomBytes, unb64u;

// 12-hub-spec §2.7.1: a notification's content encrypted to one phone's own
// notification key, as a compact JWE (`dir`/`A256GCM`). Mirrors
// runtime/src/ledger-v2/push-notice.ts; shared vectors in
// tests/fixtures/push-notice/v1/vectors.json. The native extension and
// messaging service open it (NovaPushCrypto on both platforms).

/// The kinds (board B ⑤): a result, a request to confirm, a reminder, and a
/// message in a conversation.
enum NoticeKind { result, approval, reminder, message }

class Notice {
  const Notice(
    this.kind,
    this.title,
    this.body, {
    this.tag,
    this.conversation,
    this.message,
  });
  final NoticeKind kind;
  final String title, body;

  /// What the notice replaces or withdraws on the phone, inside the
  /// ciphertext: the copy beside it is routing only, open to the hub.
  final String? tag;

  /// What opening the notice shows: a conversation and a message in it.
  final String? conversation, message;

  Notice withTag(String? tag) => Notice(
    kind,
    title,
    body,
    tag: tag,
    conversation: conversation,
    message: message,
  );

  @override
  bool operator ==(Object other) =>
      other is Notice &&
      other.kind == kind &&
      other.title == title &&
      other.body == body &&
      other.tag == tag &&
      other.conversation == conversation &&
      other.message == message;
  @override
  int get hashCode =>
      Object.hash(kind, title, body, tag, conversation, message);
  @override
  String toString() =>
      'Notice(${kind.name}, $title, $body, $tag, $conversation, $message)';
}

final noticeTagPattern = RegExp(r'^[A-Za-z0-9_-]{1,64}$');

/// A conversation or message id: printable ASCII that JSON leaves unescaped.
final noticeIdPattern = RegExp(r'^[\x21\x23-\x5B\x5D-\x7E]{1,128}$');

/// Absent, or a string matching [pattern] (a JSON `null` is not absent).
bool _optional(Map value, String key, RegExp pattern) {
  if (!value.containsKey(key)) return true;
  final field = value[key];
  return field is String && pattern.hasMatch(field);
}

/// `{"alg":"dir","enc":"A256GCM"}`, spelled one way on every end.
const _header = 'eyJhbGciOiJkaXIiLCJlbmMiOiJBMjU2R0NNIn0';
const noticeMaxBytes = 3000;
const noticeTitleMax = 120, noticeBodyMax = 1024;
const _titleBytes = 360, _bodyBytes = 1400;
final _gcm = DartAesGcm.with256bits();

/// UTF-8 bytes of [text] inside the JSON plaintext (escapes counted).
int _jsonBytes(String text) => utf8.encode(jsonEncode(text)).length - 2;

/// [text] cut on a code point to at most [units] UTF-16 units and [bytes]
/// UTF-8 bytes once JSON-escaped, an ellipsis marking the cut; the same cut
/// as the desktop's.
String clipNotice(String text, int units, int bytes) {
  if (text.length <= units && _jsonBytes(text) <= bytes) return text;
  final out = StringBuffer();
  var n = 0, b = 0;
  for (final rune in text.runes) {
    final point = String.fromCharCode(rune);
    final u = point.length, w = _jsonBytes(point);
    if (n + u > units - 1 || b + w > bytes - 3) break;
    out.write(point);
    n += u;
    b += w;
  }
  return '$out…';
}

/// The clipped plaintext, keys in this order (the desktop's `JSON.stringify`).
String noticePlaintext(Notice notice) {
  final fields = {
    'tag': ?notice.tag,
    'conversation': ?notice.conversation,
    'message': ?notice.message,
  };
  if (!_optional(fields, 'tag', noticeTagPattern) ||
      !_optional(fields, 'conversation', noticeIdPattern) ||
      !_optional(fields, 'message', noticeIdPattern)) {
    throw ArgumentError('invalid_notice');
  }
  return jsonEncode({
    'kind': notice.kind.name,
    'title': clipNotice(notice.title, noticeTitleMax, _titleBytes),
    'body': clipNotice(notice.body, noticeBodyMax, _bodyBytes),
    ...fields,
  });
}

/// Encrypts [notice] to a phone's 32-byte key; [iv] for the vectors only.
String sealNotice(List<int> key, Notice notice, {List<int>? iv}) {
  final nonce = iv ?? randomBytes(12);
  if (key.length != 32 || nonce.length != 12) {
    throw ArgumentError('invalid_notice_key');
  }
  final box = _gcm.encryptSync(
    utf8.encode(noticePlaintext(notice)),
    secretKeyData: SecretKeyData(key),
    nonce: nonce,
    aad: ascii.encode(_header),
  );
  final compact =
      '$_header..${b64u(nonce)}.${b64u(box.cipherText)}.${b64u(box.mac.bytes)}';
  if (compact.length > noticeMaxBytes) throw StateError('notice_too_large');
  return compact;
}

/// Opens a notice as the phone's extension would; null when anything is off.
Notice? openNotice(List<int> key, String compact) {
  try {
    final parts = compact.split('.');
    if (compact.length > noticeMaxBytes ||
        parts.length != 5 ||
        parts[1].isNotEmpty) {
      return null;
    }
    final header = jsonDecode(utf8.decode(unb64u(parts[0]))) as Map;
    if (header.length != 2 ||
        header['alg'] != 'dir' ||
        header['enc'] != 'A256GCM') {
      return null;
    }
    final iv = unb64u(parts[2]), tag = unb64u(parts[4]);
    if (iv.length != 12 || tag.length != 16) return null;
    final plain = _gcm.decryptSync(
      SecretBox(unb64u(parts[3]), nonce: iv, mac: Mac(tag)),
      secretKeyData: SecretKeyData(key),
      aad: ascii.encode(parts[0]),
    );
    final value = jsonDecode(utf8.decode(plain)) as Map;
    final kind = NoticeKind.values
        .where((k) => k.name == value['kind'])
        .firstOrNull;
    final title = value['title'], body = value['body'], sealed = value['tag'];
    final conversation = value['conversation'], message = value['message'];
    if (!_optional(value, 'tag', noticeTagPattern) ||
        !_optional(value, 'conversation', noticeIdPattern) ||
        !_optional(value, 'message', noticeIdPattern)) {
      return null;
    }
    if (kind == null ||
        title is! String ||
        body is! String ||
        title.length > noticeTitleMax ||
        body.length > noticeBodyMax) {
      return null;
    }
    return Notice(
      kind,
      title,
      body,
      tag: sealed as String?,
      conversation: conversation as String?,
      message: message as String?,
    );
  } catch (_) {
    return null;
  }
}

/// A fresh 32-byte notification key, unpadded base64url.
String newNoticeKey() => b64u(Uint8List.fromList(randomBytes(32)));
