import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:nova_mobile/sync/schedule_plan.dart';

// 15 §3.2–3.3 on the phone: the shared planner vectors.

void main() {
  test('shared vectors: who claims which slot, and when', () {
    final cases =
        (jsonDecode(
                  File(
                    '../../tests/fixtures/schedules/v1/plan.json',
                  ).readAsStringSync(),
                )
                as Map)['cases']
            as List;
    expect(cases.length, greaterThanOrEqualTo(15));
    for (final c in cases.cast<Map>()) {
      final i = c['input'] as Map;
      expect(
        planSlot(
          executor: i['executor'] as String,
          enabled: i['enabled'] as bool,
          slot: i['slot'] as int,
          now: i['now'] as int,
          self: i['self'] as String,
          phone: i['phone'] as bool,
          foreground: i['foreground'] as bool,
          members: (i['members'] as List).cast<String>(),
          owner: i['owner'] as String?,
          ownerSeen: i['ownerSeen'] as int?,
          claimed: i['claimed'] as bool,
          reads: i['reads'] as bool? ?? true,
        ).name,
        c['expect'],
        reason: '${c['name']}',
      );
    }
  });
}
