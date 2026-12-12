import 'package:flutter/material.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';

/// Card kind colours, mirrored from the shared contract palette
/// (tests/fixtures/personal-agent/v1/contract/kind-tone-palette.json).
/// timeline_palette_test.dart asserts the two stay equal. The values are the
/// desktop `--nova-*` tokens, so text here can differ by a shade from `NearSide`.
typedef TimelineKindColors = ({Color accent, Color wash});

const timelineKindPalette =
    <String, ({TimelineKindColors light, TimelineKindColors dark})>{
      'insight': (
        light: (accent: Color(0xFF2251C6), wash: Color(0xFFE4EDFE)),
        dark: (accent: Color(0xFF9EBDFD), wash: Color(0xFF1A2742)),
      ),
      'attention': (
        light: (accent: Color(0xFFB42318), wash: Color(0xFFFDECEA)),
        dark: (accent: Color(0xFFFF7B72), wash: Color(0xFF34181A)),
      ),
      'deadline': (
        light: (accent: Color(0xFF884D07), wash: Color(0xFFFFF1DC)),
        dark: (accent: Color(0xFFF2B54F), wash: Color(0xFF2E2414)),
      ),
      'progress': (
        light: (accent: Color(0xFF1E7A3A), wash: Color(0xFFE6F4EA)),
        dark: (accent: Color(0xFF4CC27A), wash: Color(0xFF13281B)),
      ),
    };

/// Fact tone dots; `neutral` shows no dot.
const timelineTonePalette = <String, ({Color? light, Color? dark})>{
  'neutral': (light: null, dark: null),
  'risk': (light: Color(0xFFB42318), dark: Color(0xFFFF7B72)),
  'warning': (light: Color(0xFFF29A1F), dark: Color(0xFFF2A93B)),
  'positive': (light: Color(0xFF1E7A3A), dark: Color(0xFF4CC27A)),
};

/// A card's kind; anything unknown (including legacy cards) reads as insight.
String timelineKind(Object? value) =>
    value is String && timelineKindPalette.containsKey(value)
    ? value
    : 'insight';

TimelineKindColors timelineKindColors(BuildContext context, String kind) {
  final entry = timelineKindPalette[timelineKind(kind)]!;
  return Theme.of(context).brightness == Brightness.dark
      ? entry.dark
      : entry.light;
}

Color? timelineToneColor(BuildContext context, Object? tone) {
  final entry = timelineTonePalette[tone];
  if (entry == null) return null;
  return Theme.of(context).brightness == Brightness.dark
      ? entry.dark
      : entry.light;
}

/// Same glyphs as the desktop card (TriangleAlert, Clock, Check, Lightbulb).
const timelineKindIcons = <String, IconData>{
  'attention': LucideIcons.triangleAlert,
  'deadline': LucideIcons.clock,
  'progress': LucideIcons.check,
  'insight': LucideIcons.lightbulb,
};

/// The heading above `why_now`, per kind (desktop timeline.tsx).
const timelineReasonLabels = <String, (String, String)>{
  'attention': ('影响', 'Impact'),
  'deadline': ('时间窗口', 'Time window'),
  'progress': ('进展', 'Progress'),
  'insight': ('判断', 'Assessment'),
};

/// Screen-reader names for the tone dots; `neutral` has no dot.
const timelineToneLabels = <String, (String, String)>{
  'risk': ('风险', 'Risk'),
  'warning': ('需留意', 'Needs attention'),
  'positive': ('正面', 'Positive'),
};
