import 'package:flutter/material.dart';

import '../sync/local_auth.dart';
import '../sync/space_approvals.dart';
import '../sync/work_log.dart' show ClaimStanding;
import 'theme.dart';

/// 15 §P5, board A ②: approvals from any device of the Space, on every device
/// at once. The first answer wins; a card answered elsewhere folds into one
/// line. A critical operation is approved with Face ID (or Touch ID, or the
/// passcode) here; the device that asked never approves its own.
class SpaceApprovalCards extends StatefulWidget {
  const SpaceApprovalCards({
    super.key,
    required this.approvals,
    required this.names,
    this.language = 'zh',
    this.auth = const LocalAuth(),
    this.margin = const EdgeInsets.fromLTRB(16, 4, 16, 8),
  });
  final SpaceApprovals approvals;

  /// Member device names from the settings log.
  final Map<String, String> Function() names;
  final String language;
  final LocalAuth auth;
  final EdgeInsetsGeometry margin;

  @override
  State<SpaceApprovalCards> createState() => _SpaceApprovalCardsState();
}

class _SpaceApprovalCardsState extends State<SpaceApprovalCards> {
  String kind = 'none';
  final busy = <String>{}, closed = <String>{}, seen = <String>{};
  final errors = <String, String>{};
  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  @override
  void initState() {
    super.initState();
    widget.approvals.addListener(_changed);
    _readKind();
  }

  void _readKind() {
    final auth = widget.auth;
    auth.kind().then((v) {
      if (mounted && identical(auth, widget.auth)) setState(() => kind = v);
    });
  }

  @override
  void didUpdateWidget(SpaceApprovalCards old) {
    super.didUpdateWidget(old);
    if (!identical(old.approvals, widget.approvals)) {
      old.approvals.removeListener(_changed);
      widget.approvals.addListener(_changed);
    }
    if (!identical(old.auth, widget.auth)) _readKind();
  }

  @override
  void dispose() {
    widget.approvals.removeListener(_changed);
    super.dispose();
  }

  void _changed() {
    if (mounted) setState(() {});
  }

  String _name(String device) {
    if (device == widget.approvals.model?.device) {
      return t('这台手机', 'this phone');
    }
    return widget.names()[device] ?? device;
  }

  String get _authVerb => switch (kind) {
    'face' => t('用面容 ID 允许', 'Allow with Face ID'),
    'touch' => t('用触控 ID 允许', 'Allow with Touch ID'),
    _ => t('用锁屏密码允许', 'Allow with passcode'),
  };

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
      var refusal = widget.approvals.answer(id, decision, forTask: forTask);
      if (refusal == 'local_auth_required') {
        final bound = widget.approvals.model;
        final ok = await widget.auth.authenticate(
          t('允许：${card.ask.summary}', 'Allow: ${card.ask.summary}'),
        );
        // Consent was for this Space's request: if the binding changed during
        // the prompt, nothing is approved.
        if (!mounted) return;
        if (!identical(bound, widget.approvals.model)) {
          refusal = 'local_auth_failed';
        } else {
          refusal = ok
              ? widget.approvals.answer(id, decision, verified: true)
              : 'local_auth_failed';
        }
      }
      if (refusal != null && mounted) {
        setState(
          () => errors[id] = switch (refusal) {
            'local_auth_failed' => t(
              '没有通过验证，未允许',
              'Not verified; not allowed.',
            ),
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
    final cards = [
      for (final c in widget.approvals.cards())
        if (c.kind != 'start') c,
    ];
    // An answered card folds into one line only where it was seen waiting.
    for (final c in cards) {
      if (c.state != ApprovalCardState.answered) seen.add(c.approval);
    }
    final shown = [
      for (final c in cards)
        if (c.state != ApprovalCardState.answered ||
            seen.contains(c.approval) && !closed.contains(c.approval))
          c,
    ];
    if (shown.isEmpty) return const SizedBox.shrink();
    // Several cards never push the page away: the list scrolls within a
    // bounded height, so every card's buttons stay reachable.
    return Padding(
      padding: widget.margin,
      child: ConstrainedBox(
        constraints: BoxConstraints(
          maxHeight: MediaQuery.sizeOf(context).height * .45,
        ),
        child: SingleChildScrollView(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              for (final c in shown)
                c.state == ApprovalCardState.answered ? _folded(c) : _card(c),
            ],
          ),
        ),
      ),
    );
  }

  Widget _folded(ApprovalCard c) {
    final where = _name(c.answeredBy ?? '');
    final text = c.decision == 'approve'
        ? t(
            '已在$where上允许 · ${c.ask.summary}',
            'Allowed on $where · ${c.ask.summary}',
          )
        : t(
            '已在$where上拒绝 · ${c.ask.summary}',
            'Declined on $where · ${c.ask.summary}',
          );
    return Semantics(
      liveRegion: true,
      child: Row(
        key: ValueKey('approval-folded-${c.approval}'),
        children: [
          Expanded(
            child: Text(
              text,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(color: Nova.secondary, fontSize: 14),
            ),
          ),
          IconButton(
            tooltip: t('收起', 'Dismiss'),
            icon: Icon(Icons.close, size: 18, color: Nova.tertiary),
            onPressed: () => setState(() => closed.add(c.approval)),
          ),
        ],
      ),
    );
  }

  Widget _card(ApprovalCard c) {
    final released = c.state == ApprovalCardState.released;
    final waiting =
        busy.contains(c.approval) || c.standing == ClaimStanding.pending;
    final from = _name(c.from);
    // Q16: the device that asked never approves its own critical operation;
    // a phone that cannot verify its owner leaves it to another device.
    final elsewhere = c.critical && (!c.answerable || kind == 'none');
    final error = errors[c.approval];
    return Padding(
      key: ValueKey('approval-${c.approval}'),
      padding: const EdgeInsets.only(bottom: 8),
      child: Semantics(
        container: true,
        liveRegion: true,
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: (c.critical ? Nova.red : Nova.star).withValues(alpha: .10),
            borderRadius: BorderRadius.circular(14),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 12, 14, 10),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  t(
                    '$from 想${c.ask.summary}',
                    '$from wants to: ${c.ask.summary}',
                  ),
                  style: TextStyle(
                    color: Nova.text,
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    height: 1.35,
                  ),
                ),
                if (c.ask.title != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Text(
                      c.ask.title!,
                      style: TextStyle(color: Nova.secondary, fontSize: 14),
                    ),
                  ),
                if (released)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      t(
                        '等了 15 分钟，任务先停下了，$from 已释放工作区。允许后从头再做。',
                        'After 15 minutes the task stopped and $from let its workspace go. Allowing now starts it over.',
                      ),
                      style: TextStyle(color: Nova.secondary, fontSize: 14),
                    ),
                  ),
                if (c.ask.detail != null)
                  Container(
                    margin: const EdgeInsets.only(top: 8),
                    padding: const EdgeInsets.symmetric(
                      horizontal: 10,
                      vertical: 6,
                    ),
                    constraints: const BoxConstraints(maxHeight: 96),
                    decoration: BoxDecoration(
                      color: Nova.inset,
                      borderRadius: BorderRadius.circular(NovaRadius.control),
                    ),
                    child: SingleChildScrollView(
                      child: Text(
                        c.ask.detail!,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 13,
                          fontFamily: 'Menlo',
                          fontFamilyFallback: const ['monospace'],
                        ),
                      ),
                    ),
                  ),
                const SizedBox(height: 8),
                Wrap(
                  spacing: 8,
                  runSpacing: 4,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    if (elsewhere) ...[
                      Text(
                        t('请在另一台设备上确认', 'Confirm on another device'),
                        style: TextStyle(color: Nova.secondary, fontSize: 14),
                      ),
                      if (c.answerable)
                        TextButton(
                          onPressed: waiting ? null : () => _answer(c, 'deny'),
                          child: Text(t('不允许', 'Don’t allow')),
                        ),
                    ] else ...[
                      FilledButton(
                        onPressed: waiting ? null : () => _answer(c, 'approve'),
                        child: Text(
                          released
                              ? t('允许并重做', 'Allow and redo')
                              : c.critical
                              ? _authVerb
                              : t('允许', 'Allow'),
                        ),
                      ),
                      OutlinedButton(
                        onPressed: waiting ? null : () => _answer(c, 'deny'),
                        child: Text(
                          released
                              ? t('不做了', 'Drop it')
                              : t('不允许', 'Don’t allow'),
                        ),
                      ),
                      if (!c.critical && !released && c.task != null)
                        TextButton(
                          onPressed: waiting
                              ? null
                              : () => _answer(c, 'approve', forTask: true),
                          child: Text(t('这个任务里都允许', 'Allow for this task')),
                        ),
                    ],
                    if (c.standing == ClaimStanding.pending)
                      Text(
                        t('正在送达…', 'Sending…'),
                        style: TextStyle(color: Nova.tertiary, fontSize: 13),
                      ),
                  ],
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      error,
                      style: TextStyle(color: Nova.red, fontSize: 13),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
