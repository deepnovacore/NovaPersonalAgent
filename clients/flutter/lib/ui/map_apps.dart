import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';

/// The map apps a navigation card can open on iOS.
enum MapApp { apple, amap, baidu }

String mapAppName(MapApp app, String language) {
  final zh = language == 'zh';
  return switch (app) {
    MapApp.apple => zh ? 'Apple 地图' : 'Apple Maps',
    MapApp.amap => zh ? '高德地图' : 'Amap',
    MapApp.baidu => zh ? '百度地图' : 'Baidu Maps',
  };
}

/// How the trip is made; null when the link did not say.
enum TravelMode { drive, walk, transit, ride }

/// Where a map card leads: the destination's coordinates and name, and the
/// start when the link named one (else the map starts from where the user
/// is). Coordinates are as the link gave them: GCJ-02 inside mainland China
/// for both Amap and Apple Maps.
@immutable
final class MapPlace {
  const MapPlace({
    this.lat,
    this.lng,
    this.name,
    this.fromLat,
    this.fromLng,
    this.fromName,
    this.mode,
    this.route = true,
  });

  final double? lat, lng;
  final String? name;
  final double? fromLat, fromLng;
  final String? fromName;
  final TravelMode? mode;

  /// Directions to the place, not just showing it.
  final bool route;

  bool get located => lat != null && lng != null;
  bool get fromLocated => fromLat != null && fromLng != null;
}

/// The link that opens [place] in [app], or null when the place has no
/// coordinates to hand over.
Uri? mapAppUri(MapApp app, MapPlace place) {
  if (!place.located) return null;
  final to = '${place.lat},${place.lng}';
  final from = place.fromLocated ? '${place.fromLat},${place.fromLng}' : null;
  switch (app) {
    case MapApp.apple:
      // `maps://?…`: Uri() would drop the empty host's slashes.
      final query = Uri(
        queryParameters: {
          if (place.route) 'daddr': to else 'll': to,
          'q': ?place.name,
          if (place.route && from != null) 'saddr': from,
          if (place.route && from != null) 'sname': ?place.fromName,
          if (place.route)
            if (place.mode case final mode?)
              'dirflg': switch (mode) {
                TravelMode.walk => 'w',
                TravelMode.transit => 'r',
                _ => 'd',
              },
        },
      ).query;
      return Uri.parse('maps://?$query');
    case MapApp.amap:
      if (!place.route) {
        return Uri(
          scheme: 'iosamap',
          host: 'viewMap',
          queryParameters: {
            'sourceApplication': 'NearSide',
            'poiname': place.name ?? '',
            'lat': '${place.lat}',
            'lon': '${place.lng}',
            'dev': '0',
          },
        );
      }
      return Uri(
        scheme: 'iosamap',
        host: 'path',
        queryParameters: {
          'sourceApplication': 'NearSide',
          if (place.fromLocated) ...{
            'slat': '${place.fromLat}',
            'slon': '${place.fromLng}',
            'sname': ?place.fromName,
          },
          'dlat': '${place.lat}',
          'dlon': '${place.lng}',
          'dname': ?place.name,
          'dev': '0',
          't': switch (place.mode) {
            TravelMode.transit => '1',
            TravelMode.walk => '2',
            TravelMode.ride => '3',
            _ => '0',
          },
        },
      );
    case MapApp.baidu:
      String point(String latLng, String? name) =>
          name == null ? 'latlng:$latLng' : 'latlng:$latLng|name:$name';
      if (!place.route) {
        return Uri(
          scheme: 'baidumap',
          host: 'map',
          path: '/marker',
          queryParameters: {
            'location': to,
            'title': place.name ?? '',
            'coord_type': 'gcj02',
            'src': 'ios.nearside',
          },
        );
      }
      return Uri(
        scheme: 'baidumap',
        host: 'map',
        path: '/direction',
        queryParameters: {
          if (from != null) 'origin': point(from, place.fromName),
          'destination': point(to, place.name),
          'coord_type': 'gcj02',
          'mode': switch (place.mode) {
            TravelMode.walk => 'walking',
            TravelMode.transit => 'transit',
            TravelMode.ride => 'riding',
            _ => 'driving',
          },
          'src': 'ios.nearside',
        },
      );
  }
}

/// The map app navigation cards open, chosen in Connectors. Apple Maps until
/// another installed one is picked; one picked and later removed falls back
/// to Apple Maps.
abstract final class DefaultMap {
  static const _key = 'default_map';

  /// What was picked.
  static final chosen = ValueNotifier<MapApp>(MapApp.apple);

  /// Third-party map apps found on this phone at the last check.
  static final installed = ValueNotifier<Set<MapApp>>({MapApp.apple});

  static Future<void>? _loading;

  /// Whether this phone opens map apps by their own links; elsewhere a card
  /// opens the link as written.
  static bool get supported =>
      !kIsWeb && defaultTargetPlatform == TargetPlatform.iOS;

  /// The app a card opens now.
  static MapApp get effective =>
      installed.value.contains(chosen.value) ? chosen.value : MapApp.apple;

  /// Reads the saved choice and checks which apps are installed, once.
  static Future<void> ensureLoaded() => _loading ??= refresh();

  /// Reads the saved choice and checks again which apps are installed.
  static Future<void> refresh() async {
    try {
      final saved = (await SharedPreferences.getInstance()).getString(_key);
      chosen.value =
          MapApp.values.where((app) => app.name == saved).firstOrNull ??
          MapApp.apple;
    } catch (_) {}
    if (!supported) return;
    final found = {MapApp.apple};
    for (final (app, probe) in [
      (MapApp.amap, 'iosamap://'),
      (MapApp.baidu, 'baidumap://'),
    ]) {
      try {
        if (await canLaunchUrl(Uri.parse(probe))) found.add(app);
      } catch (_) {}
    }
    installed.value = found;
  }

  static Future<void> choose(MapApp app) async {
    chosen.value = app;
    final storage = await SharedPreferences.getInstance();
    if (!await storage.setString(_key, app.name)) {
      throw StateError('preference_save_failed');
    }
  }

  @visibleForTesting
  static void reset() {
    chosen.value = MapApp.apple;
    installed.value = {MapApp.apple};
    _loading = null;
  }
}

/// Opens [place] in the default map app; [original] (the link as written)
/// when this phone cannot pick the app or the place has no coordinates.
Future<bool> openMapPlace(MapPlace place, {Uri? original}) async {
  if (DefaultMap.supported) {
    await DefaultMap.ensureLoaded();
    for (final app in {DefaultMap.effective, MapApp.apple}) {
      final uri = mapAppUri(app, place);
      if (uri == null) continue;
      try {
        if (await launchUrl(uri, mode: LaunchMode.externalApplication)) {
          return true;
        }
      } catch (_) {}
    }
  }
  final fallback =
      original ??
      (place.located
          ? Uri.parse(
              'geo:${place.lat},${place.lng}?q=${place.lat},${place.lng}'
              '${place.name == null ? '' : '(${Uri.encodeComponent(place.name!)})'}',
            )
          : null);
  if (fallback == null) return false;
  return launchUrl(fallback, mode: LaunchMode.externalApplication);
}
