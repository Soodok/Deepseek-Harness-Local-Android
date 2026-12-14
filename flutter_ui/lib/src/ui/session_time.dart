/// Host times arrive as epoch numbers whose unit is not declared: values past
/// 1e12 are milliseconds, smaller positive values seconds, the rest unknown.
DateTime? sessionInstant(num updatedAt) {
  if (updatedAt <= 0) return null;
  final ms = updatedAt > 1e12 ? updatedAt.toInt() : (updatedAt * 1000).toInt();
  return DateTime.fromMillisecondsSinceEpoch(ms);
}

DateTime _day(DateTime t) => DateTime.utc(t.year, t.month, t.day);

const _weekdays = ['周一', '周二', '周三', '周四', '周五', '周六', '周日'];

/// [withClock] adds the time of day to labels that name only a day (and
/// gives the clock time in place of "N 小时前"), so two rows from the same day
/// can be told apart.
///
/// [dayKnown] says a heading above the row already names its day (昨天), so
/// the row gives only the time of day instead of repeating it.
String? sessionTimeLabel(
  num updatedAt,
  DateTime now, {
  bool withClock = false,
  bool dayKnown = false,
}) {
  final at = sessionInstant(updatedAt);
  if (at == null) return null;
  final gap = now.difference(at);
  if (gap.inMinutes < 1) return '刚刚';
  if (gap.inHours < 1) return '${gap.inMinutes} 分钟前';
  final clock =
      '${at.hour.toString().padLeft(2, '0')}:'
      '${at.minute.toString().padLeft(2, '0')}';
  String day(String label) => withClock ? '$label $clock' : label;
  final days = _day(now).difference(_day(at)).inDays;
  if (days == 0) return withClock ? clock : '${gap.inHours} 小时前';
  if (days == 1) return dayKnown ? clock : day('昨天');
  if (days < 7) return day(_weekdays[at.weekday - 1]);
  if (at.year == now.year) return day('${at.month}月${at.day}日');
  return day('${at.year}/${at.month}/${at.day}');
}

enum SessionAge {
  today('今天'),
  yesterday('昨天'),
  week('近 7 天'),
  older('更早');

  const SessionAge(this.label);
  final String label;
}

SessionAge sessionAge(num updatedAt, DateTime now) {
  final at = sessionInstant(updatedAt);
  if (at == null) return SessionAge.older;
  final days = _day(now).difference(_day(at)).inDays;
  if (days <= 0) return SessionAge.today;
  if (days == 1) return SessionAge.yesterday;
  if (days < 7) return SessionAge.week;
  return SessionAge.older;
}
