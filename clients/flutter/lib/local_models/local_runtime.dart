import 'dart:async';
import 'dart:io';
import 'dart:ui' show PlatformDispatcher;

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:nova_local_ai/nova_local_ai.dart';
import 'package:path_provider/path_provider.dart';

import 'local_model_catalog.dart';
import 'local_model_manager.dart';

/// The LLM half of the native engine (see `NovaLocalAi` for the wire contract).
abstract interface class LocalLlmEngine {
  /// [imageMaxTokens] caps the tokens one picture is encoded into and [visionGpu] runs the vision
  /// encoder on the GPU; both are Android-only and never sent on iOS.
  Future<void> load({
    required String directory,
    required int contextTokens,
    int? imageMaxTokens,
    bool visionGpu = false,
  });

  /// Fails with a [PlatformException] carrying the engine's error code; cancelling the
  /// subscription cancels the generation.
  Stream<LocalLlmEvent> generate(
    List<Map<String, Object>> messages, {
    int maxTokens = 1024,
    bool thinking = false,
  });
  Future<void> cancel();
  Future<void> unload();
  Stream<String> get unloaded;
}

/// On-device ASR/TTS, shaped like `LocalSpeech` in nova_local_ai.
abstract interface class LocalSpeechEngine {
  Future<String> transcribe(
    Uint8List pcm16, {
    required int sampleRate,
    required String directory,
    String kind = 'sense-voice',
  });
  Stream<({Uint8List pcm16, int sampleRate})> synthesize(
    String text, {
    required String directory,
    String kind = 'kokoro',
    int? speakerId,
    double speed = 1.0,
  });
  Future<void> unload();
}

/// Android runs MiniCPM-V's vision encoder on the GPU (OpenCL): on the CPU one picture takes
/// minutes. Qwen's encoder is fast on the CPU (and fails on the phone's OpenCL driver).
const androidVisionGpuLlmIds = {androidMiniCpmLlmId};

/// The engine never gets a context outside 2K–4K tokens on iOS.
int localContextTokens(LocalModel model) {
  final value = model.runtime['contextTokens'];
  return (value is int ? value : 4096).clamp(2048, 4096);
}

class _PluginLlm implements LocalLlmEngine {
  NovaLocalAi get _ai => NovaLocalAi.instance;
  @override
  Future<void> load({
    required String directory,
    required int contextTokens,
    int? imageMaxTokens,
    bool visionGpu = false,
  }) => _ai.llmLoad(
    directory: directory,
    contextTokens: contextTokens,
    imageMaxTokens: imageMaxTokens,
    visionGpu: visionGpu,
  );
  @override
  Stream<LocalLlmEvent> generate(
    List<Map<String, Object>> messages, {
    int maxTokens = 1024,
    bool thinking = false,
  }) => _ai.llmGenerate(messages, maxTokens: maxTokens, thinking: thinking);
  @override
  Future<void> cancel() => _ai.llmCancel();
  @override
  Future<void> unload() => _ai.llmUnload();
  @override
  Stream<String> get unloaded => _ai.llmUnloaded;
}

class _PluginSpeech implements LocalSpeechEngine {
  LocalSpeech get _speech => LocalSpeech.instance;
  @override
  Future<String> transcribe(
    Uint8List pcm16, {
    required int sampleRate,
    required String directory,
    String kind = 'sense-voice',
  }) => _speech.transcribe(
    pcm16,
    sampleRate: sampleRate,
    directory: directory,
    kind: kind,
  );
  @override
  Stream<({Uint8List pcm16, int sampleRate})> synthesize(
    String text, {
    required String directory,
    String kind = 'kokoro',
    int? speakerId,
    double speed = 1.0,
  }) => _speech.synthesize(
    text,
    directory: directory,
    kind: kind,
    speakerId: speakerId,
    speed: speed,
  );
  @override
  Future<void> unload() => _speech.unload();
}

const _transportMessages = {
  'cancelled': '下载已暂停',
  'download_failed': '模型下载失败，请检查网络后重试',
  'archive_invalid': '模型压缩包无效',
  'io_error': '无法写入模型文件',
  'invalid_arguments': '本地模型请求无效',
};

LocalModelException _transportFailure(PlatformException error) {
  // A wrong length is a failed download; the manager retries the next source.
  final code = error.code == 'size_mismatch' ? 'download_failed' : error.code;
  return LocalModelException(
    code,
    _transportMessages[code] ?? '本地模型操作失败：${error.message ?? code}',
  );
}

Future<T> _mapped<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on PlatformException catch (error) {
    throw _transportFailure(error);
  } on MissingPluginException {
    throw const LocalModelException('local_model_unavailable', '这台设备不支持本地模型');
  }
}

/// [LocalModelTransport] over the nova_local_ai plugin (iOS and Android).
class NovaLocalAiTransport implements LocalModelTransport {
  NovaLocalAiTransport([NovaLocalAi? ai]) : ai = ai ?? NovaLocalAi.instance;
  final NovaLocalAi ai;

  @override
  Future<void> fetch({
    required String key,
    required Uri url,
    required String partPath,
    required int expectedBytes,
    required void Function(int receivedBytes) onBytes,
    bool allowExpensive = true,
  }) async {
    final progress = ai.downloadProgress
        .where((event) => event.key == key)
        .listen((event) => onBytes(event.receivedBytes), onError: (_) {});
    try {
      await _mapped(
        () => ai.fetch(
          key: key,
          url: url,
          partPath: partPath,
          expectedBytes: expectedBytes,
          allowExpensive: allowExpensive,
        ),
      );
    } finally {
      await progress.cancel();
    }
  }

  @override
  Future<void> cancel(String key) async {
    try {
      await _mapped(() => ai.cancelFetch(key));
    } on LocalModelException catch (error) {
      if (error.code != 'cancelled') rethrow;
    }
  }

  @override
  Future<bool> expensiveNetwork() async =>
      (await _mapped(ai.networkPath)).expensive;

  @override
  Future<int> receivedBytes(String partPath) =>
      _mapped(() => ai.receivedBytes(partPath));
  @override
  Future<String> sha256(String path) => _mapped(() => ai.sha256(path));
  @override
  Future<void> extractTarBz2(
    String archivePath,
    String directory,
    List<String> rules,
  ) => _mapped(() => ai.extractTarBz2(archivePath, directory, rules));
  @override
  Future<int?> freeBytes(String path) => _mapped(() => ai.freeDiskBytes(path));
  @override
  Future<void> excludeFromBackup(String path) =>
      _mapped(() => ai.excludeFromBackup(path));
}

Future<LocalModelManager> _openPlatformManager(
  bool Function(LocalModel model) runsHere,
  LocalModelTarget target,
) async {
  final support = await getApplicationSupportDirectory();
  final catalog = await LocalModelCatalog.load();
  final ai = NovaLocalAi.instance;
  final ram = await _mapped(ai.physicalMemoryBytes);
  return LocalModelManager(
    root: '${support.path}/local-models',
    catalog: catalog,
    transport: NovaLocalAiTransport(ai),
    ramBytes: ram,
    runsHere: runsHere,
    target: target,
    language: () => PlatformDispatcher.instance.locale.languageCode == 'zh'
        ? 'zh-CN'
        : 'en',
  );
}

/// App-side owner of on-device model state: the download manager, which LLM is loaded, and
/// unloading everything when the app leaves the foreground. Low memory frees only the speech
/// models; the engine itself sheds its buffer cache and keeps the LLM, so a reply in progress
/// goes on (see `LlmEngine`). Nothing happens
/// until first use. iOS and Android have offline speech and on-device chat, each with its own
/// models ([target]); elsewhere every entry point reports `local_model_unavailable`.
class LocalRuntime with WidgetsBindingObserver {
  /// [supported] turns on both halves; [speechSupported] and [llmSupported] override it.
  LocalRuntime({
    bool supported = false,
    bool? speechSupported,
    bool? llmSupported,
    this._openManager,
    this._llm,
    this._speech,
    this.target = LocalModelTarget.ios,
  }) : speechSupported = speechSupported ?? supported,
       llmSupported = llmSupported ?? supported;

  /// What each platform runs on device: both halves on iOS and Android.
  static ({bool speech, bool llm}) capabilitiesFor({
    required bool ios,
    required bool android,
  }) => (speech: ios || android, llm: ios || android);

  static LocalRuntime? _instance;
  static LocalRuntime get instance => _instance ??= () {
    final can = capabilitiesFor(
      ios: Platform.isIOS,
      android: Platform.isAndroid,
    );
    return LocalRuntime(
      speechSupported: can.speech,
      llmSupported: can.llm,
      target: Platform.isAndroid
          ? LocalModelTarget.android
          : LocalModelTarget.ios,
    );
  }();

  /// Replaces the shared runtime (tests); null restores the platform default on next use.
  @visibleForTesting
  static set debugInstance(LocalRuntime? value) {
    _instance?.dispose();
    _instance = value;
  }

  /// Offline ASR/TTS (sherpa-onnx) and the model downloads they need.
  final bool speechSupported;

  /// The on-device chat model. Implies [speechSupported] wherever it is true today (iOS, Android).
  final bool llmSupported;

  /// Whose engines run here: which entries [runsHere], which files are downloaded and how a
  /// model is loaded.
  final LocalModelTarget target;

  /// Whether the download manager and the speech or chat models are available at all.
  bool get supported => speechSupported || llmSupported;

  /// Whether this device runs catalog entry [model]. On iOS: every entry iOS runs where the
  /// on-device LLM is supported, otherwise only the speech entries Android runs. On Android: the
  /// entries Android runs, chat models only where the on-device LLM is supported.
  bool runsHere(LocalModel model) => switch (target) {
    LocalModelTarget.ios =>
      llmSupported
          ? model.runsOnIos
          : speechSupported && model.stage != 'llm' && model.runsOnAndroid,
    LocalModelTarget.android =>
      model.runsOnAndroid &&
          (model.stage == 'llm' ? llmSupported : speechSupported),
  };

  /// Null: the platform manager, which lists and downloads only what [runsHere].
  final Future<LocalModelManager> Function()? _openManager;
  LocalLlmEngine? _llm;
  LocalSpeechEngine? _speech;
  LocalLlmEngine get llm => _llm ??= _PluginLlm();
  LocalSpeechEngine get speech => _speech ??= _PluginSpeech();

  Future<LocalModelManager>? _manager;
  bool _observing = false, _disposed = false, _speechUsed = false;
  StreamSubscription<String>? _unloadedEvents;
  String? _loadedLlm;
  int _epoch = 0, _speechEpoch = 0;

  /// Serializes every LLM load and unload: a teardown waits for the load in progress and a load
  /// admitted after a teardown runs after it, so an unload never aborts a newer request's model.
  Future<void> _llmQueue = Future.value();

  /// Directory of the LLM the engine currently holds, if any.
  String? get loadedLlmDirectory => _loadedLlm;

  void _observe() {
    if (_observing || _disposed) return;
    _observing = true;
    WidgetsBinding.instance.addObserver(this);
  }

  /// Null where nothing runs on device ([supported]) or when the catalog/plugin cannot be opened.
  Future<LocalModelManager?> manager() async {
    if (!supported || _disposed) return null;
    _observe();
    try {
      return await (_manager ??=
          _openManager?.call() ?? _openPlatformManager(runsHere, target));
    } catch (_) {
      _manager = null;
      return null;
    }
  }

  /// Whether [id] is installed and [runsHere]. An earlier version of it
  /// ([LocalModelManager.outdated]) still counts: it keeps working until its update replaces it.
  Future<bool> installed(String id) async {
    try {
      final manager = await this.manager();
      return manager != null &&
          runsHere(manager.model(id)) &&
          manager.runnable(id);
    } catch (_) {
      return false;
    }
  }

  /// The installed directory of [id] if it is a catalog model of [stage] that [runsHere].
  Future<({LocalModel model, String directory})> installedModel(
    String id,
    String stage,
  ) async {
    final manager = await this.manager();
    if (manager == null) {
      throw const LocalModelException('local_model_unavailable', '这台设备不支持本地模型');
    }
    final model = manager.catalog.find(id);
    if (model != null && model.stage == stage && !runsHere(model)) {
      throw const LocalModelException(
        'local_model_unsupported',
        '这个模型不能在这台设备上运行',
      );
    }
    if (model == null || model.stage != stage || !manager.runnable(id)) {
      throw const LocalModelException('local_model_missing', '本地模型尚未下载');
    }
    return (model: model, directory: manager.modelDirectory(id));
  }

  /// Whether the app is out of the foreground, where the chat model never runs.
  bool get inBackground => _background;

  final _foregrounded = StreamController<void>.broadcast();
  bool _leftForeground = false;

  /// Fires each time the app comes back to the foreground after leaving it, once the chat model
  /// may run again (a call answers what it was asked meanwhile).
  Stream<void> get foregrounded {
    _observe();
    return _foregrounded.stream;
  }

  String? _warm;
  int _warmSerial = 0;

  /// Keeps the chat model [id] loaded ahead of the first turn while a conversation on it is on
  /// screen: loaded now if the engine holds nothing, and again each time the app returns to the
  /// foreground (which unloads it). Never replaces another model, such as one a call is using.
  /// The returned release only stops this; the weights go with the usual lifecycle.
  void Function() keepWarm(String id) {
    final serial = ++_warmSerial;
    _warm = id;
    _observe();
    _warmUp();
    return () {
      if (serial == _warmSerial) _warm = null;
    };
  }

  void _warmUp() {
    final id = _warm;
    if (id == null || _disposed || _background || _loadedLlm != null) return;
    unawaited(ensureLlm(id).then((_) {}, onError: (Object _) {}));
  }

  bool get _background => switch (WidgetsBinding.instance.lifecycleState) {
    AppLifecycleState.paused ||
    AppLifecycleState.hidden ||
    AppLifecycleState.detached => true,
    _ => false,
  };

  /// Read before the first await of any on-device request and handed to [ensureCurrent].
  int get epoch => _epoch;

  /// Throws unless the app is in the foreground and nothing was unloaded since [epoch] was read:
  /// `local_model_background` in the background, otherwise `cancelled`. Called immediately before
  /// every engine call (load, generate, transcribe, synthesize), so a request that lost a race
  /// with [unloadAll] never starts the engine.
  void ensureCurrent(int epoch) => _ensure(epoch, _epoch);

  /// [epoch] for speech requests: it also moves when low memory frees only the speech models.
  int get speechEpoch => _speechEpoch;

  /// [ensureCurrent] for a request that read [speechEpoch].
  void ensureSpeechCurrent(int epoch) =>
      _ensure(epoch, _speechEpoch, speech: true);

  /// Calls that keep running behind Picture in Picture. Speech runs on the CPU, which iOS
  /// allows with background audio, so while one is held recognition and reading aloud go on
  /// in the background; the chat model still runs only in the foreground (no GPU there).
  int _backgroundSpeechHolds = 0;

  /// Keeps on-device speech usable in the background until the returned release runs.
  void Function() holdSpeechInBackground() {
    _backgroundSpeechHolds++;
    var released = false;
    return () {
      if (released) return;
      released = true;
      _backgroundSpeechHolds--;
      // Left behind in the background: free what the call kept loaded.
      if (_backgroundSpeechHolds == 0 && _background) {
        _speechEpoch++;
        if (_speechUsed) {
          _speechUsed = false;
          unawaited(speech.unload().catchError((_) {}));
        }
      }
    };
  }

  void _ensure(int read, int current, {bool speech = false}) {
    if (_background && !(speech && _backgroundSpeechHolds > 0)) {
      throw const LocalModelException('local_model_background', '本地模型只在前台运行');
    }
    if (read != current) {
      throw const LocalModelException('cancelled', '本地模型已卸载');
    }
  }

  /// Loads the installed LLM [id] unless it is already loaded; returns its context size.
  /// [epoch] defaults to the current one; pass the value read when the request began.
  /// [onLoading] runs once if the weights are not in memory when this is called (or a teardown
  /// takes them before this request's turn), never for a model that is already loaded.
  /// Throws [LocalModelException] with `local_model_*` codes or the engine's own code.
  Future<int> ensureLlm(
    String id, {
    int? epoch,
    void Function()? onLoading,
  }) async {
    final started = epoch ?? _epoch;
    ensureCurrent(started);
    final (:model, :directory) = await installedModel(id, 'llm');
    final contextTokens = localContextTokens(model);
    ensureCurrent(started);
    // Waking is said as soon as the model is known not to be in memory, also while this request
    // waits behind a load or teardown already in progress.
    var waking = false;
    void wake() {
      if (waking) return;
      waking = true;
      onLoading?.call();
    }

    if (_loadedLlm != directory) wake();
    final result = _llmQueue.then((_) async {
      // A request queued behind a load that outlived the foreground must not load now.
      ensureCurrent(started);
      if (_loadedLlm == directory) return;
      _unloadedEvents ??= llm.unloaded.listen(
        (_) => _loadedLlm = null,
        onError: (_) {},
      );
      // A load replaces whatever the engine held, and a failed or superseded one (`cancelled`)
      // may leave nothing: nothing counts as loaded until this load succeeds.
      _loadedLlm = null;
      wake();
      final android = target == LocalModelTarget.android;
      await _engine(
        () => android
            ? llm.load(
                directory: directory,
                contextTokens: contextTokens,
                imageMaxTokens: model.androidImageMaxTokens,
                visionGpu: androidVisionGpuLlmIds.contains(model.id),
              )
            : llm.load(directory: directory, contextTokens: contextTokens),
      );
      try {
        ensureCurrent(started);
      } catch (_) {
        // Backgrounded while loading: the model must not stay resident.
        await _engine(llm.unload).catchError((_) {});
        rethrow;
      }
      _loadedLlm = directory;
    });
    _llmQueue = result.catchError((_) {});
    await result;
    return contextTokens;
  }

  /// Completes when the background request in progress, if any, has left the engine.
  Future<void>? _backgroundRequest;

  /// Starts a generation on the LLM [ensureLlm] loaded for the request that read [epoch]. The
  /// user's turn takes the engine from a [generateBackground] request in progress, which ends
  /// with `cancelled` and is repeated by its caller later.
  Stream<LocalLlmEvent> generate(
    int epoch,
    List<Map<String, Object>> messages, {
    int maxTokens = 1024,
    bool thinking = false,
  }) {
    ensureCurrent(epoch);
    final background = _backgroundRequest;
    if (background == null) {
      return llm.generate(messages, maxTokens: maxTokens, thinking: thinking);
    }
    return () async* {
      await _engine(llm.cancel).catchError((_) {});
      await background;
      ensureCurrent(epoch);
      yield* llm.generate(messages, maxTokens: maxTokens, thinking: thinking);
    }();
  }

  /// One whole request of background work (noticing what to remember) on the LLM already in
  /// memory, answered as its full text. Throws [LocalModelException]: `busy` while another
  /// background request runs, `cancelled` when the user's turn took the engine, otherwise the
  /// engine's own code. The engine keeps one conversation cache, so the next chat turn after a
  /// background request re-reads its history once.
  Future<String> generateBackground(
    int epoch,
    List<Map<String, String>> messages, {
    int maxTokens = 96,
    String? requireDirectory,
    bool Function()? stillWanted,
  }) async {
    // Everything up to the claim is synchronous: a user turn cannot slip
    // between the checks and the claim.
    ensureCurrent(epoch);
    if (_backgroundRequest != null) {
      throw const LocalModelException('busy', '本地模型正在使用');
    }
    if (requireDirectory != null && _loadedLlm != requireDirectory) {
      throw const LocalModelException('not_loaded', '本地模型未加载');
    }
    if (stillWanted != null && !stillWanted()) {
      throw const LocalModelException('busy', '本地模型正在使用');
    }
    final done = Completer<void>();
    _backgroundRequest = done.future;
    try {
      final text = StringBuffer();
      await for (final event in llm.generate(messages, maxTokens: maxTokens)) {
        if (event is LocalLlmText) text.write(event.text);
      }
      return '$text';
    } on PlatformException catch (error) {
      throw LocalModelException(error.code, error.message ?? error.code);
    } finally {
      _backgroundRequest = null;
      done.complete();
    }
  }

  /// Ends the [generateBackground] request in progress, if any, with
  /// `cancelled`. A foreground turn is never cancelled: with no background
  /// request this does nothing.
  void cancelBackground() {
    if (_backgroundRequest != null) {
      unawaited(_engine(llm.cancel).catchError((_) {}));
    }
  }

  /// The engine reported it holds no model; the next turn loads it again.
  void forgetLlm() => _loadedLlm = null;

  /// Marks the speech engine as holding models, so it is freed with the LLM.
  void speechUsed() {
    _speechUsed = true;
    _observe();
  }

  /// Frees every loaded model; generations in flight end with `cancelled`. Requests that began
  /// before this call fail; the LLM teardown is queued with loads, so a load in progress ends
  /// with nothing loaded, and a request that begins afterwards loads only once the teardown is done.
  Future<void> unloadAll() async {
    _epoch++;
    _speechEpoch++;
    final freeSpeech = _speechUsed;
    _speechUsed = false;
    final teardown = _llmQueue.then((_) async {
      // A load that was in progress has already undone itself (its epoch is stale).
      if (_loadedLlm == null) return;
      _loadedLlm = null;
      await _engine(llm.cancel).catchError((_) {});
      await _engine(llm.unload).catchError((_) {});
    });
    _llmQueue = teardown;
    if (freeSpeech) await speech.unload().catchError((_) {});
    await teardown;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      _leftForeground = true;
      unawaited(_backgroundSpeechHolds > 0 ? _unloadLlm() : unloadAll());
    } else if (state == AppLifecycleState.resumed && _leftForeground) {
      _leftForeground = false;
      // A call held through Picture in Picture loads its own model for what it was asked.
      if (_backgroundSpeechHolds == 0) _warmUp();
      _foregrounded.add(null);
    }
  }

  /// [unloadAll] for the chat model only: a call held in the background keeps its speech.
  Future<void> _unloadLlm() {
    _epoch++;
    final teardown = _llmQueue.then((_) async {
      if (_loadedLlm == null) return;
      _loadedLlm = null;
      await _engine(llm.cancel).catchError((_) {});
      await _engine(llm.unload).catchError((_) {});
    });
    _llmQueue = teardown;
    return teardown;
  }

  /// Never tears down the LLM: that would end the reply being written with `cancelled`, the
  /// "stopped" message nobody asked for. The engine frees MLX's buffer cache on the same warning.
  @override
  void didHaveMemoryPressure() {
    // Speech requests that began before this see `cancelled`, as after [unloadAll].
    _speechEpoch++;
    if (!_speechUsed) return;
    _speechUsed = false;
    unawaited(speech.unload().catchError((_) {}));
  }

  void dispose() {
    if (_disposed) return;
    _disposed = true;
    if (_observing) WidgetsBinding.instance.removeObserver(this);
    unawaited(_foregrounded.close());
    unawaited(_unloadedEvents?.cancel());
  }
}

Future<T> _engine<T>(Future<T> Function() action) async {
  try {
    return await action();
  } on PlatformException catch (error) {
    // The engine refuses to run while the app is not in the foreground.
    if (error.code == 'background') {
      throw const LocalModelException('local_model_background', '本地模型只在前台运行');
    }
    throw LocalModelException(error.code, error.message ?? error.code);
  } on MissingPluginException {
    throw const LocalModelException('engine_unavailable', '本地推理引擎不可用');
  }
}
