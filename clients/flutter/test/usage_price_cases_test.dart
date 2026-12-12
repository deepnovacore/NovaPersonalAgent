// The price cases shared with the runtime (docs/specs/fixtures): both price
// tables must give the same amounts.
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/usage/usage_pricing.dart';
import 'package:nova_mobile/usage/usage_record.dart';

void main() {
  final fixture =
      jsonDecode(
            File(
              '../../docs/specs/fixtures/usage-price-cases.json',
            ).readAsStringSync(),
          )
          as Map<String, dynamic>;

  test('the shared cases carry this table\'s price date', () {
    expect(fixture['priceDate'], usagePriceDate);
  });

  for (final c in (fixture['cases'] as List).cast<Map<String, dynamic>>()) {
    test(c['name'] as String, () {
      int? n(String key) => (c[key] as num?)?.toInt();
      final record = UsageRecord(
        at: DateTime.parse(c['at'] as String? ?? '2026-12-13T02:00:00Z'),
        provider: c['provider'] as String,
        host: c['host'] as String,
        service: UsageService.values.byName(c['service'] as String),
        model: c['model'] as String,
        feature: UsageFeature.chat,
        outcome: UsageOutcome.success,
        source: UsageSource.reported,
        inputTokens: n('inputTokens'),
        outputTokens: n('outputTokens'),
        cachedTokens: n('cachedTokens'),
        reasoningTokens: n('reasoningTokens'),
        inputTextTokens: n('inputTextTokens'),
        inputAudioTokens: n('inputAudioTokens'),
        outputTextTokens: n('outputTextTokens'),
        outputAudioTokens: n('outputAudioTokens'),
        audioMs: n('audioMs'),
        characters: n('characters'),
        textBytes: n('textBytes'),
        reportedCostUsd: (c['reportedCostUsd'] as num?)?.toDouble(),
      );
      final price = priceUsage(record);
      final expected = c['expect'] as Map<String, dynamic>?;
      if (expected == null) {
        expect(price, isNull);
        return;
      }
      expect(price, isNotNull);
      expect(price!.cny, closeTo((expected['cny'] as num).toDouble(), 1e-9));
      expect(price.usd, closeTo((expected['usd'] as num).toDouble(), 1e-9));
    });
  }
}
