import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/ui/app_link_card.dart';
import 'package:nova_mobile/ui/map_apps.dart';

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
      expect(find.text('西湖'), findsOneWidget);
      expect(find.text('东站 → 西湖 · 驾车'), findsOneWidget);
      expect(find.text('打开'), findsNothing);
      debugDefaultTargetPlatformOverride = null;
    });

    testWidgets('an Amap card without a start shows only the mode', (
      tester,
    ) async {
      await pump(
        tester,
        'https://uri.amap.com/navigation?to=120.13,30.24,%E8%A5%BF%E6%B9%96&mode=car',
      );
      expect(find.text('西湖'), findsOneWidget);
      expect(find.text('驾车'), findsOneWidget);
    });
  });
}
