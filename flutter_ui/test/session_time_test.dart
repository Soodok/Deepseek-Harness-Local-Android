import 'package:dsh_native_chat/src/ui/session_time.dart';
import 'package:flutter_test/flutter_test.dart';

final _now = DateTime(2026, 12, 6, 15, 0);

void main() {
  test('seconds and milliseconds are both understood', () {
    final at = DateTime(2026, 12, 6, 14, 57);
    expect(sessionInstant(at.millisecondsSinceEpoch), at);
    expect(sessionInstant(at.millisecondsSinceEpoch ~/ 1000), at);
    expect(sessionInstant(0), isNull);
  });

  test('labels read like a person would say them', () {
    String label(DateTime at) =>
        sessionTimeLabel(at.millisecondsSinceEpoch, _now)!;
    expect(label(_now.subtract(const Duration(seconds: 20))), '刚刚');
    expect(label(_now.subtract(const Duration(minutes: 3))), '3 分钟前');
    expect(label(_now.subtract(const Duration(hours: 2))), '2 小时前');
    expect(label(DateTime(2026, 12, 5, 23, 10)), '昨天');
    expect(label(DateTime(2026, 12, 2, 9)), '周三');
    expect(label(DateTime(2026, 11, 20, 9)), '11月20日');
    expect(label(DateTime(2025, 11, 20, 9)), '2025/11/20');
    expect(sessionTimeLabel(0, _now), isNull);
  });

  test('with the clock, a day label also gives the time of day', () {
    String label(DateTime at) =>
        sessionTimeLabel(at.millisecondsSinceEpoch, _now, withClock: true)!;
    // Minutes apart already reads apart.
    expect(label(_now.subtract(const Duration(minutes: 3))), '3 分钟前');
    expect(label(DateTime(2026, 12, 6, 9, 5)), '09:05');
    expect(label(DateTime(2026, 12, 5, 23, 10)), '昨天 23:10');
    expect(label(DateTime(2026, 12, 2, 9)), '周三 09:00');
    expect(label(DateTime(2026, 11, 20, 14, 30)), '11月20日 14:30');
    expect(label(DateTime(2025, 11, 20, 9)), '2025/11/20 09:00');
  });

  test('a clock running ahead never says the future', () {
    expect(
      sessionTimeLabel(
        _now.add(const Duration(minutes: 5)).millisecondsSinceEpoch,
        _now,
      ),
      '刚刚',
    );
  });

  test('local calendar boundaries survive daylight saving changes', () {
    for (final date in [DateTime(2026, 3, 8, 12), DateTime(2026, 11, 1, 12)]) {
      final at = date.millisecondsSinceEpoch;
      final tomorrow = DateTime(date.year, date.month, date.day + 1, 12);
      final nextWeek = DateTime(date.year, date.month, date.day + 7, 12);
      expect(sessionAge(at, tomorrow), SessionAge.yesterday);
      expect(sessionTimeLabel(at, tomorrow), '昨天');
      expect(sessionAge(at, nextWeek), SessionAge.older);
      expect(sessionTimeLabel(at, nextWeek), '${date.month}月${date.day}日');
    }
  });

  test('ages group by calendar day', () {
    SessionAge age(DateTime at) => sessionAge(at.millisecondsSinceEpoch, _now);
    expect(age(DateTime(2026, 12, 6, 0, 1)), SessionAge.today);
    expect(age(DateTime(2026, 12, 5, 23, 59)), SessionAge.yesterday);
    expect(age(DateTime(2026, 11, 30)), SessionAge.week);
    expect(age(DateTime(2026, 11, 29)), SessionAge.older);
    expect(sessionAge(0, _now), SessionAge.older);
    expect(SessionAge.today.label, '今天');
  });
}
