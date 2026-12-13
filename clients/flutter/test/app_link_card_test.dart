import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/mcp/place_names.dart';
import 'package:nova_mobile/ui/app_link_card.dart';
import 'package:nova_mobile/ui/connector_approval.dart';
import 'package:nova_mobile/ui/map_apps.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  setUp(DefaultMap.reset);

  group('Apple Maps links', () {
    test('destination, start and mode come from the link', () {
      final link = appLinks(
        '开车 25 分钟。\n'
        'https://maps.apple.com/?daddr=30.2489,120.1365&q=%E8%A5%BF%E6%B9%96'
        '&saddr=30.2910,120.2130&sname=%E6%9D%AD%E5%B7%9E%E4%B8%9C%E7%AB%99&dirflg=d',
      ).single;
      expect(link.kind, AppLinkKind.appleMaps);
      expect(link.to, '西湖');
      expect(link.from, '杭州东站');
      final place = link.place!;
      expect((place.lat, place.lng), (30.2489, 120.1365));
      expect((place.fromLat, place.fromLng), (30.2910, 120.2130));
      expect(place.mode, TravelMode.drive);
      expect(place.route, isTrue);
    });

    test('a link without a start or mode leaves them out', () {
      final link = appLinks(
        'https://maps.apple.com/?daddr=30.2489,120.1365&q=Lingyin',
      ).single;
      expect(link.from, isNull);
      expect(link.place!.mode, isNull);
      expect(link.place!.fromLocated, isFalse);
    });

    test('the link line goes from the words', () {
      const text =
          '离你最近的是这家。\n\n'
          'https://maps.apple.com/?daddr=30.25,120.16&q=Arabica&dirflg=w';
      expect(withoutAppLinks(text), '离你最近的是这家。');
      expect(appLinks(text).single.place!.mode, TravelMode.walk);
    });
  });

  group('Amap links', () {
    test('web navigation: from and to as lng,lat,name', () {
      final link = appLinks(
        'https://uri.amap.com/navigation?from=120.2130,30.2910,%E6%9D%AD%E5%B7%9E%E4%B8%9C%E7%AB%99'
        '&to=120.1365,30.2489,%E8%A5%BF%E6%B9%96&mode=car&callnative=1',
      ).single;
      expect(link.kind, AppLinkKind.amap);
      expect(link.from, '杭州东站');
      expect(link.to, '西湖');
      final place = link.place!;
      expect((place.lat, place.lng), (30.2489, 120.1365));
      expect((place.fromLat, place.fromLng), (30.2910, 120.2130));
      expect(place.mode, TravelMode.drive);
      expect(link.amapNavigation, isTrue);
    });

    test('route plan: slat/slon/sname and dlat/dlon/dname', () {
      final link = appLinks(
        'amapuri://route/plan/?slat=30.29&slon=120.21&sname=A&dlat=30.24&dlon=120.13&dname=B&t=2',
      ).single;
      expect((link.from, link.to), ('A', 'B'));
      expect(link.place!.fromLat, 30.29);
      expect(link.place!.lng, 120.13);
      expect(link.place!.mode, TravelMode.walk);
    });

    test('a start named without coordinates', () {
      final link = appLinks(
        'https://uri.amap.com/navigation?to=120.13,30.24,B&sname=%E5%85%AC%E5%8F%B8&mode=bus',
      ).single;
      expect(link.from, '公司');
      expect(link.place!.fromLocated, isFalse);
      expect(link.place!.mode, TravelMode.transit);
    });

    test('no start: nothing made up', () {
      final link = appLinks(
        'https://uri.amap.com/navigation?to=120.13,30.24,B&mode=car',
      ).single;
      expect(link.from, isNull);
      expect(link.to, 'B');
    });

    test('a marker shows the place, without a route', () {
      final link = appLinks(
        'https://uri.amap.com/marker?position=120.21,30.25&name=x',
      ).single;
      expect(link.to, 'x');
      expect(link.place!.route, isFalse);
      expect(link.place!.lat, 30.25);
    });
  });

  group('opening in the default map app', () {
    const place = MapPlace(
      lat: 30.24,
      lng: 120.13,
      name: '西湖',
      fromLat: 30.29,
      fromLng: 120.21,
      fromName: '东站',
      mode: TravelMode.drive,
    );

    test('Apple Maps', () {
      final uri = mapAppUri(MapApp.apple, place)!;
      expect(uri.toString(), startsWith('maps://?'));
      expect(uri.queryParameters, {
        'daddr': '30.24,120.13',
        'q': '西湖',
        'saddr': '30.29,120.21',
        'sname': '东站',
        'dirflg': 'd',
      });
    });

    test('Amap', () {
      final uri = mapAppUri(MapApp.amap, place)!;
      expect('${uri.scheme}://${uri.host}', 'iosamap://path');
      expect(uri.queryParameters['dlat'], '30.24');
      expect(uri.queryParameters['dlon'], '120.13');
      expect(uri.queryParameters['sname'], '东站');
      expect(uri.queryParameters['t'], '0');
    });

    test('Baidu, in GCJ-02', () {
      final uri = mapAppUri(MapApp.baidu, place)!;
      expect(uri.toString(), startsWith('baidumap://map/direction?'));
      expect(uri.queryParameters['destination'], 'latlng:30.24,120.13|name:西湖');
      expect(uri.queryParameters['origin'], 'latlng:30.29,120.21|name:东站');
      expect(uri.queryParameters['coord_type'], 'gcj02');
    });

    test('without coordinates there is nothing to hand over', () {
      expect(mapAppUri(MapApp.apple, const MapPlace(name: 'x')), isNull);
    });

    test('a chosen app that is not installed falls back to Apple Maps', () {
      DefaultMap.chosen.value = MapApp.baidu;
      expect(DefaultMap.effective, MapApp.apple);
      DefaultMap.installed.value = {MapApp.apple, MapApp.baidu};
      expect(DefaultMap.effective, MapApp.baidu);
    });
  });

  group('maps_open and place names', () {
    const trip = {
      'latitude': 22.5333,
      'longitude': 114.0556,
      'name': '星河COCO Park(福田店)',
      'mode': 'directions',
    };

    test('maps_open opens the default map app and says which', () async {
      SharedPreferences.setMockInitialValues({'default_map': 'amap'});
      DefaultMap.installed.value = {MapApp.apple, MapApp.amap};
      var native = false;
      final opened = <MapPlace>[];
      final reply = await runMapsOpen(
        trip,
        () async {
          native = true;
          return {'available': true, 'status': 'handoff_requested'};
        },
        open: (place) async {
          opened.add(place);
          return true;
        },
        foreground: true,
      );
      expect(reply['status'], 'handoff_requested');
      expect(reply['app'], 'amap');
      expect(native, isFalse);
      await Future<void>.delayed(const Duration(milliseconds: 250));
      expect(opened.single.name, '星河COCO Park(福田店)');
      expect(opened.single.route, isTrue);
      expect(mapAppUri(MapApp.amap, opened.single)!.scheme, 'iosamap');
      // The confirm card names the same app.
      final card = connectorApproval('maps.open', trip, 'zh')!;
      expect(card.verb, '打开高德地图');
      expect(card.preview, contains('打开高德地图'));
    });

    test('maps_open in the background opens nothing', () async {
      SharedPreferences.setMockInitialValues({'default_map': 'amap'});
      DefaultMap.installed.value = {MapApp.apple, MapApp.amap};
      final reply = await runMapsOpen(
        trip,
        () async => {},
        open: (_) async => fail('opened'),
        foreground: false,
      );
      expect(reply['reason'], 'foreground_required');
    });

    test('with Apple Maps, maps_open stays on MapKit', () async {
      SharedPreferences.setMockInitialValues({});
      final reply = await runMapsOpen(
        trip,
        () async => {'available': true, 'status': 'handoff_requested'},
        open: (_) async => fail('opened'),
      );
      expect(reply['app'], 'apple');
      final card = connectorApproval('maps.open', trip, 'en')!;
      expect(card.verb, 'Open Apple Maps');
    });

    test('a maps_open call becomes an Apple Maps route', () {
      final link = mapsOpenLink({
        'latitude': 22.5531,
        'longitude': 114.0566,
        'name': '深圳体育馆',
        'mode': 'directions',
        'transport': 'walking',
      })!;
      expect(link.kind, AppLinkKind.appleMaps);
      expect(link.to, '深圳体育馆');
      expect(link.place!.route, isTrue);
      expect(link.place!.mode, TravelMode.walk);
      expect((link.place!.lat, link.place!.lng), (22.5531, 114.0566));
    });

    test('showing a place is not a route', () {
      final link = mapsOpenLink({
        'latitude': 22.5,
        'longitude': 114.0,
        'name': 'x',
      })!;
      expect(link.place!.route, isFalse);
      expect(mapsOpenLink({'name': 'no coordinates'}), isNull);
    });

    test('Apple lookups and nearby coordinates name a place', () {
      PlaceNames.learn({
        'items': [
          {'name': '腾讯滨海大厦', 'latitude': 22.522, 'longitude': 113.935},
        ],
      });
      expect(PlaceNames.nameAt(22.5221, 113.9352), '腾讯滨海大厦');
      expect(PlaceNames.nameAt(22.53, 113.935), isNull);
      // A geocoded address names its row.
      PlaceNames.learn({
        'items': [
          {'latitude': 31.2, 'longitude': 121.4},
        ],
      }, fallback: '上海站');
      expect(PlaceNames.nameAt('31.2', '121.4'), '上海站');
    });
  });

  group('the card', () {
    Future<void> pump(WidgetTester tester, String text) => tester.pumpWidget(
      MaterialApp(
        locale: const Locale('zh'),
        supportedLocales: const [Locale('zh'), Locale('en')],
        localizationsDelegates: GlobalMaterialLocalizations.delegates,
        home: Scaffold(body: AppLinkCard(appLinks(text).single)),
      ),
    );

    testWidgets('an Apple Maps card: place, trip and mode', (tester) async {
      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      addTearDown(() => debugDefaultTargetPlatformOverride = null);
      await pump(
        tester,
        'https://maps.apple.com/?daddr=30.24,120.13&q=%E8%A5%BF%E6%B9%96'
        '&saddr=30.29,120.21&sname=%E4%B8%9C%E7%AB%99&dirflg=d',
      );
      // Title, then the route row: start ● - - ● end, then the mode.
      expect(find.text('西湖'), findsNWidgets(2));
      expect(find.text('东站'), findsOneWidget);
      expect(find.text('驾车'), findsOneWidget);
      expect(find.text('打开'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('an Amap route without a start starts at my location', (
      tester,
    ) async {
      await pump(
        tester,
        'https://uri.amap.com/navigation?to=120.13,30.24,%E8%A5%BF%E6%B9%96&mode=car',
      );
      expect(find.text('西湖'), findsNWidgets(2));
      expect(find.text('我的位置'), findsOneWidget);
      expect(find.text('驾车'), findsOneWidget);
    });

    testWidgets('an Amap navi link is named from this run\'s lookups', (
      tester,
    ) async {
      PlaceNames.learn(
        '{"pois":[{"name":"深圳湾公园","location":"113.9412,22.5101"}]}',
      );
      await pump(
        tester,
        'amapuri://navi?sourceApplication=x&lat=22.51012&lon=113.94118&dev=0',
      );
      expect(find.text('深圳湾公园'), findsNWidgets(2));
      expect(find.text('我的位置'), findsOneWidget);
    });

    testWidgets('coordinates no lookup named say so', (tester) async {
      await pump(
        tester,
        'amapuri://navi?sourceApplication=x&lat=1.234&lon=5.678&dev=0',
      );
      expect(find.text('开始导航'), findsOneWidget);
      expect(find.text('地图上选定的位置'), findsOneWidget);
    });

    testWidgets('showing a place draws no route row', (tester) async {
      await pump(
        tester,
        'https://uri.amap.com/marker?position=120.13,30.24&name=%E8%A5%BF%E6%B9%96',
      );
      expect(find.text('西湖'), findsOneWidget);
      expect(find.text('我的位置'), findsNothing);
    });
  });
}
