import 'dart:math' as math;

import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import 'motion.dart';
import 'theme.dart';

/// What an approval asks, in words: the action, where, what it changes, and
/// the raw details folded away. Every "may NearSide do this?" in the app is drawn
/// from one of these by [ApprovalCard].
class ApprovalAsk {
  const ApprovalAsk({
    required this.icon,
    required this.title,
    required this.verb,
    this.facts = const [],
    this.preview = '',
    this.warning,
    this.details = const [],
    this.destructive = false,
  });

  final IconData icon;

  /// The action as a sentence: “在 Notion 页面末尾追加一段”.
  final String title;

  /// The allow button's verb: 追加 / 创建 / 提交 / 打开 / 删除.
  final String verb;

  /// Short label → value lines under the title (位置, 影响).
  final List<(String, String)> facts;

  /// The text that will be sent, shown in full on demand.
  final String preview;

  /// One line above everything else, e.g. “上次可能已经发出了”.
  final String? warning;

  /// The raw tool and arguments, behind 详情.
  final List<(String, String)> details;

  /// Allowing loses something (a delete): the button is red.
  final bool destructive;
}

/// The one approval card: inline where the request happened, never a modal.
class ApprovalCard extends StatefulWidget {
  const ApprovalCard({
    super.key,
    required this.ask,
    required this.language,
    required this.onAllow,
    required this.onDeny,
    this.scope,
    this.allowLabel,
    this.allowIcon,
    this.denyLabel,
    this.secondaryLabel,
    this.onSecondary,
    this.busy = false,
    this.note,
    this.error,
  });

  final ApprovalAsk ask;
  final String language;

  /// Null hides the allow button (another device must answer).
  final VoidCallback? onAllow;

  /// Null hides the deny button.
  final VoidCallback? onDeny;

  /// “只对这一次 · 2 分钟内有效”; null uses that default.
  final String? scope;

  /// Replaces [ApprovalAsk.verb], e.g. “用面容 ID 允许”.
  final String? allowLabel;
  final IconData? allowIcon;

  /// Replaces 不允许, e.g. 不做了.
  final String? denyLabel;

  /// A quieter third choice under the buttons (这个任务里都允许).
  final String? secondaryLabel;
  final VoidCallback? onSecondary;

  /// The answer is on its way: buttons rest, a spinner shows.
  final bool busy;

  /// A status line in place of the scope (请在另一台设备上确认).
  final String? note;
  final String? error;

  @override
  State<ApprovalCard> createState() => _ApprovalCardState();
}

class _ApprovalCardState extends State<ApprovalCard> {
  bool _details = false, _full = false;

  String t(String zh, String en) => widget.language == 'zh' ? zh : en;

  static const _previewLines = 5;

  @override
  Widget build(BuildContext context) {
    final ask = widget.ask;
    final scope =
        widget.note ??
        widget.scope ??
        t('只对这一次 · 2 分钟内有效', 'This time only · valid for 2 minutes');
    return Semantics(
      container: true,
      liveRegion: true,
      child: Container(
        decoration: BoxDecoration(
          color: Nova.dark ? Nova.cell : Nova.page,
          borderRadius: BorderRadius.circular(NovaRadius.bubble),
          border: Border.all(color: Nova.separator, width: .8),
          boxShadow: [
            if (!Nova.dark)
              BoxShadow(
                color: const Color(0xff1b2027).withValues(alpha: .05),
                blurRadius: 12,
                offset: const Offset(0, 2),
              ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Container(
                  width: 36,
                  height: 36,
                  decoration: BoxDecoration(
                    color: (ask.destructive ? Nova.red : Nova.accent)
                        .withValues(alpha: Nova.dark ? .18 : .10),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Icon(
                    ask.icon,
                    size: 18,
                    color: ask.destructive ? Nova.red : Nova.accentInk,
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Row(
                        children: [
                          Container(
                            width: 6,
                            height: 6,
                            decoration: BoxDecoration(
                              color: Nova.star,
                              shape: BoxShape.circle,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            t('等你允许', 'Waiting for you'),
                            style: TextStyle(
                              color: Nova.amber,
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 3),
                      Text(
                        ask.title,
                        style: TextStyle(
                          color: Nova.text,
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          height: 1.35,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
            if (ask.facts.isNotEmpty) ...[
              const SizedBox(height: 10),
              for (final (label, value) in ask.facts)
                Padding(
                  padding: const EdgeInsets.only(left: 48, bottom: 4),
                  child: Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      SizedBox(
                        width: 56,
                        child: Text(
                          label,
                          style: TextStyle(
                            color: Nova.tertiary,
                            fontSize: 14,
                            height: 1.4,
                          ),
                        ),
                      ),
                      Expanded(
                        child: Text(
                          value,
                          style: TextStyle(
                            color: Nova.secondary,
                            fontSize: 14,
                            height: 1.4,
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
            ],
            if (ask.warning != null) ...[
              const SizedBox(height: 10),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: const EdgeInsets.only(top: 2),
                    child: Icon(
                      LucideIcons.triangleAlert,
                      size: 14,
                      color: Nova.red,
                    ),
                  ),
                  const SizedBox(width: 6),
                  Expanded(
                    child: Text(
                      ask.warning!,
                      key: const ValueKey('approval.prior_unknown'),
                      style: TextStyle(
                        color: Nova.red,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
            ],
            if (ask.preview.isNotEmpty) ...[
              const SizedBox(height: 10),
              _preview(ask.preview),
            ],
            if (ask.details.isNotEmpty) _detailsBlock(ask.details),
            const SizedBox(height: 12),
            _buttons(),
            if (widget.secondaryLabel != null && widget.onSecondary != null)
              Center(
                child: CupertinoButton(
                  key: const ValueKey('approval.secondary'),
                  minimumSize: const Size(44, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 12),
                  onPressed: widget.busy ? null : widget.onSecondary,
                  child: Text(
                    widget.secondaryLabel!,
                    style: TextStyle(
                      fontSize: 14,
                      fontWeight: FontWeight.w500,
                      color: widget.busy ? Nova.tertiary : Nova.accent,
                    ),
                  ),
                ),
              ),
            const SizedBox(height: 8),
            Row(
              mainAxisAlignment: MainAxisAlignment.center,
              children: [
                if (widget.busy) ...[
                  const CupertinoActivityIndicator(radius: 6),
                  const SizedBox(width: 6),
                ],
                Flexible(
                  child: Text(
                    widget.busy ? t('正在送达…', 'Sending…') : scope,
                    textAlign: TextAlign.center,
                    style: TextStyle(color: Nova.tertiary, fontSize: 12),
                  ),
                ),
              ],
            ),
            if (widget.error != null)
              Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  widget.error!,
                  textAlign: TextAlign.center,
                  style: TextStyle(color: Nova.red, fontSize: 13),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _preview(String text) {
    final style = TextStyle(color: Nova.text, fontSize: 13.5, height: 1.5);
    return LayoutBuilder(
      builder: (context, box) {
        final painter = TextPainter(
          text: TextSpan(text: text, style: style),
          maxLines: _previewLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: math.max(0, box.maxWidth - 24));
        final long = painter.didExceedMaxLines;
        painter.dispose();
        return Container(
          key: const ValueKey('approval.preview'),
          decoration: BoxDecoration(
            color: Nova.inset,
            borderRadius: BorderRadius.circular(NovaRadius.panel),
          ),
          padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              _NovaSize(
                child: _full || !long
                    ? SelectableText(text, style: style)
                    : ShaderMask(
                        blendMode: BlendMode.dstIn,
                        shaderCallback: (r) => const LinearGradient(
                          begin: Alignment.topCenter,
                          end: Alignment.bottomCenter,
                          colors: [
                            Colors.white,
                            Colors.white,
                            Colors.transparent,
                          ],
                          stops: [0, .62, 1],
                        ).createShader(r),
                        child: Text(
                          text,
                          style: style,
                          maxLines: _previewLines,
                          overflow: TextOverflow.clip,
                        ),
                      ),
              ),
              if (long)
                GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTap: () => setState(() => _full = !_full),
                  child: Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: Text(
                      _full
                          ? t('收起', 'Show less')
                          : t(
                              '看全文（共 ${text.characters.length} 字）',
                              'Show all (${text.characters.length} characters)',
                            ),
                      style: TextStyle(
                        color: Nova.accent,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ),
            ],
          ),
        );
      },
    );
  }

  Widget _detailsBlock(List<(String, String)> details) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Align(
        alignment: Alignment.centerLeft,
        child: CupertinoButton(
          key: const ValueKey('approval.details'),
          padding: const EdgeInsets.only(top: 8, right: 12),
          minimumSize: const Size(44, 36),
          onPressed: () => setState(() => _details = !_details),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                t('详情', 'Details'),
                style: TextStyle(
                  color: Nova.secondary,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
              const SizedBox(width: 2),
              NovaChevron(open: _details, size: 14, color: Nova.secondary),
            ],
          ),
        ),
      ),
      _NovaSize(
        child: !_details
            ? const SizedBox(width: double.infinity)
            : Container(
                key: const ValueKey('approval.details.body'),
                margin: const EdgeInsets.only(top: 2),
                padding: const EdgeInsets.all(10),
                constraints: const BoxConstraints(maxHeight: 240),
                decoration: BoxDecoration(
                  color: Nova.inset,
                  borderRadius: BorderRadius.circular(NovaRadius.control),
                ),
                child: SingleChildScrollView(
                  child: SelectableText.rich(
                    TextSpan(
                      children: [
                        for (final (i, (key, value)) in details.indexed) ...[
                          if (i > 0) const TextSpan(text: '\n'),
                          TextSpan(
                            text: '$key  ',
                            style: TextStyle(color: Nova.tertiary),
                          ),
                          TextSpan(text: value),
                        ],
                      ],
                    ),
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 12,
                      height: 1.5,
                      fontFamily: 'Menlo',
                      fontFamilyFallback: const ['monospace'],
                    ),
                  ),
                ),
              ),
      ),
    ],
  );

  Widget _buttons() {
    final allow = widget.onAllow;
    final deny = widget.onDeny;
    final label = widget.allowLabel ?? widget.ask.verb;
    final tint = widget.ask.destructive ? Nova.red : Nova.accent;
    Widget button({
      required Key key,
      required String text,
      required VoidCallback? onPressed,
      required bool primary,
      IconData? icon,
    }) => Expanded(
      child: SizedBox(
        height: 44,
        child: FilledButton(
          key: key,
          onPressed: widget.busy ? null : onPressed,
          style: FilledButton.styleFrom(
            backgroundColor: primary ? tint : Nova.inset,
            foregroundColor: primary ? Nova.onAccent : Nova.text,
            disabledBackgroundColor: (primary ? tint : Nova.inset).withValues(
              alpha: .45,
            ),
            disabledForegroundColor: (primary ? Nova.onAccent : Nova.text)
                .withValues(alpha: .7),
            elevation: 0,
            padding: const EdgeInsets.symmetric(horizontal: 12),
            textStyle: const TextStyle(
              fontFamily: 'CupertinoSystemText',
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.center,
            mainAxisSize: MainAxisSize.min,
            children: [
              if (icon != null) ...[
                Icon(icon, size: 17),
                const SizedBox(width: 6),
              ],
              Flexible(child: Text(text, overflow: TextOverflow.ellipsis)),
            ],
          ),
        ),
      ),
    );
    return Row(
      children: [
        if (deny != null)
          button(
            key: const ValueKey('approval.deny'),
            text: widget.denyLabel ?? t('不允许', 'Don’t allow'),
            onPressed: deny,
            primary: false,
          ),
        if (deny != null && allow != null) const SizedBox(width: 10),
        if (allow != null)
          button(
            key: const ValueKey('approval.allow'),
            text: label,
            onPressed: allow,
            primary: true,
            icon: widget.allowIcon,
          ),
      ],
    );
  }
}

enum ApprovalOutcome { allowed, denied, expired }

/// What an answered card folds into: one line that stays in the chat.
class ApprovalRecord extends StatelessWidget {
  const ApprovalRecord({
    super.key,
    required this.outcome,
    required this.text,
    this.actionLabel,
    this.onAction,
    this.onClose,
    this.closeTooltip,
  });

  final ApprovalOutcome outcome;
  final String text;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback? onClose;
  final String? closeTooltip;

  @override
  Widget build(BuildContext context) {
    final (icon, color) = switch (outcome) {
      ApprovalOutcome.allowed => (LucideIcons.circleCheck, Nova.ok),
      ApprovalOutcome.denied => (LucideIcons.circleX, Nova.tertiary),
      ApprovalOutcome.expired => (LucideIcons.clock3, Nova.tertiary),
    };
    return Semantics(
      liveRegion: true,
      child: Container(
        constraints: const BoxConstraints(minHeight: 44),
        padding: const EdgeInsets.only(left: 12),
        decoration: BoxDecoration(
          color: Nova.cell,
          borderRadius: BorderRadius.circular(NovaRadius.panel),
        ),
        child: Row(
          children: [
            Icon(icon, size: 16, color: color),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: TextStyle(color: Nova.secondary, fontSize: 14),
              ),
            ),
            if (actionLabel != null && onAction != null)
              CupertinoButton(
                minimumSize: const Size(44, 44),
                padding: const EdgeInsets.symmetric(horizontal: 12),
                onPressed: onAction,
                child: Text(
                  actionLabel!,
                  style: TextStyle(
                    color: Nova.accent,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              )
            else if (onClose != null)
              IconButton(
                tooltip: closeTooltip,
                icon: Icon(LucideIcons.x, size: 16, color: Nova.tertiary),
                onPressed: onClose,
              )
            else
              const SizedBox(width: 12),
          ],
        ),
      ),
    );
  }
}

/// Opening and closing on the content band; under Reduce Motion the size
/// simply changes (a zero-length AnimatedSize asserts).
class _NovaSize extends StatelessWidget {
  const _NovaSize({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) => NovaMotion.of(context).reduced
      ? child
      : AnimatedSize(
          duration: NovaMotion.base,
          curve: NovaMotion.enter,
          alignment: Alignment.topCenter,
          child: child,
        );
}
