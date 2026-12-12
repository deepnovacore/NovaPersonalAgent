import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/components.dart';
import '../ui/theme.dart';
import 'call_controller.dart';
import 'call_platform.dart';
import 'call_session.dart';
import 'call_task.dart';
import '../ui/motion.dart';
import '../persona/persona.dart' show named;

/// The call surface: confirm the number and purpose, listen in, read the result.
/// It follows [calls] and closes itself once the controller is idle.
Future<void> showCallSheet(
  BuildContext context,
  CallController calls, {
  required String language,
}) => showNovaSheet<void>(
  context,
  isScrollControlled: true,
  useSafeArea: true,
  // The number must be confirmed or declined, never dropped by a stray swipe
  // or tap. A call in progress collapses into its card in the conversation
  // instead (its own swipe, the collapse button or back); it keeps running.
  isDismissible: false,
  enableDrag: false,
  builder: (_) => CallSheet(calls: calls, language: language),
);

class CallSheet extends StatefulWidget {
  const CallSheet({super.key, required this.calls, required this.language});
  final CallController calls;
  final String language;
  @override
  State<CallSheet> createState() => _CallSheetState();
}

class _CallSheetState extends State<CallSheet> {
  bool _closing = false;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  void _close() {
    if (_closing) return;
    _closing = true;
    if (mounted) Navigator.of(context).pop();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: widget.calls,
    builder: (context, _) {
      final c = widget.calls;
      final Widget face;
      if (c.proposal != null) {
        face = _ConfirmFace(
          key: ValueKey(c.proposal),
          calls: c,
          t: t,
          onClose: _close,
        );
      } else if (c.session != null) {
        face = _LiveFace(
          key: ValueKey(c.session),
          calls: c,
          session: c.session!,
          t: t,
          onCollapse: _close,
        );
      } else if (c.outcome != null) {
        face = _ResultFace(
          key: ValueKey(c.outcome),
          outcome: c.outcome!,
          t: t,
          onClose: () {
            c.dismissOutcome();
            _close();
          },
        );
      } else {
        WidgetsBinding.instance.addPostFrameCallback((_) => _close());
        face = const SizedBox(key: ValueKey('call.idle'), height: 120);
      }
      return PopScope(
        canPop: c.proposal == null,
        // Confirm, live and result swap in place: the sheet eases to the
        // new face's height instead of jumping.
        child: SafeArea(
          top: false,
          child: NovaSwitcher(
            sized: true,
            alignment: Alignment.topCenter,
            child: face,
          ),
        ),
      );
    },
  );
}

Widget _title(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(20, 18, 20, 8),
  child: Text(text, style: NovaText.title),
);

class _ConfirmFace extends StatefulWidget {
  const _ConfirmFace({
    super.key,
    required this.calls,
    required this.t,
    required this.onClose,
  });
  final CallController calls;
  final String Function(String, String) t;
  final VoidCallback onClose;
  @override
  State<_ConfirmFace> createState() => _ConfirmFaceState();
}

class _ConfirmFaceState extends State<_ConfirmFace> {
  late final CallProposal _proposal = widget.calls.proposal!;
  CallTask get _task => _proposal.task;
  late final _name = TextEditingController(text: _task.callerName);
  late final _goal = TextEditingController(text: _task.goal);
  late final _share = TextEditingController(text: _task.mayShare);
  bool _settingUp = false, _goalMissing = false;
  String? _setupError;

  /// The number the owner approves; one of the candidates when there is a choice.
  late String _number = _task.number;
  bool get _choosing => _task.candidates.length > 1;

  String Function(String, String) get t => widget.t;

  @override
  void dispose() {
    _name.dispose();
    _goal.dispose();
    _share.dispose();
    super.dispose();
  }

  Future<void> _setUp() async {
    setState(() {
      _settingUp = true;
      _setupError = null;
    });
    final error = await widget.calls.setUp();
    if (mounted) {
      setState(() {
        _settingUp = false;
        _setupError = error;
      });
    }
  }

  void _dial() {
    final goal = _goal.text.trim();
    if (goal.isEmpty) return setState(() => _goalMissing = true);
    // A picked candidate is who gets called, not the place first proposed.
    String? picked;
    for (final c in _task.candidates) {
      if (c.number == _number && c.name.trim().isNotEmpty) {
        picked = c.name.trim();
      }
    }
    widget.calls.confirm(
      _task.copyWith(
        number: _number,
        callee: picked,
        callerName: _name.text.trim(),
        goal: goal,
        mayShare: _share.text.trim(),
      ),
    );
  }

  String _setupMessage(String code) => switch (code) {
    'phone_permission_denied' => named(
      t(
        '没有获得电话权限。请在系统设置里允许 NearSide 拨打电话后再试。',
        'Phone permission was not granted. Allow NearSide to make calls in system settings and try again.',
      ),
    ),
    'companion_not_granted' || 'helper_unavailable' => t(
      '手机操作的配对还没完成，请先在「手机操作」里完成配对。',
      'Phone control is not paired yet. Finish pairing in Phone control first.',
    ),
    'companion_refused' => callReasonCopy(code, t),
    _ => t('设置没有完成，请稍后再试。', 'Setup did not finish. Please try again.'),
  };

  Widget _field(
    TextEditingController controller,
    String label, {
    int lines = 1,
    String? hint,
    String? error,
  }) => Padding(
    padding: const EdgeInsets.only(bottom: 12),
    child: TextField(
      controller: controller,
      minLines: lines,
      maxLines: lines == 1 ? 1 : 6,
      onChanged: (_) {
        if (_goalMissing) setState(() => _goalMissing = false);
      },
      decoration: InputDecoration(
        labelText: label,
        hintText: hint,
        errorText: error,
      ),
    ),
  );

  Widget _voiceNotice() => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      NovaNotice(
        named(
          t(
            '还没有设置语音服务，NearSide 没法开口说话。',
            'No voice service is set up yet, so NearSide cannot speak on the call.',
          ),
        ),
        tone: NovaTone.warning,
      ),
      Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
        child: Align(
          alignment: Alignment.centerLeft,
          child: OutlinedButton(
            onPressed: widget.calls.setUpVoice,
            child: Text(t('设置语音服务', 'Set up voice')),
          ),
        ),
      ),
    ],
  );

  Widget _readiness(CallReadiness r) {
    if (r.ready) return const SizedBox.shrink();
    final needsPairing = !r.helper;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        NovaNotice(
          needsPairing
              ? t(
                  '先在「手机操作」里完成配对，才能拨打电话。',
                  'Pair in Phone control first to place calls.',
                )
              : named(
                  t(
                    '还需要完成一次通话设置：授权 NearSide 管理通话，并允许使用电话。',
                    'One-time call setup is needed: let NearSide manage calls and allow phone access.',
                  ),
                ),
          tone: NovaTone.warning,
        ),
        if (!needsPairing)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
            child: Align(
              alignment: Alignment.centerLeft,
              child: OutlinedButton.icon(
                onPressed: _settingUp ? null : _setUp,
                icon: _settingUp
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const SizedBox.shrink(),
                label: Text(t('完成通话设置', 'Finish call setup')),
              ),
            ),
          ),
        if (_setupError != null) NovaNotice(_setupMessage(_setupError!)),
      ],
    );
  }

  Widget _candidateList() => NovaCard(
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(t('选择要拨打的号码', 'Choose the number to call'), style: NovaText.group),
        const SizedBox(height: 6),
        for (final c in _task.candidates)
          Semantics(
            inMutuallyExclusiveGroup: true,
            checked: c.number == _number,
            child: InkWell(
              key: ValueKey('candidate:${c.number}'),
              onTap: () => setState(() => _number = c.number),
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 8),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(
                      c.number == _number
                          ? Icons.radio_button_checked
                          : Icons.radio_button_unchecked,
                      size: 22,
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            c.name.isEmpty ? _task.callee : c.name,
                            style: NovaText.body,
                          ),
                          if (c.address.isNotEmpty)
                            Text(c.address, style: NovaText.caption),
                          // Never truncated: the owner approves exactly this number.
                          Text(
                            c.number,
                            style: NovaText.title.copyWith(fontSize: 22),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    ),
  );

  @override
  Widget build(BuildContext context) {
    final proposal = _proposal;
    final ready = proposal.ready;
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        Flexible(
          child: SingleChildScrollView(
            padding: EdgeInsets.only(
              bottom: MediaQuery.viewInsetsOf(context).bottom,
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                _title(named(t('让 NearSide 打这通电话？', 'Let NearSide make this call?'))),
                NovaCard(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      if (_task.callee.isNotEmpty)
                        Text(_task.callee, style: NovaText.heading),
                      // Never truncated: the owner approves exactly this number.
                      if (!_choosing)
                        SelectableText(
                          _number,
                          style: NovaText.title.copyWith(fontSize: 26),
                        ),
                      if (_task.numberSource.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 6),
                          child: Text(
                            t('号码来源：', 'Number from: ') + _task.numberSource,
                            style: NovaText.caption,
                          ),
                        ),
                    ],
                  ),
                ),
                if (_choosing) _candidateList(),
                Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16),
                  child: Column(
                    children: [
                      _field(_name, t('称呼', 'Your name')),
                      _field(
                        _goal,
                        t('目的', 'Purpose'),
                        lines: 2,
                        error: _goalMissing
                            ? t('请填写通话目的', 'Please state the purpose')
                            : null,
                      ),
                      _field(
                        _share,
                        named(t('可以告诉对方的信息', 'What NearSide may share')),
                        lines: 2,
                        hint: t('不填就什么都不透露', 'Leave empty to share nothing'),
                      ),
                    ],
                  ),
                ),
                if (_task.questions.isNotEmpty)
                  NovaCard(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          t('要问的问题', 'Questions to ask'),
                          style: NovaText.group,
                        ),
                        const SizedBox(height: 6),
                        for (final q in _task.questions)
                          Padding(
                            padding: const EdgeInsets.only(bottom: 4),
                            child: Text('• $q', style: NovaText.body),
                          ),
                      ],
                    ),
                  ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
                  child: Text(
                    named(
                      t(
                        'NearSide 会先说明自己是 AI 助手。通话声音会发送给你设置的语音服务。你可以全程旁听，随时接管或挂断。',
                        'NearSide will say it is an AI assistant first. Call audio is sent to the voice service you set up. You can listen in, take over or hang up at any time.',
                      ),
                    ),
                    style: NovaText.caption,
                  ),
                ),
                if (!proposal.voice) _voiceNotice(),
                _readiness(proposal.readiness),
              ],
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.fromLTRB(16, 4, 16, 12),
          child: Row(
            children: [
              Expanded(
                child: OutlinedButton(
                  onPressed: () {
                    widget.calls.decline();
                    widget.onClose();
                  },
                  child: Text(t('取消', 'Cancel')),
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: FilledButton(
                  onPressed: ready ? _dial : null,
                  child: Text(t('拨打', 'Call')),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _LiveFace extends StatefulWidget {
  const _LiveFace({
    super.key,
    required this.calls,
    required this.session,
    required this.t,
    required this.onCollapse,
  });
  final CallController calls;
  final CallSession session;
  final String Function(String, String) t;

  /// Hides the sheet; the call goes on in the conversation's card.
  final VoidCallback onCollapse;
  @override
  State<_LiveFace> createState() => _LiveFaceState();
}

class _LiveFaceState extends State<_LiveFace> {
  final _scroll = ScrollController();
  Timer? _tick;
  String Function(String, String) get t => widget.t;

  @override
  void initState() {
    super.initState();
    widget.session.addListener(_follow);
    // Reopened mid-call: run the clock and show the newest line at once.
    _follow();
  }

  void _follow() {
    if (!mounted) return;
    if (widget.session.stage == CallStage.talking && _tick == null) {
      _tick = Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
    if (widget.session.stage == CallStage.ended) _tick?.cancel();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (_scroll.hasClients) {
        _scroll.jumpTo(_scroll.position.maxScrollExtent);
      }
    });
  }

  @override
  void dispose() {
    widget.session.removeListener(_follow);
    _tick?.cancel();
    _scroll.dispose();
    super.dispose();
  }

  String get _status {
    switch (widget.session.stage) {
      case CallStage.connecting:
        return t('正在准备', 'Getting ready');
      case CallStage.dialing:
        return t('正在拨号…', 'Dialing…');
      case CallStage.talking:
        final s = DateTime.now()
            .difference(widget.session.talkingSince ?? DateTime.now())
            .inSeconds;
        final mmss =
            '${(s ~/ 60).toString().padLeft(2, '0')}:${(s % 60).toString().padLeft(2, '0')}';
        return '${t('通话中', 'On the call')} $mmss';
      case CallStage.ended:
        return t('通话结束', 'Call ended');
    }
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.session;
    final live = s.stage != CallStage.ended;
    return GestureDetector(
      behavior: HitTestBehavior.translucent,
      onVerticalDragEnd: (drag) {
        if ((drag.primaryVelocity ?? 0) > 300) widget.onCollapse();
      },
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .85,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(child: _title(_status)),
                Padding(
                  padding: const EdgeInsets.only(top: 10, right: 8),
                  child: IconButton(
                    key: const ValueKey('callSheet.collapse'),
                    tooltip: t('收起，通话继续', 'Hide; the call goes on'),
                    onPressed: widget.onCollapse,
                    icon: const Icon(LucideIcons.chevronDown),
                  ),
                ),
              ],
            ),
            if (s.stage == CallStage.talking && !s.monitorOn)
              NovaNotice(
                named(
                  t(
                    '这台手机上听不到 NearSide 的声音，可看下面的字幕',
                    'You cannot hear NearSide on this phone; follow the captions below.',
                  ),
                ),
                tone: NovaTone.warning,
              ),
            Flexible(
              child: _Captions(captions: s.captions, controller: _scroll, t: t),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: SizedBox(
                      height: 56,
                      child: OutlinedButton(
                        onPressed: live && !s.handingOver ? s.takeover : null,
                        child: Text(
                          s.handingOver
                              ? t('正在接管…', 'Taking over…')
                              : t('我来说', 'Take over'),
                        ),
                      ),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: SizedBox(
                      height: 56,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                          backgroundColor: Nova.red,
                          foregroundColor: Nova.onAccent,
                        ),
                        onPressed: live ? s.hangup : null,
                        child: Text(t('挂断', 'Hang up')),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _Captions extends StatelessWidget {
  const _Captions({required this.captions, required this.t, this.controller});
  final List<CallCaption> captions;
  final ScrollController? controller;
  final String Function(String, String) t;

  @override
  Widget build(BuildContext context) {
    final lines = captions.where((c) => c.text.trim().isNotEmpty).toList();
    if (lines.isEmpty) return const SizedBox(height: 80);
    return ListView.builder(
      controller: controller,
      shrinkWrap: true,
      padding: const EdgeInsets.symmetric(horizontal: 16),
      itemCount: lines.length,
      itemBuilder: (_, i) {
        final line = lines[i];
        return Align(
          alignment: line.agent ? Alignment.centerLeft : Alignment.centerRight,
          child: Container(
            margin: const EdgeInsets.only(bottom: 8),
            padding: const EdgeInsets.all(12),
            constraints: BoxConstraints(
              maxWidth: MediaQuery.sizeOf(context).width * .8,
            ),
            decoration: BoxDecoration(
              color: line.agent ? Nova.wash : Nova.cell,
              borderRadius: BorderRadius.circular(NovaRadius.panel),
            ),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  line.agent ? named('NearSide') : t('对方', 'Other party'),
                  style: NovaText.group.copyWith(
                    color: line.agent ? Nova.accentInk : Nova.secondary,
                  ),
                ),
                Text(line.text, style: NovaText.body),
              ],
            ),
          ),
        );
      },
    );
  }
}

class _ResultFace extends StatelessWidget {
  const _ResultFace({
    super.key,
    required this.outcome,
    required this.t,
    required this.onClose,
  });
  final CallOutcome outcome;
  final String Function(String, String) t;
  final VoidCallback onClose;

  String get _headline => switch (outcome.status) {
    CallStatus.completed => t('通话结束', 'Call ended'),
    CallStatus.unanswered => t('没人接', 'No answer'),
    CallStatus.busy => t('对方占线', 'Line busy'),
    CallStatus.noVoice => t('接通后没有人说话', 'Connected, but nobody spoke'),
    CallStatus.takenOver => t('已由你接管', 'You took over'),
    CallStatus.declined => t('已取消', 'Cancelled'),
    CallStatus.timeLimit => t('到时间了，已挂断', 'Time limit reached; hung up'),
    CallStatus.failed => t('没打成', 'The call did not go through'),
  };

  String? get _why => outcome.status != CallStatus.failed
      ? null
      : callReasonCopy(outcome.reason, t);

  @override
  Widget build(BuildContext context) {
    final why = _why;
    final transcript = outcome.transcript;
    return ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          _title(_headline),
          if (why != null)
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 8),
              child: Text(why, style: NovaText.body),
            ),
          if (outcome.result.isNotEmpty)
            NovaCard(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    named(t('NearSide 的结果', 'Result from NearSide')),
                    style: NovaText.group,
                  ),
                  const SizedBox(height: 4),
                  SelectableText(outcome.result, style: NovaText.body),
                ],
              ),
            ),
          if (transcript.isNotEmpty)
            Flexible(
              child: _Captions(captions: transcript, t: t),
            ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 12),
            child: SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: onClose,
                child: Text(t('关闭', 'Close')),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Why a call could not be made, in words; never the raw code.
String callReasonCopy(
  String? reason,
  String Function(String, String) t,
) => switch (reason) {
  'voice_not_configured' => t('还没有设置语音服务。', 'No voice service is set up.'),
  'helper_unavailable' => t(
    '手机操作助手没有连接。',
    'The phone helper is not connected.',
  ),
  'companion_not_granted' => named(
    t('还没有授权 NearSide 管理通话。', 'NearSide has not been allowed to manage calls.'),
  ),
  'companion_refused' => named(
    t(
      '系统没有同意让 NearSide 管理通话，可以在「手机操作」里重新配对后再试。',
      'The system did not let NearSide manage calls. Pair again in Phone control and retry.',
    ),
  ),
  'phone_permission_denied' => t('没有电话权限。', 'Phone permission was denied.'),
  'busy' ||
  'call_in_progress' => t('手机正在通话中。', 'The phone is already on a call.'),
  'emergency_number' => named(
    t('NearSide 不会拨打紧急号码。', 'NearSide does not dial emergency numbers.'),
  ),
  'special_code' => named(
    t('NearSide 不会拨打特殊代码。', 'NearSide does not dial special codes.'),
  ),
  'invalid_number' => t('这个号码无法拨打。', 'This number cannot be dialed.'),
  'unsupported' || 'calls_unavailable' => named(
    t(
      '这台手机暂时不能由 NearSide 打电话。',
      'NearSide cannot place calls on this phone right now.',
    ),
  ),
  _ => t('这边出了点岔子，过一会儿再试试。', 'Something went sideways. Try again in a bit.'),
};
