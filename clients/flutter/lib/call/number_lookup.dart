/// Finds a business's phone number by running a read-only lookup task in a
/// maps or reviews app. It never dials; every number it returns was read from
/// the screen by the native side and is validated again here.
class NumberLookup {
  NumberLookup({
    required this.listApps,
    required this.runTask,
    required this.validate,
  });

  /// Installed apps as `{apps: [{package, label}]}`.
  final Future<Map<String, dynamic>> Function() listApps;

  /// The native chat task runner: request, operation id, result.
  final Future<Map<String, dynamic>> Function(
    Map<String, dynamic> request,
    String id,
  )
  runTask;

  /// The dialable form of a number; throws when it is not one.
  final Future<String> Function(String number) validate;

  /// Maps and reviews apps in the order they are tried.
  static const preferredApps = <(String, String)>[
    ('com.autonavi.minimap', '高德地图'),
    ('com.baidu.BaiduMap', '百度地图'),
    ('com.tencent.map', '腾讯地图'),
    ('com.dianping.v1', '大众点评'),
    ('com.sankuai.meituan', '美团'),
  ];

  static const maxCandidates = 3;

  static const _hints = <String, String>{
    'no_lookup_app':
        'No maps or reviews app was found on this phone. Ask the user to install one (for example 高德地图), or to give you the number.',
    'device_busy':
        'Another phone task is still running. Tell the user, and try again once it has finished.',
    'left_for_dialer':
        'The lookup ended up in the phone dialer, so it was stopped. Nothing was dialled. Ask the user for the number.',
    'unexpected_call_blocked':
        'The app tried to start a call during the lookup and it was blocked. Nothing was dialled. Ask the user for the number.',
    'number_not_on_screen':
        'The number could not be confirmed on the screen. Ask the user for the number.',
    'helper_unavailable': _setup,
    'model_settings_required': _setup,
    'display_unavailable': _setup,
  };
  static const _setup =
      'NearSide\'s phone control is not set up or not connected. The user can pair it in NearSide under Phone control, then try again, or give you the number.';

  /// One line of plain text: no control characters, no brackets that could
  /// close the quoted business name, capped at [max] characters.
  static String clean(String? text, int max) {
    final flat = (text ?? '')
        .replaceAll(RegExp(r'[\u0000-\u001f\u007f  ]+'), ' ')
        .replaceAll(RegExp(r'[「」]'), ' ')
        .replaceAll(RegExp(r'\s+'), ' ')
        .trim();
    return String.fromCharCodes(flat.runes.take(max));
  }

  static String _hintFor(Map result) {
    final code = result['reason'] ?? result['error'];
    if (code is! String) return '';
    if (code.startsWith('accessibility_')) return _setup;
    return _hints[code] ?? '';
  }

  Future<Map<String, dynamic>> find(
    Map<String, dynamic> args,
    String operationId,
  ) async {
    final business = clean(args['business'] as String?, 80);
    final area = clean(args['area'] as String?, 80);
    if (business.isEmpty) {
      return {'status': 'failed', 'reason': 'business_required'};
    }
    final appName = clean(args['app_name'] as String?, 40);
    String label;
    String? package;
    if (appName.isNotEmpty) {
      label = appName;
    } else {
      final List installed;
      try {
        installed = (await listApps())['apps'] as List? ?? const [];
      } catch (_) {
        return {'status': 'failed', 'reason': 'installed_apps_unavailable'};
      }
      final have = {
        for (final app in installed.whereType<Map>())
          if (app['package'] is String) app['package'] as String: app['label'],
      };
      final pick = preferredApps
          .where((app) => have.containsKey(app.$1))
          .firstOrNull;
      if (pick == null) {
        return {
          'status': 'failed',
          'reason': 'no_lookup_app',
          'what_the_user_can_do': _hints['no_lookup_app'],
        };
      }
      package = pick.$1;
      final installedLabel = clean('${have[package] ?? ''}', 40);
      label = installedLabel.isEmpty ? pick.$2 : installedLabel;
    }
    final where = area.isEmpty ? '' : '（地区：$area）';
    final Map<String, dynamic> result;
    try {
      result = await runTask({
        'goal':
            '在$label里搜索「$business」$where，打开最匹配的商家页面，找到它的联系电话。只查看，不下单、不预订、不收藏、不拨打。',
        'acceptance': '屏幕上能看到该商家的电话号码。',
        'mode': 'lookup',
        if (package != null) 'target_package': package else 'app_name': label,
      }, operationId);
    } catch (_) {
      return {'status': 'outcome_unknown', 'reason': 'lookup_failed'};
    }
    if (result['status'] != 'completed') {
      final hint = _hintFor(result);
      return {...result, if (hint.isNotEmpty) 'what_the_user_can_do': hint};
    }
    final found = result['found'];
    final candidates = <Map<String, dynamic>>[];
    final seen = <String>{};
    if (found is List) {
      for (final item in found) {
        if (candidates.length >= maxCandidates) break;
        if (item is! Map) continue;
        final shown = item['number'];
        if (shown is! String || shown.trim().isEmpty || shown.length > 40) {
          continue;
        }
        final String dialable;
        try {
          dialable = await validate(shown.trim());
        } catch (_) {
          continue;
        }
        if (!seen.add(dialable)) continue;
        final name = clean(item['name'] as String?, 80);
        final address = clean(item['address'] as String?, 120);
        candidates.add({
          'name': name.isEmpty ? business : name,
          if (address.isNotEmpty) 'address': address,
          'number': dialable,
          'shown': shown.trim(),
        });
      }
    }
    return {
      'status': 'completed',
      'source_app': label,
      'candidates': candidates,
      if (candidates.isEmpty)
        'note': 'The business or its number was not found in $label.',
    };
  }
}
