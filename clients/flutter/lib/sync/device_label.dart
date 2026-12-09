import 'dart:io';

import 'package:flutter/services.dart';

/// What this phone is called on the Space's devices page. `Platform.localHostname`
/// is `localhost` on iOS and Android, so the name comes from the OS: the name
/// the owner gave the phone when it says something, else its model
/// ("iPhone 13 Pro", "Xiaomi 14").
class DeviceLabel {
  static const channel = MethodChannel('nova/device/v1');

  /// Read once at startup; [SpaceLogs.thisDevice] uses it from then on.
  static String? current;

  static Future<void> load() async {
    if (!Platform.isIOS && !Platform.isAndroid) return;
    try {
      final identity = await channel.invokeMapMethod<String, Object?>(
        'identity',
      );
      current = label(identity ?? const {}, ios: Platform.isIOS);
    } on MissingPluginException {
      // Tests and hosts without the bridge keep the model fallback.
    } on PlatformException {
      // Same.
    }
  }

  /// [identity] is what `nova/device/v1` answered.
  static String label(Map<String, Object?> identity, {required bool ios}) {
    String text(String key) => (identity[key] as String? ?? '').trim();
    final model = ios
        ? iphoneModel(text('machine'))
        : androidModel(text('marketName'), text('manufacturer'), text('model'));
    final name = text('name');
    return _says(name, model) ? name : model;
  }

  /// A name worth showing: not empty, not a host placeholder, and more than
  /// the bare platform word iOS 16+ gives apps without an entitlement.
  static bool _says(String name, String model) {
    final lower = name.toLowerCase();
    return name.isNotEmpty &&
        !const {'localhost', 'iphone', 'ipad', 'android'}.contains(lower) &&
        !lower.startsWith('localhost');
  }

  static String androidModel(
    String marketName,
    String manufacturer,
    String model,
  ) {
    if (marketName.isNotEmpty) {
      return _withBrand(marketName, manufacturer);
    }
    if (model.isEmpty) return manufacturer.isEmpty ? 'Android' : manufacturer;
    return _withBrand(model, manufacturer);
  }

  /// "14" + "Xiaomi" → "Xiaomi 14"; "Xiaomi 14" stays.
  static String _withBrand(String model, String manufacturer) {
    if (manufacturer.isEmpty ||
        model.toLowerCase().startsWith(manufacturer.toLowerCase())) {
      return model;
    }
    final brand = manufacturer[0].toUpperCase() + manufacturer.substring(1);
    return '$brand $model';
  }

  /// `iPhone14,2` → "iPhone 13 Pro"; an identifier missing from the table
  /// stays recognisable as "iPhone"/"iPad".
  static String iphoneModel(String machine) =>
      _iphones[machine] ?? (machine.startsWith('iPad') ? 'iPad' : 'iPhone');

  static const _iphones = {
    'iPhone12,1': 'iPhone 11',
    'iPhone12,3': 'iPhone 11 Pro',
    'iPhone12,5': 'iPhone 11 Pro Max',
    'iPhone12,8': 'iPhone SE',
    'iPhone13,1': 'iPhone 12 mini',
    'iPhone13,2': 'iPhone 12',
    'iPhone13,3': 'iPhone 12 Pro',
    'iPhone13,4': 'iPhone 12 Pro Max',
    'iPhone14,4': 'iPhone 13 mini',
    'iPhone14,5': 'iPhone 13',
    'iPhone14,2': 'iPhone 13 Pro',
    'iPhone14,3': 'iPhone 13 Pro Max',
    'iPhone14,6': 'iPhone SE',
    'iPhone14,7': 'iPhone 14',
    'iPhone14,8': 'iPhone 14 Plus',
    'iPhone15,2': 'iPhone 14 Pro',
    'iPhone15,3': 'iPhone 14 Pro Max',
    'iPhone15,4': 'iPhone 15',
    'iPhone15,5': 'iPhone 15 Plus',
    'iPhone16,1': 'iPhone 15 Pro',
    'iPhone16,2': 'iPhone 15 Pro Max',
    'iPhone17,3': 'iPhone 16',
    'iPhone17,4': 'iPhone 16 Plus',
    'iPhone17,1': 'iPhone 16 Pro',
    'iPhone17,2': 'iPhone 16 Pro Max',
    'iPhone17,5': 'iPhone 16e',
    'iPhone18,3': 'iPhone 17',
    'iPhone18,1': 'iPhone 17 Pro',
    'iPhone18,2': 'iPhone 17 Pro Max',
    'iPhone18,4': 'iPhone Air',
  };
}
