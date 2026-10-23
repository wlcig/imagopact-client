/// 节假日日历（`GET /api/holidays?year=`）。
///
/// 后端代理假日数据并按年缓存；接口不可用时前端降级为「周末即休息」，
/// 所以这里只保留工作日 / 休息日两个日期集合，缺数据也能判定。
class HolidayCalendar {
  const HolidayCalendar({
    required this.year,
    this.versionCode = 0,
    this.freeDates = const {},
    this.workDates = const {},
  });

  final int year;

  /// 后端数据版本号（节假日调整会变），仅用于展示。
  final int versionCode;

  /// 放假日期（`yyyy-MM-dd`），含调休放假的周末。
  final Set<String> freeDates;

  /// 调休上班日期（`yyyy-MM-dd`），周末但要上班。
  final Set<String> workDates;

  /// 空日历：没有接口数据时用，判定退化为「周末休息」。
  factory HolidayCalendar.empty(int year) => HolidayCalendar(year: year);

  static String dateKey(DateTime day) {
    String two(int value) => value.toString().padLeft(2, '0');
    return '${day.year}-${two(day.month)}-${two(day.day)}';
  }

  /// 是否休息日：调休上班优先，其次看放假表，都没有就按周末。
  bool isFreeDay(DateTime day) {
    final key = dateKey(day);
    if (workDates.contains(key)) return false;
    if (freeDates.contains(key)) return true;
    return day.weekday >= DateTime.saturday;
  }

  /// 从 [from]（含当天）起找**本年历内**的第一个休息日；
  /// 到年底都没有就返回 null（跨年由调用方取下一年的年历接着找）。
  DateTime? nextFreeDay(DateTime from) {
    var day = DateTime(from.year, from.month, from.day);
    final end = DateTime(year + 1, 1, 1);
    while (day.isBefore(end)) {
      if (isFreeDay(day)) return day;
      day = day.add(const Duration(days: 1));
    }
    return null;
  }

  bool get isEmpty => freeDates.isEmpty && workDates.isEmpty;

  factory HolidayCalendar.fromJson(Map<String, dynamic> json) =>
      HolidayCalendar(
        year: (json['year'] as num?)?.toInt() ?? DateTime.now().year,
        versionCode: (json['versioncode'] as num?)?.toInt() ?? 0,
        freeDates: {
          for (final e in (json['free_dates'] as List?) ?? const []) '$e',
        },
        workDates: {
          for (final e in (json['work_dates'] as List?) ?? const []) '$e',
        },
      );
}
