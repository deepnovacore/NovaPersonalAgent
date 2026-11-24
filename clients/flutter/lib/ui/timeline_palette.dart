import 'package:flutter/cupertino.dart';
import 'package:flutter/material.dart';

/// Card kind colours, mirrored from the shared contract palette
/// (tests/fixtures/personal-agent/v1/contract/kind-tone-palette.json).
/// timeline_palette_test.dart asserts the two stay equal.
typedef TimelineKindColors = ({Color accent, Color wash});

const timelineKindPalette =
    <String, ({TimelineKindColors light, TimelineKindColors dark})>{
      'insight': (
        light: (accent: Color(0xFF087FAE), wash: Color(0xFFE9F5FB)),
        dark: (accent: Color(0xFF72BDDC), wash: Color(0xFF1B303C)),
      ),
      'attention': (
        light: (accent: Color(0xFFB34D53), wash: Color(0xFFFFF0ED)),
        dark: (accent: Color(0xFFF29A9E), wash: Color(0xFF39262D)),
      ),
      'deadline': (
        light: (accent: Color(0xFF9C6B19), wash: Color(0xFFFFF5DF)),
        dark: (accent: Color(0xFFE4BC77), wash: Color(0xFF352E22)),
      ),
      'progress': (
        light: (accent: Color(0xFF138478), wash: Color(0xFFE5F5EF)),
        dark: (accent: Color(0xFF72C9B6), wash: Color(0xFF1B342F)),
      ),
    };

/// Fact tone dots; `neutral` shows no dot.
const timelineTonePalette = <String, ({Color? light, Color? dark})>{
  'neutral': (light: null, dark: null),
  'risk': (light: Color(0xFFDC5364), dark: Color(0xFFDC5364)),
  'warning': (light: Color(0xFFD49020), dark: Color(0xFFD49020)),
  'positive': (light: Color(0xFF229778), dark: Color(0xFF229778)),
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
  'attention': CupertinoIcons.exclamationmark_triangle,
  'deadline': CupertinoIcons.clock,
  'progress': CupertinoIcons.checkmark_alt,
  'insight': CupertinoIcons.lightbulb,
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
  'positive': ('进展良好', 'Going well'),
};
