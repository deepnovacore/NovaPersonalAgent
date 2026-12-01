import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import 'browser_return.dart';

import 'model_client.dart';
import 'model_presets.dart';
import 'model_settings.dart';
import 'provider_credentials.dart';

/// OpenRouter's OpenAI-compatible API; the key the sign-in returns is an
/// ordinary OpenRouter API key, kept in the one OpenRouter slot of the
/// device's key store.
const openRouterEndpoint = 'https://openrouter.ai/api/v1';
const _authorize = 'https://openrouter.ai/auth';
const _browserChannel = MethodChannel('nova/chatgpt_browser/v1');

/// The verifier and its S256 challenge for one sign-in (RFC 7636).
class OpenRouterPkce {
  const OpenRouterPkce(this.verifier) : assert(verifier.length >= 43);
  final String verifier;

  factory OpenRouterPkce.generate() => OpenRouterPkce(_random(64));

  String get challenge => openRouterChallenge(verifier);
}

String openRouterChallenge(String verifier) => base64Url
    .encode(sha256.convert(ascii.encode(verifier)).bytes)
    .replaceAll('=', '');

String _random([int count = 32]) {
  final random = Random.secure();
  return base64Url
      .encode(List.generate(count, (_) => random.nextInt(256)))
      .replaceAll('=', '');
}

/// The page that asks the person to let Nova create a key on their account.
Uri openRouterAuthorizeUri({
  required Uri callback,
  required OpenRouterPkce pkce,
  required String state,
}) => Uri.parse(_authorize).replace(
  queryParameters: {
    'callback_url': callback.toString(),
    'code_challenge': pkce.challenge,
    'code_challenge_method': 'S256',
    'state': state,
    'key_label': 'Nova Personal Agent',
  },
);

/// The authorization code from OpenRouter's redirect to [expectedPath], which
/// must carry back the [state] this sign-in sent, once.
String parseOpenRouterCallback(Uri uri, String state, String expectedPath) {
  final values = uri.queryParametersAll;
  if (uri.path != expectedPath ||
      values.values.any((v) => v.length != 1) ||
      uri.queryParameters['state'] != state) {
    // A declined consent comes back without state; say so rather than
    // reporting a forged callback.
    if (uri.path == expectedPath && uri.queryParameters.containsKey('error')) {
      throw const AgentFailure('openrouter_authorization_declined');
    }
    throw const AgentFailure('openrouter_state_invalid');
  }
  if (uri.queryParameters.containsKey('error')) {
    throw const AgentFailure('openrouter_authorization_declined');
  }
  final code = uri.queryParameters['code'] ?? '';
  if (code.isEmpty) throw const AgentFailure('openrouter_code_missing');
  return code;
}

/// The key in OpenRouter's answer to the code exchange.
String parseOpenRouterKey(Object? body) {
  final key = body is Map ? body['key'] : null;
  if (key is! String ||
      key.trim().isEmpty ||
      key.length > 8192 ||
      RegExp(r'[\x00-\x20\x7f]').hasMatch(key)) {
    throw const AgentFailure('openrouter_key_invalid');
  }
  return key;
}

/// One entry of OpenRouter's model catalogue that Nova can chat with.
class OpenRouterModel {
  const OpenRouterModel(this.id, this.name);
  final String id, name;
}

/// Chat models from `/api/v1/models` that say they take and give text and
/// call tools (Nova's agent needs them); a model that does not say is left
/// out rather than guessed at.
List<OpenRouterModel> parseOpenRouterModels(Object? body) {
  final data = body is Map ? body['data'] : null;
  if (data is! List) throw const AgentFailure('openrouter_models_invalid');
  final models = <OpenRouterModel>[];
  final seen = <String>{};
  for (final entry in data) {
    if (entry is! Map) continue;
    final id = entry['id'];
    if (id is! String || id.isEmpty || !seen.add(id)) continue;
    final parameters = entry['supported_parameters'];
    final architecture = entry['architecture'];
    final input = architecture is Map ? architecture['input_modalities'] : null;
    final output = architecture is Map
        ? architecture['output_modalities']
        : null;
    if (parameters is! List ||
        !parameters.contains('tools') ||
        input is! List ||
        !input.contains('text') ||
        output is! List ||
        !output.contains('text')) {
      continue;
    }
    final name = entry['name'];
    models.add(
      OpenRouterModel(id, name is String && name.isNotEmpty ? name : id),
    );
  }
  return models;
}

/// A few widely used chat models, offered first in the picker. The first is
/// the preset's own default; ids OpenRouter no longer lists simply drop out.
final openRouterSuggestions = [
  ...ModelPreset.byId('openrouter')!.recommendedModels,
  'openai/gpt-5-mini',
  'anthropic/claude-sonnet-4.5',
  'google/gemini-2.5-flash',
  'deepseek/deepseek-chat-v3.1',
];

/// The [openRouterSuggestions] that [models] still lists, in that order.
List<OpenRouterModel> recommendedOpenRouterModels(
  List<OpenRouterModel> models,
) {
  final byId = {for (final model in models) model.id: model};
  return [for (final id in openRouterSuggestions) ?byId[id]];
}

typedef OpenRouterRequest =
    Future<Object?> Function(
      Uri uri, {
      Map<String, Object?>? json,
      String? bearer,
    });

/// Signs in to OpenRouter with OAuth PKCE and keeps the conversation route on
/// the key it returns. Everything else (chat, model choice) is the ordinary
/// OpenRouter API-key route, so a key pasted on the API-key page counts as
/// signed in too.
class OpenRouterAccount {
  OpenRouterAccount(
    this.settings, {
    OpenRouterRequest? request,
    Future<bool> Function(Uri)? openBrowser,
    Future<void> Function()? closeBrowser,
    this.timeout = const Duration(minutes: 5),
  }) : request = request ?? _request,
       openBrowser = openBrowser ?? _openBrowser,
       closeBrowser = closeBrowser ?? _closeBrowser;
  final ModelSettings settings;
  final OpenRouterRequest request;
  final Future<bool> Function(Uri) openBrowser;
  final Future<void> Function() closeBrowser;
  final Duration timeout;

  static bool _signingIn = false;

  /// Bumped by every sign-in and by cancelling; a sign-in whose number is no
  /// longer current never stores its key or switches the conversation.
  static int _attempt = 0;
  static Completer<Uri>? _pending;

  bool get signingIn => _signingIn;

  /// Stops a pending sign-in: before the browser returns, or while its key is
  /// still being exchanged.
  void cancelSignIn() {
    _attempt++;
    _browserClosed();
  }

  void _browserClosed() {
    final pending = _pending;
    if (pending != null && !pending.isCompleted) {
      pending.completeError(const AgentFailure('openrouter_sign_in_cancelled'));
    }
  }

  void _ensureCurrent(int attempt) {
    if (attempt != _attempt) {
      throw const AgentFailure('openrouter_sign_in_cancelled');
    }
  }

  Future<ProviderCredential?> credential() =>
      settings.credentials.resolve(openRouterEndpoint);

  /// The OpenRouter model the conversation uses now, or null when it is on
  /// something else (a ChatGPT account, another provider, on-device).
  Future<String?> modelInUse() async {
    if (await settings.chatGpt.active() != null) return null;
    final record = await settings.readConversationDraft();
    final endpoint = record?['endpoint'];
    if (record == null ||
        endpoint is! String ||
        record['protocol'] == ModelProtocol.local.name ||
        ProviderCredentials.scopeForEndpoint(endpoint) !=
            ProviderCredentials.scopeForEndpoint(openRouterEndpoint)) {
      return null;
    }
    final credential = await settings.credentials.resolve(
      endpoint,
      credentialId: record['credentialId'] as String?,
    );
    return credential == null ? null : record['model'] as String?;
  }

  /// Opens OpenRouter's consent page and returns the key it issues. The
  /// callback comes back to a one-off listener on this device, at a path no
  /// other local app can guess.
  Future<String> authorize() async {
    if (_signingIn) throw const AgentFailure('openrouter_sign_in_pending');
    _signingIn = true;
    final attempt = ++_attempt;
    // Set before any wait, so a cancel during setup is never lost.
    final returned = _pending = Completer<Uri>();
    // A cancel before the wait below must not surface as an unhandled error.
    returned.future.ignore();
    final servers = <HttpServer>[];
    var opened = false, browserShut = false;
    BrowserReturn? backedOut;
    try {
      final v4 = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      servers.add(v4);
      // `localhost` may resolve to ::1 first; answer there too when we can.
      try {
        servers.add(
          await HttpServer.bind(InternetAddress.loopbackIPv6, v4.port),
        );
      } catch (_) {}
      final state = _random(), pkce = OpenRouterPkce.generate();
      final path = '/openrouter/${_random(16)}';
      final callback = Uri.parse('http://localhost:${v4.port}$path');
      for (final server in servers) {
        server.listen((incoming) async {
          final uri = incoming.uri;
          if (incoming.method != 'GET' || uri.path != path) {
            incoming.response.statusCode = 404;
          } else if (uri.queryParametersAll.values.any((v) => v.length != 1) ||
              (uri.queryParameters['state'] != state &&
                  !uri.queryParameters.containsKey('error'))) {
            incoming.response.statusCode = 400;
          } else if (!returned.isCompleted) {
            returned.complete(uri);
            incoming.response.headers.contentType = ContentType.html;
            incoming.response.headers.set('Cache-Control', 'no-store');
            incoming.response.write(
              '<!doctype html><meta name="viewport" content="width=device-width"><p>Return to Nova Personal Agent to finish signing in.</p>',
            );
          }
          await incoming.response.close();
        });
      }
      _ensureCurrent(attempt);
      // Watched before the browser opens, so leaving for it is seen.
      if (!Platform.isIOS) backedOut = BrowserReturn.watch(_browserClosed);
      opened = await openBrowser(
        openRouterAuthorizeUri(callback: callback, pkce: pkce, state: state),
      );
      if (!opened) throw const AgentFailure('openrouter_browser_unavailable');
      // The shared browser channel is this sign-in's only once its own
      // browser is up; a refused open leaves another's handler alone.
      if (Platform.isIOS) {
        _browserChannel.setMethodCallHandler((call) async {
          // Closing the browser abandons only an unanswered sign-in; once
          // the code is back the key exchange carries on, as for ChatGPT.
          if (call.method == 'closed') _browserClosed();
        });
      }
      final Uri answer;
      try {
        answer = await returned.future.timeout(timeout);
      } on TimeoutException {
        throw const AgentFailure('openrouter_sign_in_timeout');
      }
      final code = parseOpenRouterCallback(answer, state, path);
      _ensureCurrent(attempt);
      // Out of the way while the key is exchanged; closed once only.
      browserShut = true;
      unawaited(closeBrowser().catchError((_) {}));
      final key = parseOpenRouterKey(
        await request(
          Uri.parse('$openRouterEndpoint/auth/keys'),
          json: {
            'code': code,
            'code_verifier': pkce.verifier,
            'code_challenge_method': 'S256',
          },
        ),
      );
      _ensureCurrent(attempt);
      return key;
    } finally {
      backedOut?.stop();
      for (final server in servers) {
        await server.close(force: true);
      }
      if (identical(_pending, returned)) _pending = null;
      // Only the browser this sign-in opened is closed, and only its own
      // handler removed: a refused open never touches another's.
      if (opened) {
        if (!browserShut) {
          try {
            await closeBrowser();
          } catch (_) {}
        }
        if (Platform.isIOS) _browserChannel.setMethodCallHandler(null);
      }
      _signingIn = false;
    }
  }

  /// Signs in and switches the conversation to OpenRouter on a recommended
  /// model, so there is nothing left to choose before chatting. [onCommit]
  /// is called once the key is in hand and the switch can no longer be
  /// cancelled.
  Future<void> signIn({void Function()? onCommit}) async {
    final attempt = _attempt + 1;
    final key = await authorize();
    final model = await _defaultModel(key);
    _ensureCurrent(attempt);
    onCommit?.call();
    await settings.save(endpoint: openRouterEndpoint, model: model, key: key);
  }

  /// Puts the conversation on the saved key with a recommended model.
  Future<void> useDefault() async {
    cancelSignIn();
    final key = (await credential())?.key;
    if (key == null) throw const AgentFailure('provider_credential_missing');
    await use(await _defaultModel(key));
  }

  /// The first suggestion this account lists; the preset's default when the
  /// list cannot be read, since every OpenRouter account offers it.
  Future<String> _defaultModel(String key) async {
    try {
      final listed = parseOpenRouterModels(
        await request(Uri.parse('$openRouterEndpoint/models'), bearer: key),
      );
      if (listed.isNotEmpty) {
        return (recommendedOpenRouterModels(listed).firstOrNull ?? listed.first)
            .id;
      }
    } catch (_) {}
    return openRouterSuggestions.first;
  }

  /// Switches the conversation to [model] on the saved OpenRouter key.
  Future<void> use(String model) {
    cancelSignIn();
    return settings.save(endpoint: openRouterEndpoint, model: model, key: '');
  }

  Future<List<OpenRouterModel>> models() async {
    final key = (await credential())?.key;
    return parseOpenRouterModels(
      await request(Uri.parse('$openRouterEndpoint/models'), bearer: key),
    );
  }

  /// Forgets the key on this device. A conversation that used it goes back
  /// to the trial model rather than pointing at a key that is gone; an
  /// OpenRouter route kept behind an active ChatGPT account is dropped too,
  /// leaving the account in use.
  Future<void> signOut() async {
    cancelSignIn();
    final saved = await credential();
    await settings.clearApiRecordFor(openRouterEndpoint);
    if (saved == null) return;
    await settings.credentials.delete(saved.id);
    await settings.refreshApiKeyProjection(saved.id);
  }

  static Future<bool> _openBrowser(Uri uri) async {
    // Safari View Controller keeps Nova in the foreground, so the loopback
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

  static Future<Object?> _request(
    Uri uri, {
    Map<String, Object?>? json,
    String? bearer,
  }) async {
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 20);
    try {
      return await (() async {
        final request = await client.openUrl(
          json == null ? 'GET' : 'POST',
          uri,
        );
        request.followRedirects = false;
        request.headers.set('Accept', 'application/json');
        if (bearer != null) {
          request.headers.set('Authorization', 'Bearer $bearer');
        }
        if (json != null) {
          request.headers.contentType = ContentType.json;
          request.write(jsonEncode(json));
        }
        final response = await request.close();
        var size = 0;
        final body = await utf8.decoder
            .bind(
              response.map((chunk) {
                size += chunk.length;
                if (size > 16 * 1024 * 1024) {
                  throw const AgentFailure('openrouter_response_too_large');
                }
                return chunk;
              }),
            )
            .join();
        if (response.statusCode != 200 && response.statusCode != 201) {
          throw AgentFailure('openrouter_http_${response.statusCode}');
        }
        try {
          return jsonDecode(body);
        } catch (_) {
          throw const AgentFailure('openrouter_response_invalid');
        }
      })().timeout(const Duration(seconds: 30));
    } on AgentFailure {
      rethrow;
    } catch (_) {
      throw const AgentFailure('openrouter_network_unavailable');
    } finally {
      client.close(force: true);
    }
  }
}
