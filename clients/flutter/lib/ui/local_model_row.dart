import 'dart:async';

import 'package:flutter/foundation.dart' show setEquals;
import 'package:flutter/material.dart';
import 'package:flutter/semantics.dart' show CustomSemanticsAction;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../local_models/local_model_catalog.dart';
import '../local_models/local_model_manager.dart';
import '../local_models/local_model_selections.dart';
import 'components.dart';
import 'theme.dart';
import 'nova_notice.dart';

/// A download size in the reader's units: "1.74 GB", "313 MB".
String localModelSize(int bytes) => bytes >= 1000000000
    ? '${(bytes / 1000000000).toStringAsFixed(2)} GB'
    : bytes > 0 && bytes < 500000
    ? '<1 MB'
    : '${(bytes / 1000000).round()} MB';

/// The chat models a phone with [manager]'s memory can run; the default alone
/// when it can run none, so one row says why.
List<String> localChatModelRows(LocalModelManager manager) {
  final fitting = [
    for (final id in manager.target.llmIds)
      if (manager.catalog.find(id) case final model?
          when manager.fit(model) != LocalModelFit.unsupported)
        id,
  ];
  return fitting.isEmpty ? [manager.target.defaultLlmId] : fitting;
}

/// Each phone's default model keeps the plain `chat` keys.
String _chatKey(String id) =>
    id == iosLocalLlmId || id == androidLocalLlmId ? 'chat' : 'chat.$id';

/// What a chat model's row says beside its size: Android's slow picture
/// readers say so before they are downloaded.
String localChatModelSummary(
  LocalModelManager manager,
  LocalModel model, {
  String language = 'zh',
}) {
  final size = localModelSize(manager.downloadBytes(model));
  return manager.target == LocalModelTarget.android &&
          androidSlowPictureLlmIds.contains(model.id)
      ? '$size · ${language == 'zh' ? '看图较慢' : 'Slow with pictures'}'
      : size;
}

/// The disk-full message the manager last reported per model; it carries the
/// space still needed, which the status alone does not.
final _lastErrors = <String, String>{};

/// One on-device download (a model, or the ASR + TTS pair shown as the offline
/// voice pack) as a row: its real state from [manager], live, and the one
/// action that applies. Downloads, pauses and deletions run in the manager, so
/// leaving the page never stops one halfway.
class LocalModelRow extends StatefulWidget {
  const LocalModelRow._({
    super.key,
    required this.manager,
    required this.ids,
    required this.voicePack,
    required this.language,
    this.selections,
    this.canDelete,
    this.note,
    this.inUse = false,
    this.onUse,
    this.onWant,
  });

  /// SenseVoice and Kokoro, downloaded and removed together.
  factory LocalModelRow.voicePack(
    LocalModelManager manager, {
    Key? key,
    String language = 'zh',
    LocalModelSelections? selections,
    bool Function()? canDelete,
  }) => LocalModelRow._(
    key: key ?? const ValueKey('localModels.voicePack'),
    manager: manager,
    ids: const [iosDefaultAsrId, iosDefaultTtsId],
    voicePack: true,
    language: language,
    selections: selections,
    canDelete: canDelete,
  );

  /// One of the on-device chat models ([LocalModelTarget.llmIds]).
  factory LocalModelRow.chat(
    LocalModelManager manager, {
    Key? key,
    String id = iosLocalLlmId,
    String language = 'zh',
    LocalModelSelections? selections,
    bool Function()? canDelete,
    String? note,
    bool inUse = false,
    VoidCallback? onUse,
    VoidCallback? onWant,
  }) => LocalModelRow._(
    key: key ?? ValueKey('localModels.${_chatKey(id)}'),
    manager: manager,
    ids: [id],
    voicePack: false,
    language: language,
    selections: selections,
    canDelete: canDelete,
    note: note,
    inUse: inUse,
    onUse: onUse,
    onWant: onWant,
  );

  final LocalModelManager manager;
  final List<String> ids;
  final bool voicePack;
  final String language;

  /// The saved choices that may point at these models. An installed row
  /// offers deletion only with it: deleting must undo those choices first and
  /// say so beforehand.
  final LocalModelSelections? selections;

  /// False while a chat turn or a call may be using the engines: deleting
  /// would unload them mid-answer.
  final bool Function()? canDelete;

  /// Said after the size: 「推荐 · 回答更好」.
  final String? note;

  /// The conversation runs on this model: 「使用中 ✓」, and it cannot be
  /// deleted until another one is chosen.
  final bool inUse;

  /// Chooses this model. With it an installed row is picked by a tap and
  /// deleted by a swipe, and a row not yet downloaded downloads on a tap.
  final VoidCallback? onUse;

  /// A tap started this model's download: the page picks it once installed,
  /// unless another one is chosen meanwhile.
  final VoidCallback? onWant;

  @override
  State<LocalModelRow> createState() => _LocalModelRowState();
}

class _LocalModelRowState extends State<LocalModelRow> {
  final _status = <String, LocalModelStatus>{};

  /// Refusals that come back from [LocalModelManager.download] without an
  /// event (the model is being deleted, for one).
  final _refused = <String, String>{};

  /// Per model, so a status read that finishes after a newer one (or after
  /// progress) never puts an older state back.
  final _reads = <String, int>{};
  StreamSubscription<LocalModelEvent>? _events;
  var _deleting = false, _asking = false, _deleteFailed = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  LocalModelManager get _manager => widget.manager;
  List<LocalModel> get _models => [
    for (final id in widget.ids) _manager.model(id),
  ];
  int get _total =>
      _models.fold(0, (sum, model) => sum + _manager.downloadBytes(model));
  bool _installedNow(String id) =>
      _status[id]?.state == LocalModelState.installed;

  bool _outdatedNow(String id) {
    try {
      return _manager.outdated(id);
    } catch (_) {
      return false;
    }
  }

  int get _received => widget.ids.fold(
    0,
    (sum, id) =>
        sum +
        (_status[id]?.receivedBytes ?? 0).clamp(
          0,
          _manager.downloadBytes(_manager.model(id)),
        ),
  );

  @override
  void initState() {
    super.initState();
    _events = _manager.events.listen(_onEvent);
    for (final id in widget.ids) {
      unawaited(_refresh(id));
    }
    _watchPack();
  }

  /// Between two models of a pack no model event arrives; the pack's end is
  /// what settles the row.
  void _watchPack() {
    final running = _manager.runningPack(widget.ids);
    if (running == null) return;
    unawaited(
      running.then((_) {
        if (!mounted) return;
        setState(() {});
        for (final id in widget.ids) {
          unawaited(_refresh(id));
        }
      }),
    );
  }

  @override
  void dispose() {
    unawaited(_events?.cancel());
    super.dispose();
  }

  int _nextRead(String id) => _reads[id] = (_reads[id] ?? 0) + 1;

  Future<void> _refresh(String id) async {
    final read = _nextRead(id);
    try {
      final status = await _manager.status(id);
      if (mounted && _reads[id] == read) setState(() => _status[id] = status);
    } catch (_) {
      // The row keeps what it showed; the next event asks again.
    }
  }

  void _onEvent(LocalModelEvent event) {
    if (!widget.ids.contains(event.id) || !mounted) return;
    switch (event) {
      case LocalModelProgressEvent(:final receivedBytes, :final totalBytes):
        _nextRead(event.id);
        setState(
          () => _status[event.id] = LocalModelStatus(
            event.id,
            LocalModelState.downloading,
            receivedBytes,
            totalBytes,
          ),
        );
      case LocalModelStateEvent(:final state, :final error):
        if (state == LocalModelState.error && error != null) {
          _lastErrors[event.id] = error;
        }
        unawaited(_refresh(event.id));
    }
  }

  /// Download, Resume and Retry. On an expensive network (cellular, a
  /// personal hotspot) it asks first; on Wi-Fi it just starts. Only an explicit
  /// "use cellular" lets the download spend mobile data: otherwise the system
  /// holds it until Wi-Fi, also if the phone leaves Wi-Fi midway.
  Future<void> _download() async {
    if (_checkingNetwork) return;
    _checkingNetwork = true;
    final bool expensive;
    try {
      expensive = await _manager.onExpensiveNetwork();
    } finally {
      _checkingNetwork = false;
    }
    if (!mounted) return;
    var allowExpensive = false;
    if (expensive) {
      final choice = await _askAboutCellular();
      if (choice == null || !mounted) return;
      allowExpensive = choice == 'cellular';
    }
    await _start(
      allowExpensive: allowExpensive,
      waitingForWifi: expensive && !allowExpensive,
    );
  }

  bool _checkingNetwork = false;

  Future<String?> _askAboutCellular() {
    final name = widget.voicePack
        ? t('离线语音', 'Offline voice')
        : _models.single.name;
    final size = localModelSize(_total);
    return showModalBottomSheet<String>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (context) => SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: Column(
            key: const ValueKey('localModels.cellularSheet'),
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 4),
                child: Text(
                  t('现在用的是蜂窝网络', "You're on cellular data"),
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 20,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(4, 8, 4, 16),
                child: Text(
                  t(
                    '$name${widget.voicePack ? '' : ' '}约 $size，用流量下载会用掉这么多。可以等连上 Wi-Fi 再自动下载。',
                    '$name is about $size, and downloading it now uses that much data. It can download by itself once you are on Wi-Fi.',
                  ),
                  style: TextStyle(
                    color: Nova.secondary,
                    fontSize: 15,
                    height: 1.5,
                  ),
                ),
              ),
              FilledButton(
                key: const ValueKey('localModels.cellular.wait'),
                onPressed: () => Navigator.pop(context, 'wifi'),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(48),
                  shape: const StadiumBorder(),
                ),
                child: Text(t('连上 Wi-Fi 再下', 'Wait for Wi-Fi')),
              ),
              const SizedBox(height: 8),
              FilledButton(
                key: const ValueKey('localModels.cellular.use'),
                onPressed: () => Navigator.pop(context, 'cellular'),
                style: FilledButton.styleFrom(
                  backgroundColor: Nova.inset,
                  foregroundColor: Nova.text,
                  minimumSize: const Size.fromHeight(48),
                  shape: const StadiumBorder(),
                ),
                child: Text(t('用流量下载', 'Download with cellular')),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Starts (or joins) the manager's pack download; the row only shows it.
  Future<void> _start({
    required bool allowExpensive,
    bool waitingForWifi = false,
  }) async {
    setState(_refused.clear);
    final pack = _manager.downloadPack(
      widget.ids,
      allowExpensive: allowExpensive,
      waitingForWifi: waitingForWifi,
    );
    _watchPack();
    final failure = await pack;
    if (!mounted) return;
    if (failure == null) {
      // A pack started again under another policy ends after the one watched.
      setState(() {});
      for (final id in widget.ids) {
        unawaited(_refresh(id));
      }
      return;
    }
    // Most failures arrive as events; a refusal before starting does not.
    final status = _status[failure.id];
    if (status == null || status.state != LocalModelState.error) {
      setState(() => _refused[failure.id] = failure.error.code);
    }
  }

  void _pause() {
    unawaited(_manager.pausePack(widget.ids));
    setState(() {});
  }

  /// What deleting does for this person, in their terms. Without an
  /// installed member only the unfinished download goes ([partialOnly]).
  String _deleteConsequence(
    LocalModelUsage? usage, {
    required bool partialOnly,
  }) {
    if (partialOnly) {
      return t(
        '删除已下载的部分，以后要用再重新下载。',
        'Delete the part already downloaded; download it again to use it.',
      );
    }
    final uses = usage?.uses ?? const <LocalModelUse>{};
    if (uses.contains(LocalModelUse.conversation) &&
        uses.contains(LocalModelUse.calls)) {
      return t(
        '对话和离线通话都在用这个模型。删除后两边都要重新选择模型。',
        'Chat and offline calls both use this model. After deleting, choose a model for each again.',
      );
    }
    if (uses.contains(LocalModelUse.conversation)) {
      return t(
        '对话正在用这个模型。删除后对话会停用本地模型，需要重新选择模型。',
        'Conversations use this model now. Deleting it turns off on-device chat; you will need to choose a model again.',
      );
    }
    if (uses.contains(LocalModelUse.calls)) {
      return t(
        '离线通话正在用它来回答。删除后通话要先在语音服务里选好语音对话模型。',
        'Offline calls answer with it now. After deleting, choose a voice model in Voice services before calling.',
      );
    }
    final dictation = uses.contains(LocalModelUse.dictation);
    final readAloud = uses.contains(LocalModelUse.readAloud);
    if (dictation || readAloud) {
      final zh = dictation && readAloud
          ? '听写和朗读'
          : dictation
          ? '听写'
          : '朗读';
      final en = dictation && readAloud
          ? 'Dictation and read-aloud use'
          : dictation
          ? 'Dictation uses'
          : 'Read-aloud uses';
      return usage!.cloudVoiceReady
          ? t(
              '$zh正在用它。删除后$zh改用云端语音（Gemini）。',
              '$en it now. After deleting, cloud voice (Gemini) takes over.',
            )
          : t(
              '$zh正在用它。删除后要先在语音服务里配好云端语音，才能再用$zh。',
              '$en it now. After deleting, set up a cloud voice service in Voice services to use it again.',
            );
    }
    return t('删除后需要重新下载才能再用。', 'You will need to download it again to use it.');
  }

  /// False, with the reason shown, while the engines may be in use.
  bool _mayDelete() {
    if (widget.canDelete?.call() != false) return true;
    NovaFloatingNotice.show(
      context,
      title: t(
        '先结束当前的对话或通话，再删除。',
        'Finish the chat or call first, then delete.',
      ),
      tone: NovaNoticeTone.warning,
    );
    return false;
  }

  Future<void> _confirmDelete() async {
    final selections = widget.selections;
    if (selections == null || _asking || _deleting) return;
    final manager = _manager, ids = widget.ids;
    // Decided once, so the sheet and the deletion agree even if a state event
    // lands while the sheet is being prepared. An unfinished download (an
    // update paused over an earlier version still in use, for one) deletes
    // only its own part: no choice is undone and no engine unloaded. So does
    // a pack with any member updating over an earlier copy: the row offers
    // that update, and the members in use stay.
    Set<String> installedNow() => {...ids.where(_installedNow)};
    final installed = installedNow();
    final partialOnly = installed.isEmpty || ids.any(_outdatedNow);
    if (!partialOnly && !_mayDelete()) return;
    setState(() {
      _asking = true;
      _deleteFailed = false;
    });
    // Asked before the sheet opens, so it says what will really happen.
    LocalModelUsage? usage;
    int? freed;
    if (!partialOnly) {
      try {
        usage = await selections.usage(ids).timeout(const Duration(seconds: 3));
      } catch (_) {}
      try {
        final sizes = await Future.wait([
          for (final id in ids) manager.installedBytes(id),
        ]).timeout(const Duration(seconds: 3));
        if (sizes.every((size) => size != null)) {
          freed = sizes.fold<int>(0, (sum, size) => sum + size!);
        }
      } catch (_) {}
    }
    if (!mounted) return;
    setState(() => _asking = false);
    // A member installed, or no longer installed, while the sheet was being
    // prepared: what it would say is stale, so nothing is offered.
    if (!setEquals(installed, installedNow())) return;
    final choice = await showNovaActions(
      context,
      language: widget.language,
      title: _deleteConsequence(usage, partialOnly: partialOnly),
      actions: [
        (
          value: 'delete',
          label: freed == null
              ? t('删除', 'Delete')
              : t(
                  '删除，释放 ${localModelSize(freed)}',
                  'Delete and free ${localModelSize(freed)}',
                ),
          destructive: true,
        ),
      ],
    );
    if (choice != 'delete' || !mounted) return;
    if (!setEquals(installed, installedNow())) return;
    // A chat or call may have started while the sheet was up.
    if (!partialOnly && !_mayDelete()) return;
    setState(() => _deleting = true);
    final deleted = await _delete(
      manager,
      selections,
      ids,
      partialOnly: partialOnly,
    );
    if (!mounted) return;
    setState(() {
      _deleting = false;
      _deleteFailed = !deleted;
      // A refusal kept from before must not outlive what it was about.
      if (deleted) ids.forEach(_refused.remove);
    });
    for (final id in ids) {
      unawaited(_refresh(id));
    }
  }

  /// Self-contained, so it finishes even if the page closes meanwhile: the
  /// choices that use these models are undone and the engines freed before
  /// any file goes. Nothing is deleted if the choices cannot be undone. With
  /// [partialOnly] nothing that runs is touched, so nothing is undone.
  static Future<bool> _delete(
    LocalModelManager manager,
    LocalModelSelections selections,
    List<String> ids, {
    required bool partialOnly,
  }) async {
    try {
      if (!partialOnly) await selections.release(ids);
      await manager.removePack(ids, partialOnly: partialOnly);
      return true;
    } catch (_) {
      return false;
    }
  }

  ({String text, bool interrupted})? _failure(String id) {
    final code = _refused[id] ?? _status[id]?.error;
    if (code == null) return null;
    final kept = _status[id]?.receivedBytes ?? 0;
    final needed = RegExp(
      r'([0-9]+) GB',
    ).firstMatch(_lastErrors[id] ?? '')?.group(1);
    return switch (code) {
      'download_failed' when kept > 0 => (
        text: t(
          '网络断了，已保留 ${localModelSize(_received)}',
          'Connection lost. ${localModelSize(_received)} kept',
        ),
        interrupted: true,
      ),
      'download_failed' => (
        text: t(
          '下载没成功，检查网络后重试',
          'Download failed. Check your connection and retry.',
        ),
        interrupted: false,
      ),
      'insufficient_space' => (
        text: needed == null
            ? t(
                '手机空间不够，清理一些空间后重试',
                'Not enough storage. Free up some space and retry.',
              )
            : t(
                '手机空间不够，还需要约 $needed GB',
                'Not enough storage. About $needed GB more is needed.',
              ),
        interrupted: false,
      ),
      'checksum_mismatch' => (
        text: t(
          '下载的文件没通过校验，已删掉，重试会重新下载',
          'The download failed verification and was removed. Retry to download it again.',
        ),
        interrupted: false,
      ),
      'archive_invalid' => (
        text: t(
          '模型文件包解不开，请重试',
          'The model package could not be unpacked. Retry.',
        ),
        interrupted: false,
      ),
      'io_error' => (
        text: t('没能写进手机存储，请重试', 'Could not write to storage. Retry.'),
        interrupted: false,
      ),
      'busy' => (
        text: t(
          '正在删除旧文件，稍后再试',
          'Old files are still being removed. Try again shortly.',
        ),
        interrupted: false,
      ),
      _ => (
        text: t('下载没成功，请重试', 'Download failed. Retry.'),
        interrupted: false,
      ),
    };
  }

  Widget _pill(
    String label,
    VoidCallback onPressed, {
    required Key key,
    bool quiet = false,
  }) => FilledButton(
    key: key,
    onPressed: onPressed,
    style: FilledButton.styleFrom(
      backgroundColor: quiet ? Nova.inset : Nova.wash,
      foregroundColor: quiet ? Nova.text : Nova.accentInk,
      minimumSize: const Size(64, 36),
      padding: const EdgeInsets.symmetric(horizontal: 16),
      shape: const StadiumBorder(),
      textStyle: TextStyle(
        fontSize: 15,
        fontWeight: quiet ? FontWeight.w500 : FontWeight.w600,
      ),
    ),
    child: MediaQuery.withClampedTextScaling(
      maxScaleFactor: 1.3,
      child: Text(label, maxLines: 1, softWrap: false),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final title = widget.voicePack
        ? t('离线语音', 'Offline voice')
        : _models.single.name;
    final icon = widget.voicePack ? LucideIcons.mic : LucideIcons.cpu;
    final size = localModelSize(_total);
    final summary = widget.voicePack
        ? t(
            '没网也能语音输入和朗读 · $size',
            'Voice input and read-aloud without a network · $size',
          )
        : [
            localChatModelSummary(
              _manager,
              _models.single,
              language: widget.language,
            ),
            ?widget.note,
          ].join(' · ');
    final key = widget.voicePack ? 'voicePack' : _chatKey(widget.ids.single);

    final unsupported = _models.where(
      (model) => _manager.fit(model) == LocalModelFit.unsupported,
    );
    if (unsupported.isNotEmpty) {
      final gb = unsupported
          .map((model) => model.minRamGBFor(_manager.target))
          .reduce((a, b) => a > b ? a : b);
      return _frame(
        key: ValueKey('localModels.$key.unsupported'),
        icon: icon,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              t('这台手机内存不够', 'Not enough memory on this phone'),
              style: _titleStyle.copyWith(color: Nova.tertiary),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 3),
              child: Text(
                widget.voicePack
                    ? t(
                        '离线语音需要 $gb GB 内存',
                        'Offline voice needs $gb GB of memory',
                      )
                    : t(
                        '本地对话需要 $gb GB 内存，离线语音仍可用',
                        'On-device chat needs $gb GB of memory; offline voice still works',
                      ),
                style: _captionStyle,
              ),
            ),
          ],
        ),
      );
    }

    if (widget.ids.any((id) => !_status.containsKey(id))) {
      return NovaTile(
        surface: Nova.sheetCell,
        leading: NovaIconTile(icon),
        title: title,
        subtitle: Text(summary),
      );
    }

    final states = {for (final id in widget.ids) _status[id]!.state};
    final failed = widget.ids
        .map(_failure)
        .whereType<({String text, bool interrupted})>()
        .firstOrNull;

    if (_deleting) {
      return NovaTile(
        surface: Nova.sheetCell,
        leading: NovaIconTile(icon),
        title: title,
        subtitle: Text(t('正在删除…', 'Deleting…')),
      );
    }

    final running = _manager.runningPack(widget.ids) != null;
    if (running && failed == null && _manager.packWaitingForWifi(widget.ids)) {
      return NovaTile(
        key: ValueKey('localModels.$key.waiting'),
        surface: Nova.sheetCell,
        leading: NovaIconTile(icon),
        title: title,
        subtitle: Text(
          widget.voicePack
              ? t('等连上 Wi-Fi 自动开始 · 约 $size', 'Starts on Wi-Fi · about $size')
              : t('等连上 Wi-Fi 自动开始 · $size', 'Starts on Wi-Fi · $size'),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            _pill(
              t('用流量', 'Use cellular'),
              () => unawaited(_start(allowExpensive: true)),
              key: ValueKey('localModels.$key.useCellular'),
              quiet: true,
            ),
            // Changed their mind before Wi-Fi: the queued download can be
            // called off, and stays off when Wi-Fi comes.
            if (_manager.packPausable(widget.ids)) ...[
              const SizedBox(width: 8),
              _pill(
                t('暂停', 'Pause'),
                _pause,
                key: ValueKey('localModels.$key.pause'),
                quiet: true,
              ),
            ],
          ],
        ),
      );
    }
    if (states.contains(LocalModelState.downloading) ||
        (running && failed == null)) {
      final received = _received, total = _total;
      final phase = widget.ids
          .map(_manager.phase)
          .whereType<LocalModelPhase>()
          .firstOrNull;
      final pausable = _manager.packPausable(widget.ids);
      final caption = switch (phase) {
        LocalModelPhase.verifying => t('正在校验…', 'Verifying…'),
        LocalModelPhase.committing => t('正在安装…', 'Installing…'),
        _ => summary,
      };
      return _frame(
        icon: icon,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(title, style: _titleStyle),
                      Padding(
                        padding: const EdgeInsets.only(top: 3),
                        child: Text(caption, style: _captionStyle),
                      ),
                    ],
                  ),
                ),
                if (pausable) ...[
                  const SizedBox(width: 8),
                  _pill(
                    t('暂停', 'Pause'),
                    _pause,
                    key: ValueKey('localModels.$key.pause'),
                    quiet: true,
                  ),
                ],
              ],
            ),
            const SizedBox(height: 8),
            Semantics(
              label: t('下载进度', 'Download progress'),
              value: '${(received * 100 ~/ total)}%',
              child: ClipRRect(
                borderRadius: BorderRadius.circular(2),
                child: LinearProgressIndicator(
                  key: ValueKey('localModels.$key.progress'),
                  value: total == 0 ? null : received / total,
                  minHeight: 4,
                  color: Nova.accent,
                  backgroundColor: Nova.inset,
                ),
              ),
            ),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: Text(
                    '${localModelSize(received)} / ${localModelSize(total)}',
                    style: _captionStyle,
                  ),
                ),
                Text(
                  t('可以离开这个页面', 'You can leave this page'),
                  style: _captionStyle,
                ),
              ],
            ),
          ],
        ),
      );
    }

    if (failed != null) {
      final tile = NovaTile(
        surface: Nova.sheetCell,
        leading: NovaIconTile(icon),
        title: title,
        subtitle: Text(
          failed.text,
          style: TextStyle(color: failed.interrupted ? Nova.amber : Nova.red),
        ),
        trailing: _pill(
          failed.interrupted ? t('继续', 'Resume') : t('重试', 'Retry'),
          _download,
          key: ValueKey(
            failed.interrupted
                ? 'localModels.$key.resume'
                : 'localModels.$key.retry',
          ),
        ),
      );
      // What a failed download kept can be deleted like a paused one.
      return _received > 0 ? _swipeToDelete(key: key, child: tile) : tile;
    }

    if (states.every((state) => state == LocalModelState.installed) &&
        widget.onUse != null) {
      return _pickable(key: key, icon: icon, title: title, summary: summary);
    }
    if (states.every((state) => state == LocalModelState.installed)) {
      return Semantics(
        hint: widget.selections == null ? null : t('轻点可删除', 'Tap to delete'),
        child: NovaTile(
          key: ValueKey('localModels.$key.installed'),
          surface: Nova.sheetCell,
          leading: NovaIconTile(icon),
          title: title,
          subtitle: _deleteFailed
              ? Text(
                  t('没能删除，请重试', 'Could not delete. Try again.'),
                  style: TextStyle(color: Nova.red),
                )
              : Text(summary),
          trailing: Text(
            t('已安装', 'Installed'),
            style: TextStyle(
              color: Nova.ok,
              fontSize: 13,
              fontWeight: FontWeight.w600,
            ),
          ),
          onTap: widget.selections == null ? null : _confirmDelete,
        ),
      );
    }

    final kept = _received;
    // A model swapped under the same id: the older copy still sits there.
    final update = widget.ids.any((id) {
      try {
        return _manager.outdated(id);
      } catch (_) {
        return false;
      }
    });
    // With an update waiting, only bytes of a member still to come make a
    // paused download; an installed member's own size would hide 「更新」.
    final partial = widget.ids.any(
      (id) =>
          _status[id]?.state != LocalModelState.installed &&
          (_status[id]?.receivedBytes ?? 0) > 0,
    );
    if (kept > 0 && (!update || partial)) {
      return _swipeToDelete(
        key: key,
        child: NovaTile(
          surface: Nova.sheetCell,
          leading: NovaIconTile(icon),
          title: title,
          subtitle: Text(
            t(
              '已暂停，已保留 ${localModelSize(kept)}',
              'Paused. ${localModelSize(kept)} kept',
            ),
            style: TextStyle(color: Nova.amber),
          ),
          trailing: _pill(
            t('继续', 'Resume'),
            _download,
            key: ValueKey('localModels.$key.resume'),
          ),
        ),
      );
    }

    return NovaTile(
      surface: Nova.sheetCell,
      leading: NovaIconTile(icon),
      title: title,
      subtitle: Text(
        update ? t('有新版本 · $size', 'Update available · $size') : summary,
      ),
      trailing: _pill(
        update ? t('更新', 'Update') : t('下载', 'Download'),
        _downloadAndUse,
        key: ValueKey('localModels.$key.download'),
      ),
      onTap: widget.onUse == null ? null : _downloadAndUse,
    );
  }

  void _downloadAndUse() {
    widget.onWant?.call();
    unawaited(_download());
  }

  /// An installed model on the chat models page: a tap picks it, a swipe
  /// (or the screen reader's delete action) offers deletion. Deleting the one
  /// in use turns on-device chat off first; the sheet says so.
  Widget _pickable({
    required String key,
    required IconData icon,
    required String title,
    required String summary,
  }) {
    final tile = NovaTile(
      key: ValueKey('localModels.$key.installed'),
      surface: Nova.sheetCell,
      leading: NovaIconTile(icon),
      title: title,
      subtitle: _deleteFailed
          ? Text(
              t('没能删除，请重试', 'Could not delete. Try again.'),
              style: TextStyle(color: Nova.red),
            )
          : Text(summary),
      trailing: widget.inUse
          ? Row(
              key: ValueKey('localModels.$key.inUse'),
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t('使用中', 'In use'),
                  style: TextStyle(
                    color: Nova.ok,
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 4),
                Icon(LucideIcons.check, size: 16, color: Nova.ok),
              ],
            )
          : null,
      onTap: widget.inUse ? null : widget.onUse,
    );
    return _swipeToDelete(
      key: key,
      child: Semantics(
        selected: widget.inUse,
        inMutuallyExclusiveGroup: true,
        child: tile,
      ),
    );
  }

  /// [child] with a leftward swipe, and the screen reader's delete action,
  /// that open the delete sheet; without [LocalModelRow.selections], as is.
  Widget _swipeToDelete({required String key, required Widget child}) {
    if (widget.selections == null) return child;
    final row = Semantics(
      customSemanticsActions: {
        CustomSemanticsAction(label: t('删除', 'Delete')): () =>
            unawaited(_confirmDelete()),
      },
      child: child,
    );
    return Dismissible(
      key: ValueKey('localModels.$key.swipe'),
      direction: DismissDirection.endToStart,
      // The sheet decides; the row itself never slides away.
      confirmDismiss: (_) async {
        unawaited(_confirmDelete());
        return false;
      },
      background: ColoredBox(
        color: Nova.red,
        child: Align(
          alignment: AlignmentDirectional.centerEnd,
          child: Padding(
            padding: const EdgeInsetsDirectional.only(end: 20),
            child: Text(
              t('删除', 'Delete'),
              style: const TextStyle(
                color: Colors.white,
                fontWeight: FontWeight.w600,
              ),
            ),
          ),
        ),
      ),
      child: row,
    );
  }

  /// A row laid out like [NovaTile] for content it cannot hold (a progress
  /// bar, a greyed title).
  Widget _frame({Key? key, required IconData icon, required Widget child}) =>
      ColoredBox(
        key: key,
        color: Nova.sheetCell,
        child: Padding(
          padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 14, 11),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Padding(
                padding: const EdgeInsets.only(top: 2),
                child: NovaIconTile(icon),
              ),
              const SizedBox(width: 12),
              Expanded(child: child),
            ],
          ),
        ),
      );

  TextStyle get _titleStyle =>
      TextStyle(color: Nova.text, fontSize: 16, height: 1.3);
  TextStyle get _captionStyle =>
      TextStyle(color: Nova.secondary, fontSize: 13, height: 1.35);
}
