import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';

import '../sync/space_approvals.dart';
import '../sync/work_log.dart' show ClaimStanding;
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'approval_card.dart' as ui;
import 'home_tab_bar.dart' show homeTabBarExtent;
import 'theme.dart';

/// 15 §P5, board A ②: approvals from any device of the Space, on every device
/// at once. The first answer wins. Board 12-09: drawn in the app's own layer
/// above every route, one card at a time over a scrim, just above the tab
/// bar; an answer the person saw waiting becomes a toast that goes by
/// itself. A critical operation (deleting, sudo, rewriting git history) asks
/// every time and is never covered by "allow for this task"; the device that
/// asked never approves its own.
class SpaceApprovalCards extends StatefulWidget {
  const SpaceApprovalCards({
    super.key,
    required this.approvals,
    required this.names,
    this.language = 'zh',
    this.toastFor = const Duration(milliseconds: 2500),
  });
  final SpaceApprovals approvals;

  /// Member device names from the settings log.
  final Map<String, String> Function() names;
  final String language;
  final Duration toastFor;

  @override
  State<SpaceApprovalCards> createState() => _SpaceApprovalCardsState();
}

class _SpaceApprovalCardsState extends State<SpaceApprovalCards> {
  final busy = <String>{}, seen = <String>{}, toasted = <String>{};
  String? toast;
  Timer? _toastTimer;
  final errors = <String, String>{};
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    widget.approvals.addListener(_changed);
  }

  @override
  void didUpdateWidget(SpaceApprovalCards old) {
    super.didUpdateWidget(old);
    if (!identical(old.approvals, widget.approvals)) {
      old.approvals.removeListener(_changed);
      widget.approvals.addListener(_changed);
    }
  }

  @override
  void dispose() {
    widget.approvals.removeListener(_changed);
    _toastTimer?.cancel();
    super.dispose();
  }

  void _changed() {
    if (!mounted) return;
    // An answer to a card seen waiting here becomes a toast, once.
    for (final c in widget.approvals.cards()) {
      if (c.state != ApprovalCardState.answered) continue;
      if (!seen.contains(c.approval) || !toasted.add(c.approval)) continue;
      _showToast(_toastText(c));
    }
    // The Space can unbind while the tree is being torn down (a Space
    // switch): rebuild after the frame instead of during it.
    final phase = SchedulerBinding.instance.schedulerPhase;
    if (phase == SchedulerPhase.persistentCallbacks ||
        phase == SchedulerPhase.midFrameMicrotasks) {
      SchedulerBinding.instance.addPostFrameCallback((_) {
        if (mounted) setState(() {});
      });
      return;
    }
    setState(() {});
  }

  void _showToast(String text) {
    _toastTimer?.cancel();
    toast = text;
    _toastTimer = Timer(widget.toastFor, () {
      if (mounted) setState(() => toast = null);
    });
  }

  String _toastText(ApprovalCard c) {
    final where = _name(c.answeredBy ?? '');
    if (c.decision != 'approve') {
      return t(
        '已在$where上拒绝 · ${c.ask.summary}',
        'Declined on $where · ${c.ask.summary}',
      );
    }
    if (c.forTask) {
      return t('已允许 · 这个任务里的命令不再问', 'Allowed · no more asks in this task');
    }
    return t(
      '已在$where上允许 · ${c.ask.summary}',
      'Allowed on $where · ${c.ask.summary}',
    );
  }

  String _name(String device) {
    if (device == widget.approvals.model?.device) {
      return t('这台手机', 'this phone');
    }
    return widget.names()[device] ?? device;
  }

  Future<void> _answer(
    ApprovalCard card,
    String decision, {
    bool forTask = false,
  }) async {
    final id = card.approval;
    if (busy.contains(id)) return;
    setState(() {
      busy.add(id);
      errors.remove(id);
    });
    try {
      final refusal = widget.approvals.answer(id, decision, forTask: forTask);
      if (refusal != null && mounted) {
        setState(
          () => errors[id] = switch (refusal) {
            'answered' => t('已经有设备答复了', 'Another device already answered.'),
            _ => t('没有送出，请稍后再试', 'Couldn’t send. Try again later.'),
          },
        );
      }
    } finally {
      if (mounted) setState(() => busy.remove(id));
    }
  }

  @override
  Widget build(BuildContext context) {
    // A delegated task's "still want it?" is answered on its task card.
    final open = [
      for (final c in widget.approvals.cards())
        if (c.kind != 'start' && c.state != ApprovalCardState.answered) c,
    ];
    // Only a card this device can answer takes the screen; a fresh request
    // goes before one whose hold ran out. This phone's own critical request
    // waits for another device in a quiet line that blocks nothing.
    final waiting = [
      for (final c in open)
        if (c.answerable && c.state != ApprovalCardState.released) c,
      for (final c in open)
        if (c.answerable && c.state == ApprovalCardState.released) c,
    ];
    final elsewhere = [
      for (final c in open)
        if (!c.answerable) c,
    ];
    final media = MediaQuery.of(context);
    final card = waiting.isEmpty ? null : waiting.first;
    // A toast only for an answer to the card the person actually saw. A new
    // card puts the keyboard away, so the card always has room to show.
    if (card != null && seen.add(card.approval)) {
      // Only the field focused when the card came, and only if it still is.
      final focused = FocusManager.instance.primaryFocus;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && focused != null && focused.hasPrimaryFocus) {
          focused.unfocus();
        }
      });
    }
    final bottom = homeTabBarExtent(media.padding.bottom) + 6;
    // Never taller than the room above it, so the command stays readable
    // in landscape too.
    final room = math.max(
      0.0,
      media.size.height - bottom - media.padding.top - 12,
    );
    return Stack(
      children: [
        if (card != null) ...[
          // Dims whatever page is showing; a stray tap never dismisses.
          Positioned.fill(
            child: ModalBarrier(
              key: const ValueKey('approval.scrim'),
              dismissible: false,
              color: const Color(0xff12161e).withValues(alpha: .32),
            ),
          ),
          Positioned(
            left: 10,
            right: 10,
            bottom: bottom,
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.min(media.size.height * .6, room),
              ),
              child: Material(
                type: MaterialType.transparency,
                child: SingleChildScrollView(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.end,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      if (waiting.length > 1)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 6, right: 6),
                          child: _pill(
                            t(
                              '还有 ${waiting.length - 1} 条',
                              '${waiting.length - 1} more',
                            ),
                          ),
                        ),
                      DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(
                            NovaRadius.bubble,
                          ),
                          boxShadow: [
                            BoxShadow(
                              color: const Color(
                                0xff0a1428,
                              ).withValues(alpha: .28),
                              blurRadius: 40,
                              offset: const Offset(0, 14),
                            ),
                          ],
                        ),
                        child: _card(card),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ],
        if (card == null && toast == null && elsewhere.isNotEmpty)
          _waitingElsewhere(media, elsewhere.first),
        if (toast case final text?)
          Positioned(
            top: media.padding.top + 8,
            left: 16,
            right: 16,
            child: IgnorePointer(
              child: Center(
                child: Semantics(
                  liveRegion: true,
                  child: Container(
                    key: const ValueKey('approval.toast'),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0xff1b2027).withValues(alpha: .88),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          LucideIcons.circleCheck,
                          size: 16,
                          color: Color(0xff7ee2a0),
                        ),
                        const SizedBox(width: 6),
                        Flexible(
                          child: Text(
                            text,
                            style: const TextStyle(
                              color: Colors.white,
                              fontSize: 14,
                              decoration: TextDecoration.none,
                              fontWeight: FontWeight.w400,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  Widget _waitingElsewhere(MediaQueryData media, ApprovalCard c) => Positioned(
    top: media.padding.top + 8,
    left: 16,
    right: 16,
    child: IgnorePointer(
      child: Center(
        child: Container(
          key: ValueKey('approval-elsewhere-${c.approval}'),
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
          decoration: BoxDecoration(
            color: Nova.dark ? Nova.cell : Nova.page,
            borderRadius: BorderRadius.circular(20),
            boxShadow: [
              BoxShadow(
                color: const Color(0xff0a1428).withValues(alpha: .12),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: Text(
            t(
              '等另一台设备确认 · ${c.ask.summary}',
              'Waiting for another device · ${c.ask.summary}',
            ),
            style: TextStyle(
              color: Nova.secondary,
              fontSize: 14,
              decoration: TextDecoration.none,
              fontWeight: FontWeight.w400,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _pill(String text) => Container(
    padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 3),
    decoration: BoxDecoration(
      color: Nova.dark ? Nova.cell : Nova.page,
      borderRadius: BorderRadius.circular(12),
    ),
    child: Text(text, style: TextStyle(color: Nova.secondary, fontSize: 12.5)),
  );

  Widget _card(ApprovalCard c) {
    final released = c.state == ApprovalCardState.released;
    final waiting =
        busy.contains(c.approval) || c.standing == ClaimStanding.pending;
    final from = _name(c.from);
    // Q16: the device that asked never approves its own critical operation.
    final elsewhere = c.critical && !c.answerable;
    return KeyedSubtree(
      key: ValueKey('approval-${c.approval}'),
      child: ui.ApprovalCard(
        ask: ui.ApprovalAsk(
          icon: LucideIcons.laptop,
          title: t(
            '$from 想${c.ask.summary}',
            '$from wants to: ${c.ask.summary}',
          ),
          verb: t('允许', 'Allow'),
          facts: [
            if (c.ask.title != null) (t('对象', 'Item'), c.ask.title!),
            if (released)
              (
                t('说明', 'Note'),
                t(
                  '等了 15 分钟，任务先停下了，$from 已释放工作区。允许后从头再做。',
                  'After 15 minutes the task stopped and $from let its workspace go. Allowing now starts it over.',
                ),
              ),
          ],
          // The command itself is what is approved: shown, not folded.
          preview: c.ask.detail ?? '',
          warning: c.critical && !released
              ? t(
                  '会删除文件或改动系统，每次都会问你',
                  'This deletes files or changes the system. You’ll be asked every time.',
                )
              : null,
          destructive: c.critical && !released,
        ),
        language: widget.language,
        scope: t('只对这一次', 'This time only'),
        note: elsewhere ? t('请在另一台设备上确认', 'Confirm on another device') : null,
        allowLabel: released ? t('允许并重做', 'Allow and redo') : null,
        denyLabel: released ? t('不做了', 'Drop it') : null,
        onAllow: elsewhere ? null : () => _answer(c, 'approve'),
        onDeny: elsewhere && !c.answerable ? null : () => _answer(c, 'deny'),
        secondaryLabel: !c.critical && !released && c.task != null
            ? t('这个任务里都允许', 'Allow for this task')
            : null,
        onSecondary: () => _answer(c, 'approve', forTask: true),
        busy: waiting,
        error: errors[c.approval],
      ),
    );
  }
}
