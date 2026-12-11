import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/didi_trips.dart';
import 'components.dart';
import 'doc_link_card.dart';
import 'nova_notice.dart';
import 'motion.dart';
import 'theme.dart';

enum AppLinkKind { amap, didi }

/// One link in a reply that opens another app, shown as a card (board
/// app-link-card v2) instead of as a raw address.
final class AppLink {
  const AppLink(this.kind, this.uri, {this.from, this.to, this.car});

  final AppLinkKind kind;

  /// What is opened: the link as written, without Nova's own `#` notes.
  final Uri uri;

  /// DiDi: the place names and car type Nova noted after `#`; Amap: the
  /// destination ([to]) and travel mode ([car]) read from the link.
  final String? from, to, car;

  bool get amapNavigation =>
      kind == AppLinkKind.amap &&
      (uri.path == '/navigation' || uri.host == 'navi' || uri.host == 'route');
}

const _stop = r'''[^\s`<>"\[\]，。；！？、（）)]''';

/// Amap's map actions (its web links fall back to a page without the app)
/// and the `amapuri://` links its navigation tool returns; DiDi's app links.
/// DiDi's mini program links (`/p/…`) are matched only to be hidden.
final _appLink = RegExp(
  '(?:https://uri\\.amap\\.com/(?:navigation|marker)|amapuri://(?:route/plan|route|navi|poi/detail|viewMap)/?)\\?$_stop+'
  '|https://v\\.didi\\.cn/$_stop+',
);

AppLink? _parse(String raw) {
  final url = raw.replaceFirst(RegExp(r"[.,;:!?'*_~]+$"), '');
  final uri = Uri.tryParse(url);
  if (uri == null) return null;
  if (uri.host == 'v.didi.cn') {
    if (uri.path.startsWith('/p/') || uri.path.length < 2) return null;
    String? note(String name) {
      try {
        final value = Uri.splitQueryString(uri.fragment)[name]?.trim();
        return value == null || value.isEmpty ? null : value;
      } catch (_) {
        return null;
      }
    }

    // A link without Nova's notes: the names seen for its coordinates and
    // product code in this run, when there are any.
    final q = uri.queryParameters;
    String? code;
    try {
      code = RegExp(
        r'product_category\W+(\d+)',
      ).firstMatch(Uri.decodeComponent(q['estimate_params'] ?? ''))?[1];
    } catch (_) {}
    return AppLink(
      AppLinkKind.didi,
      uri.removeFragment(),
      from: note('from') ?? DidiTrips.nameAt(q['slat'], q['slng']),
      to: note('to') ?? DidiTrips.nameAt(q['dlat'], q['dlng']),
      car: note('car') ?? (code == null ? null : DidiTrips.carFor(code)),
    );
  }
  String? to;
  try {
    final parts = (uri.queryParameters['to'] ?? '').split(',');
    to = parts.length >= 3
        ? parts.sublist(2).join(',')
        : uri.queryParameters['name'] ?? uri.queryParameters['dname'];
  } catch (_) {}
  final mode = uri.queryParameters['mode'];
  return AppLink(
    AppLinkKind.amap,
    uri,
    to: to == null || to.trim().isEmpty ? null : to.trim(),
    car: mode,
  );
}

/// The app links in [text], in order, each once, at most three.
List<AppLink> appLinks(String text) {
  final seen = <String>{};
  final links = <AppLink>[];
  for (final match in _appLink.allMatches(text)) {
    final link = _parse(match[0]!);
    if (link == null || !seen.add('${link.uri}')) continue;
    links.add(link);
    if (links.length == 3) break;
  }
  return links;
}

/// A line that only labelled a link that is now a card ("DiDi App:",
/// "【小程序】", "**Mini Program (小程序):**").
bool _labelOnly(String line) {
  final bare = line
      .replaceAll(RegExp(r'[*_`>#\-•【】\[\]()（）:：\s]'), '')
      .toLowerCase();
  return bare.isNotEmpty &&
      RegExp(
        r'^(didi|滴滴|出行|app|应用|小程序|微信|miniprogram|mini|program|link|links|链接|amap|高德|地图|导航|打开|open|腾讯文档|tencentdocs|tencent|docs|doc|文档|url)+$',
      ).hasMatch(bare);
}

/// [text] with every app link taken out (a markdown link around one goes
/// whole) and the lines left holding only a label dropped. The chat shows
/// the links as cards; the original text is still what a copy takes.
String withoutAppLinks(String text) {
  if (!_appLink.hasMatch(text) && !docLinkPattern.hasMatch(text)) return text;
  String strip(String line) {
    for (final link in [_appLink, docLinkPattern]) {
      line = line
          .replaceAllMapped(
            RegExp(r'\[([^\]]*)\]\(<?\s*(' + link.pattern + r')\s*>?\)'),
            (_) => '',
          )
          .replaceAllMapped(RegExp('<(${link.pattern})>'), (_) => '')
          .replaceAll(link, '');
    }
    return line;
  }

  // A line that only names a file the card already lists goes too.
  String bare(String line) => line
      .replaceAll(RegExp(r'^\s*([-*•]|\d+[.)])\s*'), '')
      .replaceAll(RegExp(r'[（(][^()（）]{0,24}[)）]\s*$'), '')
      .replaceAll(RegExp(r'[*_`]'), '')
      .replaceAll(RegExp(r'[\s:：。.,，]+$'), '')
      .trim();
  final named = {
    for (final doc in docLinks(text))
      if (doc.name case final name?) bare(name),
  };
  final lines = <String>[];
  for (final line in text.split('\n')) {
    final out = strip(line);
    if (named.isNotEmpty && named.contains(bare(out))) continue;
    // A list marker or a label the link leaves behind goes with it.
    final emptied =
        out != line &&
        out.replaceAll(RegExp(r'[\s*_`>#\-•.\d)（）()]'), '').isEmpty;
    if (emptied || _labelOnly(out)) continue;
    lines.add(out.replaceFirst(RegExp(r'[ \t]+$'), ''));
  }
  return lines.join('\n').replaceAll(RegExp(r'\n{3,}'), '\n\n').trim();
}

/// The card: the app's icon, what one tap does, what the link already
/// holds, and an Open capsule. The whole card is one button.
class AppLinkCard extends StatefulWidget {
  const AppLinkCard(this.link, {super.key});
  final AppLink link;

  @override
  State<AppLinkCard> createState() => _AppLinkCardState();
}

class _AppLinkCardState extends State<AppLinkCard> {
  bool _pressed = false;

  bool get _zh => Localizations.localeOf(context).languageCode == 'zh';
  String t(String zh, String en) => _zh ? zh : en;

  String get _title => switch (widget.link.kind) {
    AppLinkKind.didi => t('在滴滴里叫车', 'Ride with DiDi'),
    AppLinkKind.amap when widget.link.amapNavigation => t(
      '用高德导航',
      'Navigate with Amap',
    ),
    AppLinkKind.amap => t('在高德地图中查看', 'Open in Amap'),
  };

  String? get _subtitle {
    final link = widget.link;
    if (link.kind == AppLinkKind.didi) {
      if (link.from != null && link.to != null) return link.car;
      return link.car == null
          ? t('起终点已填好', 'Trip filled in')
          : '${link.car} · ${t('起终点已填好', 'trip filled in')}';
    }
    final mode = switch (link.car) {
      'car' => t('驾车', 'driving'),
      'walk' => t('步行', 'walking'),
      'bus' => t('公交', 'transit'),
      'ride' => t('骑行', 'cycling'),
      _ => null,
    };
    final to = link.to == null
        ? null
        : (link.amapNavigation ? t('到 ${link.to}', 'To ${link.to}') : link.to);
    final parts = [?to, ?mode];
    return parts.isEmpty ? null : parts.join(' · ');
  }

  String get _app => widget.link.kind == AppLinkKind.didi
      ? t('滴滴', 'DiDi')
      : t('高德地图', 'Amap');

  Future<void> _open() async {
    var opened = false;
    try {
      // DiDi's link redirects straight into its app (onetravel://), with no
      // web page to fall back on: without the app, say so here instead of
      // leaving the user on a browser error.
      if (widget.link.kind == AppLinkKind.didi &&
          !await canLaunchUrl(Uri.parse('onetravel://'))) {
        throw StateError('didi_missing');
      }
      opened = await launchUrl(
        widget.link.uri,
        mode: LaunchMode.externalApplication,
      );
    } catch (_) {}
    if (opened || !mounted) return;
    NovaFloatingNotice.show(
      context,
      title: t(
        '没能打开$_app。装好$_app后再点一次。',
        'Couldn’t open $_app. Install it and tap again.',
      ),
      tone: NovaNoticeTone.error,
    );
  }

  @override
  Widget build(BuildContext context) {
    final link = widget.link;
    final subtitle = _subtitle;
    final route =
        link.kind == AppLinkKind.didi && link.from != null && link.to != null;
    final base = Nova.inset;
    final words = DefaultTextStyle.of(context).style.copyWith(letterSpacing: 0);
    return Semantics(
      button: true,
      label: [
        _title,
        if (route) '${link.from} → ${link.to}',
        ?subtitle,
        t('打开$_app', 'opens $_app'),
      ].join(t('，', ', ')),
      excludeSemantics: true,
      child: GestureDetector(
        key: ValueKey('appLink.${link.kind.name}'),
        behavior: HitTestBehavior.opaque,
        onTapDown: (_) => setState(() => _pressed = true),
        onTapCancel: () => setState(() => _pressed = false),
        onTapUp: (_) => setState(() => _pressed = false),
        onTap: _open,
        child: AnimatedContainer(
          duration: NovaMotion.press,
          curve: NovaMotion.standard,
          constraints: const BoxConstraints(minHeight: 60),
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _pressed
                ? Color.alphaBlend(Nova.text.withValues(alpha: .06), base)
                : base,
            borderRadius: BorderRadius.circular(14),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  switch (link.kind) {
                    AppLinkKind.didi => AppIconTile.appIcon(
                      'assets/connectors/didi.png',
                      size: 40,
                    ),
                    AppLinkKind.amap => AppIconTile.appIcon(
                      'assets/connectors/amap.png',
                      size: 40,
                    ),
                  },
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _title,
                          style: words.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: Nova.text,
                          ),
                        ),
                        if (subtitle != null)
                          Text(
                            subtitle,
                            style: words.copyWith(
                              fontSize: 13,
                              height: 1.35,
                              color: Nova.tertiary,
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 10),
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 6,
                    ),
                    decoration: BoxDecoration(
                      color: Nova.wash,
                      borderRadius: BorderRadius.circular(999),
                    ),
                    child: Text(
                      t('打开', 'Open'),
                      style: words.copyWith(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                        color: Nova.accent,
                      ),
                    ),
                  ),
                ],
              ),
              if (route)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 52, top: 4),
                  child: _Route(link.from!, link.to!, words),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// Start ● - - - ● end. The dots only echo the names beside them.
class _Route extends StatelessWidget {
  const _Route(this.from, this.to, this.words);
  final String from, to;
  final TextStyle words;

  @override
  Widget build(BuildContext context) {
    final style = words.copyWith(fontSize: 13, color: Nova.secondary);
    Widget dot(Color color) => Container(
      width: 6,
      height: 6,
      decoration: BoxDecoration(color: color, shape: BoxShape.circle),
    );
    return Row(
      children: [
        dot(Nova.ok),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            from,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
        const SizedBox(width: 6),
        const Expanded(child: _Dashes()),
        const SizedBox(width: 6),
        dot(const Color(0xffff6a1a)),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            to,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: style,
          ),
        ),
      ],
    );
  }
}

class _Dashes extends StatelessWidget {
  const _Dashes();

  @override
  Widget build(BuildContext context) => ConstrainedBox(
    constraints: const BoxConstraints(minWidth: 14),
    child: CustomPaint(
      size: const Size(double.infinity, 2),
      painter: _DashPainter(Nova.separator),
    ),
  );
}

class _DashPainter extends CustomPainter {
  const _DashPainter(this.color);
  final Color color;

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1.5;
    final y = size.height / 2;
    for (var x = 0.0; x < size.width; x += 6) {
      canvas.drawLine(
        Offset(x, y),
        Offset((x + 3).clamp(0, size.width), y),
        paint,
      );
    }
  }

  @override
  bool shouldRepaint(_DashPainter old) => old.color != color;
}
