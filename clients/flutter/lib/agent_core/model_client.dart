import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'chatgpt_accounts.dart';
import 'model_catalog.dart';
import 'model_presets.dart';
import '../telemetry/telemetry.dart';
import '../usage/usage_meter.dart';
import '../usage/usage_record.dart';
export '../usage/usage_record.dart' show UsageFeature;

class AgentFailure implements Exception {
  const AgentFailure(this.code);
  final String code;
  @override
  String toString() => code;
}

class ModelRequestFailure extends AgentFailure {
  const ModelRequestFailure(
    super.code, {
    this.status,
    this.body,
    this.requestId,
    this.parameter,
  });
  final int? status;
  final String? body, requestId, parameter;
}

/// A server fault worth one more try: the provider is overloaded or its
/// gateway lost the upstream, not a refusal of this request.
bool _transientStatus(int status) =>
    status == 502 || status == 503 || status == 504;

ModelRequestFailure responseFailure(Map<String, dynamic> event) {
  final response = event['response'];
  final error = response is Map ? response['error'] : event['error'];
  return ModelRequestFailure(
    error is Map && error['code'] is String
        ? error['code'] as String
        : 'model_response_failed',
    body: jsonEncode(event),
    parameter: error is Map ? error['param'] as String? : null,
  );
}

/// [local] runs the on-device model (see `LocalModelClient`): no endpoint, key or tools.
enum ModelProtocol { chatCompletions, responses, chatgptResponses, local }

/// The fixed endpoint of every [ModelProtocol.local] configuration; never a network address.
const localModelEndpoint = 'local://on-device';

/// Delta key the on-device route sets (to true) while it reads the model into memory before it can
/// generate; any later delta of the turn means the model is ready.
const localWakingDelta = '_nova_local_waking';

/// Delta key the on-device route sets to `[index, count]` when the engine starts reading picture
/// `index` (1-based) of the `count` this turn carries (Android); any later delta without it means
/// the pictures are read.
const localReadingImageDelta = '_nova_local_reading_image';

/// How a stored credential is sent. Recorded with the credential when it is
/// saved, never guessed from the address: a pasted key and an account sign-in
/// may point at the same host.
enum CredentialAuth {
  /// A pasted API key: `Authorization: Bearer`.
  bearer,

  /// A DeepSeek Platform sign-in: the token goes in `x-dsh-auth-token`.
  deepSeekAccount,

  /// A Kimi Code sign-in: an OAuth access token sent as `Bearer`, renewed
  /// with its refresh token.
  kimiAccount;

  /// Unknown or missing names read as a pasted key.
  static CredentialAuth parse(Object? name) =>
      values.where((v) => v.name == name).firstOrNull ?? bearer;

  /// The header carrying the key instead of `Authorization: Bearer`, if any.
  /// Native transfers accept only these names.
  String? get header => this == deepSeekAccount ? 'x-dsh-auth-token' : null;

  bool get isAccount => this != bearer;
}

/// How hard the user asked the conversation model to think. [auto] sends
/// nothing and leaves the provider's default; [off] asks for as little as the
/// model allows; the rest ask for that much reasoning in the field each
/// provider reads (see [thinkingFields]).
enum ThinkingLevel {
  auto,
  off,
  low,
  medium,
  high;

  /// Unknown or missing names read as [auto].
  static ThinkingLevel parse(Object? name) =>
      values.where((v) => v.name == name).firstOrNull ?? auto;

  bool get on => index >= low.index;
}

class ModelConfiguration {
  ModelConfiguration({
    required this.endpoint,
    required this.model,
    required this.key,
    this.protocol = ModelProtocol.chatCompletions,
    this.auth = CredentialAuth.bearer,
    this.thinking = ThinkingLevel.auto,
  }) {
    if (protocol == ModelProtocol.local || endpoint == localModelEndpoint) {
      // `model` is a catalog id; there is no URL or key to validate.
      if (protocol != ModelProtocol.local ||
          endpoint != localModelEndpoint ||
          key.isNotEmpty ||
          model.trim().isEmpty ||
          model.length > 200) {
        throw const AgentFailure('invalid_model_settings');
      }
      return;
    }
    if (protocol == ModelProtocol.chatgptResponses &&
        endpoint != chatGptResource) {
      throw const AgentFailure('invalid_chatgpt_endpoint');
    }
    final uri = Uri.tryParse(endpoint);
    final host = uri?.host.replaceAll('[', '').replaceAll(']', '');
    final loopback =
        host == 'localhost' ||
        (host != null && InternetAddress.tryParse(host)?.isLoopback == true);
    if (uri == null ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty ||
        uri.hasQuery ||
        uri.hasFragment ||
        !(uri.scheme == 'https' || (uri.scheme == 'http' && loopback)) ||
        model.trim().isEmpty ||
        model.length > 200 ||
        key.isEmpty ||
        key.length > 8192 ||
        key.contains('\n') ||
        key.contains('\r')) {
      throw const AgentFailure('invalid_model_settings');
    }
  }
  final String endpoint, model, key;
  final ModelProtocol protocol;

  /// How [key] is sent; taken from the credential it was read from.
  final CredentialAuth auth;

  /// The user's thinking choice for this model; only conversation turns use
  /// it, never background calls.
  final ThinkingLevel thinking;

  ModelConfiguration withThinking(ThinkingLevel level) => level == thinking
      ? this
      : ModelConfiguration(
          endpoint: endpoint,
          model: model,
          key: key,
          protocol: protocol,
          auth: auth,
          thinking: level,
        );
  bool get isLocal => protocol == ModelProtocol.local;

  /// Throws for [ModelProtocol.local]: nothing may address the network with it.
  Uri get requestUri => isLocal
      ? throw const AgentFailure('local_model_unsupported')
      : compatibleEndpoint(
          endpoint,
          protocol != ModelProtocol.chatCompletions
              ? 'responses'
              : 'chat/completions',
        );
  Map<String, dynamic> toJson() => {
    'endpoint': endpoint,
    'model': model,
    'key': key,
    'protocol': protocol.name,
    'auth_header': ?authHeader,
    'session_header': ?sessionHeader,
  };

  /// Header that carries [key] instead of `Authorization: Bearer`.
  String? get authHeader => isLocal ? null : auth.header;

  /// The request headers that carry [key].
  Map<String, String> get authHeaders => {
    authHeader ?? 'Authorization': authHeader == null ? 'Bearer $key' : key,
  };

  /// Header name the provider requires for a conversation session id, if any.
  String? get sessionHeader =>
      isLocal ? null : ModelPreset.forEndpoint(endpoint)?.sessionHeader;
  bool get isOfficialDeepSeekFlash =>
      protocol == ModelProtocol.chatCompletions &&
      model == 'deepseek-flash' &&
      const [
        'https://api.deepseek.com/chat/completions',
        'https://api.deepseek.com/v1/chat/completions',
      ].contains(requestUri.toString());
  bool get isExperienceGateway =>
      protocol == ModelProtocol.chatCompletions &&
      model == 'deepseek-flash' &&
      requestUri.toString() ==
          'https://api.deepnovacore.com/nearside/beta/v1/chat/completions';
  bool get supportsJsonObject =>
      isOfficialDeepSeekFlash ||
      protocol == ModelProtocol.chatCompletions &&
          requestUri.toString() ==
              'https://dashscope.aliyuncs.com/compatible-mode/v1/chat/completions' &&
          ['qwen-flash', 'qwen3-vl-plus'].contains(model);
}

/// [source], with the time to its first output and any failure counted for
/// usage statistics (provider preset, failure class; nothing else). Every
/// model path goes through it: cloud, the iOS native transfer, on-device.
Stream<Map<String, dynamic>> countedModelStream(
  ModelConfiguration configuration,
  Stream<Map<String, dynamic>> source,
) {
  final provider = telemetryProviderOf(configuration);
  final started = Stopwatch()..start();
  var first = true;
  // A transformer, not a generator: [source] is listened to at once, as
  // callers counting activity from the listen expect.
  return source.transform(
    StreamTransformer.fromHandlers(
      handleData: (delta, sink) {
        // The on-device model still loading is not its first word.
        if (first && !delta.containsKey(localWakingDelta)) {
          first = false;
          Telemetry.instance.count('latency', {
            'provider': provider,
            'bucket': telemetryLatencyBucket(started.elapsed),
          });
        }
        sink.add(delta);
      },
      handleError: (error, stack, sink) {
        if (error is AgentFailure && error.code != 'cancelled') {
          final (kind, httpClass) = telemetryModelFailure(
            error.code,
            error is ModelRequestFailure ? error.status : null,
          );
          Telemetry.instance.count('model_error', {
            'provider': provider,
            'http_class': httpClass,
            'kind': kind,
            'phase': first ? 'connect' : 'stream',
          });
        }
        sink.addError(error, stack);
      },
    ),
  );
}

/// The provider as usage statistics name it: a preset id from this
/// repository, or `experience`, `chatgpt`, `local` or `custom`; never the
/// endpoint or the model name.
String telemetryProviderOf(ModelConfiguration configuration) =>
    configuration.isLocal
    ? 'local'
    : configuration.isExperienceGateway
    ? 'experience'
    : configuration.protocol == ModelProtocol.chatgptResponses
    ? 'chatgpt'
    : telemetryProvider(ModelPreset.forEndpoint(configuration.endpoint)?.id);

/// One client per turn: cancellation closes connections, including a pending open.
class ModelClient {
  ModelClient({
    this.timeout = const Duration(seconds: 60),
    this.maxDuration = const Duration(minutes: 10),
    this.maxBytes = 16 * 1024 * 1024,
    this.maxOutputBytes = 512 * 1024,
    this.collectUsage = false,
    this.usageFeature = UsageFeature.other,
    this.disableThinking = false,
    this.jsonObject = false,
    this.maxOutputTokens,
    this.retryDelays = const [Duration(seconds: 1), Duration(seconds: 2)],
  });
  final bool collectUsage;

  /// What this client's calls are for, in the phone's usage ledger.
  final UsageFeature usageFeature;

  /// Waits before re-sending a request the provider answered with a passing
  /// server fault (502/503/504, for example DeepSeek's "server overloaded"),
  /// one per retry. Nothing has streamed by then, so a retry repeats nothing.
  final List<Duration> retryDelays;
  final bool jsonObject;

  /// Caps the reply (reasoning included) for short calls such as the
  /// connection test; unset keeps each protocol's own default budget.
  final int? maxOutputTokens;

  /// Background profile/voice turns skip thinking; chat explicitly enables it
  /// on supported providers so visible reasoning can stream to the UI.
  final bool disableThinking;
  CompletedModelUsage? completedUsage;
  final Duration timeout, maxDuration;
  final int maxBytes, maxOutputBytes;
  HttpClient? _http;
  bool _cancelled = false;

  /// Sent to providers that require a session id on every request.
  final String sessionId = newSessionId();
  void cancel() {
    _cancelled = true;
    _http?.close(force: true);
  }

  /// [_stream], with the time to the first output and any failure counted
  /// for usage statistics (see [countedModelStream]).
  Stream<Map<String, dynamic>> stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) => countedModelStream(
    configuration,
    _stream(configuration, messages, tools: tools),
  );

  Stream<Map<String, dynamic>> _stream(
    ModelConfiguration configuration,
    List<Map<String, dynamic>> messages, {
    List<Map<String, dynamic>> tools = const [],
  }) async* {
    if (_cancelled) throw const AgentFailure('cancelled');
    if (configuration.isLocal) {
      throw const AgentFailure('local_model_unsupported');
    }
    completedUsage = null;
    // The usage ledger watches; it never changes what is sent or streamed.
    final metered = _meteredProvider(configuration);
    final meter = metered == null ? null : LlmUsageMeter();
    final meterAt = DateTime.now(), meterWatch = Stopwatch()..start();
    var meterDone = false, meterFailed = false, meterThinking = false;
    final usage =
        collectUsage && configuration.protocol == ModelProtocol.chatCompletions
        ? ChatCompletionUsage(
            configuration.model,
            allowTerminalChoiceUsage: configuration.isOfficialDeepSeekFlash,
          )
        : null;
    final accountChanges =
        configuration.protocol == ModelProtocol.chatgptResponses
        ? ChatGptAccounts.changes.stream.listen((_) => cancel())
        : null;
    final http = _http = HttpClient()..connectionTimeout = timeout;
    var expired = false;
    Timer? idleTimer;
    void expire() {
      expired = true;
      http.close(force: true);
    }

    void receivedOutput() {
      idleTimer?.cancel();
      idleTimer = Timer(timeout, expire);
    }

    receivedOutput();
    final timer = Timer(maxDuration, expire);
    try {
      final payload = jsonEncode({
        ...modelRequestBody(
          configuration,
          messages,
          tools,
          disableThinking: disableThinking,
          jsonObject: jsonObject,
          includeUsage: usage != null || _requestsUsage(configuration),
          maxOutputTokens: maxOutputTokens,
        ),
      });
      // Qwen bills a thinking request at its thinking price.
      meterThinking = payload.contains('"enable_thinking":true');
      Future<HttpClientResponse> send() async {
        final request = await http.postUrl(configuration.requestUri);
        request.followRedirects = false;
        request.headers.contentType = ContentType.json;
        configuration.authHeaders.forEach(request.headers.set);
        request.headers.set('Accept', 'text/event-stream');
        final sessionHeader = configuration.sessionHeader;
        if (sessionHeader != null) {
          request.headers.set(sessionHeader, sessionId);
        }
        request.write(payload);
        return request.close();
      }

      var response = await send();
      for (final delay in retryDelays) {
        if (!_transientStatus(response.statusCode)) break;
        await response.drain<void>().catchError((Object _) {});
        await Future<void>.delayed(delay);
        if (_cancelled) throw const AgentFailure('cancelled');
        if (expired) throw const AgentFailure('model_timeout');
        response = await send();
      }
      if (response.statusCode != 200) {
        var count = 0;
        final body = await utf8.decoder
            .bind(
              response.map((bytes) {
                count += bytes.length;
                if (count > 1024 * 1024) {
                  throw const AgentFailure('model_response_too_large');
                }
                return bytes;
              }),
            )
            .join();
        Map<String, dynamic> detail = {};
        try {
          detail = Map<String, dynamic>.from(jsonDecode(body) as Map);
        } catch (_) {}
        final failure = responseFailure(detail);
        final uri = configuration.requestUri;
        // Kimi Code answers 403 to a signed-in account whose membership has
        // no coding quota.
        final kimiPlanMissing =
            response.statusCode == 403 &&
            uri.host == 'api.kimi.com' &&
            uri.path.startsWith('/coding/');
        throw ModelRequestFailure(
          kimiPlanMissing
              ? 'kimi_code_plan_required'
              : failure.code == 'model_response_failed'
              ? 'model_http_${response.statusCode}'
              : failure.code,
          status: response.statusCode,
          body: body,
          parameter: failure.parameter,
          requestId:
              response.headers.value('openai-request-id') ??
              response.headers.value('x-request-id'),
        );
      }
      if (response.headers.contentType?.mimeType != 'text/event-stream') {
        throw const AgentFailure('model_stream_required');
      }
      final responses = ResponsesStream(maxBytes: maxOutputBytes);
      var size = 0;
      var outputSize = 0;
      final bytes = response.map((chunk) {
        size += chunk.length;
        if (size > maxBytes) {
          throw const AgentFailure('model_response_too_large');
        }
        return chunk;
      });
      var data = <String>[];
      await for (final line
          in utf8.decoder.bind(bytes).transform(const LineSplitter())) {
        if (_cancelled) throw const AgentFailure('cancelled');
        if (expired) throw const AgentFailure('model_timeout');
        if (line.isEmpty) {
          if (data.isEmpty) continue;
          final event = data.join('\n');
          data = [];
          if (event == '[DONE]') {
            if (configuration.protocol != ModelProtocol.chatCompletions &&
                !responses.finished) {
              throw const AgentFailure('model_stream_interrupted');
            }
            completedUsage = usage?.finish();
            meterDone = true;
            return;
          }
          final root = jsonDecode(event) as Map<String, dynamic>;
          if (root['error'] != null) {
            throw responseFailure(root);
          }
          meter?.add(root);
          usage?.add(root);
          final Map<String, dynamic> delta;
          var reasoningBytes = 0;
          if (configuration.protocol != ModelProtocol.chatCompletions) {
            delta = responses.add(root);
          } else {
            final choices = root['choices'] as List;
            if (choices.isEmpty) continue;
            if (choices.length != 1) {
              throw const AgentFailure('invalid_model_response');
            }
            if ((choices.single as Map)['finish_reason'] == 'length') {
              throw const AgentFailure('model_output_limit');
            }
            delta = Map<String, dynamic>.from(
              (choices.single as Map)['delta'] as Map,
            );
            final reasoning = delta['reasoning_content'] is String
                ? delta['reasoning_content'] as String
                : delta['reasoning'] is String
                ? delta['reasoning'] as String
                : null;
            if (reasoning != null) {
              delta['reasoning'] = reasoning;
              reasoningBytes = utf8.encode(reasoning).length;
            }
          }
          outputSize +=
              utf8.encode(delta['content'] as String? ?? '').length +
              reasoningBytes;
          for (final call in delta['tool_calls'] as List? ?? []) {
            final function = call['function'] as Map?;
            outputSize += utf8
                .encode(function?['arguments'] as String? ?? '')
                .length;
          }
          if (outputSize > maxOutputBytes) {
            throw const AgentFailure('model_response_too_large');
          }
          if (delta.isNotEmpty) receivedOutput();
          yield delta;
          if (responses.finished) {
            meterDone = true;
            return;
          }
        } else if (line.startsWith('data:')) {
          data.add(line.substring(5).replaceFirst(RegExp(r'^ '), ''));
        }
      }
      throw const AgentFailure('model_stream_interrupted');
    } on AgentFailure {
      meterFailed = true;
      rethrow;
    } catch (_) {
      meterFailed = true;
      throw AgentFailure(
        _cancelled
            ? 'cancelled'
            : expired
            ? 'model_timeout'
            : 'model_request_failed',
      );
    } finally {
      if (meter != null && metered != null) {
        final (provider, billing) = metered;
        recordLlmUsage(
          meter,
          provider: provider,
          billing: billing,
          configuration: configuration,
          feature: usageFeature,
          at: meterAt,
          watch: meterWatch,
          thinking: meterThinking,
          outcome: meterDone
              ? UsageOutcome.success
              : meterFailed && !_cancelled
              ? UsageOutcome.error
              : UsageOutcome.cancelled,
        );
      }
      await accountChanges?.cancel();
      timer.cancel();
      idleTimer?.cancel();
      http.close(force: true);
      _http = null;
    }
  }
}

(String, UsageBilling)? _meteredProvider(ModelConfiguration configuration) =>
    meteredLlmProvider(configuration);

bool _requestsUsage(ModelConfiguration configuration) =>
    requestsUsageSafely(configuration);

/// [llmProvider], or null when it cannot tell.
(String, UsageBilling)? meteredLlmProvider(ModelConfiguration configuration) {
  try {
    return llmProvider(configuration);
  } catch (_) {
    return null;
  }
}

/// [requestsUsage], or false when it cannot tell.
bool requestsUsageSafely(ModelConfiguration configuration) {
  try {
    return requestsUsage(configuration);
  } catch (_) {
    return false;
  }
}

/// Accept a Base URL or an existing complete compatible endpoint.
Uri compatibleEndpoint(String endpoint, String route) {
  final uri = Uri.parse(endpoint);
  var path = uri.path.replaceFirst(RegExp(r'/$'), '');
  for (final suffix in [
    '/chat/completions',
    '/responses',
    '/audio/transcriptions',
    '/audio/speech',
  ]) {
    if (path.endsWith(suffix)) {
      path = path.substring(0, path.length - suffix.length);
      break;
    }
  }
  return uri.replace(path: '$path/$route');
}

/// Model ids from `{base}/models`. Public catalogues may accept invalid keys,
/// so a successful response does not establish access to inference.
/// Input validation is shared with [ModelConfiguration]. This is the id-only
/// view of [listModelsDetailed]; failures keep their `model_http_NNN` codes.
Future<List<String>> listModels({
  required String endpoint,
  required String key,
  ProviderKind kind = ProviderKind.openAiCompat,
  CredentialAuth auth = CredentialAuth.bearer,
  Duration timeout = const Duration(seconds: 15),
}) async {
  ModelConfiguration(endpoint: endpoint, model: '-', key: key);
  final result = await listModelsDetailed(
    endpoint: endpoint,
    key: key,
    kind: kind,
    auth: auth,
    timeout: timeout,
  );
  switch (result) {
    case ModelListOk(:final models):
      final ids = {
        for (final model in models)
          if (model.usable && model.id.length <= 200) model.id,
      }.toList()..sort();
      return ids.take(500).toList();
    case ModelListFailed(:final reason, :final status):
      throw switch (reason) {
        ListFailure.badUrl => const AgentFailure('invalid_model_settings'),
        ListFailure.network => const AgentFailure('model_request_failed'),
        ListFailure.badResponse when status == null => const AgentFailure(
          'invalid_model_response',
        ),
        _ when status != null => ModelRequestFailure(
          'model_http_$status',
          status: status,
        ),
        _ => const AgentFailure('invalid_model_response'),
      };
  }
}

/// Lists a provider's models with capabilities and a typed failure reason.
/// [endpoint] may be a Base URL or a saved complete route. Only the protocols
/// the model client can call ([ModelProtocol.chatCompletions] and
/// [ModelProtocol.responses]) make a model usable. [key] may be empty for
/// OpenAI-compatible local services.
Future<ModelListResult> listModelsDetailed({
  required String endpoint,
  required String key,
  ProviderKind kind = ProviderKind.openAiCompat,
  Map<String, String> headers = const {},
  CredentialAuth auth = CredentialAuth.bearer,
  Duration timeout = const Duration(seconds: 15),
}) {
  if (key.length > 8192 || key.contains('\n') || key.contains('\r')) {
    return Future.value(const ModelListFailed(ListFailure.auth));
  }
  // An account token goes in its own header, never as Bearer.
  final header = auth.header;
  if (header != null) {
    headers = {...headers, header: key};
    key = '';
  }
  final headersWithSession = {...headers, ...?_sessionHeaders(endpoint)};
  return ModelCatalog(
    timeout: timeout,
    speaks: const {WireProtocol.chatCompletions, WireProtocol.responses},
  ).list(kind, catalogBase(endpoint), key, headers: headersWithSession);
}

Map<String, String>? _sessionHeaders(String endpoint) {
  final name = ModelPreset.forEndpoint(endpoint)?.sessionHeader;
  return name == null ? null : {name: newSessionId()};
}

/// A fresh opaque conversation id for providers that require one.
String newSessionId() {
  final random = Random.secure();
  return [
    for (var i = 0; i < 16; i++)
      random.nextInt(256).toRadixString(16).padLeft(2, '0'),
  ].join();
}

/// Chat Completions history: provider-private thinking is replayed only to the
/// host that requires it back, and internal bookkeeping never reaches the wire.
Map<String, dynamic> _chatMessage(
  ModelConfiguration config,
  Map<String, dynamic> message,
) {
  final deepseek = config.requestUri.host == 'api.deepseek.com';
  final value = Map<String, dynamic>.from(message)
    ..remove('_nova_response_items')
    ..remove('_nova_images')
    ..remove('reasoning');
  final images = imageContentParts(message, ModelProtocol.chatCompletions);
  if (images != null) value['content'] = images;
  if (!deepseek) {
    value.remove('reasoning_content');
  } else if (value['role'] == 'assistant' &&
      value['reasoning_content'] is! String) {
    // Legacy turns predate visible thinking; DeepSeek still expects the field.
    value['reasoning_content'] = '';
  }
  return value;
}

/// A user turn's photos as content parts, or null when it has none. Each
/// image is preceded by a label so the model can tell several apart, as the
/// runtime's model gateway does.
List<Map<String, dynamic>>? imageContentParts(
  Map<String, dynamic> message,
  ModelProtocol protocol,
) {
  final images = message['_nova_images'];
  if (message['role'] != 'user' || images is! List || images.isEmpty) {
    return null;
  }
  final chat = protocol == ModelProtocol.chatCompletions;
  final text = message['content'] is String ? message['content'] as String : '';
  Map<String, dynamic> label(String value) => chat
      ? {'type': 'text', 'text': value}
      : {'type': 'input_text', 'text': value};
  return [
    if (text.trim().isNotEmpty) label(text),
    for (final (index, image) in images.indexed) ...[
      if (images.length > 1) label('[image ${index + 1}]'),
      if (chat)
        {
          'type': 'image_url',
          'image_url': {
            'url': 'data:${image['media_type']};base64,${image['data']}',
          },
        }
      else
        {
          'type': 'input_image',
          'image_url': 'data:${image['media_type']};base64,${image['data']}',
        },
    ],
  ];
}

/// The version in a model id such as `glm-5.3-flash` or `kimi-k2.6` after
/// [prefix], as major * 100 + minor; null when there is none.
int? _modelVersion(String model, String prefix) {
  final match = RegExp(
    '(?:^|/)${RegExp.escape(prefix)}(\\d+)(?:\\.(\\d+))?(?![\\d.])',
  ).firstMatch(model);
  if (match == null) return null;
  return int.parse(match[1]!) * 100 + int.parse(match[2] ?? '0');
}

/// What turns thinking off, or as low as it goes, for one background call on
/// [config]'s provider; empty where the model does not think or the provider
/// has no such switch (MiniMax). Only models known to take the field get it:
/// providers refuse a request that turns off a model that always thinks.
/// Checked against each provider's live API on 2026-12-05.
Map<String, dynamic> backgroundThinkingOff(ModelConfiguration config) {
  final host = config.requestUri.host;
  final model = config.model.toLowerCase();
  // `-thinking`, `-instruct` and `-code` models have one fixed mode.
  final fixed =
      model.contains('thinking') ||
      model.contains('instruct') ||
      model.contains('code');
  const off = {
    'thinking': {'type': 'disabled'},
  };
  final glm = _modelVersion(model, 'glm-');
  if (_isAgnes(host)) {
    return const {
      'chat_template_kwargs': {'enable_thinking': false},
    };
  }
  // Qwen3 hybrids on DashScope (China, international or a plan's host).
  if (host.contains('dashscope') && host.endsWith('.aliyuncs.com')) {
    return model.startsWith('qwen3') && !fixed
        ? const {'enable_thinking': false}
        : const {};
  }
  // Zhipu and Z.ai, pay-as-you-go and coding plans: GLM-4.5 to 5.2 switch;
  // 5.3 and later always think and refuse it, but take a low effort.
  if (host == 'open.bigmodel.cn' || host == 'api.z.ai') {
    if (glm == null || glm < 405) return const {};
    return glm <= 502 ? off : const {'reasoning_effort': 'low'};
  }
  // Volcengine Ark: the Doubao Seed models switch; older Doubao do not.
  if (host.endsWith('.volces.com')) {
    return model.startsWith('doubao-seed') && !model.contains('character')
        ? off
        : const {};
  }
  // Moonshot: K2.5 and later K2 models switch; K3 takes an effort of none;
  // the code models must think and refuse being turned off, but go low.
  if (host == 'api.moonshot.cn' || host == 'api.moonshot.ai') {
    final kimi = _modelVersion(model, 'kimi-k');
    if (kimi == null || kimi < 205) return const {};
    if (model.contains('code')) return const {'reasoning_effort': 'low'};
    return kimi < 300 ? off : const {'reasoning_effort': 'none'};
  }
  // Gemini: only 2.5 Flash turns it off; the rest go as low as they allow.
  if (host == 'generativelanguage.googleapis.com') {
    if (model.startsWith('gemini-2.5-flash')) {
      return const {'reasoning_effort': 'none'};
    }
    // Gemini 4 refuses MINIMAL (checked 2026-12-13); low is its floor.
    if (RegExp(r'^gemini-([4-9]|\d{2})').hasMatch(model)) {
      return const {'reasoning_effort': 'low'};
    }
    return RegExp(r'^gemini-(2\.5|3)').hasMatch(model)
        ? const {'reasoning_effort': 'minimal'}
        : const {};
  }
  // OpenRouter ignores it for models that do not think; "none" is refused by
  // the ones that must, so it asks for the least they all take.
  if (host == 'openrouter.ai') {
    return const {
      'reasoning': {'effort': 'low'},
    };
  }
  // SiliconFlow's hybrid open models. Its GLM-5.3 and later always think and
  // take no switch at all.
  if (host == 'api.siliconflow.cn' || host == 'api.siliconflow.com') {
    final kimi = _modelVersion(model, 'kimi-k');
    final hybrid =
        RegExp(
          r'(^|/)(qwen3|deepseek-v(3\.[1-9]|[4-9])|hunyuan-a13b)',
        ).hasMatch(model) ||
        (glm != null && glm >= 405 && glm <= 502) ||
        (kimi != null && kimi >= 205 && kimi < 300);
    return !fixed && hybrid ? const {'enable_thinking': false} : const {};
  }
  return const {};
}

/// Agnes AI, international and domestic sites and the domestic mirror.
bool _isAgnes(String host) =>
    host == 'apihub.agnes-ai.com' ||
    host == 'apihub.agnes-ai.cn' ||
    host == 'api.agnes-ai.cn';

/// The Chat Completions fields that turn thinking on at [level] (low, medium
/// or high) on [config]'s provider. Hosts with an on/off switch only get the
/// switch; hosts that read an effort get the level; an unknown host gets the
/// OpenAI `reasoning_effort` most compatible servers read.
Map<String, dynamic> thinkingOn(
  ModelConfiguration config,
  ThinkingLevel level,
) {
  final host = config.requestUri.host;
  final model = config.model.toLowerCase();
  final effort = {'reasoning_effort': level.name};
  const enabled = {
    'thinking': {'type': 'enabled'},
  };
  final glm = _modelVersion(model, 'glm-');
  // DeepSeek reads low, high or max and runs at high when told nothing; its
  // thinking switch is sent with every request already.
  if (host == 'api.deepseek.com') {
    return {
      'reasoning_effort': switch (level) {
        ThinkingLevel.low => 'low',
        ThinkingLevel.high => 'max',
        _ => 'high',
      },
    };
  }
  if (_isAgnes(host)) {
    return const {
      'chat_template_kwargs': {'enable_thinking': true},
    };
  }
  if (host.contains('dashscope') && host.endsWith('.aliyuncs.com')) {
    return const {'enable_thinking': true};
  }
  if (host == 'open.bigmodel.cn' || host == 'api.z.ai') {
    return glm != null && glm <= 502 ? enabled : effort;
  }
  if (host.endsWith('.volces.com')) return enabled;
  // Moonshot: thinking K2 models need their reasoning replayed with tool
  // results, which this client does not keep, so they stay as they are; K3
  // reads an effort of low or high.
  if (host == 'api.moonshot.cn' || host == 'api.moonshot.ai') {
    final kimi = _modelVersion(model, 'kimi-k');
    if (kimi == null || kimi < 300) return const {};
    return {'reasoning_effort': level == ThinkingLevel.low ? 'low' : 'high'};
  }
  // OpenAI: only its reasoning models read an effort; the GPT-4 family
  // refuses one.
  if (host == 'api.openai.com') {
    return RegExp(r'^(o\d|gpt-5)').hasMatch(model) ? effort : const {};
  }
  if (host == 'openrouter.ai') {
    return {
      'reasoning': {'effort': level.name},
    };
  }
  if (host == 'api.siliconflow.cn' || host == 'api.siliconflow.com') {
    return const {'enable_thinking': true};
  }
  return effort;
}

/// The output cap for a conversation turn that thinks at the user's request
/// on a host not known to take more: reasoning shares it with the answer, so
/// 12000 runs out before a long file.
const thinkingOutputTokens = 32768;

/// The cap for a thinking turn on [config]'s provider: 65536 where the
/// provider is known to take it (thinking alone was seen past 32768), the
/// safer [thinkingOutputTokens] elsewhere, since a cap above a provider's
/// limit is refused outright.
int thinkingCap(ModelConfiguration config) {
  final host = config.requestUri.host;
  final model = config.model.toLowerCase();
  final large =
      _isAgnes(host) ||
      host == 'api.deepseek.com' ||
      host == 'open.bigmodel.cn' ||
      host == 'api.z.ai' ||
      host == 'generativelanguage.googleapis.com' ||
      host == 'openrouter.ai' ||
      ((host == 'api.moonshot.cn' || host == 'api.moonshot.ai') &&
          (_modelVersion(model, 'kimi-k') ?? 0) >= 300) ||
      (host == 'api.openai.com' && RegExp(r'^(o\d|gpt-5)').hasMatch(model));
  return large ? 65536 : thinkingOutputTokens;
}

Map<String, dynamic> modelRequestBody(
  ModelConfiguration config,
  List<Map<String, dynamic>> messages,
  List<Map<String, dynamic>> tools, {
  bool disableThinking = false,
  bool jsonObject = false,
  bool includeUsage = false,
  int? maxOutputTokens,
}) {
  // A background call keeps thinking off whatever the user chose.
  final level = disableThinking ? ThinkingLevel.auto : config.thinking;
  final off = disableThinking || level == ThinkingLevel.off;
  if (config.protocol == ModelProtocol.chatCompletions) {
    final deepseek = config.requestUri.host == 'api.deepseek.com';
    // OpenAI's reasoning models reject `max_tokens` and every one of its chat
    // models accepts `max_completion_tokens`, so each request to that host
    // uses it. Other hosts keep `max_tokens`, which they all understand.
    final capName = config.requestUri.host == 'api.openai.com'
        ? 'max_completion_tokens'
        : 'max_tokens';
    return {
      'model': config.model,
      'stream': true,
      if (includeUsage) 'stream_options': {'include_usage': true},
      if (jsonObject &&
          disableThinking &&
          tools.isEmpty &&
          config.supportsJsonObject)
        'response_format': {'type': 'json_object'},
      // DeepSeek shares this budget between thinking and generated tool source.
      capName:
          maxOutputTokens ??
          (deepseek && !off
              ? 65536
              : level.on
              ? thinkingCap(config)
              : 12000),
      if (deepseek) 'thinking': {'type': off ? 'disabled' : 'enabled'},
      if (['qwen-flash', 'qwen3-vl-plus'].contains(config.model) &&
          config.requestUri.host == 'dashscope.aliyuncs.com')
        'enable_thinking': !off
      // Other providers' thinking models think by default; a background call
      // (a tag, a title) turns it off, or it outruns its few seconds, and so
      // does a user who chose off.
      else if (off)
        ...backgroundThinkingOff(config)
      else if (level.on)
        ...thinkingOn(config, level),
      'messages': [for (final m in messages) _chatMessage(config, m)],
      if (tools.isNotEmpty) 'tools': tools,
    };
  }
  final input = <Map<String, dynamic>>[];
  for (final m in messages) {
    if (m['role'] == 'tool') {
      input.add({
        'type': 'function_call_output',
        'call_id': m['tool_call_id'],
        'output': m['content'],
      });
    } else if (m['role'] == 'assistant' &&
        (m['_nova_response_items'] as List? ?? []).isNotEmpty) {
      // Replay exact output items, including encrypted reasoning, once only.
      input.addAll(
        (m['_nova_response_items'] as List).map(
          (e) => Map<String, dynamic>.from(e as Map),
        ),
      );
    } else {
      final images = imageContentParts(m, config.protocol);
      if (images != null || (m['content'] != null && m['content'] != '')) {
        input.add({
          'role':
              config.protocol == ModelProtocol.chatgptResponses &&
                  m['role'] == 'system'
              ? 'developer'
              : m['role'],
          'content': images ?? m['content'],
        });
      }
      for (final c in m['tool_calls'] as List? ?? []) {
        input.add({
          'type': 'function_call',
          'call_id': c['id'],
          'name': c['function']['name'],
          'arguments': c['function']['arguments'],
        });
      }
    }
  }
  return {
    'model': config.model,
    'stream': true,
    'store': false,
    'include': ['reasoning.encrypted_content'],
    // No cap unless asked: the Responses route has none to outgrow.
    'max_output_tokens': ?maxOutputTokens,
    // OpenAI reasoning models accept low at the least; "none" and "minimal"
    // are refused by some, so off asks for low.
    if (level != ThinkingLevel.auto)
      'reasoning': {'effort': level.on ? level.name : 'low'},
    'input': input,
    if (tools.isNotEmpty)
      'tools': config.protocol == ModelProtocol.chatgptResponses
          ? [
              {
                'type': 'namespace',
                'name': 'nova',
                'description':
                    'Tools executed locally under NearSide authority.',
                'tools': [
                  for (final t in tools)
                    {
                      'type': 'function',
                      ...Map<String, dynamic>.from(t['function'] as Map),
                    },
                ],
              },
            ]
          : [
              for (final t in tools)
                {
                  'type': 'function',
                  ...Map<String, dynamic>.from(t['function'] as Map),
                },
            ],
  };
}

/// Convert Responses SSE into the existing text/tool delta contract.
class ResponsesStream {
  ResponsesStream({this.maxBytes = 512 * 1024});
  final int maxBytes;
  int _itemBytes = 0;
  bool finished = false;
  final items = <Map<String, dynamic>>[];
  int _calls = 0;
  Map<String, dynamic> add(Map<String, dynamic> event) {
    switch (event['type']) {
      case 'response.output_text.delta':
        if (event['delta'] is! String) {
          throw const AgentFailure('invalid_model_response');
        }
        return {'content': event['delta']};
      case 'response.output_item.done':
        final item = Map<String, dynamic>.from(event['item'] as Map);
        if (!['message', 'function_call', 'reasoning'].contains(item['type'])) {
          throw const AgentFailure('unsupported_model_output');
        }
        _itemBytes += utf8.encode(jsonEncode(item)).length;
        if (_itemBytes > maxBytes) {
          throw const AgentFailure('model_response_too_large');
        }
        items.add(item);
        if (item['type'] == 'function_call') {
          if (item['call_id'] is! String ||
              item['name'] is! String ||
              item['arguments'] is! String ||
              _calls >= 8) {
            throw const AgentFailure('invalid_tool_calls');
          }
          return {
            'tool_calls': [
              {
                'index': _calls++,
                'id': item['call_id'],
                'type': 'function',
                'function': {
                  'name': item['name'],
                  'arguments': item['arguments'],
                },
              },
            ],
          };
        }
        if (item['type'] == 'reasoning') {
          // Encrypted reasoning has no human-readable text; never fabricate it.
          final summary = item['summary'];
          final text = summary is List
              ? [
                  for (final part in summary)
                    if (part is Map &&
                        part['text'] is String &&
                        (part['text'] as String).isNotEmpty)
                      part['text'] as String,
                ].join('\n')
              : '';
          if (text.isNotEmpty) return {'reasoning': text};
        }
        return {};
      case 'response.completed':
        final response = event['response'] as Map;
        if (response['status'] != null && response['status'] != 'completed') {
          throw const AgentFailure('model_stream_interrupted');
        }
        finished = true;
        return {'_nova_response_items': items};
      case 'response.failed':
      case 'response.incomplete':
      case 'error':
        throw responseFailure(event);
      default:
        return {};
    }
  }
}

/// Billing evidence is exposed only after a complete, consistent SSE response.
class CompletedModelUsage {
  const CompletedModelUsage({
    required this.responseId,
    required this.model,
    required this.promptTokens,
    required this.completionTokens,
    this.cachedPromptTokens,
  });
  final String responseId, model;
  final int promptTokens, completionTokens;

  /// Prompt tokens the provider served from its prefix cache, when it says.
  final int? cachedPromptTokens;
}

/// OpenAI-style `prompt_tokens_details.cached_tokens`, or DeepSeek's
/// `prompt_cache_hit_tokens`. Optional: anything unusable is just unknown.
int? _cachedPromptTokens(Map usage, int input) {
  int? valid(Object? v) => v is int && v >= 0 && v <= input ? v : null;
  final details = usage['prompt_tokens_details'];
  return valid(details is Map ? details['cached_tokens'] : null) ??
      valid(usage['prompt_cache_hit_tokens']);
}

class ChatCompletionUsage {
  ChatCompletionUsage(this.model, {this.allowTerminalChoiceUsage = false});
  final String model;
  final bool allowTerminalChoiceUsage;
  String? _id;
  bool _invalid = false, _stopped = false;
  CompletedModelUsage? _usage;

  void add(Map<String, dynamic> event) {
    final id = event['id'];
    if (id is! String ||
        id.isEmpty ||
        id.length > 256 ||
        event['model'] != model ||
        (_id != null && _id != id)) {
      _invalid = true;
      return;
    }
    _id = id;
    final choices = event['choices'];
    if (choices is! List || choices.length > 1 || _usage != null) {
      _invalid = true;
      return;
    }
    if (choices.isNotEmpty) {
      final choice = choices.single;
      if (choice is! Map || choice['index'] != 0 || _stopped) {
        _invalid = true;
        return;
      }
      final reason = choice['finish_reason'];
      if (reason != null) {
        if (reason == 'stop') {
          _stopped = true;
        } else {
          _invalid = true;
        }
      }
    }
    final usage = event['usage'];
    if (usage == null) return;
    final terminal = choices.isEmpty ? null : choices.single as Map;
    final delta = terminal?['delta'];
    // DeepSeek reports usage on its empty terminal choice, not a separate chunk.
    final terminalUsage =
        allowTerminalChoiceUsage &&
        model == 'deepseek-flash' &&
        terminal?['finish_reason'] == 'stop' &&
        delta is Map &&
        delta.entries.every(
          (entry) =>
              (entry.key == 'role' && entry.value == null) ||
              (const ['content', 'reasoning_content'].contains(entry.key) &&
                  (entry.value == null || entry.value == '')),
        );
    if (usage is! Map || !_stopped || (choices.isNotEmpty && !terminalUsage)) {
      _invalid = true;
      return;
    }
    final input = usage['prompt_tokens'],
        output = usage['completion_tokens'],
        total = usage['total_tokens'];
    if (input is! int ||
        output is! int ||
        total is! int ||
        input < 1 ||
        output < 1 ||
        input > 1000000 ||
        output > 32768 ||
        total != input + output) {
      _invalid = true;
      return;
    }
    _usage = CompletedModelUsage(
      responseId: id,
      model: model,
      promptTokens: input,
      completionTokens: output,
      cachedPromptTokens: _cachedPromptTokens(usage, input),
    );
  }

  CompletedModelUsage? finish() => !_invalid && _stopped ? _usage : null;
}
