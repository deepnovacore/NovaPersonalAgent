import 'package:flutter/material.dart';

import 'motion.dart';
import 'theme.dart';

/// A row that folds content away under its title, the iOS way: a turning
/// [NovaChevron] at the end of the title row and the content opening below
/// it through [NovaPresence]. Under Reduce Motion the content only fades.
class NovaDisclosure extends StatefulWidget {
  const NovaDisclosure({
    super.key,
    required this.title,
    required this.children,
    this.subtitle,
    this.leading,
    this.initiallyExpanded = false,
    this.onExpansionChanged,
    this.padding = EdgeInsets.zero,
    this.childrenPadding = EdgeInsets.zero,
    this.crossAxisAlignment = CrossAxisAlignment.start,
    this.chevronColor,
  });
  final Widget title;
  final Widget? subtitle, leading;
  final List<Widget> children;
  final bool initiallyExpanded;
  final ValueChanged<bool>? onExpansionChanged;

  /// Around the title row, and around the content under it.
  final EdgeInsetsGeometry padding, childrenPadding;
  final CrossAxisAlignment crossAxisAlignment;
  final Color? chevronColor;

  @override
  State<NovaDisclosure> createState() => _NovaDisclosureState();
}

class _NovaDisclosureState extends State<NovaDisclosure> {
  late bool _open = widget.initiallyExpanded;

  void _toggle() {
    setState(() => _open = !_open);
    widget.onExpansionChanged?.call(_open);
  }

  @override
  Widget build(BuildContext context) {
    final leading = widget.leading, subtitle = widget.subtitle;
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          button: true,
          expanded: _open,
          // Focusable, so a hardware keyboard reaches and opens it too.
          child: InkWell(
            splashFactory: NoSplash.splashFactory,
            highlightColor: Colors.transparent,
            onTap: _toggle,
            child: ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 44),
              child: Padding(
                padding: widget.padding,
                child: Row(
                  children: [
                    if (leading != null) ...[
                      leading,
                      const SizedBox(width: 12),
                    ],
                    Expanded(
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          DefaultTextStyle.merge(
                            style: TextStyle(color: Nova.text, fontSize: 15),
                            child: widget.title,
                          ),
                          if (subtitle != null) ...[
                            const SizedBox(height: 2),
                            DefaultTextStyle.merge(
                              style: TextStyle(
                                color: Nova.secondary,
                                fontSize: 13,
                              ),
                              child: subtitle,
                            ),
                          ],
                        ],
                      ),
                    ),
                    const SizedBox(width: 8),
                    NovaChevron(
                      open: _open,
                      color: widget.chevronColor ?? Nova.tertiary,
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
        NovaPresence(
          visible: _open,
          animateIn: false,
          child: Padding(
            padding: widget.childrenPadding,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: widget.crossAxisAlignment,
              children: widget.children,
            ),
          ),
        ),
      ],
    );
  }
}
