import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

import '../../persona/user_name.dart' show activeUserName;
import '../motion.dart';
import '../theme.dart';
import 'profile_page.dart' show profileSummaryText, profileUpdatedAt;
import 'profile_view.dart';

/// Lines of prose the card shows before it fades and offers 「查看更多」.
const knowledgeCardLines = 6;

/// 「我对阿哲的了解」 on the 我的 tab (board mobile-ia-1205 ③ / fig6): the
/// title, when it last changed, a hairline, then what the assistant knows in
/// prose. Only text that really runs past [knowledgeCardLines] fades out and
/// offers 「查看更多」; the whole card opens the profile either way.
class KnowledgeCard extends StatelessWidget {
  const KnowledgeCard({
    super.key,
    required this.language,
    this.name,
    this.text,
    this.updatedAt,
    this.loading = false,
    this.onOpen,
    this.onEditName,
    this.child,
  });

  /// The card for [view], the same text the profile summary shows.
  factory KnowledgeCard.fromView(
    ProfileView view, {
    Key? key,
    required String language,
    String? name,
    VoidCallback? onOpen,
    VoidCallback? onEditName,
  }) {
    final text = profileSummaryText(view);
    return KnowledgeCard(
      key: key,
      language: language,
      name: name,
      text: text,
      updatedAt: profileUpdatedAt(view),
      loading: text.isEmpty && view.fillingIn,
      onOpen: onOpen,
      onEditName: onEditName,
    );
  }

  final String language;

  /// What the user is called; [activeUserName] by default, 「你」 before it
  /// is known.
  final String? name;

  /// The prose; empty or null says there is nothing yet.
  final String? text;

  /// Local time of the newest thing in it; no date line without one.
  final DateTime? updatedAt;

  /// Nothing to show yet but the assistant is reading: placeholder bars.
  final bool loading;
  final VoidCallback? onOpen;

  /// Changes what the assistant calls the user, from the pencil beside the
  /// title.
  final VoidCallback? onEditName;

  /// Shown instead of [text] (an experience persona's own profile).
  final Widget? child;

  String t(String zh, String en) => language == 'zh' ? zh : en;

  String get title {
    final value = (name ?? activeUserName).trim();
    if (language == 'zh') return '我对${value.isEmpty ? '你' : value}的了解';
    return 'What I know about ${value.isEmpty ? 'you' : value}';
  }

  static String stamp(DateTime at) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${at.year}-${two(at.month)}-${two(at.day)} '
        '${two(at.hour)}:${two(at.minute)}';
  }

  static TextStyle get _prose =>
      TextStyle(color: Nova.text, fontSize: 15, height: 1.6);

  @override
  Widget build(BuildContext context) {
    final at = updatedAt;
    final card = NovaPressable(
      key: const ValueKey('knowledge-card'),
      onTap: onOpen,
      child: Container(
        decoration: BoxDecoration(
          color: Nova.cell,
          borderRadius: BorderRadius.circular(NovaRadius.panel),
        ),
        padding: const EdgeInsets.fromLTRB(16, 14, 16, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: NovaText.heading,
                  ),
                ),
                // Room for the rename button, laid over the card below.
                if (onEditName != null) const SizedBox.square(dimension: 24),
              ],
            ),
            if (at != null) ...[
              const SizedBox(height: 2),
              Text(
                t('更新于 ${stamp(at)}', 'Updated ${stamp(at)}'),
                style: TextStyle(
                  color: Nova.tertiary,
                  fontSize: 12,
                  fontFeatures: const [FontFeature.tabularFigures()],
                ),
              ),
            ],
            const SizedBox(height: 10),
            Container(height: .5, color: Nova.separator),
            const SizedBox(height: 10),
            child ?? _body(context),
          ],
        ),
      ),
    );
    final rename = onEditName;
    if (rename == null) return card;
    // Over the card rather than in it, so pressing it doesn't press the
    // card too; 44 pt to tap around the 24 pt slot in the title row.
    return Stack(
      children: [
        card,
        PositionedDirectional(
          top: 4,
          end: 6,
          child: Tooltip(
            message: t('改称呼', 'Change your name'),
            child: InkResponse(
              key: const ValueKey('knowledge-card.name'),
              onTap: rename,
              radius: 18,
              child: SizedBox.square(
                dimension: 44,
                child: Icon(
                  LucideIcons.pencil,
                  size: 15,
                  color: Nova.secondary,
                ),
              ),
            ),
          ),
        ),
      ],
    );
  }

  Widget _body(BuildContext context) {
    final prose = text?.trim() ?? '';
    if (prose.isEmpty && loading) {
      return ExcludeSemantics(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final (i, width) in const [1.0, .8, .55].indexed) ...[
              if (i > 0) const SizedBox(height: 10),
              FractionallySizedBox(
                widthFactor: width,
                child: Container(
                  height: 12,
                  decoration: BoxDecoration(
                    color: Nova.cellPressed,
                    borderRadius: BorderRadius.circular(6),
                  ),
                ),
              ),
            ],
          ],
        ),
      );
    }
    if (prose.isEmpty) {
      return Text(
        t('还没有内容，多聊几句我就记住了。', 'Nothing yet. Talk with me and I’ll remember.'),
        key: const ValueKey('knowledge-card.empty'),
        style: TextStyle(color: Nova.secondary, fontSize: 15, height: 1.6),
      );
    }
    return LayoutBuilder(
      builder: (context, constraints) {
        final painter = TextPainter(
          text: TextSpan(text: prose, style: _prose),
          maxLines: knowledgeCardLines,
          textDirection: Directionality.of(context),
          textScaler: MediaQuery.textScalerOf(context),
        )..layout(maxWidth: constraints.maxWidth);
        final overflows = painter.didExceedMaxLines;
        painter.dispose();
        final body = Text(
          prose,
          key: const ValueKey('knowledge-card.text'),
          maxLines: knowledgeCardLines,
          overflow: TextOverflow.clip,
          style: _prose,
        );
        if (!overflows) return body;
        return Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            ShaderMask(
              key: const ValueKey('knowledge-card.fade'),
              blendMode: BlendMode.dstIn,
              shaderCallback: (bounds) => const LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Color(0xff000000), Color(0x00000000)],
                stops: [.62, 1],
              ).createShader(bounds),
              child: body,
            ),
            const SizedBox(height: 6),
            Semantics(
              button: true,
              child: GestureDetector(
                key: const ValueKey('knowledge-card.more'),
                behavior: HitTestBehavior.opaque,
                onTap: onOpen,
                child: Padding(
                  padding: const EdgeInsets.symmetric(vertical: 4),
                  child: Text(
                    t('查看更多', 'See more'),
                    style: TextStyle(
                      color: Nova.accent,
                      fontSize: 15,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
              ),
            ),
          ],
        );
      },
    );
  }
}
