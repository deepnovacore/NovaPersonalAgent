import 'dart:async';

import 'package:flutter/material.dart';

import '../agent_core/model_settings.dart';
import '../local_models/local_model_catalog.dart';
import '../local_models/local_model_manager.dart';
import '../local_models/local_model_selections.dart';
import 'components.dart';
import 'local_model_row.dart';
import 'theme.dart';
import 'nova_notice.dart';

/// What the conversation runs on, when it is one of the on-device chat
/// models: its catalog id, else null.
Future<String?> localChatModelInUse(ModelSettings settings) async {
  try {
    final model = await settings.read();
    return model?.isLocal == true ? model!.model : null;
  } catch (_) {
    return null;
  }
}

/// The subtitle of 「本地对话模型」 on the model services page.
String localChatModelsSummary(
  LocalModelManager manager,
  String? inUse,
  String language,
) {
  final zh = language == 'zh';
  final model = inUse == null ? null : manager.catalog.find(inUse);
  if (model != null) {
    return zh ? '使用中 · ${model.name}' : 'In use · ${model.name}';
  }
  final rows = localChatModelRows(manager);
  final installed = rows.where((id) {
    try {
      return manager.installed(id);
    } catch (_) {
      return false;
    }
  }).length;
  if (installed > 0) {
    return zh ? '已下载 $installed 个 · 没在用' : '$installed downloaded · not in use';
  }
  return zh ? '${rows.length} 个可选' : '${rows.length} to choose from';
}

/// What a model is good for, after its size.
String? _note(LocalModel model, int ramBytes, bool zh) {
  final strength = switch (model.id) {
    iosLocalLlmId => zh ? '回答更好' : 'Better answers',
    iosSmallLlmId => zh ? '小而快' : 'Small and quick',
    iosMiniCpmLlmId => zh ? '看图更强' : 'Better with photos',
    _ => null,
  };
  final fit = model.iosFit(ramBytes);
  final tag = switch (fit) {
    LocalModelFit.supported => zh ? '内存偏紧' : 'Tight on memory',
    _ when model.id == iosLocalLlmId => zh ? '推荐' : 'Recommended',
    _ => null,
  };
  final parts = [?tag, ?strength];
  return parts.isEmpty ? null : parts.join(' · ');
}

/// The on-device chat models this phone can run, one row each: a tap uses
/// it (downloading first when needed), a swipe deletes it. Models too big
/// for the phone are not listed.
class LocalChatModelsPage extends StatefulWidget {
  const LocalChatModelsPage({
    super.key,
    required this.manager,
    required this.settings,
    this.selections,
    this.canDelete,
    this.blocked,
    this.language = 'zh',
  });

  final LocalModelManager manager;
  final ModelSettings settings;
  final LocalModelSelections? selections;
  final bool Function()? canDelete;

  /// Why the conversation model cannot change right now (a reply under way),
  /// or null.
  final String? Function()? blocked;
  final String language;

  @override
  State<LocalChatModelsPage> createState() => _LocalChatModelsPageState();
}

class _LocalChatModelsPageState extends State<LocalChatModelsPage> {
  String? _inUse;
  var _switching = false;
  StreamSubscription<void>? _changes;
  StreamSubscription<LocalModelEvent>? _installs;

  /// Tapped while not downloaded: used once installed, unless another model
  /// is chosen first. Leaving the page drops it; the download carries on and
  /// a tap uses it later.
  String? _wanted;

  bool get _zh => widget.language == 'zh';
  String t(String zh, String en) => _zh ? zh : en;

  @override
  void initState() {
    super.initState();
    _changes = widget.settings.changes.listen((_) => unawaited(_read()));
    _installs = widget.manager.events.listen((event) {
      if (event is LocalModelStateEvent &&
          event.state == LocalModelState.installed &&
          event.id == _wanted) {
        _wanted = null;
        unawaited(_use(event.id));
      }
    });
    unawaited(_read());
  }

  @override
  void dispose() {
    unawaited(_changes?.cancel());
    unawaited(_installs?.cancel());
    super.dispose();
  }

  Future<void> _read() async {
    final id = await localChatModelInUse(widget.settings);
    if (mounted) setState(() => _inUse = id);
  }

  Future<void> _use(String id) async {
    if (_wanted != id) _wanted = null;
    if (_switching || _inUse == id) return;
    final why = widget.blocked?.call();
    if (why != null) {
      NovaFloatingNotice.show(context, title: why, tone: NovaNoticeTone.info);
      return;
    }
    _switching = true;
    try {
      await widget.settings.useLocal(id);
      if (mounted) setState(() => _inUse = id);
    } catch (_) {
      if (mounted) {
        NovaFloatingNotice.show(
          context,
          title: t(
            '没能换成这个模型，请重试。',
            'Could not switch to this model. Try again.',
          ),
          tone: NovaNoticeTone.error,
        );
      }
    } finally {
      _switching = false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final manager = widget.manager;
    final gb = (manager.ramBytes / 1e9).round();
    return Scaffold(
      backgroundColor: Nova.sheet,
      appBar: AppBar(title: Text(t('本地对话模型', 'On-device chat models'))),
      body: ListView(
        padding: const EdgeInsets.fromLTRB(4, 20, 4, 28),
        children: [
          NovaSection(
            key: const ValueKey('localChatModels.list'),
            surface: Nova.sheetCell,
            header: t(
              '只陪聊，要办的事仍用云端模型',
              'For chatting only; tasks still use a cloud model',
            ),
            footer: [
              t(
                '点一下就换成它，没下载的会先下载。',
                'Tap one to use it; it downloads first if needed.',
              ),
              if (widget.selections != null)
                t(
                  '左滑已下载的可以删除，正在用的要先换掉。',
                  'Swipe left to delete one you are not using.',
                ),
              if (gb > 0)
                t('这台手机 $gb GB 内存。', 'This phone has $gb GB of memory.'),
            ].join(_zh ? '' : ' '),
            children: [
              for (final id in localChatModelRows(manager))
                LocalModelRow.chat(
                  manager,
                  id: id,
                  language: widget.language,
                  selections: widget.selections,
                  canDelete: widget.canDelete,
                  note: switch (manager.catalog.find(id)) {
                    final model? => _note(model, manager.ramBytes, _zh),
                    null => null,
                  },
                  inUse: _inUse == id,
                  onUse: () => unawaited(_use(id)),
                  onWant: () => _wanted = id,
                ),
            ],
          ),
        ],
      ),
    );
  }
}
