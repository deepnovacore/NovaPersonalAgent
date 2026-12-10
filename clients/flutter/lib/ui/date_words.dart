// Dates as the app shows them: a day always carries its weekday.

const weekdaysZh = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];
const weekdaysEn = ['Mon', 'Tue', 'Wed', 'Thu', 'Fri', 'Sat', 'Sun'];
const monthsEn = [
  'Jan', 'Feb', 'Mar', 'Apr', 'May', 'Jun', //
  'Jul', 'Aug', 'Sep', 'Oct', 'Nov', 'Dec',
];

/// 「周三」 / "Wed".
String weekdayWord(DateTime day, String language) =>
    (language == 'zh' ? weekdaysZh : weekdaysEn)[day.weekday - 1];

/// 「12月9日 周三」 / "Wed, Dec 9"; with [year], 「2027年1月5日 周二」 /
/// "Tue, Jan 5, 2027".
String dayLabel(DateTime day, String language, {bool year = false}) =>
    language == 'zh'
    ? '${year ? '${day.year}年' : ''}${day.month}月${day.day}日 '
          '${weekdaysZh[day.weekday - 1]}'
    : '${weekdaysEn[day.weekday - 1]}, ${monthsEn[day.month - 1]} ${day.day}'
          '${year ? ', ${day.year}' : ''}';
