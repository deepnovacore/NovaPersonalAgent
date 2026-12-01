import 'dart:convert';

import 'package:flutter/services.dart' show rootBundle;

/// Copied from clients/desktop/src/main/local-models/catalog.json by tool/sync_local_model_catalog.sh.
const localModelCatalogAsset = 'assets/local_models/catalog.json';

/// The on-device LLMs offered on iOS, all on MLX and all reading pictures: the default, a lighter
/// one, and MiniCPM-V; and the default speech models.
const iosLocalLlmId = 'qwen3.5-2b-mlx';
const iosSmallLlmId = 'qwen3.5-0.8b-mlx';
const iosMiniCpmLlmId = 'minicpm-v4.7-1b-mlx';
const iosLocalLlmIds = [iosLocalLlmId, iosSmallLlmId, iosMiniCpmLlmId];

/// The order offline calls try the on-device LLMs in: [chat], the one conversations run on,
/// then [iosLocalLlmIds]. The first installed one answers; with none, the first is what to
/// download.
List<String> callLlmOrder(String? chat) => [
  ?chat,
  ...iosLocalLlmIds.where((id) => id != chat),
];
const iosDefaultAsrId = 'sensevoice-small-int8';

/// The on-device LLMs offered on Android, both on llama.cpp and both reading pictures: the default,
/// and MiniCPM-V, which reads pictures slowly.
const androidLocalLlmId = 'qwen3.5-0.8b';
const androidMiniCpmLlmId = 'minicpm-v4.7-1b';
const androidLocalLlmIds = [androidLocalLlmId, androidMiniCpmLlmId];

/// The chat models on any phone ([LocalModelTarget.llmIds] are this phone's).
const localLlmIds = [...iosLocalLlmIds, ...androidLocalLlmIds];

/// Android models whose vision encoder is slow enough that the UI says so up front.
const androidSlowPictureLlmIds = {androidMiniCpmLlmId};

/// Which phone's engines a [LocalModelManager] downloads for.
enum LocalModelTarget {
  ios,
  android;

  /// The chat models this phone offers, the default first.
  List<String> get llmIds => switch (this) {
    ios => iosLocalLlmIds,
    android => androidLocalLlmIds,
  };

  String get defaultLlmId => llmIds.first;
}

const iosDefaultTtsId = 'kokoro-zh-en-v1.1-int8';

const localModelStages = ['llm', 'asr', 'tts'];
const _engines = {
  'llm': ['llama.cpp', 'mlx'],
  'asr': ['sherpa-onnx'],
  'tts': ['sherpa-onnx'],
};
const _suitability = ['recommended', 'experimental', 'unsupported'];
final _id = RegExp(r'^[a-z0-9][a-z0-9.-]{0,63}$');
final _fileName = RegExp(r'^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$');
final _sha256 = RegExp(r'^[0-9a-f]{64}$');
final _extractEntry = RegExp(r'^(?:\*|[A-Za-z0-9][A-Za-z0-9._-]{0,127}/?)$');

enum LocalModelFit { unsupported, supported, recommended }

Never _fail(String message) => throw FormatException('本地模型目录无效：$message');

bool _validSource(Object? value) {
  final uri = value is String ? Uri.tryParse(value) : null;
  return uri != null &&
      uri.scheme == 'https' &&
      uri.host.isNotEmpty &&
      uri.userInfo.isEmpty &&
      uri.query.isEmpty &&
      uri.fragment.isEmpty;
}

class LocalModelRequirement {
  const LocalModelRequirement(this.minRamGB, this.recommendedRamGB);
  final int minRamGB;
  final int recommendedRamGB;

  static LocalModelRequirement? _parse(Object? value) {
    if (value is! Map) return null;
    final min = value['minRamGB'], recommended = value['recommendedRamGB'];
    if (min is! int || recommended is! int || min <= 0 || recommended < min) {
      return null;
    }
    return LocalModelRequirement(min, recommended);
  }
}

class LocalModelFile {
  const LocalModelFile({
    required this.role,
    required this.name,
    required this.bytes,
    required this.sha256,
    required this.sources,
    this.extract,
  });

  final String? role;
  final String name;
  final int bytes;
  final String sha256;
  final List<String> sources;

  /// Archive entries to keep (role `archive` only).
  final List<String>? extract;
}

class LocalModel {
  const LocalModel({
    required this.id,
    required this.stage,
    required this.engine,
    required this.name,
    required this.tier,
    required this.languages,
    required this.licenseName,
    required this.licenseUrl,
    required this.capabilities,
    required this.macos,
    required this.ios,
    required this.runtime,
    required this.files,
    this.kind,
    this.android,
    this.androidImageMaxTokens,
  });

  final String id;
  final String stage;
  final String engine;

  /// The sherpa-onnx model family of a speech entry (`sense-voice`, `kokoro`, ...).
  final String? kind;
  final String name;
  final String tier;
  final List<String> languages;
  final String licenseName;
  final String licenseUrl;
  final Map<String, Object?> capabilities;
  final LocalModelRequirement macos;
  final LocalModelRequirement ios;
  final Map<String, Object?> runtime;
  final List<LocalModelFile> files;

  /// Android's memory gate for an llama.cpp LLM (`requirements.android`); null where Android does
  /// not run it.
  final LocalModelRequirement? android;

  /// The most tokens Android encodes one picture into (`android.imageMaxTokens`); null: the
  /// projector's own limit.
  final int? androidImageMaxTokens;

  int get downloadBytes => files.fold(0, (sum, file) => sum + file.bytes);

  /// iOS runs its LLMs on MLX, so a GGUF vision projector is never downloaded.
  List<LocalModelFile> get iosFiles =>
      List.unmodifiable(files.where((file) => file.role != 'mmproj'));

  int get iosDownloadBytes => iosFiles.fold(0, (sum, file) => sum + file.bytes);

  /// The one check for whether the iOS engines can run this entry: the MLX LLMs
  /// [iosLocalLlmIds] (GGUF entries are desktop models), SenseVoice ASR and Kokoro TTS. Listing,
  /// downloading and inference all use it.
  bool get runsOnIos => switch (stage) {
    'llm' => engine == 'mlx' && iosLocalLlmIds.contains(id),
    'asr' => kind == 'sense-voice',
    'tts' => kind == 'kokoro',
    _ => false,
  };

  /// Whether Android can run this entry: the llama.cpp LLMs [androidLocalLlmIds] that carry an
  /// Android memory gate, and the sherpa-onnx speech models iOS runs (SenseVoice ASR, Kokoro TTS).
  /// Speech entries use the same [ios] memory requirement and [iosFiles] as on iOS.
  bool get runsOnAndroid => switch (stage) {
    'llm' =>
      engine == 'llama.cpp' &&
          android != null &&
          androidLocalLlmIds.contains(id),
    'asr' => kind == 'sense-voice',
    'tts' => kind == 'kokoro',
    _ => false,
  };

  /// What Android downloads: an LLM's [files] (the GGUF weights and vision projector the desktop
  /// runs), a speech entry's [iosFiles].
  List<LocalModelFile> get androidFiles => stage == 'llm' ? files : iosFiles;

  int get androidDownloadBytes =>
      androidFiles.fold(0, (sum, file) => sum + file.bytes);

  /// Device fit on Android: an LLM against [android], a speech entry exactly as [iosFit].
  LocalModelFit androidFit(int ramBytes) {
    final requirement = android;
    if (stage != 'llm' || requirement == null) return iosFit(ramBytes);
    // Android reports total memory less the kernel's reservation, a little under the marketed
    // size in binary gigabytes (an "8 GB" phone reports about 7.3 GiB).
    final ramGB = (ramBytes / (1 << 30)).ceil();
    if (ramGB < requirement.minRamGB) return LocalModelFit.unsupported;
    return ramGB < requirement.recommendedRamGB
        ? LocalModelFit.supported
        : LocalModelFit.recommended;
  }

  /// The files [target]'s engines download and load.
  List<LocalModelFile> filesFor(LocalModelTarget target) => switch (target) {
    LocalModelTarget.ios => iosFiles,
    LocalModelTarget.android => androidFiles,
  };

  int downloadBytesFor(LocalModelTarget target) => switch (target) {
    LocalModelTarget.ios => iosDownloadBytes,
    LocalModelTarget.android => androidDownloadBytes,
  };

  LocalModelFit fitFor(LocalModelTarget target, int ramBytes) =>
      switch (target) {
        LocalModelTarget.ios => iosFit(ramBytes),
        LocalModelTarget.android => androidFit(ramBytes),
      };

  /// The memory [target] needs to run this entry at all.
  int minRamGBFor(LocalModelTarget target) =>
      target == LocalModelTarget.android && stage == 'llm' && android != null
      ? android!.minRamGB
      : ios.minRamGB;

  /// Device fit from physical memory alone, as the desktop `assessModel` does for iOS.
  LocalModelFit iosFit(int ramBytes) {
    // iPhones report physical memory below their marketed size (a "6 GB"
    // phone reports about 5.5 GiB), so compare in nominal decimal gigabytes.
    final ramGB = (ramBytes / 1e9).round();
    if (ramGB < ios.minRamGB) return LocalModelFit.unsupported;
    return ramGB < ios.recommendedRamGB
        ? LocalModelFit.supported
        : LocalModelFit.recommended;
  }
}

class LocalModelCatalog {
  const LocalModelCatalog(this.models);
  final List<LocalModel> models;

  LocalModel? find(String id) {
    for (final model in models) {
      if (model.id == id) return model;
    }
    return null;
  }

  static Future<LocalModelCatalog> load() async =>
      parse(await rootBundle.loadString(localModelCatalogAsset));

  /// Rejects anything the download manager or the engines could not safely act on.
  static LocalModelCatalog parse(String source) {
    final Object? document;
    try {
      document = jsonDecode(source);
    } on FormatException {
      _fail('JSON');
    }
    if (document is! Map ||
        document['schema'] != 'nova.local-models' ||
        document['version'] != 1 ||
        document['models'] is! List) {
      _fail('schema');
    }
    final ids = <String>{};
    return LocalModelCatalog(
      List.unmodifiable([
        for (final model in document['models'] as List) _parseModel(model, ids),
      ]),
    );
  }

  static LocalModel _parseModel(Object? model, Set<String> ids) {
    final id = model is Map ? model['id'] : null;
    if (model is! Map || id is! String || !_id.hasMatch(id) || !ids.add(id)) {
      _fail('id $id');
    }
    final stage = model['stage'], engine = model['engine'];
    if (!localModelStages.contains(stage) ||
        !_engines[stage]!.contains(engine)) {
      _fail('$id stage');
    }
    final name = model['name'], tier = model['tier'];
    if (name is! String || name.isEmpty || tier is! String) _fail('$id name');
    final requirements = model['requirements'];
    final macos = LocalModelRequirement._parse(
      requirements is Map ? requirements['macos'] : null,
    );
    final ios = LocalModelRequirement._parse(
      requirements is Map ? requirements['ios'] : null,
    );
    if (macos == null || ios == null) _fail('$id requirements');
    final license = model['license'];
    if (license is! Map ||
        license['name'] is! String ||
        !_validSource(license['url'])) {
      _fail('$id license');
    }
    final capabilities = model['capabilities'];
    for (final key in ['taskExecution', 'mobileUse']) {
      if (capabilities is Map &&
          capabilities.containsKey(key) &&
          !_suitability.contains(capabilities[key])) {
        _fail('$id $key');
      }
    }
    final files = model['files'];
    if (files is! List || files.isEmpty) _fail('$id files');
    final names = <String>{};
    final parsed = [for (final file in files) _parseFile(id, file, names)];
    if (stage == 'llm' && !parsed.any((file) => file.role == 'model')) {
      _fail('$id model file');
    }
    final languages = model['languages'], runtime = model['runtime'];
    final kind = model['kind'];
    if (kind != null && kind is! String) _fail('$id kind');
    final android = requirements is Map && requirements['android'] != null
        ? (LocalModelRequirement._parse(requirements['android']) ??
              _fail('$id requirements'))
        : null;
    final androidEntry = model['android'];
    if (androidEntry != null && androidEntry is! Map) _fail('$id android');
    final imageMaxTokens = androidEntry is Map
        ? androidEntry['imageMaxTokens']
        : null;
    if (imageMaxTokens != null &&
        (imageMaxTokens is! int ||
            imageMaxTokens < 64 ||
            imageMaxTokens > 4096)) {
      _fail('$id android imageMaxTokens');
    }
    return LocalModel(
      id: id,
      stage: stage as String,
      engine: engine as String,
      kind: kind as String?,
      name: name,
      tier: tier,
      languages: List.unmodifiable(
        languages is List ? languages.whereType<String>() : const <String>[],
      ),
      licenseName: license['name'] as String,
      licenseUrl: license['url'] as String,
      capabilities: Map.unmodifiable(
        capabilities is Map ? capabilities.cast<String, Object?>() : const {},
      ),
      macos: macos,
      ios: ios,
      runtime: Map.unmodifiable(
        runtime is Map ? runtime.cast<String, Object?>() : const {},
      ),
      files: List.unmodifiable(parsed),
      android: android,
      androidImageMaxTokens: imageMaxTokens as int?,
    );
  }

  static LocalModelFile _parseFile(String id, Object? file, Set<String> names) {
    final name = file is Map ? file['name'] : null;
    if (file is! Map ||
        name is! String ||
        !_fileName.hasMatch(name) ||
        !names.add(name)) {
      _fail('$id file name');
    }
    final bytes = file['bytes'],
        sha256 = file['sha256'],
        sources = file['sources'];
    if (bytes is! int ||
        bytes <= 0 ||
        sha256 is! String ||
        !_sha256.hasMatch(sha256)) {
      _fail('$id $name digest');
    }
    if (sources is! List || sources.isEmpty || !sources.every(_validSource)) {
      _fail('$id $name sources');
    }
    final role = file['role'], extract = file['extract'];
    if (role != null && role is! String) _fail('$id $name role');
    if (role == 'archive') {
      if (!name.endsWith('.tar.bz2') ||
          extract is! List ||
          !extract.every(
            (entry) => entry is String && _extractEntry.hasMatch(entry),
          )) {
        _fail('$id $name extract');
      }
    } else if (file.containsKey('extract')) {
      _fail('$id $name extract');
    }
    return LocalModelFile(
      role: role as String?,
      name: name,
      bytes: bytes,
      sha256: sha256,
      sources: List.unmodifiable(sources.cast<String>()),
      extract: extract is List
          ? List.unmodifiable(extract.cast<String>())
          : null,
    );
  }
}
