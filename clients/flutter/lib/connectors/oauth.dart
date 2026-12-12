import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';

import '../agent_core/browser_return.dart';
import '../agent_core/openrouter_account.dart' show OpenRouterPkce;
import 'account_connector.dart';

/// Where the Android sign-in page sends the person once the redirect has
/// landed: `OAuthReturnActivity` brings NearSide's task forward over the browser.
const oauthReturnUri = 'nearside://oauth-return';

/// The page the loopback listener answers the redirect with. iOS closes its
/// own browser and keeps the plain line; off iOS the Custom Tab would just sit
/// there, so the page sends the person back to NearSide itself, with a button for
/// a browser that refuses the automatic hop.
String oauthReturnPage({required bool android}) {
  const head =
      '<!doctype html><meta charset="utf-8"><meta name="viewport" content="width=device-width">';
  if (!android) return '$head<p>Return to NearSide.</p>';
  return '$head<title>NearSide</title>'
      '<body style="font-family:system-ui,sans-serif;text-align:center;padding:48px 24px">'
      '<p>正在返回 NearSide…<br>Returning to NearSide…</p>'
      '<p><a href="$oauthReturnUri" style="display:inline-block;padding:12px 28px;'
      'border-radius:24px;background:#222;color:#fff;text-decoration:none">返回 NearSide · Back to NearSide</a></p>'
      '<script>location.replace("$oauthReturnUri")</script>';
}

/// OAuth for a remote MCP server (MCP authorization, 2025-06-18): protected
/// resource metadata → authorization server metadata → dynamic client
/// registration → PKCE (S256) with a one-off loopback redirect. Public
/// client, no secret anywhere.
class McpOAuthServer {
  const McpOAuthServer({
    required this.authorize,
    required this.token,
    required this.register,
    required this.resource,
  });
  final Uri authorize, token, register;
  final String resource;
}

class OAuthTokens {
  const OAuthTokens({
    required this.access,
    this.refresh,
    this.expiresAt,
    required this.clientId,
  });
  final String access, clientId;
  final String? refresh;
  final DateTime? expiresAt;

  bool expiringBy(DateTime when) =>
      expiresAt != null && !when.isBefore(expiresAt!);

  Map<String, dynamic> toJson() => {
    'access': access,
    'refresh': ?refresh,
    'expires_at': ?expiresAt?.toIso8601String(),
    'client_id': clientId,
  };

  static OAuthTokens fromJson(Map json) => OAuthTokens(
    access: json['access'] as String,
    refresh: json['refresh'] as String?,
    expiresAt: json['expires_at'] == null
        ? null
        : DateTime.parse(json['expires_at'] as String),
    clientId: json['client_id'] as String,
  );
}

String _random([int count = 32]) => base64Url
    .encode(List.generate(count, (_) => Random.secure().nextInt(256)))
    .replaceAll('=', '');

class McpOAuth {
  McpOAuth({
    required this.endpoint,
    required this.clientName,
    ConnectorHttp? http,
    Future<bool> Function(Uri)? openBrowser,
    Future<void> Function()? closeBrowser,
    DateTime Function()? now,
    this.timeout = const Duration(minutes: 5),
    bool? checkNativeAllowlist,
  }) : checkNativeAllowlist = checkNativeAllowlist ?? Platform.isIOS,
       http = http ?? connectorHttp,
       openBrowser = openBrowser ?? _openBrowser,
       closeBrowser = closeBrowser ?? _closeBrowser,
       now = now ?? DateTime.now;

  final Uri endpoint;
  final String clientName;
  final ConnectorHttp http;
  final Future<bool> Function(Uri) openBrowser;
  final Future<void> Function() closeBrowser;
  final DateTime Function() now;
  final Duration timeout;

  /// Whether the authorize URL must be one the iOS app delegate will open
  /// (`ios/Runner/AppDelegate.swift`): refused here with a clear error
  /// instead of a silent `false` from the native side.
  final bool checkNativeAllowlist;

  /// Hosts besides the MCP endpoint's own that may serve its OAuth
  /// metadata and endpoints.
  static const trustedHosts = {'mcp.notion.com', 'api.notion.com'};

  bool _trusted(Uri uri) =>
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      (uri.host == endpoint.host || trustedHosts.contains(uri.host));

  static const _browserChannel = MethodChannel('nova/chatgpt_browser/v1');

  Future<McpOAuthServer> discover() async {
    final origin = endpoint.replace(path: '', query: null);
    // Path-specific metadata first (RFC 9728 §3.1), then the origin's.
    Map? resource;
    for (final path in [
      '/.well-known/oauth-protected-resource${endpoint.path}',
      '/.well-known/oauth-protected-resource',
    ]) {
      final r = await http('GET', origin.replace(path: path));
      if (r.status == 200 && r.body is Map) {
        resource = r.body as Map;
        break;
      }
    }
    final servers = resource?['authorization_servers'];
    final issuer = servers is List && servers.isNotEmpty
        ? Uri.tryParse('${servers.first}')
        : origin;
    if (issuer == null || !_trusted(issuer)) {
      throw const ConnectorFailure('oauth_metadata_invalid');
    }
    final meta = await http(
      'GET',
      issuer.replace(path: '/.well-known/oauth-authorization-server'),
    );
    final m = meta.body;
    if (meta.status != 200 ||
        m is! Map ||
        m['authorization_endpoint'] is! String ||
        m['token_endpoint'] is! String ||
        m['registration_endpoint'] is! String) {
      throw const ConnectorFailure('oauth_metadata_invalid');
    }
    final methods = m['code_challenge_methods_supported'];
    if (methods is List && !methods.contains('S256')) {
      throw const ConnectorFailure('oauth_pkce_unsupported');
    }
    final authorize = Uri.tryParse(m['authorization_endpoint'] as String);
    final token = Uri.tryParse(m['token_endpoint'] as String);
    final register = Uri.tryParse(m['registration_endpoint'] as String);
    // The tokens and the consent page go only where the MCP server's own
    // metadata says, and only to https hosts we expect.
    if (authorize == null ||
        token == null ||
        register == null ||
        !_trusted(authorize) ||
        !_trusted(token) ||
        !_trusted(register)) {
      throw const ConnectorFailure('oauth_metadata_untrusted');
    }
    if (checkNativeAllowlist &&
        !(authorize.host == 'mcp.notion.com' &&
            authorize.path == '/authorize')) {
      throw const ConnectorFailure('oauth_authorize_unsupported');
    }
    return McpOAuthServer(
      authorize: authorize,
      token: token,
      register: register,
      resource: (resource?['resource'] as String?) ?? origin.toString(),
    );
  }

  Future<String> _registerClient(McpOAuthServer server, Uri redirect) async {
    final r = await http(
      'POST',
      server.register,
      json: {
        'client_name': clientName,
        'redirect_uris': [redirect.toString()],
        'grant_types': ['authorization_code', 'refresh_token'],
        'response_types': ['code'],
        'token_endpoint_auth_method': 'none',
      },
    );
    final id = r.body is Map ? (r.body as Map)['client_id'] : null;
    if (r.status >= 300 || id is! String || id.isEmpty) {
      throw const ConnectorFailure('oauth_registration_failed');
    }
    return id;
  }

  /// The whole sign-in: the user approves in an in-app browser and the
  /// redirect comes back to a listener on this device only.
  Future<OAuthTokens> signIn() async {
    final server = await discover();
    final listener = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
    var opened = false;
    BrowserReturn? backedOut;
    try {
      final path = '/oauth/${_random(12)}';
      final redirect = Uri.parse('http://127.0.0.1:${listener.port}$path');
      final clientId = await _registerClient(server, redirect);
      final state = _random(), pkce = OpenRouterPkce.generate();
      final returned = Completer<Uri>();
      // A `closed` event can fail this before anything awaits it (the
      // browser failed to open); that error must not escape unhandled.
      returned.future.ignore();
      var handled = false;
      listener.listen((incoming) async {
        final uri = incoming.uri;
        if (incoming.method == 'GET' &&
            uri.path == path &&
            (uri.queryParameters['state'] == state ||
                uri.queryParameters.containsKey('error')) &&
            !handled) {
          // The page must reach the browser before signIn hears the answer:
          // a decline ends signIn at once and its force-close would cut an
          // unsent page, leaving the Custom Tab on a connection error.
          handled = true;
          incoming.response
            ..persistentConnection = false
            ..headers.contentType = ContentType.html
            ..write(oauthReturnPage(android: Platform.isAndroid));
          try {
            await incoming.response.close();
          } catch (_) {}
          if (!returned.isCompleted) returned.complete(uri);
          return;
        }
        incoming.response.statusCode = 404;
        await incoming.response.close();
      });
      // Before the browser opens, so a `closed` sent at once is not lost.
      if (Platform.isIOS) {
        _browserChannel.setMethodCallHandler((call) async {
          if (call.method == 'closed' && !returned.isCompleted) {
            returned.completeError(const ConnectorFailure('cancelled'));
          }
        });
      } else {
        // Backing out of the browser comes back to NearSide with no redirect.
        backedOut = BrowserReturn.watch(() {
          if (!returned.isCompleted) {
            returned.completeError(const ConnectorFailure('cancelled'));
          }
        });
      }
      opened = await openBrowser(
        server.authorize.replace(
          queryParameters: {
            ...server.authorize.queryParameters,
            'response_type': 'code',
            'client_id': clientId,
            'redirect_uri': redirect.toString(),
            'state': state,
            'code_challenge': pkce.challenge,
            'code_challenge_method': 'S256',
            'resource': server.resource,
          },
        ),
      );
      if (!opened) throw const ConnectorFailure('browser_unavailable');
      final Uri answer;
      try {
        answer = await returned.future.timeout(timeout);
      } on TimeoutException {
        throw const ConnectorFailure('timeout');
      }
      if (answer.queryParameters.containsKey('error')) {
        throw const ConnectorFailure('declined');
      }
      final code = answer.queryParameters['code'];
      if (code == null || code.isEmpty) {
        throw const ConnectorFailure('declined');
      }
      return _token(server.token, clientId, {
        'grant_type': 'authorization_code',
        'code': code,
        'redirect_uri': redirect.toString(),
        'code_verifier': pkce.verifier,
        'resource': server.resource,
      });
    } finally {
      backedOut?.stop();
      await listener.close(force: true);
      if (opened) {
        try {
          await closeBrowser();
        } catch (_) {}
      }
      if (Platform.isIOS) _browserChannel.setMethodCallHandler(null);
    }
  }

  Future<OAuthTokens> refresh(OAuthTokens tokens) async {
    final refresh = tokens.refresh;
    if (refresh == null) throw const ConnectorFailure('unauthorized');
    final server = await discover();
    return _token(server.token, tokens.clientId, {
      'grant_type': 'refresh_token',
      'refresh_token': refresh,
      'resource': server.resource,
    }, keepRefresh: refresh);
  }

  Future<OAuthTokens> _token(
    Uri endpoint,
    String clientId,
    Map<String, String> form, {
    String? keepRefresh,
  }) async {
    final r = await http(
      'POST',
      endpoint,
      headers: const {'Accept': 'application/json'},
      form: {...form, 'client_id': clientId},
    );
    final b = r.body;
    final access = b is Map ? b['access_token'] : null;
    if (r.status == 400 || r.status == 401) {
      throw const ConnectorFailure('unauthorized');
    }
    if (r.status >= 300 || access is! String || access.isEmpty) {
      throw const ConnectorFailure('oauth_token_failed');
    }
    final expires = (b as Map)['expires_in'];
    return OAuthTokens(
      access: access,
      refresh: (b['refresh_token'] as String?) ?? keepRefresh,
      expiresAt: expires is num
          ? now().add(Duration(seconds: expires.toInt()))
          : null,
      clientId: clientId,
    );
  }

  static Future<bool> _openBrowser(Uri uri) async {
    // Safari View Controller keeps NearSide in the foreground, so the loopback
    // listener keeps running while the person signs in.
    if (Platform.isIOS) {
      return await _browserChannel.invokeMethod<bool>('open', {
            'url': uri.toString(),
          }) ??
          false;
    }
    return launchUrl(uri, mode: LaunchMode.inAppBrowserView);
  }

  static Future<void> _closeBrowser() async {
    if (Platform.isIOS) await _browserChannel.invokeMethod<void>('close');
  }
}
