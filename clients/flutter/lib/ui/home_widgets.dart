import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

import '../photos/photo_evidence_source.dart' show photoOnlyTimelineEntry;
import 'timeline_briefs.dart' show timelineEntryDay;
import 'timeline_palette.dart' show timelineKind;

/// Where a tap on a home-screen widget asks the app to go.
enum HomeWidgetRoute {
  timeline,
  chat,
  voice,
  news;

  static HomeWidgetRoute? parse(Object? value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    final name = uri == null || uri.host.isEmpty ? value : uri.host;
    return HomeWidgetRoute.values.where((r) => r.name == name).firstOrNull;
  }
}

/// A widget tap: where it goes, and the Space the tapped widget showed.
typedef HomeWidgetTap = ({HomeWidgetRoute route, String? space});

/// A Space id as the widgets carry it: letters, digits, `_` and `-` only.
final _spaceId = RegExp(r'^[A-Za-z0-9_-]{1,200}$');

/// What the platform hands over for a tap: `{route, space}`, or a bare
/// route. A malformed Space is dropped; the tap stays in the open one.
HomeWidgetTap? parseHomeWidgetTap(Object? value) {
  final route = HomeWidgetRoute.parse(value is Map ? value['route'] : value);
  if (route == null) return null;
  final space = value is Map ? value['space'] : null;
  return (
    route: route,
    space: space is String && _spaceId.hasMatch(space) ? space : null,
  );
}

/// Opens Space [id] for a widget tap; true once it is the open one. False
/// when it is no longer the user's, or they chose to stay.
typedef OpenWidgetSpace = Future<bool> Function(String id);

/// Lets a widget tap open the Space the widget showed.
class HomeWidgetSpaces extends InheritedWidget {
  const HomeWidgetSpaces({super.key, required this.open, required super.child});

  final OpenWidgetSpace open;

  static OpenWidgetSpace? of(BuildContext context) =>
      context.getInheritedWidgetOfExactType<HomeWidgetSpaces>()?.open;

  @override
  bool updateShouldNotify(HomeWidgetSpaces oldWidget) => false;
}

String _day(DateTime date) =>
    '${date.year.toString().padLeft(4, '0')}-${date.month.toString().padLeft(2, '0')}-${date.day.toString().padLeft(2, '0')}';

String _text(Object? value) => value is String ? value.trim() : '';

/// What the widgets show, as plain data. Every item keeps its own day, so
/// the widgets pick "today" themselves and stay right past midnight without
/// the app.
Map<String, dynamic> homeWidgetSnapshot({
  required List todos,
  Map<String, dynamic>? timeline,
  List goals = const [],
  List schedules = const [],
  List news = const [],
  required String assistantName,
  required String language,
  String? space,
  DateTime? now,
}) {
  final moment = now ?? DateTime.now();
  final today = _day(moment);
  final open = <(String?, int, Map<String, dynamic>)>[];
  for (final (index, value) in todos.indexed) {
    if (value is! Map) continue;
    if (const {'done', 'cancelled'}.contains(value['status'])) continue;
    final title = _text(value['title']);
    if (title.isEmpty) continue;
    final due = value['due'] is String && _isoDay.hasMatch(value['due'])
        ? value['due'] as String
        : null;
    final remind = _millis(value['remind_at']);
    open.add((
      due,
      index,
      {'id': '${value['id']}', 'title': title, 'due': ?due, 'remind': ?remind},
    ));
  }
  // Soonest first; undated last, in the order they were made.
  open.sort((a, b) {
    final (ad, ai, _) = a;
    final (bd, bi, _) = b;
    if (ad != bd) {
      if (ad == null) return 1;
      if (bd == null) return -1;
      return ad.compareTo(bd);
    }
    return ai.compareTo(bi);
  });

  final opening = _text(timeline?['opening']);
  final generated = timeline?['generated_at'] is String
      ? DateTime.tryParse(timeline!['generated_at'] as String)?.toLocal()
      : null;
  final briefs = <(DateTime, Map<String, dynamic>)>[];
  for (final entry in timeline?['entries'] as List? ?? const []) {
    if (entry is! Map || (entry['kind'] ?? 'profile') != 'timeline') continue;
    final brief = entry['brief'];
    if (brief is! Map || photoOnlyTimelineEntry(entry)) continue;
    final day = timelineEntryDay(entry);
    if (day == null) continue;
    final title = _text(brief['title']).isNotEmpty
        ? _text(brief['title'])
        : _text(entry['text']);
    if (title.isEmpty) continue;
    final facts = brief['facts'] is List ? brief['facts'] as List : const [];
    final detail = facts
        .whereType<Map>()
        .map((fact) => _text(fact['text']))
        .where((text) => text.isNotEmpty)
        .firstOrNull;
    briefs.add((
      day,
      {
        'key': '${entry['key']}',
        'title': title,
        'detail': ?detail,
        'kind': timelineKind(brief['kind']),
        'day': _day(day),
      },
    ));
  }
  // Today first, then past days newest first (the latest is what an empty
  // day falls back to), then coming days soonest first, so the cut below
  // never drops those for others; within a day attention first, then the
  // newest.
  int bucket(String day) =>
      day == today ? 0 : (day.compareTo(today) < 0 ? 1 : 2);
  briefs.sort((a, b) {
    final ad = a.$2['day'] as String, bd = b.$2['day'] as String;
    if (ad != bd) {
      final ab = bucket(ad), bb = bucket(bd);
      if (ab != bb) return ab.compareTo(bb);
      return ab == 2 ? ad.compareTo(bd) : bd.compareTo(ad);
    }
    final ak = a.$2['kind'] == 'attention' ? 0 : 1;
    final bk = b.$2['kind'] == 'attention' ? 0 : 1;
    return ak != bk ? ak.compareTo(bk) : b.$1.compareTo(a.$1);
  });

  final latestPast = briefs
      .map((b) => b.$2['day'] as String)
      .where((day) => day.compareTo(today) < 0)
      .firstOrNull;

  // The fallbacks, shown when today has nothing: the next scheduled tasks
  // (a few, so the widget moves on to the next when one comes due), the
  // goals under way, the top news.
  final upcoming = [
    for (final item in schedules.whereType<Map>())
      if (item['enabled'] == true && _text(item['title']).isNotEmpty)
        if (_millis((item['next_slot'] as Map?)?['scheduled_at']) case final at?
            when at > moment.millisecondsSinceEpoch)
          {'title': _text(item['title']), 'at': at},
  ]..sort((a, b) => (a['at'] as int).compareTo(b['at'] as int));
  final allTodos = todos.whereType<Map>().toList();
  final goalRows = [
    for (final goal in goals.whereType<Map>())
      if ((goal['status'] ?? 'active') == 'active' &&
          _text(goal['title']).isNotEmpty)
        _goalRow(goal, allTodos),
  ];
  final newsRows = [
    for (final item in news.whereType<Map>())
      if (_text(item['title']).isNotEmpty)
        {
          'title': _text(item['title']),
          'source': ?(_text(item['source_name']).isEmpty
              ? null
              : _text(item['source_name'])),
          'at': ?_millis(item['published_at'] ?? item['first_seen']),
        },
  ];

  return {
    'v': 2,
    // Which Space this is: each keeps its own snapshot, so a widget can
    // be pinned to one while another is open.
    'space': ?space,
    'lang': language == 'zh' ? 'zh' : 'en',
    'assistant': assistantName,
    'todos': [for (final (_, _, row) in open.take(8)) row],
    if (opening.isNotEmpty && generated != null)
      'opening': {'text': opening, 'day': _day(generated)},
    // Today's, then a few of the latest earlier day (what an empty day falls
    // back to) and of coming days (today's after midnight, if the app has
    // not written since): neither crowds out the other.
    'briefs': [
      for (final (_, row) in briefs.where((b) => b.$2['day'] == today).take(6))
        row,
      for (final (_, row)
          in briefs.where((b) => b.$2['day'] == latestPast).take(3))
        row,
      for (final (_, row)
          in briefs
              .where((b) => (b.$2['day'] as String).compareTo(today) > 0)
              .take(3))
        row,
    ],
    'schedules': upcoming.take(3).toList(),
    'goals': goalRows.take(2).toList(),
    'news': newsRows.take(2).toList(),
  };
}

/// [value], an ISO time, as epoch milliseconds: both platforms read that.
int? _millis(Object? value) =>
    value is String ? DateTime.tryParse(value)?.millisecondsSinceEpoch : null;

/// One goal under way: its steps done of all, and the next open one.
Map<String, dynamic> _goalRow(Map goal, List<Map> todos) {
  final steps = todos
      .where((t) => t['goal_id'] == goal['id'] && t['status'] != 'cancelled')
      .toList();
  final progress = goal['progress'] as Map?;
  final done =
      (progress?['done'] as num?)?.toInt() ??
      steps.where((t) => t['status'] == 'done').length;
  final total = (progress?['total'] as num?)?.toInt() ?? steps.length;
  final next = goalNextStep(goal, todos);
  return {
    'title': _text(goal['title']),
    'done': done,
    'total': total,
    'next': ?(next == null ? null : _text(next['title'])),
  };
}

/// The next open step of [goal]: soonest due first, then oldest. The row
/// itself, not a copy, so a caller can remove it from [todos].
T? goalNextStep<T extends Map>(Map goal, List<T> todos) {
  final open =
      todos
          .where(
            (t) =>
                t['goal_id'] == goal['id'] &&
                !const ['done', 'cancelled'].contains(t['status']),
          )
          .toList()
        ..sort((a, b) {
          final ad = a['due'] as String?, bd = b['due'] as String?;
          if (ad != bd) {
            if (ad == null) return 1;
            if (bd == null) return -1;
            return ad.compareTo(bd);
          }
          return '${a['created_at'] ?? ''}'.compareTo(
            '${b['created_at'] ?? ''}',
          );
        });
  return open.firstOrNull;
}

final _isoDay = RegExp(r'^\d{4}-\d{2}-\d{2}$');

/// The app's side of the home-screen widgets: it hands them a snapshot to
/// draw and the assistant's portrait, and takes the place a tap asked for.
class HomeWidgets {
  HomeWidgets({MethodChannel? channel, this.delay = const Duration(seconds: 1)})
    : _channel = channel ?? const MethodChannel('nova/widget/v1');

  final MethodChannel _channel;
  final Duration delay;
  Timer? _timer;
  String? _sent;
  Map<String, dynamic> Function()? _build;
  Object? _avatarKey;

  /// Bumped by each [setAvatar]; only the latest one reaches the widgets.
  int _avatarRequest = 0;
  bool _unsupported = false;

  /// Sends what [build] returns at most once per [delay]. It is built when
  /// sent, so calling this on every frame costs nothing; the same snapshot
  /// twice is sent once.
  void publish(Map<String, dynamic> Function() build) {
    if (_unsupported) return;
    _build = build;
    _timer ??= Timer(delay, () => unawaited(_send()));
  }

  Future<void> _send() async {
    _timer = null;
    final build = _build;
    if (build == null) return;
    final String json;
    try {
      json = jsonEncode(build());
    } catch (_) {
      return;
    }
    if (json == _sent) return;
    try {
      await _channel.invokeMethod<void>('update', json);
      _sent = json;
    } on MissingPluginException {
      _unsupported = true;
    } on PlatformException {
      // The widgets keep the last snapshot; the next change tries again.
    }
  }

  /// Gives the widgets the portrait: [file] when the user picked one, else
  /// the default [asset]. Its first frame goes as a small PNG, once per
  /// change of [key].
  Future<void> setAvatar({
    required Object key,
    String? space,
    String? file,
    required String asset,
    Future<ByteData> Function(String)? loadAsset,
  }) async {
    if (_unsupported || key == _avatarKey) return;
    _avatarKey = key;
    final request = ++_avatarRequest;
    try {
      Uint8List? png;
      if (file != null) {
        try {
          png = await _firstFramePng(await File(file).readAsBytes(), 192);
        } catch (_) {
          // A missing or unreadable file shows the default, as in the App.
          png = null;
        }
      }
      if (png == null) {
        final data = await (loadAsset ?? rootBundle.load)(asset);
        png = await _firstFramePng(
          data.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes),
          192,
        );
      }
      // A later call took over while this one decoded: its portrait goes.
      if (request != _avatarRequest) return;
      await _channel.invokeMethod<void>('avatar', {'space': space, 'png': png});
    } on MissingPluginException {
      _unsupported = true;
    } catch (_) {
      // Only the latest request's key is forgotten, so it is tried again.
      if (request == _avatarRequest) _avatarKey = null;
    }
  }

  static Future<Uint8List?> _firstFramePng(Uint8List bytes, int size) async {
    // The shorter side becomes [size] and the aspect is kept; the widgets
    // crop it to a circle themselves.
    // Every native handle is released, also when a damaged file fails to decode.
    final buffer = await ui.ImmutableBuffer.fromUint8List(bytes);
    ui.ImageDescriptor? descriptor;
    ui.Codec? codec;
    ui.Image? image;
    try {
      descriptor = await ui.ImageDescriptor.encoded(buffer);
      final wide = descriptor.width >= descriptor.height;
      codec = await descriptor.instantiateCodec(
        targetWidth: wide ? null : size,
        targetHeight: wide ? size : null,
      );
      image = (await codec.getNextFrame()).image;
      final data = await image.toByteData(format: ui.ImageByteFormat.png);
      return data?.buffer.asUint8List(data.offsetInBytes, data.lengthInBytes);
    } finally {
      image?.dispose();
      codec?.dispose();
      descriptor?.dispose();
      buffer.dispose();
    }
  }

  /// No Space is open: widgets that follow the open Space go empty. Pinned
  /// ones keep their Space's last snapshot, which is still its own.
  static Future<void> clear({MethodChannel? channel}) async {
    final c = channel ?? const MethodChannel('nova/widget/v1');
    try {
      await c.invokeMethod<void>('update', jsonEncode({'v': 1}));
    } on MissingPluginException {
      // No widgets on this platform.
    } on PlatformException {
      // Tried again the next time no Space is open.
    }
  }

  static String? _spacesSent;

  /// The Spaces a widget may be pinned to, as (id, name). What the widgets
  /// hold of any other Space is dropped, so a removed Space leaves nothing
  /// on the home screen. Sent only when it changes.
  static Future<void> syncSpaces(
    Iterable<({String id, String name})> spaces, {
    MethodChannel? channel,
  }) async {
    final json = jsonEncode([
      for (final s in spaces) {'id': s.id, 'name': s.name},
    ]);
    if (json == _spacesSent) return;
    final c = channel ?? const MethodChannel('nova/widget/v1');
    try {
      await c.invokeMethod<void>('spaces', json);
      _spacesSent = json;
    } on MissingPluginException {
      // No widgets on this platform.
    } on PlatformException {
      // Sent again with the next change.
    }
  }

  @visibleForTesting
  static void debugResetSpaces() => _spacesSent = null;

  /// A tap handed from one Space's shell to the Space it came from.
  static HomeWidgetTap? _held;

  @visibleForTesting
  static void debugResetHeld() => _held = null;

  /// The place a widget tap asked for while the app was closed, once.
  /// [space] is the open Space: a tap held for it comes first.
  Future<HomeWidgetTap?> takeRoute({String? space}) async {
    if (_held case final held? when held.space == space) {
      _held = null;
      return held;
    }
    if (_unsupported) return null;
    try {
      return parseHomeWidgetTap(
        await _channel.invokeMethod<Object?>('takeRoute'),
      );
    } on MissingPluginException {
      _unsupported = true;
      return null;
    } on PlatformException {
      return null;
    }
  }

  /// Where [tap] is followed. Shown by a Space other than [current], that
  /// Space is opened first and its shell takes the tap: null is returned.
  /// When it cannot open (gone, or the user stays), the tap is followed in
  /// [current] and returned.
  static Future<HomeWidgetTap?> follow(
    HomeWidgetTap tap, {
    required String? current,
    required OpenWidgetSpace? open,
  }) async {
    final space = tap.space;
    if (space == null || space == current || open == null) return tap;
    // Held first: the next shell may ask before [open] returns.
    _held = tap;
    bool opened;
    try {
      opened = await open(space);
    } catch (_) {
      opened = false;
    }
    if (opened) return null;
    if (identical(_held, tap)) _held = null;
    return tap;
  }

  /// [listener] runs when a widget is tapped while the app is open.
  void onRoute(void Function() listener) {
    _routeOwners[_channel.name] = this;
    _channel.setMethodCallHandler((call) async {
      if (call.method == 'route') listener();
    });
  }

  /// Who holds each channel's handler: a shell disposed after its successor
  /// registered must not clear the successor's.
  static final _routeOwners = <String, HomeWidgets>{};

  @visibleForTesting
  String? get sent => _sent;

  void dispose() {
    _timer?.cancel();
    if (identical(_routeOwners[_channel.name], this)) {
      _routeOwners.remove(_channel.name);
      _channel.setMethodCallHandler(null);
    }
  }
}
