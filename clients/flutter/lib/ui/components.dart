import 'dart:async';

import 'dart:math' as math;
import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'local_dialog.dart';
import 'strings.dart';
import 'theme.dart';

/// iOS inset-grouped section in Nova colours.
class NovaSection extends StatelessWidget {
  const NovaSection({
    super.key,
    required this.children,
    this.header,
    this.footer,
    this.trailing,
    this.onHeaderTap,
    this.surface,
    this.margin = const EdgeInsets.fromLTRB(16, 0, 16, 10),
  });
  final List<Widget> children;
  final String? header, footer;
  final Widget? trailing;
  final VoidCallback? onHeaderTap;
  final EdgeInsetsGeometry margin;

  /// Row background, [Nova.cell] by default; use [Nova.sheetCell] when the
  /// section sits on [Nova.sheet].
  final Color? surface;
  @override
  Widget build(BuildContext context) => CupertinoListSection.insetGrouped(
    backgroundColor: Colors.transparent,
    decoration: BoxDecoration(
      color: surface ?? Nova.cell,
      borderRadius: BorderRadius.circular(NovaRadius.panel),
    ),
    separatorColor: Nova.separator,
    margin: margin,
    header: header == null
        ? null
        : GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: onHeaderTap,
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    header!,
                    style: TextStyle(
                      color: Nova.secondary,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
                ?trailing,
              ],
            ),
          ),
    footer: footer == null
        ? null
        : Text(footer!, style: TextStyle(color: Nova.secondary, fontSize: 13)),
    children: children,
  );
}

class NovaTile extends StatelessWidget {
  const NovaTile({
    super.key,
    required this.title,
    this.subtitle,
    this.leading,
    this.trailing,
    this.onTap,
    this.titleLines = 3,
    this.surface,
  });
  final String title;
  final Widget? subtitle, leading, trailing;
  final VoidCallback? onTap;
  final int titleLines;
  final Color? surface;
  @override
  Widget build(BuildContext context) => CupertinoListTile(
    backgroundColor: surface ?? Nova.cell,
    backgroundColorActivated: Nova.cellPressed,
    padding: const EdgeInsetsDirectional.fromSTEB(16, 11, 14, 11),
    leadingSize: 26,
    leadingToTitle: 12,
    leading: leading,
    title: Text(
      title,
      maxLines: titleLines,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(color: Nova.text, fontSize: 16, height: 1.3),
    ),
    subtitle: subtitle == null
        ? null
        : DefaultTextStyle.merge(
            style: TextStyle(color: Nova.secondary, fontSize: 13, height: 1.35),
            maxLines: 3,
            overflow: TextOverflow.ellipsis,
            child: Padding(
              padding: const EdgeInsets.only(top: 3),
              child: subtitle!,
            ),
          ),
    trailing: trailing,
    onTap: onTap,
  );
}

/// Secondary line made of short parts; urgent parts render in amber.
class MetaLine extends StatelessWidget {
  const MetaLine(this.parts, {super.key, this.urgent = const {}});
  final List<String?> parts;
  final Set<String> urgent;
  @override
  Widget build(BuildContext context) {
    final visible = parts.whereType<String>().where((p) => p.isNotEmpty);
    return Text.rich(
      TextSpan(
        children: [
          for (final (i, part) in visible.indexed) ...[
            if (i > 0) const TextSpan(text: ' · '),
            TextSpan(
              text: part,
              style: urgent.contains(part)
                  ? TextStyle(color: Nova.amber)
                  : null,
            ),
          ],
        ],
      ),
    );
  }
}

class RoundCheck extends StatelessWidget {
  const RoundCheck({super.key, required this.value, this.onChanged});
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) => Semantics(
    checked: value,
    button: true,
    enabled: onChanged != null,
    child: GestureDetector(
      behavior: HitTestBehavior.opaque,
      onTap: onChanged == null ? null : () => onChanged!(!value),
      child: SizedBox(
        width: 26,
        height: 26,
        child: Center(
          child: AnimatedContainer(
            duration: const Duration(milliseconds: 160),
            width: 22,
            height: 22,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: value ? Nova.accent : Colors.transparent,
              border: Border.all(
                color: value
                    ? Nova.accent
                    : onChanged == null
                    ? Nova.tertiary
                    : Nova.secondary,
                width: 1.6,
              ),
            ),
            child: value
                ? Icon(LucideIcons.check, size: 15, color: Nova.onAccent)
                : null,
          ),
        ),
      ),
    ),
  );
}

class ProgressRing extends StatelessWidget {
  const ProgressRing({super.key, required this.done, required this.total});
  final num done, total;
  @override
  Widget build(BuildContext context) => SizedBox(
    width: 26,
    height: 26,
    child: CustomPaint(
      painter: _Ring(total > 0 ? (done / total).clamp(0, 1).toDouble() : 0),
    ),
  );
}

class _Ring extends CustomPainter {
  _Ring(this.value);
  final double value;
  @override
  void paint(Canvas canvas, Size size) {
    final rect = Offset.zero & size;
    final paint = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.6
      ..strokeCap = StrokeCap.round;
    canvas.drawArc(
      rect.deflate(2),
      0,
      math.pi * 2,
      false,
      paint..color = Nova.separator,
    );
    if (value > 0) {
      canvas.drawArc(
        rect.deflate(2),
        -math.pi / 2,
        math.pi * 2 * value,
        false,
        paint..color = Nova.accent,
      );
    }
  }

  @override
  bool shouldRepaint(_Ring old) => old.value != value;
}

/// Quiet empty state inside a grouped list. With a [title] it becomes a
/// friendlier invitation: a bigger glyph, a line in Nova's voice, and up to
/// two [actions] (the first filled, the rest as text buttons).
class EmptyNote extends StatelessWidget {
  const EmptyNote(
    this.text, {
    super.key,
    this.icon,
    this.glyph,
    this.title,
    this.actions = const [],
  });
  final String text;
  final IconData? icon;

  /// Drawn in place of [icon].
  final Widget? glyph;
  final String? title;
  final List<({String label, VoidCallback? onPressed})> actions;

  @override
  Widget build(BuildContext context) => Padding(
    padding: title == null
        ? const EdgeInsets.fromLTRB(32, 28, 32, 24)
        : const EdgeInsets.fromLTRB(32, 40, 32, 28),
    child: Column(
      children: [
        if (glyph case final glyph?)
          glyph
        else if (icon != null)
          Icon(icon, size: 30, color: Nova.tertiary),
        if (icon != null || glyph != null)
          SizedBox(height: title == null ? 10 : 16),
        if (title case final title?) ...[
          Text(
            title,
            textAlign: TextAlign.center,
            style: TextStyle(
              color: Nova.text,
              fontSize: 18,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
        ],
        Text(
          text,
          textAlign: TextAlign.center,
          style: TextStyle(color: Nova.secondary, fontSize: 14, height: 1.45),
        ),
        if (actions.isNotEmpty) ...[
          const SizedBox(height: 18),
          Wrap(
            alignment: WrapAlignment.center,
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final (i, action) in actions.indexed)
                i == 0
                    ? FilledButton(
                        onPressed: action.onPressed,
                        child: Text(action.label),
                      )
                    : TextButton(
                        onPressed: action.onPressed,
                        child: Text(action.label),
                      ),
            ],
          ),
        ],
      ],
    ),
  );
}

/// One rounded block for longer content (reminders, suggestions, summaries).
class NovaCard extends StatelessWidget {
  const NovaCard({super.key, required this.child, this.onTap});
  final Widget child;
  final VoidCallback? onTap;
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 0, 16, 10),
    child: Material(
      color: Nova.cell,
      borderRadius: BorderRadius.circular(12),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(padding: const EdgeInsets.all(16), child: child),
      ),
    ),
  );
}

/// A grouped-list row with a trailing iOS switch (never a Material `Switch`).
class NovaSwitchRow extends StatelessWidget {
  const NovaSwitchRow({
    super.key,
    required this.title,
    required this.value,
    required this.onChanged,
    this.subtitle,
    this.leading,
    this.surface,
  });
  final String title;
  final String? subtitle;
  final Widget? leading;
  final Color? surface;
  final bool value;
  final ValueChanged<bool>? onChanged;
  @override
  Widget build(BuildContext context) => NovaTile(
    title: title,
    surface: surface,
    subtitle: subtitle == null ? null : Text(subtitle!),
    leading: leading,
    onTap: onChanged == null ? null : () => onChanged!(!value),
    trailing: CupertinoSwitch(
      value: value,
      activeTrackColor: Nova.accent,
      onChanged: onChanged,
    ),
  );
}

/// Quiet recessed well behind a row icon.
///
/// Icons read in body ink on [Nova.inset]; pass [color] only when the row
/// carries a meaning (danger, warning), which tints both icon and well.
class NovaIconTile extends StatelessWidget {
  const NovaIconTile(this.icon, {super.key, this.color});
  final IconData icon;
  final Color? color;
  @override
  Widget build(BuildContext context) => DecoratedBox(
    decoration: BoxDecoration(
      color: color?.withValues(alpha: Nova.dark ? .18 : .12) ?? Nova.inset,
      borderRadius: BorderRadius.circular(NovaRadius.control),
    ),
    child: SizedBox(
      width: 30,
      height: 30,
      child: Icon(icon, size: 17, color: color ?? Nova.text),
    ),
  );
}

enum NovaTone { neutral, active, success, warning, danger }

/// Small rounded status label (running, waiting, done...), tinted from the palette.
class NovaStatusChip extends StatelessWidget {
  const NovaStatusChip(this.label, {super.key, this.tone = NovaTone.neutral});
  final String label;
  final NovaTone tone;
  @override
  Widget build(BuildContext context) {
    final color = switch (tone) {
      NovaTone.active || NovaTone.success => Nova.accent,
      NovaTone.warning => Nova.amber,
      NovaTone.danger => Nova.red,
      NovaTone.neutral => Nova.secondary,
    };
    return DecoratedBox(
      decoration: BoxDecoration(
        color: color.withValues(alpha: .12),
        borderRadius: BorderRadius.circular(999),
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 3),
        child: Text(
          label,
          style: TextStyle(
            color: color,
            fontSize: 12,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

/// Inline message bar for errors and warnings, replacing bare coloured text.
class NovaNotice extends StatelessWidget {
  const NovaNotice(this.text, {super.key, this.tone = NovaTone.danger});
  final String text;
  final NovaTone tone;
  @override
  Widget build(BuildContext context) {
    final color = tone == NovaTone.warning ? Nova.amber : Nova.red;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 4, 16, 10),
      child: DecoratedBox(
        decoration: BoxDecoration(
          color: color.withValues(alpha: .1),
          borderRadius: BorderRadius.circular(12),
        ),
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: SelectableText(
            text,
            style: TextStyle(color: color, fontSize: 14, height: 1.4),
          ),
        ),
      ),
    );
  }
}

/// Shared shell for pushed secondary screens: quiet sheet colour and a centered title.
class NovaPage extends StatelessWidget {
  const NovaPage({
    super.key,
    required this.title,
    required this.body,
    this.actions,
    this.floatingActionButton,
    this.leading,
  });
  final String title;
  final Widget body;
  final Widget? leading;
  final List<Widget>? actions;
  final Widget? floatingActionButton;
  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: Nova.sheet,
    appBar: AppBar(
      backgroundColor: Nova.sheet,
      centerTitle: true,
      leading: leading,
      title: Text(
        title,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600),
      ),
      actions: actions,
    ),
    floatingActionButton: floatingActionButton,
    body: body,
  );
}

/// Plain accent text action, iOS style.
class LinkAction extends StatelessWidget {
  const LinkAction(this.label, {super.key, this.onPressed, this.muted = false});
  final String label;
  final VoidCallback? onPressed;
  final bool muted;
  @override
  Widget build(BuildContext context) => CupertinoButton(
    padding: const EdgeInsets.only(right: 18, top: 6, bottom: 2),
    minimumSize: const Size(0, 30),
    onPressed: onPressed,
    child: Text(
      label,
      style: TextStyle(
        fontSize: 15,
        fontWeight: FontWeight.w500,
        color: onPressed == null
            ? Nova.tertiary
            : muted
            ? Nova.secondary
            : Nova.accent,
      ),
    ),
  );
}

String relativeTime(String? iso, String language, {DateTime? now}) {
  final time = iso == null ? null : DateTime.tryParse(iso)?.toLocal();
  if (time == null) return '';
  final current = now ?? DateTime.now(), zh = language == 'zh';
  final age = current.difference(time);
  if (age.inMinutes < 1) return zh ? '刚刚' : 'Just now';
  if (age.inHours < 1) {
    return zh ? '${age.inMinutes} 分钟前' : '${age.inMinutes}m ago';
  }
  if (age.inHours < 24 && time.day == current.day) {
    return zh ? '${age.inHours} 小时前' : '${age.inHours}h ago';
  }
  final days = DateUtils.dateOnly(
    current,
  ).difference(DateUtils.dateOnly(time)).inDays;
  if (days == 1) return zh ? '昨天' : 'Yesterday';
  if (days < 7 && days > 1) return zh ? '$days 天前' : '${days}d ago';
  final sameYear = time.year == current.year;
  if (zh) return '${sameYear ? '' : '${time.year}年'}${time.month}月${time.day}日';
  const months = [
    'Jan',
    'Feb',
    'Mar',
    'Apr',
    'May',
    'Jun',
    'Jul',
    'Aug',
    'Sep',
    'Oct',
    'Nov',
    'Dec',
  ];
  return '${months[time.month - 1]} ${time.day}${sameYear ? '' : ', ${time.year}'}';
}

/// Due date label and whether it is today or overdue.
({String text, bool urgent})? dueLabel(
  Object? due,
  String language, {
  DateTime? now,
}) {
  final day = due is String ? DateTime.tryParse(due) : null;
  if (day == null) return null;
  final today = DateUtils.dateOnly(now ?? DateTime.now());
  final diff = DateUtils.dateOnly(day).difference(today).inDays;
  final zh = language == 'zh';
  final text = diff < 0
      ? (zh
            ? '已逾期 · ${day.month}月${day.day}日'
            : 'Overdue · ${day.month}/${day.day}')
      : diff == 0
      ? (zh ? '今天' : 'Today')
      : diff == 1
      ? (zh ? '明天' : 'Tomorrow')
      : (zh ? '${day.month}月${day.day}日' : '${day.month}/${day.day}');
  return (text: text, urgent: diff <= 0);
}

typedef SheetAction = ({String value, String label, bool destructive});

Future<String?> showNovaActions(
  BuildContext context, {
  required String language,
  String? title,
  required List<SheetAction> actions,
}) => showCupertinoModalPopup<String>(
  context: context,
  builder: (context) => CupertinoTheme(
    data: CupertinoThemeData(
      brightness: Nova.dark ? Brightness.dark : Brightness.light,
      primaryColor: Nova.accent,
    ),
    child: CupertinoActionSheet(
      title: title == null
          ? null
          : Text(title, maxLines: 2, overflow: TextOverflow.ellipsis),
      actions: [
        for (final action in actions)
          CupertinoActionSheetAction(
            isDestructiveAction: action.destructive,
            onPressed: () => Navigator.pop(context, action.value),
            child: Text(action.label),
          ),
      ],
      cancelButton: CupertinoActionSheetAction(
        isDefaultAction: true,
        onPressed: () => Navigator.pop(context),
        child: Text(tr(language, 'Cancel')),
      ),
    ),
  ),
);

/// iOS-style sheet with Cancel · title · Save for one text field.
Future<String?> editTextSheet(
  BuildContext context, {
  required String language,
  required String title,
  String value = '',
  String? hint,
  int limit = 200,
  int lines = 1,
}) async {
  final controller = TextEditingController(text: value);
  final dirty = editedSince([controller]);
  final result = await showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    enableDrag: false,
    builder: (context) => UnsavedGuard(
      dirty: dirty,
      language: language,
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            SheetHeader(
              title: title,
              cancel: tr(language, 'Cancel'),
              done: tr(language, 'Save'),
              onDone: () => Navigator.pop(context, controller.text.trim()),
            ),
            // Header stays pinned; the field scrolls when the keyboard leaves little room.
            Flexible(
              child: SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(16, 4, 16, 20),
                child: TextField(
                  controller: controller,
                  autofocus: true,
                  maxLength: limit,
                  minLines: lines,
                  maxLines: math.max(lines, 6),
                  style: const TextStyle(fontSize: 16, height: 1.4),
                  decoration: InputDecoration(
                    hintText: hint,
                    counterStyle: TextStyle(color: Nova.tertiary, fontSize: 12),
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    ),
  );
  // The sheet's reverse animation may still read the controller this frame.
  WidgetsBinding.instance.addPostFrameCallback((_) => controller.dispose());
  return result;
}

class SheetHeader extends StatelessWidget {
  const SheetHeader({
    super.key,
    required this.title,
    required this.cancel,
    required this.done,
    this.onDone,
  });
  final String title, cancel, done;
  final VoidCallback? onDone;
  @override
  Widget build(BuildContext context) => Column(
    children: [
      Container(
        margin: const EdgeInsets.only(top: 6),
        width: 36,
        height: 5,
        decoration: BoxDecoration(
          color: Nova.tertiary,
          borderRadius: BorderRadius.circular(3),
        ),
      ),
      SizedBox(
        height: 48,
        child: Row(
          children: [
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onPressed: () => Navigator.pop(context),
              child: Text(
                cancel,
                style: TextStyle(color: Nova.accent, fontSize: 17),
              ),
            ),
            Expanded(
              child: Text(
                title,
                textAlign: TextAlign.center,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            CupertinoButton(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              onPressed: onDone,
              child: Text(
                done,
                style: TextStyle(
                  color: onDone == null ? Nova.tertiary : Nova.accent,
                  fontSize: 17,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
      ),
    ],
  );
}

/// The composer's send key, shown only while there is something to send or
/// stop: an empty composer leaves the row to typing and holding to talk.
class ComposerSendKey extends StatelessWidget {
  const ComposerSendKey({
    super.key,
    required this.visible,
    required this.child,
  });
  final bool visible;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    final duration = MediaQuery.disableAnimationsOf(context)
        ? Duration.zero
        : const Duration(milliseconds: 150);
    // Only fades: the key is tappable from the frame it appears.
    return AnimatedSwitcher(
      duration: duration,
      transitionBuilder: (child, animation) =>
          FadeTransition(opacity: animation, child: child),
      child: visible
          ? KeyedSubtree(key: const ValueKey('send.visible'), child: child)
          : const SizedBox.shrink(key: ValueKey('send.hidden')),
    );
  }
}

/// A chat message that offers copy, and regenerate where [onRegenerate] is
/// given, when held. Messages carry no row of keys of their own.
class MessageHold extends StatelessWidget {
  const MessageHold({
    super.key,
    required this.copy,
    required this.language,
    required this.child,
    this.onRegenerate,
  });
  final String copy;
  final String language;
  final VoidCallback? onRegenerate;
  final Widget child;

  String _t(String zh, String en) => language == 'zh' ? zh : en;

  Future<void> _menu(BuildContext context, Offset at) async {
    unawaited(HapticFeedback.mediumImpact());
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    Widget row(IconData icon, String label) => Row(
      children: [
        Icon(icon, size: 18, color: Nova.secondary),
        const SizedBox(width: 12),
        Text(label, style: TextStyle(color: Nova.text, fontSize: 15)),
      ],
    );
    final choice = await showMenu<String>(
      context: context,
      position: RelativeRect.fromRect(
        at & const Size(1, 1),
        Offset.zero & overlay.size,
      ),
      color: Nova.sheetCell,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(14)),
      items: [
        PopupMenuItem(
          key: const ValueKey('message.copy'),
          value: 'copy',
          child: row(LucideIcons.copy, _t('复制', 'Copy')),
        ),
        if (onRegenerate != null)
          PopupMenuItem(
            key: const ValueKey('message.regenerate'),
            value: 'regenerate',
            child: row(LucideIcons.rotateCw, _t('重新生成', 'Regenerate')),
          ),
      ],
    );
    if (!context.mounted) return;
    switch (choice) {
      case 'copy':
        await Clipboard.setData(ClipboardData(text: copy));
        if (!context.mounted) return;
        ScaffoldMessenger.maybeOf(context)
          ?..hideCurrentSnackBar()
          ..showSnackBar(
            SnackBar(
              content: Text(_t('已复制', 'Copied')),
              duration: const Duration(milliseconds: 1200),
            ),
          );
      case 'regenerate':
        onRegenerate?.call();
    }
  }

  /// The menu from the keyboard: beside the message's centre.
  void _menuHere(BuildContext context) {
    final box = context.findRenderObject();
    if (box is! RenderBox || !box.hasSize) return;
    unawaited(_menu(context, box.localToGlobal(box.size.center(Offset.zero))));
  }

  @override
  Widget build(BuildContext context) => FocusableActionDetector(
    // Enter and Space activate by default; the menu key too.
    shortcuts: const {
      SingleActivator(LogicalKeyboardKey.contextMenu): ActivateIntent(),
      SingleActivator(LogicalKeyboardKey.f10, shift: true): ActivateIntent(),
    },
    actions: {
      ActivateIntent: CallbackAction<ActivateIntent>(
        onInvoke: (_) {
          _menuHere(context);
          return null;
        },
      ),
    },
    child: Semantics(
      onLongPressHint: onRegenerate == null
          ? _t('复制', 'Copy')
          : _t('复制或重新生成', 'Copy or regenerate'),
      child: GestureDetector(
        behavior: HitTestBehavior.opaque,
        onLongPressStart: (details) =>
            unawaited(_menu(context, details.globalPosition)),
        child: child,
      ),
    ),
  );
}
