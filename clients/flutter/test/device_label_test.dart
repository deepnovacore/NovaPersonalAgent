import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/device_label.dart';

void main() {
  test('an iPhone without a usable name shows its model', () {
    for (final name in ['', 'localhost', 'iPhone', ' localhost ']) {
      expect(
        DeviceLabel.label({'name': name, 'machine': 'iPhone14,2'}, ios: true),
        'iPhone 13 Pro',
      );
    }
  });

  test('an owner-given name wins over the model', () {
    expect(
      DeviceLabel.label({'name': '小王的手机', 'machine': 'iPhone14,2'}, ios: true),
      '小王的手机',
    );
  });

  test('an unknown identifier still says iPhone or iPad', () {
    expect(DeviceLabel.iphoneModel('iPhone99,1'), 'iPhone');
    expect(DeviceLabel.iphoneModel('iPad16,3'), 'iPad');
  });

  test('Android: retail name over the model code, brand in front', () {
    expect(
      DeviceLabel.label({
        'name': '',
        'marketName': '14',
        'manufacturer': 'Xiaomi',
        'model': '23127PN0CC',
      }, ios: false),
      'Xiaomi 14',
    );
    expect(
      DeviceLabel.label({
        'marketName': 'Xiaomi 14',
        'manufacturer': 'Xiaomi',
        'model': '23127PN0CC',
      }, ios: false),
      'Xiaomi 14',
    );
    expect(
      DeviceLabel.label({
        'manufacturer': 'google',
        'model': 'Pixel 8',
      }, ios: false),
      'Google Pixel 8',
    );
    expect(
      DeviceLabel.label({
        'name': 'localhost',
        'manufacturer': '',
        'model': '',
      }, ios: false),
      'Android',
    );
    expect(
      DeviceLabel.label({
        'name': 'Xiaomi 14',
        'manufacturer': 'Xiaomi',
        'model': '23127PN0CC',
      }, ios: false),
      'Xiaomi 14',
    );
  });
}
