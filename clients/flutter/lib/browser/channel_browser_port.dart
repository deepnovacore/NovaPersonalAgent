import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'browser_port.dart';

/// [BrowserPort] over the native hosts (docs/browser-tools.md, section 1).
class ChannelBrowserPort implements BrowserPort {
  /// [allowLoopback] lets the hosts load pages served on this device
  /// (`localhost`, 127.0.0.0/8, ::1); the rest of the local network stays
  /// refused. [workspaceRoot] is the folder `nova-file:///workspace/…` reads.
  ChannelBrowserPort({this.allowLoopback = false, this.workspaceRoot});
  final bool allowLoopback;
  final String? Function()? workspaceRoot;

  static const _channel = MethodChannel('nova/browser/v1');
  static const _frameChannel = EventChannel('nova/browser/frames');

  Future<T?> _call<T>(String method, [Map<String, Object?>? arguments]) async {
    try {
      // The hosts bound their own work (20 s for a load, 10 s for a script);
      // this covers a reply that never comes.
      return await _channel
          .invokeMethod<T>(method, arguments)
          .timeout(const Duration(seconds: 30));
    } on TimeoutException {
      throw const BrowserPortException('timeout');
    } on PlatformException catch (error) {
      throw BrowserPortException(error.code, error.message);
    } on MissingPluginException {
      throw const BrowserPortException('not_open');
    }
  }

  Future<Map<String, dynamic>> _map(
    String method, [
    Map<String, Object?>? arguments,
  ]) async => Map<String, dynamic>.from(
    await _call<Map<Object?, Object?>>(method, arguments) ?? const {},
  );

  @override
  Future<void> open({required String pageScript}) => _call<void>('open', {
    'page_script': pageScript,
    'allow_loopback': allowLoopback,
  });

  @override
  Future<void> close() => _call<void>('close');

  @override
  Future<Map<String, dynamic>> navigate(String url) =>
      _map('navigate', {'url': url, 'workspace_root': ?workspaceRoot?.call()});

  @override
  Future<Map<String, dynamic>> back() => _map('back');

  @override
  Future<Map<String, dynamic>> state() => _map('state');

  @override
  Future<Object?> page(String function, [List<Object?> args = const []]) async {
    final raw = await _call<String>('page', {
      'function': function,
      'args_json': jsonEncode(args),
    });
    if (raw == null || raw.isEmpty) return null;
    try {
      return jsonDecode(raw);
    } on FormatException {
      throw const BrowserPortException('script_error');
    }
  }

  @override
  Future<void> tap(double x, double y) => _call<void>('tap', {'x': x, 'y': y});

  @override
  Future<void> cancelInput() => _call<void>('cancel_input');

  @override
  Future<void> insertText(String text) =>
      _call<void>('insert_text', {'text': text});

  @override
  Future<void> key(String name) => _call<void>('key', {'name': name});

  @override
  Future<void> scroll(double x, double y, double dx, double dy) =>
      _call<void>('scroll', {'x': x, 'y': y, 'dx': dx, 'dy': dy});

  /// The native side captures only while this has a listener.
  @override
  late final Stream<BrowserFrame> frames = _frameChannel
      .receiveBroadcastStream()
      .where((event) => event is Map && event['jpeg'] is Uint8List)
      .map((event) {
        final frame = event as Map;
        return BrowserFrame(
          frame['jpeg'] as Uint8List,
          (frame['width'] as num?)?.toInt() ?? 0,
          (frame['height'] as num?)?.toInt() ?? 0,
        );
      });

  @override
  Future<void> setTakeover(bool active) =>
      _call<void>('set_takeover', {'active': active});

  @override
  Future<List<String>> sites() async => [
    for (final host in await _call<List<Object?>>('sites') ?? const [])
      if (host is String) host,
  ];

  @override
  Future<void> clearSite(String? host) =>
      _call<void>('clear_site', {'host': host});
}

/// The platform view that shows the agent's WebView during a takeover. It
/// claims every gesture, so the page scrolls and zooms inside a Flutter page.
Widget browserPlatformView() {
  const type = 'nova/browser/view';
  final gestures = <Factory<OneSequenceGestureRecognizer>>{
    Factory<OneSequenceGestureRecognizer>(EagerGestureRecognizer.new),
  };
  return Platform.isIOS
      ? UiKitView(viewType: type, gestureRecognizers: gestures)
      : AndroidView(viewType: type, gestureRecognizers: gestures);
}
