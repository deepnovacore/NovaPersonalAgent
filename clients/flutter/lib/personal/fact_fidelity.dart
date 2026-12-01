/// Phone port of the Host's deterministic fact check
/// (runtime/src/memory-substrate/fact-fidelity.ts): a generated text may only
/// state dates and measured numbers its sources contain. It lowers the chance
/// of a silently altered fact; it is not a proof.
bool factsMatchSources(String generated, Iterable<String> sources) {
  final origin = [
    for (final source in sources)
      if (source.trim().isNotEmpty) _Facts.of(source),
  ];
  if (generated.trim().isEmpty || origin.isEmpty) return true;
  final facts = _Facts.of(generated);
  bool any(bool Function(_Facts) test) => origin.any(test);
  return facts.full.every(
        (date) => any(
          (o) =>
              o.full.contains(date) || o.shortOnly.contains(date.substring(5)),
        ),
      ) &&
      facts.monthDay.every((key) => any((o) => o.monthDay.contains(key))) &&
      facts.numbers.every((value) => any((o) => o.numbers.contains(value)));
}

final _fullDate = RegExp(
  r'(?<![\d.])(\d{4})(?:[-/](\d{1,2})[-/](\d{1,2})|\s{0,2}年\s{0,2}(\d{1,2})\s{0,2}月\s{0,2}(\d{1,2})(?:\s{0,2}[日号])?)(?!\d)',
);
final _shortDate = RegExp(
  r'(?<![\d年])(\d{1,2})\s{0,2}月\s{0,2}(\d{1,2})\s{0,2}[日号]',
);
const _number = r'(?:\d{1,3}(?:,\d{3})+|\d+)(?:\.\d+)?';
const _units =
    r'(?:万|千)?(?:元|块|yuan|rmb)|美元|usd|dollars?|小时|分钟|天|周|月(?!份)|年|公里|次|kg|km|%';
final _measured = RegExp(
  '(?<![A-Za-z0-9_.,])(?:([¥\$])\\s?($_number)([万千])?|($_number)\\s?($_units)(?![a-z]))',
  caseSensitive: false,
);

class _Facts {
  _Facts._(this.full, this.monthDay, this.shortOnly, this.numbers);

  factory _Facts.of(String raw) {
    final full = <String>{}, monthDay = <String>{}, shortOnly = <String>{};
    var text = _halfWidth(raw).replaceAllMapped(_fullDate, (m) {
      final month = _pad(m[2] ?? m[4]!), day = _pad(m[3] ?? m[5]!);
      full.add('${m[1]}-$month-$day');
      monthDay.add('$month-$day');
      return ' ';
    });
    text = text.replaceAllMapped(_shortDate, (m) {
      final key = '${_pad(m[1]!)}-${_pad(m[2]!)}';
      monthDay.add(key);
      shortOnly.add(key);
      return ' ';
    });
    return _Facts._(full, monthDay, shortOnly, _numbers(text));
  }

  final Set<String> full, monthDay, shortOnly, numbers;

  static String _pad(String value) => value.padLeft(2, '0');

  /// The part of NFKC that changes what these patterns see.
  static String _halfWidth(String text) => String.fromCharCodes([
    for (final rune in text.runes)
      if (rune >= 0xff01 && rune <= 0xff5e)
        rune - 0xfee0
      else if (rune == 0xffe5)
        0xa5
      else if (rune == 0x3000 || rune == 0xa0)
        0x20
      else
        rune,
  ]);

  static Set<String> _numbers(String text) => {
    for (final match in _measured.allMatches(text)) _numberKey(match),
  };

  static String _numberKey(RegExpMatch match) {
    const minutes = {'分钟': 1, '小时': 60, '天': 1440, '周': 10080};
    final unit = (match[1] ?? match[5]!).toLowerCase();
    final raw = match[2] ?? match[4]!;
    final currency =
        unit == '¥' || RegExp(r'^(?:[万千])?(?:元|块|yuan|rmb)$').hasMatch(unit);
    final family = currency
        ? 'cny'
        : RegExp(r'^(?:\$|美元|usd|dollars?)$').hasMatch(unit)
        ? 'usd'
        : minutes.containsKey(unit)
        ? 'duration'
        : unit;
    int magnitude(String? mark) => switch (mark) {
      '万' => 10000,
      '千' => 1000,
      _ => 1,
    };
    final factor = match[3] != null
        ? magnitude(match[3])
        : currency
        ? magnitude(unit.substring(0, 1))
        : minutes[unit] ?? 1;
    return '$family:${_scaled(raw, factor)}';
  }

  /// Decimal multiplication stays exact, including fractional minutes.
  static String _scaled(String raw, int factor) {
    final parts = raw.replaceAll(',', '').split('.');
    final fraction = parts.length > 1 ? parts[1] : '';
    final digits = (BigInt.parse(parts[0] + fraction) * BigInt.from(factor))
        .toString();
    if (fraction.isEmpty) return digits;
    final padded = digits.padLeft(fraction.length + 1, '0');
    final cut = padded.length - fraction.length;
    final tail = padded.substring(cut).replaceFirst(RegExp(r'0+$'), '');
    final whole = padded.substring(0, cut);
    return tail.isEmpty ? whole : '$whole.$tail';
  }
}
