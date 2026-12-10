/// Messages this far apart get a time line between them in the chat.
const chatTimeGap = Duration(minutes: 10);

/// Whether a time line goes above [current]: the first message, a gap of
/// [chatTimeGap] or more, or a new calendar day.
bool needsChatTime(DateTime? previous, DateTime current) {
  if (previous == null) return true;
  final a = previous.toLocal(), b = current.toLocal();
  return b.difference(a).abs() >= chatTimeGap ||
      a.year != b.year ||
      a.month != b.month ||
      a.day != b.day;
}

/// "18:52", "昨天 21:03", "周一 09:10", "12月8日 09:10", "2025年12月8日 09:10",
/// in this phone's local time.
String chatTimeLabel(DateTime at, DateTime now, String language) {
  final local = at.toLocal(), today = now.toLocal();
  String two(int value) => value.toString().padLeft(2, '0');
  final clock = '${two(local.hour)}:${two(local.minute)}';
  // Calendar days, not elapsed time: a daylight-saving day is 23 or 25 hours.
  final days = DateTime.utc(
    today.year,
    today.month,
    today.day,
  ).difference(DateTime.utc(local.year, local.month, local.day)).inDays;
  final zh = language == 'zh';
  const months = [
    'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
    'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
  ];
  final day = switch (days) {
    0 => null,
    1 => zh ? '昨天' : 'Yesterday',
    > 1 && < 7 =>
      zh
          ? const ['周一', '周二', '周三', '周四', '周五', '周六', '周日'][local.weekday - 1]
          : const [
              'Mon',
              'Tue',
              'Wed',
              'Thu',
              'Fri',
              'Sat',
              'Sun',
            ][local.weekday - 1],
    _ when local.year == today.year =>
      zh
          ? '${local.month}月${local.day}日'
          : '${months[local.month - 1]} ${local.day}',
    _ =>
      zh
          ? '${local.year}年${local.month}月${local.day}日'
          : '${months[local.month - 1]} ${local.day}, ${local.year}',
  };
  return day == null ? clock : '$day $clock';
}
