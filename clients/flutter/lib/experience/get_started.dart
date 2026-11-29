import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../local_models/local_model_catalog.dart';
import '../persona/persona.dart';
import '../space/space_storage.dart';
import '../ui/theme.dart';

/// Set once a Space exists, so the Get started flow never returns.
const getStartedDoneKey = 'nova.get_started_done';

Future<bool> getStartedDone() async {
  try {
    return (await SharedPreferences.getInstance()).getBool(getStartedDoneKey) ??
        false;
  } catch (_) {
    return false;
  }
}

Future<void> markGetStartedDone() async {
  try {
    await (await SharedPreferences.getInstance()).setBool(
      getStartedDoneKey,
      true,
    );
  } catch (_) {}
}

/// Where Get started step 3 sends the person once the shell is up. The shell
/// calls [take] on its first build and opens that settings destination:
/// [apiKey] (the model services page) or [localModel] (the on-device model
/// entry on the same page).
abstract final class GetStartedHandoff {
  static const apiKey = 'model_services';
  static const localModel = 'local_models';
  static final pending = ValueNotifier<String?>(null);

  /// The destination left by Get started, cleared as it is read.
  static String? take() {
    final value = pending.value;
    pending.value = null;
    return value;
  }
}

/// A name for a new Space that no existing one uses.
String defaultSpaceName(SpaceCatalog catalog, String language) {
  final taken = {for (final s in catalog.spaces) s.name};
  final base = language == 'zh' ? '我的 Space' : 'My Space';
  var candidate = base;
  for (var i = 2; taken.contains(candidate); i++) {
    candidate = '$base $i';
  }
  return candidate;
}

/// The 「起个名字」 sheet shared by Get started and the Space chooser.
/// Resolves to the trimmed name, or null when dismissed.
Future<String?> showSpaceNameSheet(
  BuildContext context, {
  required String language,
  required String initial,
}) => showModalBottomSheet<String>(
  context: context,
  isScrollControlled: true,
  backgroundColor: Nova.sheet,
  shape: const RoundedRectangleBorder(
    borderRadius: BorderRadius.vertical(top: Radius.circular(NovaRadius.sheet)),
  ),
  builder: (_) => _NameSheet(language: language, initial: initial),
);

class _NameSheet extends StatefulWidget {
  const _NameSheet({required this.language, required this.initial});
  final String language, initial;
  @override
  State<_NameSheet> createState() => _NameSheetState();
}

class _NameSheetState extends State<_NameSheet> {
  late final controller = TextEditingController(text: widget.initial);
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  String? error;

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void submit() {
    final value = controller.text.trim();
    if (value.isEmpty) {
      setState(() => error = t('请为 Space 命名', 'Enter a Space name.'));
      return;
    }
    Navigator.pop(context, value);
  }

  @override
  Widget build(BuildContext context) => Padding(
    padding: EdgeInsets.fromLTRB(
      20,
      20,
      20,
      20 + MediaQuery.viewInsetsOf(context).bottom,
    ),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(t('起个名字', 'Name it'), style: NovaText.title),
        const SizedBox(height: 6),
        Text(
          t(
            '用来区分不同的 Space，比如「工作」「家里」',
            'Tells your Spaces apart, like “Work” or “Home”.',
          ),
          style: NovaText.caption,
        ),
        const SizedBox(height: 16),
        TextField(
          key: const ValueKey('space.name'),
          controller: controller,
          autofocus: true,
          textInputAction: TextInputAction.done,
          onChanged: (_) {
            if (error != null) setState(() => error = null);
          },
          onSubmitted: (_) => submit(),
          decoration: InputDecoration(errorText: error),
        ),
        const SizedBox(height: 16),
        FilledButton(onPressed: submit, child: Text(t('创建', 'Create'))),
      ],
    ),
  );
}

/// First run, with no Space at all: pick an assistant, name the Space, then
/// connect a model. The Space itself is made by [onCreate].
class GetStartedFlow extends StatefulWidget {
  const GetStartedFlow({
    super.key,
    required this.catalog,
    required this.language,
    required this.onCreate,
    required this.onConnectComputer,
    required this.onExperienceCode,
    required this.onApiKey,
    required this.onLocalModel,
    required this.onFinish,
  });
  final SpaceCatalog catalog;
  final String language;
  final Future<void> Function(PersonaPreset preset, String name) onCreate;
  final VoidCallback onConnectComputer;

  /// Runs the experience code dialog; true when a code was redeemed.
  final Future<bool> Function(BuildContext context) onExperienceCode;
  final VoidCallback onApiKey, onLocalModel;

  /// Leaves the flow for the app.
  final VoidCallback onFinish;
  @override
  State<GetStartedFlow> createState() => _GetStartedFlowState();
}

class _GetStartedFlowState extends State<GetStartedFlow> {
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;
  var selected = publicPersonaPresets.first;
  var step = 1;
  bool busy = false;
  String? error, localSize;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSize());
  }

  Future<void> _loadSize() async {
    try {
      final model = (await LocalModelCatalog.load()).find(iosLocalLlmId);
      if (model == null || !mounted) return;
      final gb = model.iosDownloadBytes / 1e9;
      setState(() => localSize = '${gb.toStringAsFixed(1)} GB');
    } catch (_) {}
  }

  Future<void> _choose() async {
    if (busy) return;
    final name = await showSpaceNameSheet(
      context,
      language: widget.language,
      initial: defaultSpaceName(widget.catalog, widget.language),
    );
    if (name == null || !mounted) return;
    setState(() {
      busy = true;
      error = null;
    });
    try {
      await widget.onCreate(selected, name);
      if (mounted) setState(() => step = 3);
    } catch (_) {
      if (mounted) {
        setState(
          () => error = t(
            '无法创建 Space，请重试。',
            'Could not create the Space. Try again.',
          ),
        );
      }
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  Widget _tile(PersonaPreset preset) {
    final on = preset.id == selected.id;
    return Semantics(
      button: true,
      selected: on,
      child: GestureDetector(
        key: ValueKey('getstarted.preset.${preset.id}'),
        onTap: () => setState(() => selected = preset),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: on ? Nova.wash : Nova.cell,
            borderRadius: BorderRadius.circular(NovaRadius.panel),
            border: Border.all(
              color: on ? Nova.accent : Colors.transparent,
              width: 1.5,
            ),
          ),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              ClipRRect(
                borderRadius: BorderRadius.circular(16),
                child: Image.asset(
                  preset.avatar,
                  width: 58,
                  height: 58,
                  cacheWidth: 116,
                  fit: BoxFit.cover,
                  errorBuilder: (_, _, _) =>
                      const SizedBox(width: 58, height: 58),
                ),
              ),
              const SizedBox(height: 10),
              Text(
                presetName(preset, widget.language),
                style: NovaText.heading,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _pick() {
    final name = presetName(selected, widget.language);
    return ListView(
      padding: const EdgeInsets.fromLTRB(20, 56, 20, 24),
      children: [
        Text(t('选一个助手', 'Pick an assistant'), style: NovaText.title),
        const SizedBox(height: 6),
        Text(
          t('名字和性格之后都能改', 'You can change the name and personality later'),
          style: NovaText.caption,
        ),
        const SizedBox(height: 20),
        GridView.count(
          crossAxisCount: 2,
          shrinkWrap: true,
          physics: const NeverScrollableScrollPhysics(),
          mainAxisSpacing: 12,
          crossAxisSpacing: 12,
          childAspectRatio: 1.25,
          children: [for (final preset in publicPersonaPresets) _tile(preset)],
        ),
        if (error != null)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: Text(
              error!,
              style: TextStyle(color: Theme.of(context).colorScheme.error),
            ),
          ),
        const SizedBox(height: 24),
        FilledButton(
          key: const ValueKey('getstarted.choose'),
          onPressed: busy ? null : _choose,
          child: Text(t('就选$name', 'Go with $name')),
        ),
        const SizedBox(height: 4),
        TextButton(
          key: const ValueKey('getstarted.connect'),
          onPressed: busy ? null : widget.onConnectComputer,
          child: Text(t('连接电脑', 'Connect a computer')),
        ),
      ],
    );
  }

  Widget _card(
    Key key,
    IconData icon,
    String title,
    String caption,
    VoidCallback onTap,
  ) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: Material(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        key: key,
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(14),
          child: Row(
            children: [
              DecoratedBox(
                decoration: BoxDecoration(
                  color: Nova.wash,
                  borderRadius: BorderRadius.circular(NovaRadius.control),
                ),
                child: SizedBox(
                  width: 30,
                  height: 30,
                  child: Icon(icon, size: 17, color: Nova.accent),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: NovaText.body.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(caption, style: NovaText.caption),
                  ],
                ),
              ),
              Icon(LucideIcons.chevronRight, size: 18, color: Nova.secondary),
            ],
          ),
        ),
      ),
    ),
  );

  Widget _model() => ListView(
    padding: const EdgeInsets.fromLTRB(20, 56, 20, 24),
    children: [
      Text(t('接一个模型', 'Connect a model'), style: NovaText.title),
      const SizedBox(height: 6),
      Text(
        t('没想好就先用体验码', 'Not sure? Start with an experience code'),
        style: NovaText.caption,
      ),
      const SizedBox(height: 20),
      _card(
        const ValueKey('getstarted.code'),
        LucideIcons.ticket,
        t('输入体验码', 'Enter an experience code'),
        t(
          '免费用云端模型，码在官方活动里发',
          'Free cloud models. Codes come from official events.',
        ),
        () async {
          if (await widget.onExperienceCode(context) && mounted) {
            widget.onFinish();
          }
        },
      ),
      _card(
        const ValueKey('getstarted.apikey'),
        LucideIcons.keyRound,
        t('用自己的 API key', 'Use your own API key'),
        t('OpenAI、DeepSeek、MiniMax 都行', 'OpenAI, DeepSeek or MiniMax all work'),
        widget.onApiKey,
      ),
      _card(
        const ValueKey('getstarted.local'),
        LucideIcons.download,
        t('下载本地模型', 'Download a local model'),
        t(
          '断网也能聊，但不能用工具 · 约 ${localSize ?? '1.5 GB'}',
          'Chats offline, but no tools · about ${localSize ?? '1.5 GB'}',
        ),
        widget.onLocalModel,
      ),
      const SizedBox(height: 8),
      TextButton(
        key: const ValueKey('getstarted.skip'),
        onPressed: widget.onFinish,
        child: Text(t('先跳过', 'Skip for now')),
      ),
    ],
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.sheet,
    body: SafeArea(child: step == 1 ? _pick() : _model()),
  );
}
