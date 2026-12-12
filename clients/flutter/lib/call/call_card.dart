import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../ui/theme.dart';
import 'call_controller.dart';
import 'call_session.dart';
import 'call_sheet.dart' show callReasonCopy;
import 'call_task.dart';
import '../ui/motion.dart';
import '../persona/persona.dart' show named;

/// Failures only the owner can fix, in the calls settings page.
const _setupReasons = {
  'voice_not_configured',
  'helper_unavailable',
  'companion_not_granted',
  'companion_refused',
  'phone_permission_denied',
};

/// One line of a finished call, read from the stored `phone_call` result.
class CallLine {
  const CallLine({required this.agent, required this.text, this.at});
  final bool agent;
  final String text;

  /// Seconds after the call connected; null for results stored before lines
  /// carried a time.
  final int? at;
}

/// What a card shows. Built from the live controller while the call runs and
/// from the stored tool result afterwards, so both look the same.
class CallCardState {
  const CallCardState({
    required this.callee,
    required this.status,
    this.live = false,
    this.canHangUp = false,
    this.talkingSince,
    this.seconds = 0,
    this.latest,
    this.hint,
    this.needsSetup = false,
    this.transcript = const [],
  });
  final String callee, status;

  /// The call is still going: the card opens the call sheet when tapped.
  final bool live, canHangUp;
  final DateTime? talkingSince;

  /// Connected time of a finished call.
  final int seconds;

  /// Newest line while talking.
  final CallLine? latest;

  /// One sentence on what the owner can do next.
  final String? hint;
  final bool needsSetup;
  final List<CallLine> transcript;

  /// From a stored `phone_call` result; null when it is not one.
  static CallCardState? fromResult(
    Map result,
    String Function(String, String) t, {
    String callee = '',
  }) {
    final status = result['status'];
    if (status is! String) return null;
    final reason = result['reason'] as String?;
    final lines = <CallLine>[
      for (final line in result['transcript'] as List? ?? const [])
        if (line is Map &&
            line['text'] is String &&
            (line['text'] as String).trim().isNotEmpty)
          CallLine(
            agent: line['speaker'] == 'nova',
            text: (line['text'] as String).trim(),
            at: line['at_seconds'] is num
                ? (line['at_seconds'] as num).toInt()
                : null,
          ),
    ];
    final retry = t(
      '可以晚点再让我打，或者换一家。',
      'I can try again later, or call another place.',
    );
    return CallCardState(
      callee: (result['callee'] as String?)?.trim().isNotEmpty == true
          ? (result['callee'] as String).trim()
          : callee,
      status: switch (status) {
        'completed' => t('通话结束', 'Call ended'),
        'timeLimit' => t('到时间了', 'Time limit reached'),
        'takenOver' => t('已由你接管', 'You took over'),
        'unanswered' => t('没人接', 'No answer'),
        'busy' => t('对方占线', 'Line busy'),
        'noVoice' => t('接通后没人说话', 'Nobody spoke'),
        'declined' => t('已取消', 'Cancelled'),
        _ => t('没打成', 'Did not go through'),
      },
      seconds: (result['connected_seconds'] as num?)?.toInt() ?? 0,
      hint: switch (status) {
        'unanswered' || 'busy' || 'noVoice' => retry,
        'failed' => callReasonCopy(reason, t),
        _ => null,
      },
      needsSetup: status == 'failed' && _setupReasons.contains(reason),
      transcript: lines,
    );
  }

  /// While the running `phone_call` request is being confirmed or its call is
  /// held; null before its proposal and once its call has ended, so an earlier
  /// call or an answered incoming one never shows here.
  static CallCardState? fromController(
    CallController calls,
    String Function(String, String) t, {
    String callee = '',
  }) {
    if (!calls.placing) return null;
    final proposal = calls.proposal;
    if (proposal != null) {
      return CallCardState(
        callee: _name(proposal.task, callee),
        status: t('等你确认', 'Waiting for you'),
        live: true,
      );
    }
    final session = calls.placedCall;
    if (session != null) {
      CallLine? latest;
      for (final c in session.captions.reversed) {
        if (c.text.trim().isEmpty) continue;
        latest = CallLine(agent: c.agent, text: c.text.trim());
        break;
      }
      final talking = session.stage == CallStage.talking;
      return CallCardState(
        callee: _name(session.task, callee),
        status: switch (session.stage) {
          CallStage.connecting => t('正在准备', 'Getting ready'),
          CallStage.dialing => t('正在拨号…', 'Dialing…'),
          CallStage.talking => t('通话中', 'On the call'),
          CallStage.ended => t('通话结束', 'Call ended'),
        },
        live: true,
        canHangUp: session.stage != CallStage.ended,
        talkingSince: talking ? session.talkingSince ?? DateTime.now() : null,
        latest: talking ? latest : null,
      );
    }
    return null;
  }

  static String _name(CallTask task, String fallback) => task.callee.isNotEmpty
      ? task.callee
      : (fallback.isNotEmpty ? fallback : task.number);
}

String _mmss(int seconds) =>
    '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';

/// A phone call inside the conversation: who, how it is going, and a way to
/// hang up while it runs; afterwards, how it ended and the transcript.
class CallCard extends StatefulWidget {
  const CallCard({
    super.key,
    required this.state,
    this.language = 'zh',
    this.onOpen,
    this.onHangUp,
    this.onSetUp,
  });
  final CallCardState state;
  final String language;

  /// Brings the call sheet back while the call runs.
  final VoidCallback? onOpen;
  final VoidCallback? onHangUp;

  /// Opens the calls settings page for a failure only the owner can fix.
  final VoidCallback? onSetUp;

  @override
  State<CallCard> createState() => _CallCardState();
}

class _CallCardState extends State<CallCard> {
  Timer? _tick;
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    _sync();
  }

  @override
  void didUpdateWidget(CallCard old) {
    super.didUpdateWidget(old);
    _sync();
  }

  void _sync() {
    if (widget.state.talkingSince == null) {
      _tick?.cancel();
      _tick = null;
    } else {
      _tick ??= Timer.periodic(const Duration(seconds: 1), (_) {
        if (mounted) setState(() {});
      });
    }
  }

  @override
  void dispose() {
    _tick?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final s = widget.state;
    final since = s.talkingSince;
    final clock = since != null
        ? _mmss(DateTime.now().difference(since).inSeconds.clamp(0, 86400))
        : s.seconds > 0
        ? _mmss(s.seconds)
        : null;
    final talking = since != null;
    final ended = !s.live;
    final body = Padding(
      padding: const EdgeInsets.all(14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 24,
                height: 24,
                decoration: BoxDecoration(
                  color: s.live ? Nova.voice : Nova.inset,
                  borderRadius: BorderRadius.circular(NovaRadius.control),
                ),
                child: Icon(
                  LucideIcons.phone,
                  size: 14,
                  color: s.live ? Nova.onAccent : Nova.voice,
                ),
              ),
              const SizedBox(width: 8),
              Text(t('打电话', 'Phone call'), style: NovaText.group),
              const Spacer(),
              if (clock != null)
                Text(
                  clock,
                  key: const ValueKey('callCard.clock'),
                  style: NovaText.group.copyWith(
                    color: talking ? Nova.voice : Nova.tertiary,
                    fontWeight: talking ? FontWeight.w600 : FontWeight.w500,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                ),
              if (s.live) ...[
                const SizedBox(width: 4),
                Icon(LucideIcons.chevronUp, size: 16, color: Nova.tertiary),
              ],
            ],
          ),
          const SizedBox(height: 10),
          Text.rich(
            TextSpan(
              children: [
                TextSpan(
                  text: s.callee,
                  style: NovaText.heading.copyWith(fontSize: 16),
                ),
                TextSpan(
                  text: ' · ${s.status}',
                  style: TextStyle(color: Nova.secondary, fontSize: 16),
                ),
              ],
            ),
          ),
          if (s.latest case final line?) ...[
            const SizedBox(height: 8),
            Text(
              '${line.agent ? named('NearSide') : t('对方', 'Them')}：${line.text}',
              key: const ValueKey('callCard.latest'),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 14,
                height: 1.5,
              ),
            ),
          ],
          if (s.hint case final hint?) ...[
            const SizedBox(height: 8),
            Text(
              hint,
              style: TextStyle(
                color: Nova.secondary,
                fontSize: 14,
                height: 1.5,
              ),
            ),
          ],
          if (s.canHangUp && widget.onHangUp != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: OutlinedButton(
                key: const ValueKey('callCard.hangUp'),
                style: OutlinedButton.styleFrom(
                  foregroundColor: Nova.red,
                  minimumSize: const Size(64, 36),
                  side: BorderSide(color: Nova.separator),
                ),
                onPressed: widget.onHangUp,
                child: Text(t('挂断', 'Hang up')),
              ),
            ),
          ],
          if (ended && s.needsSetup && widget.onSetUp != null) ...[
            const SizedBox(height: 10),
            Align(
              alignment: Alignment.centerRight,
              child: FilledButton(
                key: const ValueKey('callCard.setUp'),
                style: FilledButton.styleFrom(minimumSize: const Size(64, 36)),
                onPressed: widget.onSetUp,
                child: Text(t('重新设置', 'Set up again')),
              ),
            ),
          ],
          if (ended && s.transcript.isNotEmpty) ...[
            const SizedBox(height: 10),
            Divider(height: 1, color: Nova.separator),
            InkWell(
              key: const ValueKey('callCard.transcript'),
              onTap: () =>
                  showCallTranscript(context, s, language: widget.language),
              child: Container(
                constraints: const BoxConstraints(minHeight: 48),
                alignment: Alignment.centerLeft,
                child: Row(
                  children: [
                    Text(
                      t('对话记录', 'Transcript'),
                      style: TextStyle(color: Nova.accent, fontSize: 14),
                    ),
                    const Spacer(),
                    Icon(
                      LucideIcons.chevronRight,
                      size: 16,
                      color: Nova.accent,
                    ),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
    return Padding(
      padding: const EdgeInsets.only(bottom: 16),
      child: Material(
        color: Nova.cell,
        borderRadius: BorderRadius.circular(NovaRadius.panel),
        clipBehavior: Clip.antiAlias,
        child: s.live && widget.onOpen != null
            ? InkWell(
                key: const ValueKey('callCard.open'),
                onTap: widget.onOpen,
                child: body,
              )
            : body,
      ),
    );
  }
}

/// The finished call's lines, each with who spoke and when.
Future<void> showCallTranscript(
  BuildContext context,
  CallCardState call, {
  String language = 'zh',
}) {
  String t(String zh, String en) => language == 'zh' ? zh : en;
  return showNovaSheet<void>(
    context,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (context) => ConstrainedBox(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * .85,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Center(
            child: Container(
              margin: const EdgeInsets.only(top: 8),
              width: 36,
              height: 5,
              decoration: BoxDecoration(
                color: Nova.separator,
                borderRadius: BorderRadius.circular(3),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 14, 20, 4),
            child: Text(call.callee, style: NovaText.title),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
            child: Text(
              [
                if (call.seconds > 0)
                  '${t('通话', 'Talked')} ${_mmss(call.seconds)}',
                call.status,
              ].join(' · '),
              style: NovaText.caption,
            ),
          ),
          Flexible(
            child: ListView.separated(
              shrinkWrap: true,
              padding: const EdgeInsets.fromLTRB(20, 0, 20, 24),
              itemCount: call.transcript.length,
              separatorBuilder: (_, _) => const SizedBox(height: 16),
              itemBuilder: (_, i) {
                final line = call.transcript[i];
                return Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text.rich(
                      TextSpan(
                        children: [
                          TextSpan(
                            text: line.agent ? named('NearSide') : t('对方', 'Them'),
                            style: TextStyle(
                              color: line.agent ? Nova.voice : Nova.text,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                          if (line.at != null)
                            TextSpan(text: ' · ${_mmss(line.at!)}'),
                        ],
                      ),
                      style: NovaText.caption.copyWith(
                        fontFeatures: const [FontFeature.tabularFigures()],
                      ),
                    ),
                    const SizedBox(height: 4),
                    SelectableText(line.text, style: NovaText.body),
                  ],
                );
              },
            ),
          ),
        ],
      ),
    ),
  );
}
