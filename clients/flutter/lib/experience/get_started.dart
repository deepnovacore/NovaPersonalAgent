import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../local_models/local_model_catalog.dart';
import '../persona/persona.dart';
import '../space/space_storage.dart';
import '../ui/components.dart' show LongHold;
import '../ui/motion.dart';
import '../ui/theme.dart';
import 'experience_reveal.dart';
import 'meet_assistant.dart';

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
  final base = language == 'zh' ? '我的空间' : 'My Space';
  var candidate = base;
  for (var i = 2; taken.contains(candidate); i++) {
    candidate = '$base $i';
  }
  return candidate;
}

/// First run, with no Space at all: meet and pick an assistant, then
/// connect a model. The Space itself is made by [onCreate], with the chosen
/// assistant and the name given to it.
class GetStartedFlow extends StatefulWidget {
  const GetStartedFlow({
    super.key,
    required this.language,
    required this.onCreate,
    required this.onScanToJoin,
    required this.onExperienceCode,
    required this.onApiKey,
    required this.onLocalModel,
    required this.onFinish,
  });
  final String language;

  /// Makes the first Space with [preset], its assistant called [name].
  final Future<void> Function(PersonaPreset preset, String name) onCreate;
  final VoidCallback onScanToJoin;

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
  var step = 1;
  String? localSize;

  @override
  void initState() {
    super.initState();
    unawaited(_loadSize());
    unawaited(ExperienceReveal.load());
  }

  Future<void> _loadSize() async {
    try {
      final model = (await LocalModelCatalog.load()).find(iosLocalLlmId);
      if (model == null || !mounted) return;
      final gb = model.iosDownloadBytes / 1e9;
      setState(() => localSize = '${gb.toStringAsFixed(1)} GB');
    } catch (_) {}
  }

  Widget _pick() => MeetAssistant(
    language: widget.language,
    onStart: (preset, name) async {
      await widget.onCreate(preset, name);
      if (mounted) setState(() => step = 3);
    },
    onScanToJoin: widget.onScanToJoin,
  );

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

  Future<void> _redeem() async {
    if (await widget.onExperienceCode(context) && mounted) {
      widget.onFinish();
    }
  }

  /// The experience code stays hidden until the title is held: codes come
  /// from official events, which say how to find it.
  Widget _model() => ValueListenableBuilder<bool>(
    valueListenable: ExperienceReveal.revealed,
    builder: (context, revealed, _) => ListView(
      padding: const EdgeInsets.fromLTRB(20, 56, 20, 24),
      children: [
        LongHold(
          key: const ValueKey('getstarted.title'),
          onHold: () {
            unawaited(ExperienceReveal.reveal());
            unawaited(_redeem());
          },
          child: Text(t('接一个模型', 'Connect a model'), style: NovaText.title),
        ),
        if (revealed) ...[
          const SizedBox(height: 6),
          Text(
            t('没想好就先用体验码', 'Not sure? Start with an experience code'),
            style: NovaText.caption,
          ),
        ],
        const SizedBox(height: 20),
        if (revealed)
          _card(
            const ValueKey('getstarted.code'),
            LucideIcons.ticket,
            t('输入体验码', 'Enter an experience code'),
            t(
              '免费用云端模型，码在官方活动里发',
              'Free cloud models. Codes come from official events.',
            ),
            () => unawaited(_redeem()),
          ),
        _card(
          const ValueKey('getstarted.apikey'),
          LucideIcons.keyRound,
          t('用自己的 API key', 'Use your own API key'),
          t(
            'OpenAI、DeepSeek、MiniMax 都行',
            'OpenAI, DeepSeek or MiniMax all work',
          ),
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
    ),
  );

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.sheet,
    // The two steps crossfade in place (board ios-motion-1211, moment 10).
    body: SafeArea(
      child: NovaSwitcher(
        style: NovaSwitch.fade,
        duration: NovaMotion.page,
        child: KeyedSubtree(
          key: ValueKey(step == 1),
          child: step == 1 ? _pick() : _model(),
        ),
      ),
    ),
  );
}
