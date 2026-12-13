import 'dart:async';

import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:url_launcher/url_launcher.dart';

import '../mcp/didi_trips.dart';
import '../mcp/place_names.dart';
import 'components.dart';
import 'doc_link_card.dart';
import 'map_apps.dart';
import 'nova_notice.dart';
import 'motion.dart';
import 'theme.dart';

enum AppLinkKind { amap, appleMaps, didi }

/// One link in a reply that opens another app, shown as a card (board
/// app-link-card v2) instead of as a raw address.
final class AppLink {
  const AppLink(
    this.kind,
    this.uri, {
    this.from,
    this.to,
    this.car,
    this.place,
  });

  final AppLinkKind kind;

  /// What is opened: the link as written, without NearSide's own `#` notes.
  final Uri uri;

  /// DiDi: the place names and car type NearSide noted after `#`; maps: the start
  /// and destination names read from the link.
  final String? from, to, car;

  /// Maps: where the card leads, handed to the default map app.
  final MapPlace? place;

  bool get map => kind != AppLinkKind.didi;

  bool get amapNavigation => kind == AppLinkKind.amap && place?.route == true;
}

const _stop = r'''[^\s`<>"\[\]，。；！？、（）)]''';

/// Amap's map actions (its web links fall back to a page without the app)
/// and the `amapuri://` links its navigation tool returns; Apple Maps
/// links; DiDi's app links. DiDi's mini program links (`/p/…`) are matched
/// only to be hidden.
final _appLink = RegExp(
  '(?:https://uri\\.amap\\.com/(?:navigation|marker)|amapuri://(?:route/plan|route|navi|poi/detail|viewMap)/?|https://maps\\.apple\\.com/?)\\?$_stop+'
  '|https://v\\.didi\\.cn/$_stop+',
);

String? _text(String? value) {
  final text = value?.trim();
  return text == null || text.isEmpty ? null : text;
}

double? _number(String? value) => double.tryParse(value?.trim() ?? '');

/// `lng,lat[,name]`, Amap's order.
({double? lat, double? lng, String? name}) _lngLat(String? value) {
  final parts = (value ?? '').split(',');
  final lng = _number(parts[0]);
  final lat = parts.length >= 2 ? _number(parts[1]) : null;
  return (
    lat: lng == null ? null : lat,
    lng: lat == null ? null : lng,
    name: parts.length >= 3 ? _text(parts.sublist(2).join(',')) : null,
  );
}

/// `lat,lng`, Apple's order; null when the value is an address instead.
({double lat, double lng})? _latLng(String? value) {
  final parts = (value ?? '').split(',');
  if (parts.length != 2) return null;
  final lat = _number(parts[0]), lng = _number(parts[1]);
  return lat == null || lng == null ? null : (lat: lat, lng: lng);
}

AppLink _amap(Uri uri) {
  final q = uri.queryParameters;
  final web = uri.scheme == 'https';
  final route = web
      ? uri.path == '/navigation'
      : uri.host == 'navi' || uri.host == 'route';
  // Destination: `to=lng,lat,name` (web), `dlat/dlon/dname` (route plan),
  // `position` + `name` (web marker), `lat/lon` + `poiname` (app).
  final to = _lngLat(q['to'] ?? q['position']);
  final toLat = to.lat ?? _number(q['dlat']) ?? _number(q['lat']);
  final toLng = to.lat != null
      ? to.lng
      : _number(q['dlon']) ?? _number(q['lon']);
  final toName =
      to.name ??
      _text(q['dname']) ??
      _text(q['name']) ??
      _text(q['poiname']) ??
      PlaceNames.nameAt(toLat, toLng);
  // Start: `from=lng,lat,name`, `slat/slon/sname`, or `sname` alone.
  final from = _lngLat(q['from']);
  final fromLat = from.lat ?? _number(q['slat']);
  final fromLng = from.lat != null ? from.lng : _number(q['slon']);
  final fromName =
      from.name ?? _text(q['sname']) ?? PlaceNames.nameAt(fromLat, fromLng);
  final mode = web
      ? switch (q['mode']) {
          'car' => TravelMode.drive,
          'walk' => TravelMode.walk,
          'bus' => TravelMode.transit,
          'ride' => TravelMode.ride,
          _ => null,
        }
      : uri.host == 'navi'
      ? TravelMode.drive
      : switch (q['t']) {
          '0' => TravelMode.drive,
          '1' => TravelMode.transit,
          '2' => TravelMode.walk,
          '3' => TravelMode.ride,
          _ => null,
        };
  return AppLink(
    AppLinkKind.amap,
    uri,
    from: fromName,
    to: toName,
    place: MapPlace(
      lat: toLat,
      lng: toLng,
      name: toName,
      fromLat: fromLat,
      fromLng: fromLng,
      fromName: fromName,
      mode: mode,
      route: route,
    ),
  );
}

AppLink _apple(Uri uri) {
  final q = uri.queryParameters;
  final to = _latLng(q['daddr'] ?? q['ll']);
  final from = _latLng(q['saddr']);
  // An address in place of coordinates still names the place.
  final toName =
      _text(q['q']) ??
      (to == null
          ? _text(q['daddr'] ?? q['address'])
          : PlaceNames.nameAt(to.lat, to.lng));
  final fromName =
      _text(q['sname']) ??
      (from == null
          ? _text(q['saddr'])
          : PlaceNames.nameAt(from.lat, from.lng));
  return AppLink(
    AppLinkKind.appleMaps,
    uri,
    from: fromName,
    to: toName,
    place: MapPlace(
      lat: to?.lat,
      lng: to?.lng,
      name: toName,
      fromLat: from?.lat,
      fromLng: from?.lng,
      fromName: fromName,
      mode: switch (q['dirflg']) {
        'd' => TravelMode.drive,
        'w' => TravelMode.walk,
        'r' => TravelMode.transit,
        _ => null,
      },
      route: q.containsKey('daddr'),
    ),
  );
}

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

    // A link without NearSide's notes: the names seen for its coordinates and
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
  // A malformed escape in a name throws on reading the query.
  try {
    return uri.host == 'maps.apple.com' ? _apple(uri) : _amap(uri);
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
}

/// The card for a completed `maps_open` call: the Maps app was opened on
/// the user's say-so, and the chat keeps a card that opens it again.
AppLink? mapsOpenLink(Map? arguments) {
  if (arguments == null) return null;
  double? number(Object? v) =>
      v is num ? v.toDouble() : double.tryParse('${v ?? ''}');
  final lat = number(arguments['latitude']);
  final lng = number(arguments['longitude']);
  if (lat == null || lng == null) return null;
  final name = arguments['name'];
  final directions = arguments['mode'] == 'directions';
  final uri = Uri.https('maps.apple.com', '/', {
    directions ? 'daddr' : 'll': '$lat,$lng',
    if (name is String && name.trim().isNotEmpty) 'q': name.trim(),
    if (directions)
      'dirflg': switch (arguments['transport']) {
        'walking' => 'w',
        'transit' => 'r',
        _ => 'd',
      },
  });
  return _parse('$uri');
}

/// Runs `maps_open` in the map app the cards open, so the confirm card, the
/// hand-off, the reply and the card under it all name one app. Apple Maps
/// goes through [native] (MapKit); Amap and Baidu Maps get their own link.
/// The result's `app` says which one was opened.
Future<Map<String, dynamic>> runMapsOpen(
  Map<String, dynamic> args,
  Future<Map<String, dynamic>> Function() native, {
  @visibleForTesting Future<bool> Function(MapPlace place)? open,
  @visibleForTesting bool? foreground,
}) async {
  await DefaultMap.ensureLoaded();
  final app = DefaultMap.effective;
  if (app == MapApp.apple) {
    final reply = await native();
    return reply['status'] == 'handoff_requested'
        ? {...reply, 'app': app.name}
        : reply;
  }
  final place = mapsOpenLink(args)?.place;
  if (place == null || !place.located) {
    return {'available': true, 'status': 'failed', 'reason': 'invalid_place'};
  }
  final active =
      foreground ??
      WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed;
  if (!active) {
    return {
      'available': true,
      'status': 'failed',
      'reason': 'foreground_required',
    };
  }
  // A moment later, so the reply reaches the chat before NearSide leaves.
  unawaited(
    Future<void>.delayed(
      const Duration(milliseconds: 200),
      () => (open ?? openMapPlace)(place),
    ),
  );
  return {'available': true, 'status': 'handoff_requested', 'app': app.name};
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
        r'^(didi|滴滴|出行|app|应用|小程序|微信|miniprogram|mini|program|link|links|链接|amap|高德|apple|maps|苹果|地图|导航|打开|open|腾讯文档|tencentdocs|tencent|docs|doc|文档|url)+$',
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

/// The card. DiDi: the app's icon, what one tap does, what the link already
/// holds, and an Open capsule. Maps: the icon of the map app a tap opens, the
/// place, the trip and ↗. The whole card is one button.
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

  @override
  void initState() {
    super.initState();
    if (widget.link.map) unawaited(DefaultMap.ensureLoaded());
  }

  /// The map app a tap opens: the default one when this phone can choose
  /// and the link holds coordinates to hand over, else the link's own.
  MapApp get _mapApp {
    final link = widget.link;
    if (DefaultMap.supported && link.place?.located == true) {
      return DefaultMap.effective;
    }
    return link.kind == AppLinkKind.amap ? MapApp.amap : MapApp.apple;
  }

  String get _title {
    final link = widget.link;
    return switch (link.kind) {
      AppLinkKind.didi => t('在滴滴里叫车', 'Ride with DiDi'),
      _ when link.to != null => link.to!,
      _ when link.place?.route == true => t('开始导航', 'Get directions'),
      _ => t('在地图中查看', 'Open in Maps'),
    };
  }

  String? get _subtitle {
    final link = widget.link;
    if (link.kind == AppLinkKind.didi) {
      if (link.from != null && link.to != null) return link.car;
      return link.car == null
          ? t('起终点已填好', 'Trip filled in')
          : '${link.car} · ${t('起终点已填好', 'trip filled in')}';
    }
    final mode = switch (link.place?.mode) {
      TravelMode.drive => t('驾车', 'Driving'),
      TravelMode.walk => t('步行', 'Walking'),
      TravelMode.transit => t('公交', 'Transit'),
      TravelMode.ride => t('骑行', 'Cycling'),
      null => null,
    };
    return mode;
  }

  /// A trip's start and end for the route row. DiDi: only what its link
  /// named. Maps directions: the start defaults to where the user is, and a
  /// destination with coordinates but no name says so.
  (String, String)? get _route {
    final link = widget.link;
    if (link.kind == AppLinkKind.didi) {
      return link.from != null && link.to != null
          ? (link.from!, link.to!)
          : null;
    }
    final place = link.place;
    if (place == null || !place.route) return null;
    const picked = ('地图上选定的位置', 'Place on the map');
    final from =
        link.from ??
        (place.fromLat != null
            ? t(picked.$1, picked.$2)
            : t('我的位置', 'My location'));
    return (from, link.to ?? t(picked.$1, picked.$2));
  }

  String get _app => widget.link.kind == AppLinkKind.didi
      ? t('滴滴', 'DiDi')
      : mapAppName(_mapApp, _zh ? 'zh' : 'en');

  Future<void> _open() async {
    final link = widget.link;
    var opened = false;
    try {
      if (link.place case final place?) {
        opened = await openMapPlace(
          place,
          original: link.kind == AppLinkKind.amap ? link.uri : null,
        );
      } else {
        // DiDi's link redirects straight into its app (onetravel://), with
        // no web page to fall back on: without the app, say so here instead
        // of leaving the user on a browser error.
        if (!await canLaunchUrl(Uri.parse('onetravel://'))) {
          throw StateError('didi_missing');
        }
        opened = await launchUrl(
          link.uri,
          mode: LaunchMode.externalApplication,
        );
      }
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

  Widget _icon() => switch (widget.link.kind) {
    AppLinkKind.didi => AppIconTile.appIcon(
      'assets/connectors/didi.png',
      size: 40,
    ),
    _ => mapAppIcon(_mapApp, size: 40),
  };

  @override
  Widget build(BuildContext context) {
    if (!widget.link.map) return _card();
    return ListenableBuilder(
      listenable: Listenable.merge([DefaultMap.chosen, DefaultMap.installed]),
      builder: (context, _) => _card(),
    );
  }

  Widget _card() {
    final link = widget.link;
    final subtitle = _subtitle;
    final route = _route;
    final base = Nova.inset;
    final words = DefaultTextStyle.of(context).style.copyWith(letterSpacing: 0);
    return Semantics(
      button: true,
      label: [
        _title,
        if (route != null) '${route.$1} → ${route.$2}',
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
                  _icon(),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _title,
                          maxLines: link.map ? 1 : null,
                          overflow: link.map ? TextOverflow.ellipsis : null,
                          style: words.copyWith(
                            fontSize: 15,
                            fontWeight: FontWeight.w600,
                            height: 1.3,
                            color: Nova.text,
                          ),
                        ),
                        // Maps: title, then the trip, then how.
                        if (link.map && route != null)
                          Padding(
                            padding: const EdgeInsets.only(top: 3, bottom: 2),
                            child: _Route(route.$1, route.$2, words),
                          ),
                        if (subtitle != null)
                          Text(
                            subtitle,
                            maxLines: link.map ? 2 : null,
                            overflow: link.map ? TextOverflow.ellipsis : null,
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
                  if (link.map)
                    Padding(
                      padding: const EdgeInsetsDirectional.only(end: 4),
                      child: Icon(
                        LucideIcons.arrowUpRight,
                        size: 20,
                        color: Nova.tertiary,
                      ),
                    )
                  else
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
              if (!link.map && route != null)
                Padding(
                  padding: const EdgeInsetsDirectional.only(start: 52, top: 4),
                  child: _Route(route.$1, route.$2, words),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

/// A map app's icon. Baidu Maps has no bundled artwork: a plain map symbol.
Widget mapAppIcon(MapApp app, {double size = 30}) => switch (app) {
  MapApp.apple => AppIconTile.maps(size: size),
  MapApp.amap => AppIconTile.appIcon('assets/connectors/amap.png', size: size),
  MapApp.baidu => AppIconTile.symbol(
    LucideIcons.map,
    color: const Color(0xff3385ff),
    size: size,
  ),
};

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
