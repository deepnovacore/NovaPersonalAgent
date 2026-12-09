import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../photos/photo_evidence_source.dart' show photoOnlyTimelineEntry;
import 'timeline_briefs.dart' show timelineEntryDay;
import 'timeline_palette.dart' show timelineKind;

/// Where a tap on a home-screen widget asks the app to go.
enum HomeWidgetRoute {
  timeline,
  chat,
  voice;

  static HomeWidgetRoute? parse(Object? value) {
    if (value is! String) return null;
    final uri = Uri.tryParse(value);
    final name = uri == null || uri.host.isEmpty ? value : uri.host;
    return HomeWidgetRoute.values.where((r) => r.name == name).firstOrNull;
  }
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
  required String assistantName,
  required String language,
  DateTime? now,
}) {
  final today = _day(now ?? DateTime.now());
  final open = <(String?, int, Map<String, dynamic>)>[];
  for (final (index, value) in todos.indexed) {
    if (value is! Map) continue;
    if (const {'done', 'cancelled'}.contains(value['status'])) continue;
    final title = _text(value['title']);
    if (title.isEmpty) continue;
    final due = value['due'] is String && _isoDay.hasMatch(value['due'])
        ? value['due'] as String
        : null;
    open.add((
      due,
      index,
      {'id': '${value['id']}', 'title': title, 'due': ?due},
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
  // Today first, then coming days soonest first, then past days newest
  // first, so the cut below never drops today's briefs for others; within a
  // day attention first, then the newest.
  int bucket(String day) =>
      day == today ? 0 : (day.compareTo(today) > 0 ? 1 : 2);
  briefs.sort((a, b) {
    final ad = a.$2['day'] as String, bd = b.$2['day'] as String;
    if (ad != bd) {
      final ab = bucket(ad), bb = bucket(bd);
      if (ab != bb) return ab.compareTo(bb);
      return ab == 1 ? ad.compareTo(bd) : bd.compareTo(ad);
    }
    final ak = a.$2['kind'] == 'attention' ? 0 : 1;
    final bk = b.$2['kind'] == 'attention' ? 0 : 1;
    return ak != bk ? ak.compareTo(bk) : b.$1.compareTo(a.$1);
  });

  return {
    'v': 1,
    'lang': language == 'zh' ? 'zh' : 'en',
    'assistant': assistantName,
    'todos': [for (final (_, _, row) in open.take(8)) row],
    if (opening.isNotEmpty && generated != null)
      'opening': {'text': opening, 'day': _day(generated)},
    'briefs': [for (final (_, row) in briefs.take(6)) row],
  };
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
      await _channel.invokeMethod<void>('avatar', png);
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

  /// Empties the widgets: no Space is open, so nothing of one may stay on
  /// the home or lock screen.
  static Future<void> clear({MethodChannel? channel}) async {
    final c = channel ?? const MethodChannel('nova/widget/v1');
    try {
      await c.invokeMethod<void>('update', jsonEncode({'v': 1}));
      await c.invokeMethod<void>('avatar', null);
    } on MissingPluginException {
      // No widgets on this platform.
    } on PlatformException {
      // Tried again the next time no Space is open.
    }
  }

  /// The place a widget tap asked for while the app was closed, once.
  Future<HomeWidgetRoute?> takeRoute() async {
    if (_unsupported) return null;
    try {
      return HomeWidgetRoute.parse(
        await _channel.invokeMethod<String>('takeRoute'),
      );
    } on MissingPluginException {
      _unsupported = true;
      return null;
    } on PlatformException {
      return null;
    }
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
