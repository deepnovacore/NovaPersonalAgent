import 'dart:async';
import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../generic/nova_opening.dart';
import '../generic/shared_ideas.dart';
import 'components.dart';
import 'motion.dart';
import 'reply_bubble.dart';
import 'theme.dart';

class SharedIdeasScope extends InheritedNotifier<SharedIdeas> {
  const SharedIdeasScope({super.key, super.notifier, required super.child});

  static SharedIdeas? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SharedIdeasScope>()?.notifier;
}

class SharedIdeaSuggestions extends StatefulWidget {
  const SharedIdeaSuggestions({
    super.key,
    required this.language,
    required this.onSend,
  });

  final String language;
  final ValueChanged<String> onSend;

  @override
  State<SharedIdeaSuggestions> createState() => _SharedIdeaSuggestionsState();
}

class _SharedIdeaSuggestionsState extends State<SharedIdeaSuggestions> {
  SharedIdeas? _ideas;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final ideas = SharedIdeasScope.of(context);
    if (identical(_ideas, ideas)) return;
    _ideas = ideas;
    if (ideas != null) unawaited(ideas.load(widget.language));
  }

  @override
  void didUpdateWidget(SharedIdeaSuggestions oldWidget) {
    super.didUpdateWidget(oldWidget);
    final ideas = _ideas;
    if (ideas != null && oldWidget.language != widget.language) {
      unawaited(ideas.load(widget.language));
    }
  }

  @override
  Widget build(BuildContext context) {
    final topics = _ideas?.topics(widget.language) ?? const <SharedIdea>[];
    if (topics.isEmpty) return const SizedBox.shrink();
    final label = widget.language == 'zh' ? '聊点什么' : 'Something to talk about';
    return NovaSection(
      header: label,
      children: [
        for (final topic in topics)
          NovaTile(
            key: ValueKey('shared-idea:${topic.id}'),
            title: topic.text,
            trailing: const Icon(LucideIcons.arrowUpRight, size: 16),
            onTap: () => widget.onSend(topic.text),
          ),
      ],
    );
  }
}

/// NearSide's first words: two short messages, the second with one topic. While
/// they can still be answered, the topic can be taken up or swapped; afterwards
/// they are plain history.
class NovaOpeningMessage extends StatefulWidget {
  const NovaOpeningMessage({
    super.key,
    required this.opening,
    required this.language,
    this.onSend,
    this.onNext,
  });
  final NovaOpening opening;
  final String language;
  final ValueChanged<String>? onSend;
  final VoidCallback? onNext;

  @override
  State<NovaOpeningMessage> createState() => _NovaOpeningMessageState();
}

class _NovaOpeningMessageState extends State<NovaOpeningMessage>
    with SingleTickerProviderStateMixin {
  AnimationController? _arrival;
  bool _asked = false;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (_asked) return;
    _asked = true;
    // Only the moment it is written plays; reading it later does not.
    final at = widget.opening.at;
    if (widget.onSend == null ||
        at == null ||
        DateTime.now().difference(at).abs() > const Duration(seconds: 2) ||
        MediaQuery.disableAnimationsOf(context)) {
      return;
    }
    // Two arrivals in turn (the message, then its actions), each fading in
    // over [NovaMotion.base]: a third of the whole.
    _arrival = AnimationController(vsync: this, duration: NovaMotion.base * 3)
      ..forward();
  }

  @override
  void dispose() {
    _arrival?.dispose();
    super.dispose();
  }

  Widget _arriving(double from, Widget child) {
    final arrival = _arrival;
    if (arrival == null) return child;
    return AnimatedBuilder(
      animation: arrival,
      // Nothing can be tapped before it is seen.
      builder: (_, child) =>
          IgnorePointer(ignoring: !arrival.isCompleted, child: child),
      child: FadeTransition(
        opacity: CurvedAnimation(
          parent: arrival,
          curve: Interval(
            from,
            math.min(1, from + 1 / 3),
            curve: NovaMotion.enter,
          ),
        ),
        child: child,
      ),
    );
  }

  Widget _action(Key key, String label, Color color, VoidCallback onTap) =>
      TextButton(
        key: key,
        onPressed: onTap,
        style: TextButton.styleFrom(
          foregroundColor: color,
          minimumSize: const Size(44, 44),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          textStyle: const TextStyle(fontSize: 14, fontWeight: FontWeight.w500),
        ),
        child: Text(label),
      );

  @override
  Widget build(BuildContext context) {
    final opening = widget.opening, zh = widget.language == 'zh';
    final send = widget.onSend, next = widget.onNext;
    final style = TextStyle(
      color: Nova.text,
      fontSize: 16,
      height: 1.45,
      letterSpacing: 0,
    );
    // The first meeting only asks for a name: answered in the composer,
    // never swapped for something else.
    if (!opening.offersTopic) {
      return _arriving(
        0,
        ReplyBubble(
          measure: opening.intro,
          style: style,
          child: SelectableText(opening.intro, style: style),
        ),
      );
    }
    // Greeting, hand-over and topic read as one thing said.
    return _arriving(
      0,
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          ReplyBubble(
            // The topic is measured bold, a touch wider than it is set.
            measure: [
              opening.intro,
              if (opening.lead.isNotEmpty) opening.lead,
              '**${opening.topic.text}**',
            ].join('\n'),
            style: style,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(opening.intro, style: style),
                if (opening.lead.isNotEmpty) Text(opening.lead, style: style),
                const SizedBox(height: 4),
                SelectableText(
                  opening.topic.text,
                  key: ValueKey('nova-opening:${opening.topic.id}'),
                  style: style.copyWith(fontWeight: FontWeight.w600),
                ),
              ],
            ),
          ),
          if (send != null)
            _arriving(
              .57,
              Wrap(
                children: [
                  _action(
                    const ValueKey('nova-opening-send'),
                    zh ? '聊聊这个' : 'Let’s talk about it',
                    Nova.accent,
                    () => send(opening.topic.text),
                  ),
                  if (next != null && opening.topics.length > 1)
                    _action(
                      const ValueKey('nova-opening-next'),
                      zh ? '换一个' : 'Something else',
                      Nova.secondary,
                      next,
                    ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
