import 'dart:convert';
import 'dart:io' show Platform;

import 'package:shared_preferences/shared_preferences.dart';

import '../local_models/local_model_catalog.dart';
import 'model_catalog.dart';
import 'model_client.dart';

/// Whether the chosen conversation model can read images.
enum VisionSupport { supported, unsupported, unknown }

/// What listings and refused requests taught us, per endpoint and model.
/// It holds no key and no content, only a yes/no per model id.
class VisionCapabilityCache {
  static const storageKey = 'nova.model-vision.v1';
  static Map<String, bool>? _memory;

  static String _key(String endpoint, String model) =>
      '${endpoint.trim().replaceAll(RegExp(r'/+$'), '')}|${model.trim()}';

  static Future<Map<String, bool>> _load() async {
    final cached = _memory;
    if (cached != null) return cached;
    var loaded = <String, bool>{};
    try {
      final raw = (await SharedPreferences.getInstance()).getString(storageKey);
      if (raw != null) {
        loaded = {
          for (final entry in (jsonDecode(raw) as Map).entries)
            if (entry.value is bool) entry.key as String: entry.value as bool,
        };
      }
    } catch (_) {}
    return _memory = loaded;
  }

  static Future<void> _save(Map<String, bool> values) async {
    _memory = values;
    try {
      // Bounded: a long-lived device keeps at most the latest 512 answers.
      final entries = values.entries.toList();
      final kept = entries.length > 512
          ? Map.fromEntries(entries.skip(entries.length - 512))
          : values;
      await (await SharedPreferences.getInstance()).setString(
        storageKey,
        jsonEncode(kept),
      );
    } catch (_) {}
  }

  static Future<bool?> lookup(String endpoint, String model) async =>
      (await _load())[_key(endpoint, model)];

  static Future<void> mark(String endpoint, String model, bool vision) async {
    final values = Map<String, bool>.of(await _load());
    values.remove(_key(endpoint, model));
    values[_key(endpoint, model)] = vision;
    await _save(values);
  }

  /// Keeps only what the listing states; silence is not "no".
  static Future<void> record(String endpoint, List<ListedModel> models) async {
    final values = Map<String, bool>.of(await _load());
    var changed = false;
    for (final model in models) {
      final vision = model.vision;
      if (vision == null) continue;
      final key = _key(endpoint, model.id);
      if (values[key] == vision) continue;
      values[key] = vision;
      changed = true;
    }
    if (changed) await _save(values);
  }

  /// Tests only.
  static void resetForTest() => _memory = null;
}

final _textOnly = <RegExp>[
  RegExp(r'deepseek-(chat|reasoner|r1|v[23])'),
  RegExp(r'(^|[-_/])(o1|o3)-mini'),
  RegExp(r'gpt-3\.5'),
  // Measured against Bailian: the unnumbered plus, max and flash accept a
  // picture and answer as if there were none; qwen3.5 to 3.7 plus and flash
  // read it.
  RegExp(
    r'^qwen(?!3\.[5-9]-(plus|flash))(\d(\.\d)?)?-(turbo|plus|max|flash|coder|long|math)',
  ),
  RegExp(r'^qwq'),
  RegExp(r'^glm-\d(\.\d)?(-(air|flash|plus|long|x))?$'),
  RegExp(r'^kimi-k\d'),
  RegExp(r'^moonshot-v1-(8k|32k|128k|auto)$'),
  RegExp(r'^(minimax-m\d|abab)'),
  RegExp(r'(embed|tts|whisper|rerank|transcribe)'),
];

final _vision = <RegExp>[
  RegExp(r'(^|[-_.])vl([-_.]|$)'),
  RegExp(r'vision'),
  RegExp(r'omni'),
  RegExp(r'gpt-4o'),
  RegExp(r'gpt-4\.1'),
  RegExp(r'gpt-[5-9]'),
  RegExp(r'(^|[-_/])o[134]($|-)'),
  RegExp(r'^claude'),
  RegExp(r'^gemini'),
  RegExp(r'^gemma-[3-9]'),
  RegExp(r'^doubao-(seed|1\.5-(vision|thinking-vision))'),
  RegExp(r'^step-(1v|1o|3)'),
  RegExp(r'^glm-\d(\.\d)?v'),
  RegExp(r'^grok-[4-9]'),
  RegExp(r'^llama-?4'),
  RegExp(r'^(pixtral|internvl)'),
  RegExp(r'^mistral-(medium|small)-3'),
  RegExp(r'^deepseek-flash$'),
  RegExp(r'^qwen3\.[5-9]-(plus|flash)'),
];

/// Best guess from the model id alone, used when no listing answered.
VisionSupport visionSupportByName(String model) {
  var id = model.trim().toLowerCase();
  // Routers prefix the vendor: openai/gpt-4o, anthropic/claude-…
  final slash = id.lastIndexOf('/');
  if (slash >= 0) id = id.substring(slash + 1);
  if (id.isEmpty) return VisionSupport.unknown;
  if (_textOnly.any((r) => r.hasMatch(id))) return VisionSupport.unsupported;
  if (_vision.any((r) => r.hasMatch(id))) return VisionSupport.supported;
  return VisionSupport.unknown;
}

/// What the chosen conversation model can do with an image. No model, or the
/// text-only experience service, counts as unsupported. Every on-device model
/// the app offers reads pictures; Android's only on Android ([android]
/// defaults to this phone).
Future<VisionSupport> visionSupportFor(
  ModelConfiguration? config, {
  bool? android,
}) async {
  if (config == null || config.isExperienceGateway) {
    return VisionSupport.unsupported;
  }
  if (config.isLocal) {
    return iosLocalLlmIds.contains(config.model) ||
            ((android ?? Platform.isAndroid) &&
                androidLocalLlmIds.contains(config.model))
        ? VisionSupport.supported
        : VisionSupport.unsupported;
  }
  final known = await VisionCapabilityCache.lookup(
    config.endpoint,
    config.model,
  );
  if (known != null) {
    return known ? VisionSupport.supported : VisionSupport.unsupported;
  }
  return visionSupportByName(config.model);
}

/// A provider's 4xx that says it cannot take the image we sent.
bool isVisionRefusal(ModelRequestFailure failure) {
  final status = failure.status;
  if (status == null || status < 400 || status >= 500) return false;
  if (status == 401 || status == 403 || status == 429) return false;
  final body = (failure.body ?? '').toLowerCase();
  // "Image too large" or "unsupported image format" is about this picture,
  // not the model: it must not mark a vision model as unable to see.
  if (RegExp(
    r'too large|too big|exceed|size|format|corrupt|decode|invalid image|invalid base64|dimension|resolution',
  ).hasMatch(body)) {
    return false;
  }
  return RegExp(
    r"(not|n't|unable to|no longer)\s+(support|accept|process|handle|allow)\w*\s+(\w+\s+){0,3}(image|vision|multimodal|multi-modal|image_url|input_image|picture)"
    r"|(image|vision|multimodal|multi-modal|image_url|input_image)\w*\s+(input\s+|content\s+|type\s+)?(is\s+|are\s+)?(not supported|unsupported|not allowed|not enabled)"
    r'|text[- ]only|only supports? text|does not have vision|modalit',
  ).hasMatch(body);
}
