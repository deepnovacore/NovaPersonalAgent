import 'dart:convert';

import 'package:crypto/crypto.dart';

import '../sync/device_calls.dart' show DeviceCallError;
import 'source_store.dart';

// `messages.read` (board connector-read-1211): the connected messages
// (Feishu and the like) for a time window, read where they are. This phone
// reads its own copy while it collects them; otherwise it asks the computer
// that does, through that computer's published `source_read`. Either way only
// a model the user allowed to process them receives them, and `coverage` says
// what the window really holds.

/// Connected messages are kept this long on every device.
const messageRetention = Duration(days: 30);
const _maxWindow = Duration(days: 31);
const _defaultWindow = Duration(days: 7);
const _pageMessages = 200;
const _textChars = 1000;

/// Calls the computer's `source_read`; throws [DeviceCallError].
typedef RemoteSourceRead =
    Future<Object?> Function(Map<String, dynamic> params);

Map<String, dynamic> _unavailable(String reason, String message) => {
  'available': false,
  'reason': reason,
  'message': message,
  'messages': const <Object>[],
};

const _remoteFailures = {
  'offline': '电脑不在线，暂时读不到飞书消息；电脑上线后再试，或如实告诉用户。',
  'device_offline': '电脑不在线，暂时读不到飞书消息；电脑上线后再试，或如实告诉用户。',
  'not_authorized': '电脑上还没有设置模型，读不到它的飞书消息；请如实告诉用户先在电脑上设置模型。',
  'unknown_method': '电脑上的应用版本太旧，还不能提供飞书消息。',
  'unknown_tool': '电脑上的应用版本太旧，还不能提供飞书消息。',
  'too_large': '这一页内容太大，缩小时间范围再试。',
  'timeout': '等电脑回复超时，稍后再试。',
};

/// Pulls the read's window into this phone's store before a read (12-12: on
/// demand, not only what background collection happened to fetch). Returns
/// `{provider, status: fresh|partial|unavailable, code?}`; never throws.
typedef LocalPull =
    Future<Map<String, dynamic>> Function(DateTime since, DateTime before);

/// A chat's display name on this phone (its Feishu name), or null.
typedef ChatName = String? Function(String chatId);

/// A cursor says which device made it: `L:<offset>` this phone's Feishu,
/// else the computer's own cursor. With no source (`all`) and both a local
/// copy and a computer, `R:<computer cursor>` the phone chats the computer
/// keeps follow the local part. A cursor made on the other device means
/// collection moved mid-read: the caller reads again (`cursor_stale`).
const _localPart = 'L:', _remotePart = 'R:';
final _localCursor = RegExp(r'^L:(\d+)$');

/// A cursor starting with this mark comes from a read whose first-page pull
/// was not fresh: every later page stays incomplete.
const _partialMark = '~';

/// Feishu collection moved to the other device in the middle of a read.
Map<String, dynamic> get _stale =>
    _unavailable('cursor_stale', '读取中途飞书改由另一台设备同步，请从头再读一次。');

/// Carries an incomplete pull to the read's later pages.
Map<String, dynamic> _carryPartial(Map<String, dynamic> read, bool partial) {
  if (!partial) return read;
  if (read['coverage'] case final Map coverage) coverage['complete'] = false;
  if (read['next_cursor'] case final String next) {
    read['next_cursor'] = '$_partialMark$next';
  }
  return read;
}

/// Reads one page. [provider] is the `endpoint|model` the result goes to.
/// [local] is this phone's store while it collects the messages itself, and
/// [pull] brings it up to date on a read's first page; [remote] reaches a
/// computer that publishes `source_read`, which pulls on its side.
/// [interactive]: the user asked just now (a chat), not a scheduled run; only
/// then may a connector with no chats chosen take the most active ones.
Future<Map<String, dynamic>> readConnectedMessages({
  required Map<String, dynamic> args,
  required String? provider,
  required SourceStore? local,
  required RemoteSourceRead? remote,
  LocalPull? pull,
  ChatName? chatName,
  DateTime Function()? now,
  bool interactive = true,
}) async {
  if (provider == null || provider.isEmpty) {
    return _unavailable('model_settings_required', '没有可用的模型设置。');
  }
  final at = (now ?? DateTime.now)().toUtc();
  DateTime? parse(Object? v) => v is String ? DateTime.tryParse(v) : null;
  final before = parse(args['before'])?.toUtc() ?? at;
  final since =
      parse(args['since'])?.toUtc() ?? before.subtract(_defaultWindow);
  if (!since.isBefore(before) || before.difference(since) > _maxWindow) {
    return _unavailable('invalid_window', '时间范围要在 31 天以内，且开始早于结束。');
  }
  final source = switch (args['source']) {
    'feishu' => 'feishu',
    'phone' => 'phone',
    _ => null,
  };
  // A cursor this read did not make is never a fresh start.
  if (args['cursor'] != null && args['cursor'] is! String) return _stale;
  final given = args['cursor'] as String?;
  var partial = given?.startsWith(_partialMark) ?? false;
  final cursor = partial ? given!.substring(_partialMark.length) : given;

  Future<Map<String, dynamic>> readRemote(String? only, String? at) async {
    if (remote == null) {
      return _unavailable(
        'no_source',
        '这台设备和同一 Space 的电脑都没有同步飞书消息；请用户先在连接器里连接飞书。',
      );
    }
    try {
      final value = await remote({
        'since': since.toIso8601String(),
        'before': before.toIso8601String(),
        'cursor': ?at,
        'source': ?only,
        'recipient': provider,
        'interactive': interactive,
      });
      if (value is Map) {
        return {'available': true, ...Map<String, dynamic>.from(value)};
      }
      return _unavailable('failed', '电脑返回的内容无法读取。');
    } on DeviceCallError catch (e) {
      return _unavailable(
        e.code == 'offline' ? 'device_offline' : e.code,
        _remoteFailures[e.code] ?? '读取电脑上的飞书消息失败（${e.code}）。',
      );
    }
  }

  // The computer's phone chats, after this phone's Feishu part of a merged
  // read. Still only phone chats if Feishu collection moved to the computer
  // since: the Feishu part was already read, and must not come again.
  if (source == null && cursor != null && cursor.startsWith(_remotePart)) {
    final rest = cursor.substring(_remotePart.length);
    final read = await readRemote('phone', rest.isEmpty ? null : rest);
    if (read['next_cursor'] is String) {
      read['next_cursor'] = '$_remotePart${read['next_cursor']}';
    }
    return _carryPartial(read, partial);
  }
  // This phone's own store holds only Feishu; phone chats live on the computer
  // it syncs to, read after the local part when every source is asked for.
  if (local != null && source != 'phone') {
    final both = source == null && remote != null;
    final offset = cursor == null
        ? 0
        : int.tryParse(_localCursor.firstMatch(cursor)?.group(1) ?? '');
    // The computer made this cursor before Feishu collection moved here; its
    // position means nothing in this store.
    if (offset == null || offset < 0) return _stale;
    final fetched = cursor == null && pull != null
        ? await pull(since, before)
        : null;
    final read = await _readLocal(
      local,
      provider,
      since,
      before,
      offset,
      at,
      chatName,
    );
    if (fetched != null && read['coverage'] is Map) {
      final coverage = read['coverage'] as Map;
      coverage['fetch'] = [fetched];
      if (fetched['status'] != 'fresh') coverage['complete'] = false;
    }
    if (fetched != null && fetched['status'] != 'fresh') partial = true;
    if (both && read['available'] == true) {
      final next = read['next_cursor'];
      // The computer's phone chats follow: the window is not done yet.
      read['next_cursor'] = next ?? _remotePart;
      if (read['coverage'] case final Map coverage) {
        coverage['complete'] = false;
      }
    }
    return _carryPartial(read, partial);
  }
  // Feishu collection moved to the computer in the middle of a merged read:
  // the computer's part goes on; a local position means nothing there.
  if (cursor != null && cursor.startsWith(_localPart)) return _stale;
  final rest = cursor != null && cursor.startsWith(_remotePart)
      ? cursor.substring(_remotePart.length)
      : cursor;
  return _carryPartial(
    await readRemote(source, rest == null || rest.isEmpty ? null : rest),
    partial,
  );
}

Future<Map<String, dynamic>> _readLocal(
  SourceStore store,
  String provider,
  DateTime since,
  DateTime before,
  int offset,
  DateTime now,
  ChatName? chatName,
) async {
  List<Map<String, dynamic>> rows;
  try {
    // 12-11 同步即同意: connecting Feishu here is the consent for the model
    // that reads it, unless the user stopped processing.
    await store.enableDefaultProcessing(provider);
    rows = await store.readAuthorizedEvidenceAsync(provider, 'profile');
  } on StateError catch (e) {
    if (e.message == 'processing_consent_required') {
      return _unavailable('not_authorized', '飞书消息没有授权给当前模型处理，请用户在飞书连接里授权。');
    }
    // The store changed under the read (a page landed): not an empty window.
    return _unavailable('busy', '飞书消息正在更新，稍后再读一次。');
  }
  final from = since.millisecondsSinceEpoch, to = before.millisecondsSinceEpoch;
  final inWindow = [
    for (final m in rows)
      if ((m['created_at'] as int) >= from && (m['created_at'] as int) < to) m,
  ];
  final page = inWindow.skip(offset).take(_pageMessages).toList();
  final next = offset + page.length;
  final kept = now.subtract(messageRetention);
  return {
    'available': true,
    'window': {
      'since': since.toIso8601String(),
      'before': before.toIso8601String(),
    },
    'messages': [
      for (final m in page)
        {
          'at': DateTime.fromMillisecondsSinceEpoch(
            m['created_at'] as int,
            isUtc: true,
          ).toIso8601String(),
          'kind': 'im',
          'conversation': _conversation(m['chat_id'] as String, chatName),
          'sender': m['relation'] == 'self'
              ? 'me'
              : _label('${m['sender_id'] ?? 'unknown'}', 'p'),
          'from_me': m['relation'] == 'self',
          'text': _clip(m['text'] as String? ?? ''),
        },
    ],
    'next_cursor': next < inWindow.length ? '$_localPart$next' : null,
    'coverage': {
      'complete': next >= inWindow.length && !since.isBefore(kept),
      'kept_since': kept.toIso8601String(),
      'retention_days': messageRetention.inDays,
      'omitted': 0,
    },
  };
}

String _clip(String text) =>
    text.length <= _textChars ? text : text.substring(0, _textChars);

/// The model never sees the connector's identifiers: a stable opaque label,
/// as the computer gives it.
String _label(String id, [String prefix = 'c']) =>
    '$prefix${sha256.convert(utf8.encode(id)).toString().substring(0, 8)}';

/// What the model calls a chat: its name as the user sees it in Feishu, or
/// the opaque label when this phone has not seen the name.
String _conversation(String chat, ChatName? chatName) {
  final name = chatName?.call(chat)?.trim();
  return name == null || name.isEmpty
      ? _label(chat)
      : (name.length <= 60 ? name : name.substring(0, 60));
}

/// The window a scheduled run reads: since this task last completed, or one
/// period of its rule the first time (a day, a week). At most 31 days; the
/// run says so when its period is longer.
({DateTime since, DateTime before}) scheduledMessagesWindow(
  Map rule,
  DateTime? lastCompleted,
  DateTime now,
) {
  final period = switch (rule['kind']) {
    'daily' => const Duration(days: 1),
    _ => const Duration(days: 7),
  };
  final before = now.toUtc();
  var since = (lastCompleted ?? before.subtract(period)).toUtc();
  if (before.difference(since) > _maxWindow) {
    since = before.subtract(_maxWindow);
  }
  return (since: since, before: before);
}
