import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../sync/endpoint.dart';
import '../sync/push_notice.dart' show newNoticeKey;
import '../sync/space_sync.dart' show BindingStore;

// "New data" wakeups (12-hub-spec §2.7). This device registers its push
// token with the push gateway and hands the hub only the opaque handle and
// credential it gets back; when another member writes, the hub asks the
// gateway for a content-free silent push and this device runs one sync round.
// Best effort throughout: sync stays authoritative, a missed wake only waits
// for the next open.
//
// Notices with content (12-hub-spec §2.7.1): this phone also keeps its own
// 32-byte notification key per Space, hands it to the native extension under
// the handle (`configureSpace`) and publishes it to the members through the
// settings log (`device.<id>.push`); a new key after every change of epoch.

/// The push gateway this build registers with: deployment configuration,
/// empty in public source (wakeups off).
const configuredPushGateway = String.fromEnvironment('NOVA_PUSH_GATEWAY_URL');

/// One gateway call; throws [PushGatewayFailure] on a refusal.
typedef PushGatewayRequest =
    Future<Map<String, dynamic>> Function(
      String method,
      Uri url, {
      String? token,
      Map<String, dynamic>? body,
    });

class PushGatewayFailure implements Exception {
  const PushGatewayFailure(this.status);
  final int status;
  @override
  String toString() => 'PushGatewayFailure($status)';
}

/// The native side: the device's push token and its wakeups.
abstract interface class PushPlatform {
  /// `{provider, token}`, or null until the OS hands one out.
  Future<Map<String, dynamic>?> token();

  /// `token`, `wake` and `syncRequired` events.
  Stream<Map<String, dynamic>> get events;

  /// Ends the OS wake window opened by the `wake` event [id].
  Future<void> wakeDone({required int id, required bool synced});

  /// Stores [key] for notices arriving under [handle] (12 §2.7.1).
  Future<void> configureSpace({required String handle, required String key});

  /// Forgets the key for [handle].
  Future<void> removeSpace(String handle);

  /// What notices show: content (T3) and quiet hours, "HH:mm" local.
  Future<void> setNoticePrefs({
    required bool showContent,
    String? quietStart,
    String? quietEnd,
  });
}

class NativePushPlatform implements PushPlatform {
  const NativePushPlatform();
  static const _channel = MethodChannel('nova/space_push');
  static final Stream<Map<String, dynamic>> _events = const EventChannel(
    'nova/space_push/events',
  ).receiveBroadcastStream().map((e) => Map<String, dynamic>.from(e as Map));

  @override
  Future<Map<String, dynamic>?> token() =>
      _channel.invokeMapMethod<String, dynamic>('getToken');
  @override
  Stream<Map<String, dynamic>> get events => _events;
  @override
  Future<void> wakeDone({required int id, required bool synced}) =>
      _channel.invokeMethod<void>('wakeDone', {'id': id, 'synced': synced});
  @override
  Future<void> configureSpace({required String handle, required String key}) =>
      _channel.invokeMethod<void>('configureSpace', {
        'handle': handle,
        'notificationKey': key,
      });
  @override
  Future<void> removeSpace(String handle) =>
      _channel.invokeMethod<void>('removeSpace', {'handle': handle});
  @override
  Future<void> setNoticePrefs({
    required bool showContent,
    String? quietStart,
    String? quietEnd,
  }) => _channel.invokeMethod<void>('setNoticePrefs', {
    'showContent': showContent,
    'quietStart': ?quietStart,
    'quietEnd': ?quietEnd,
  });
}

/// Wakeups for one synced Space; one instance while its sync is attached.
class SpacePush {
  SpacePush({
    required this.localSpace,
    required this.store,
    required this.setHubTarget,
    required this.getGrant,
    required this.onWake,
    this.epoch,
    this.onNoticeKey,
    this.gatewayUrl = configuredPushGateway,
    this.platform = const NativePushPlatform(),
    PushGatewayRequest? request,
    DateTime Function()? now,
  }) : request = request ?? gatewayRequest,
       now = now ?? DateTime.now;

  final String localSpace;
  final BindingStore store;

  /// Hands the hub `{handle, credential}` (12 §2.7, `PUT /v1/push`).
  final Future<void> Function(Map<String, String> target) setHubTarget;

  /// A short-lived registration grant from the hub (12 §2.7,
  /// `POST /v1/push/grant`); null when the hub sends no wakeups.
  final Future<String?> Function() getGrant;

  /// One sync round; concurrent wakes may share it.
  final Future<void> Function() onWake;

  /// The Space's newest epoch: a key made under an older one is replaced.
  final int Function()? epoch;

  /// This phone's notification key, once the native side holds it: for the
  /// settings log (`device.<id>.push`).
  final void Function(String key)? onNoticeKey;
  final String gatewayUrl;
  final PushPlatform platform;
  final PushGatewayRequest request;
  final DateTime Function() now;

  /// The gateway lease is renewed at most this often between cold starts; the hub is told on every open.
  static const renewEvery = Duration(days: 1);

  static String _key(String localSpace) => 'nova.push.wake.$localSpace';
  static String _noticeKey(String localSpace) => 'nova.push.notice.$localSpace';

  StreamSubscription<Map<String, dynamic>>? _events;
  Future<void> _registering = Future.value();
  bool _stopped = false;

  /// HTTPS only, or HTTP on loopback for local development; anything else
  /// leaves wakeups off rather than sending a token in the clear.
  static bool usableGateway(String url) {
    final uri = Uri.tryParse(url);
    return uri != null &&
        uri.host.isNotEmpty &&
        (uri.scheme == 'https' ||
            (uri.scheme == 'http' &&
                ['localhost', '127.0.0.1', '::1'].contains(uri.host)));
  }

  /// Listens for wakeups and registers this device; never throws.
  Future<void> start() async {
    if (!usableGateway(gatewayUrl) || _stopped) return;
    _events = platform.events.listen(
      _event,
      onError: (Object _) {},
      cancelOnError: false,
    );
    await refresh();
  }

  /// Registers or renews with the current token: on start and on every
  /// return to the foreground (renewal at most daily after the first since
  /// start, see [_renewDue]). Never throws.
  Future<void> refresh() async {
    if (_events == null || _stopped) return;
    try {
      final token = await platform.token();
      if (token != null) await register(token);
    } on MissingPluginException {
      /* A host without the native push channel. */
    } on PlatformException {
      /* No push service on this device. */
    }
  }

  void stop() {
    _stopped = true;
    unawaited(_events?.cancel());
    _events = null;
  }

  void _event(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'token':
        unawaited(register(event));
      case 'wake':
        unawaited(_wake(id: event['id'] as int?));
      case 'syncRequired':
        unawaited(_wake(id: null));
    }
  }

  /// One round; [id] names the OS window to close (none for `syncRequired`).
  Future<void> _wake({required int? id}) async {
    var synced = false;
    try {
      await onWake();
      synced = true;
    } catch (_) {
      /* The next open syncs anyway. */
    }
    if (id == null) return;
    try {
      await platform.wakeDone(id: id, synced: synced);
    } catch (_) {
      /* The native side ends the window on its own timeout. */
    }
  }

  /// Registers [token] (`{provider, token}`) with the gateway and hands the
  /// result to the hub; serialised, best effort.
  Future<void> register(Map<String, dynamic> token) =>
      _registering = _registering.then((_) => _register(token));

  /// Until one renewal at the gateway succeeds after start, the next
  /// registration renews there whatever the lease says: a handle the gateway
  /// dropped (a dead token) is replaced the same day. Also covers a token that
  /// arrives later as an event (iOS hands it over asynchronously).
  bool _renewDue = true;

  Future<void> _register(Map<String, dynamic> token) async {
    final provider = token['provider'], value = token['token'];
    if (_stopped || provider is! String || value is! String) return;
    final wanted = {
      'provider': provider,
      'token': value,
      // Matches aps-environment: Debug builds are signed for development.
      if (provider == 'apns')
        'environment': kDebugMode ? 'sandbox' : 'production',
    };
    // The handle whose notification key is kept current, whatever else fails.
    String? keyHandle;
    var keyed = false;
    Future<void> keyReady(String handle) async {
      keyed = true;
      await _noticeReady(handle);
    }

    try {
      final raw = await store.read(_key(localSpace));
      var saved = raw == null
          ? null
          : Map<String, dynamic>.from(jsonDecode(raw) as Map);
      if (saved != null && saved['gateway'] != gatewayUrl) saved = null;
      keyHandle = saved?['handle'] as String?;
      final at = now().millisecondsSinceEpoch;
      final sameToken =
          saved != null &&
          wanted.entries.every((e) => saved![e.key] == e.value);
      if (!_renewDue &&
          saved != null &&
          sameToken &&
          at - (saved['renewedAt'] as int? ?? 0) < renewEvery.inMilliseconds) {
        // The gateway lease is fresh, but the hub may have dropped its copy
        // (a restore): hand it over again, it is cheap.
        try {
          await setHubTarget({
            'handle': saved['handle'] as String,
            'credential': saved['credential'] as String,
          });
        } finally {
          await keyReady(saved['handle'] as String);
        }
        return;
      }
      final before = saved?['handle'] as String?;
      // The gateway registers only members its trusted hub vouches for; a
      // removed device gets no grant and its lease runs out.
      final grant = await getGrant();
      if (grant == null) {
        // The hub sends no wakeups (or no longer vouches for this device):
        // nothing to register, but the key still follows the epoch.
        if (keyHandle != null) await keyReady(keyHandle);
        return;
      }
      // A stopped instance never registers: its POST would evict the handle
      // of the instance that replaced it.
      if (_stopped) return;
      final body = {...wanted, 'grant': grant};
      final base = Uri.parse(gatewayUrl);
      if (saved != null) {
        try {
          await request(
            'PUT',
            underBase(base, 'v1/registrations/${saved['handle']}'),
            token: saved['credential'] as String,
            body: body,
          );
        } on PushGatewayFailure catch (failure) {
          // Expired or dropped (a dead token): start over.
          if (failure.status != 401) rethrow;
          saved = null;
        }
      }
      if (saved == null) {
        if (_stopped) return;
        final created = await request(
          'POST',
          underBase(base, 'v1/registrations'),
          body: body,
        );
        saved = {
          'handle': created['handle'] as String,
          'credential': created['credential'] as String,
        };
      }
      saved = {...saved, ...wanted, 'gateway': gatewayUrl, 'renewedAt': at};
      final handle = saved['handle'] as String;
      // The record before the hub: a replacement handle is never lost to a
      // failed hand-over, which the next foreground return repeats.
      if (_stopped) return;
      await store.write(_key(localSpace), jsonEncode(saved));
      // Renewed only once the record holds it; a failed write renews again.
      _renewDue = false;
      keyHandle = handle;
      if (before != null && before != handle) {
        await platform.removeSpace(before).catchError((Object _) {});
      }
      try {
        await setHubTarget({
          'handle': handle,
          'credential': saved['credential'] as String,
        });
      } finally {
        await keyReady(handle);
      }
    } catch (error) {
      debugPrint('[NearSide] push wake registration skipped: $error');
      // No grant or no gateway (offline, say): the key still follows the epoch.
      if (!keyed && keyHandle != null) {
        await _noticeReady(keyHandle).catchError((Object _) {});
      }
    }
  }

  /// Makes sure the native side holds this phone's notification key under
  /// [handle], a new one when the epoch moved on (a member may have been
  /// removed), then hands it on for the settings log.
  Future<void> _noticeReady(String handle) async {
    if (_stopped) return;
    final current = epoch?.call() ?? 0;
    final raw = await store.read(_noticeKey(localSpace));
    final saved = raw == null
        ? null
        : Map<String, dynamic>.from(jsonDecode(raw) as Map);
    final fresh =
        saved == null ||
        saved['key'] is! String ||
        (saved['epoch'] as int? ?? 0) < current;
    final key = fresh ? newNoticeKey() : saved['key'] as String;
    // Stopped (or forgotten) while reading: never bring a deleted key back.
    if (_stopped) return;
    if (fresh || saved['handle'] != handle) {
      await platform.configureSpace(handle: handle, key: key);
      await store.write(
        _noticeKey(localSpace),
        jsonEncode({'key': key, 'epoch': current, 'handle': handle}),
      );
    }
    if (!_stopped) onNoticeKey?.call(key);
  }

  /// Sync turned off or this device left: the gateway forgets the handle.
  /// Never throws.
  static Future<void> forget(
    String localSpace,
    BindingStore store, {
    PushGatewayRequest? request,
    PushPlatform platform = const NativePushPlatform(),
  }) async {
    try {
      await store.write(_noticeKey(localSpace), null);
      final raw = await store.read(_key(localSpace));
      if (raw == null) return;
      await store.write(_key(localSpace), null);
      final saved = Map<String, dynamic>.from(jsonDecode(raw) as Map);
      await platform
          .removeSpace(saved['handle'] as String)
          .catchError((Object _) {});
      await (request ?? gatewayRequest)(
        'DELETE',
        underBase(
          Uri.parse(saved['gateway'] as String),
          'v1/registrations/${saved['handle']}',
        ),
        token: saved['credential'] as String,
      ).timeout(const Duration(seconds: 10));
    } catch (_) {
      /* The handle expires with its lease. */
    }
  }
}

Future<Map<String, dynamic>> gatewayRequest(
  String method,
  Uri url, {
  String? token,
  Map<String, dynamic>? body,
}) async {
  if (!SpacePush.usableGateway('$url')) throw const PushGatewayFailure(0);
  final http = HttpClient()..connectionTimeout = const Duration(seconds: 15);
  try {
    final req = await http.openUrl(method, url);
    req.followRedirects = false;
    if (token != null) req.headers.set('authorization', 'Bearer $token');
    if (body != null) {
      req.headers.contentType = ContentType.json;
      req.write(jsonEncode(body));
    }
    final response = await req.close().timeout(const Duration(seconds: 30));
    final text = await response.transform(utf8.decoder).join();
    if (response.statusCode < 200 || response.statusCode > 299) {
      throw PushGatewayFailure(response.statusCode);
    }
    return Map<String, dynamic>.from(jsonDecode(text) as Map);
  } finally {
    http.close();
  }
}
