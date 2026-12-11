import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'provider_credentials.dart';

/// Development builds only: API keys compiled in with
/// `--dart-define=NOVA_DEV_KEYS=true --dart-define-from-file=<json>` (written
/// by `tool/dev_keys.mjs`) are saved for their providers on first launch, so a
/// fresh install can be tried without pasting keys. A key the user entered is
/// kept; one an earlier dev build saved is replaced when the compiled key
/// changes. Device builds are Release builds, so the build mode cannot tell a
/// dev build apart: what keeps keys out of shipped apps is that the release
/// archive scripts refuse any `NOVA_DEV_` define.
const devKeysEnabled = bool.fromEnvironment('NOVA_DEV_KEYS');

/// `String.fromEnvironment` needs constant names, hence the literal list.
const _devKeys = <(String, String)>[
  (
    String.fromEnvironment('NOVA_DEV_DASHSCOPE_API_KEY'),
    'https://dashscope.aliyuncs.com/compatible-mode/v1',
  ),
  (
    String.fromEnvironment('NOVA_DEV_DEEPSEEK_API_KEY'),
    'https://api.deepseek.com',
  ),
  (
    String.fromEnvironment('NOVA_DEV_ARK_API_KEY'),
    'https://ark.cn-beijing.volces.com/api/v3',
  ),
  (
    String.fromEnvironment('NOVA_DEV_DOUBAO_BIGMODEL_API_KEY'),
    'wss://openspeech.bytedance.com/api/v3/tts/bidirection',
  ),
  (
    String.fromEnvironment('NOVA_DEV_OPENROUTER_API_KEY'),
    'https://openrouter.ai/api/v1',
  ),
  (
    String.fromEnvironment('NOVA_DEV_GEMINI_API_KEY'),
    'https://generativelanguage.googleapis.com/v1beta/openai',
  ),
  (
    String.fromEnvironment('NOVA_DEV_OPENAI_API_KEY'),
    'https://api.openai.com/v1',
  ),
  (
    String.fromEnvironment('NOVA_DEV_STEPFUN_API_KEY'),
    'https://api.stepfun.com/v1',
  ),
];

/// Fingerprints of the keys this seeding saved, by endpoint, so a later build
/// can tell its own key from one the user entered.
const devSeededKey = 'nova.dev-keys.seeded.v1';

String _fingerprint(String key) => sha256.convert(utf8.encode(key)).toString();

/// Saves each compiled-in key whose provider has none yet, or still has the
/// one an earlier dev build saved. Returns how many were written; failures
/// are skipped, since this is a convenience.
Future<int> seedDevKeys({
  ProviderCredentials? credentials,
  bool enabled = devKeysEnabled,
  List<(String, String)> keys = _devKeys,
}) async {
  if (!enabled) return 0;
  final store = credentials ?? ProviderCredentials();
  Map<String, dynamic> seeded;
  try {
    seeded = Map<String, dynamic>.from(
      jsonDecode(await store.storage.read(key: devSeededKey) ?? '{}') as Map,
    );
  } catch (_) {
    seeded = {};
  }
  var saved = 0;
  for (final (raw, endpoint) in keys) {
    final key = raw.trim();
    if (key.isEmpty) continue;
    try {
      final existing = await store.resolve(endpoint);
      if (existing != null &&
          (existing.key == key ||
              seeded[endpoint] != _fingerprint(existing.key))) {
        continue;
      }
      await store.save(id: existing?.id, endpoint: endpoint, key: key);
      seeded[endpoint] = _fingerprint(key);
      saved++;
    } catch (_) {}
  }
  if (saved > 0) {
    try {
      await store.storage.write(key: devSeededKey, value: jsonEncode(seeded));
    } catch (_) {}
  }
  return saved;
}
