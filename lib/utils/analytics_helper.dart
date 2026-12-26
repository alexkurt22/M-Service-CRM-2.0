import 'dart:math' as math;
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';
import 'debt_helper.dart';
import 'phone_helper.dart';

/// Короткие русские названия месяцев (индекс 0 = Январь .. 11 = Декабрь).
const List<String> kMonthShortRu = [
  'Янв',
  'Фев',
  'Мар',
  'Апр',
  'Май',
  'Июн',
  'Июл',
  'Авг',
  'Сен',
  'Окт',
  'Ноя',
  'Дек',
];

/// Полные русские названия месяцев (именительный падеж).
const List<String> kMonthFullRu = [
  'Январь',
  'Февраль',
  'Март',
  'Апрель',
  'Май',
  'Июнь',
  'Июль',
  'Август',
  'Сентябрь',
  'Октябрь',
  'Ноябрь',
  'Декабрь',
];

/// Русские названия месяцев в предложном падеже («в январе», «в феврале»...).
const List<String> kMonthInRu = [
  'январе',
  'феврале',
  'марте',
  'апреле',
  'мае',
  'июне',
  'июле',
  'августе',
  'сентябре',
  'октябре',
  'ноябре',
  'декабре',
];

/// Пресеты периода статистики.
enum StatsPeriodPreset {
  today,
  days7,
  days30,
  months3,
  year,
  allTime,
  custom,
}

String statsPeriodLabel(StatsPeriodPreset preset) {
  switch (preset) {
    case StatsPeriodPreset.today:
      return 'Сегодня';
    case StatsPeriodPreset.days7:
      return '7 дней';
    case StatsPeriodPreset.days30:
      return '30 дней';
    case StatsPeriodPreset.months3:
      return '3 месяца';
    case StatsPeriodPreset.year:
      return 'Год';
    case StatsPeriodPreset.allTime:
      return 'Всё время';
    case StatsPeriodPreset.custom:
      return 'Свой период';
  }
}

/// Дата заказа для аналитики: приоритетно `completed_at`, fallback `created_at`.
DateTime? getOrderAnalyticsDate(Map<String, dynamic> data) {
  final raw = data['completed_at'] ?? data['created_at'];
  if (raw is Timestamp) return raw.toDate();
  return null;
}

/// Возвращает начало календарного дня (00:00:00).
DateTime startOfDay(DateTime dt) => DateTime(dt.year, dt.month, dt.day);

/// Возвращает конец календарного дня (23:59:59.999).
DateTime endOfDay(DateTime dt) =>
    DateTime(dt.year, dt.month, dt.day, 23, 59, 59, 999);

/// Вычисляет диапазон дат [DateTimeRange] для пресета (null для «Всё время»).
DateTimeRange? resolveStatsDateRange(
  StatsPeriodPreset preset, {
  DateTimeRange? customRange,
  DateTime? nowOverride,
}) {
  final now = nowOverride ?? DateTime.now();
  final todayStart = startOfDay(now);
  final todayEnd = endOfDay(now);

  switch (preset) {
    case StatsPeriodPreset.today:
      return DateTimeRange(start: todayStart, end: todayEnd);
    case StatsPeriodPreset.days7:
      return DateTimeRange(
        start: todayStart.subtract(const Duration(days: 6)),
        end: todayEnd,
      );
    case StatsPeriodPreset.days30:
      return DateTimeRange(
        start: todayStart.subtract(const Duration(days: 29)),
        end: todayEnd,
      );
    case StatsPeriodPreset.months3:
      return DateTimeRange(
        start: DateTime(now.year, now.month - 3, now.day),
        end: todayEnd,
      );
    case StatsPeriodPreset.year:
      return DateTimeRange(
        start: DateTime(now.year - 1, now.month, now.day),
        end: todayEnd,
      );
    case StatsPeriodPreset.allTime:
      return null;
    case StatsPeriodPreset.custom:
      if (customRange == null) return null;
      return DateTimeRange(
        start: startOfDay(customRange.start),
        end: endOfDay(customRange.end),
      );
  }
}

/// Проверяет, попадает ли дата заказа в выбранный период.
bool isDateWithinRange(DateTime? date, DateTimeRange? range) {
  if (range == null) return true;
  if (date == null) return false;
  return !date.isBefore(range.start) && !date.isAfter(range.end);
}

/// Определяет, связан ли заказ с заправкой картриджей.
/// Учитывает `refills_added > 0`, а также явное упоминание заправки в полях заказа.
bool isCartridgeRefillOrder(Map<String, dynamic> data) {
  final rawRefills = data['refills_added'];
  if (rawRefills is num && rawRefills > 0) return true;
  if (rawRefills is String) {
    final parsed = int.tryParse(rawRefills.trim()) ?? 0;
    if (parsed > 0) return true;
  }

  final String jobDetails =
      (data['job_details'] ?? '').toString().toLowerCase();
  final String problem = (data['problem'] ?? '').toString().toLowerCase();
  final String deviceType =
      (data['device_type'] ?? '').toString().toLowerCase();
  final String category = (data['category'] ?? '').toString().toLowerCase();

  if (jobDetails.contains('заправка картридж') ||
      jobDetails.contains('заправк') && jobDetails.contains('картридж')) {
    return true;
  }
  if (category.contains('заправк') ||
      deviceType.contains('заправк') ||
      problem.contains('заправк')) {
    return true;
  }

  return false;
}

/// Извлекает чистую категорию заказа для сводки «Что нас кормит».
String extractOrderCategory(Map<String, dynamic> data) {
  if (data['is_from_store'] == true) {
    return 'Магазин';
  }

  final rawCat = (data['category'] ?? '').toString().trim();
  if (rawCat.isNotEmpty) {
    return rawCat;
  }

  final rawDevice = (data['device_type'] ?? '').toString().trim();
  if (rawDevice.isNotEmpty) {
    final dotIdx = rawDevice.indexOf('•');
    if (dotIdx > 0) {
      final prefix = rawDevice.substring(0, dotIdx).trim();
      if (prefix.isNotEmpty) return prefix;
    }
    if (rawDevice.toLowerCase() == 'заказ из магазина') {
      return 'Магазин';
    }
    return rawDevice;
  }

  if (isCartridgeRefillOrder(data)) {
    return 'Заправка картриджей';
  }

  return 'Без категории';
}

/// Извлекает название услуги/направления для персональной аналитики клиента.
String extractClientServiceLabel(Map<String, dynamic> data) {
  if (data['is_from_store'] == true) {
    return 'Покупка в магазине';
  }
  if (isCartridgeRefillOrder(data)) {
    return 'Заправка картриджей';
  }
  final rawDevice = (data['device_type'] ?? '').toString().trim();
  if (rawDevice.isNotEmpty) {
    return rawDevice;
  }
  final rawCat = (data['category'] ?? '').toString().trim();
  if (rawCat.isNotEmpty) {
    return rawCat;
  }
  return 'Общая заявка';
}

/// Нормализует телефон клиента (или возвращает очищенный исходный).
String normalizeAnalyticsPhone(dynamic raw) {
  final str = (raw ?? '').toString().trim();
  if (str.isEmpty) return '';
  return normalizeTmPhone(str) ?? str;
}

/// Красиво форматирует ось Y компактно (1.2k, 15k и т.д.).
String formatCompactAxisValue(double value) {
  final absVal = value.abs();
  if (absVal >= 1000000) {
    final m = value / 1000000.0;
    return '${m.toStringAsFixed(m >= 10 ? 0 : 1)}M';
  }
  if (absVal >= 1000) {
    final k = value / 1000.0;
    return '${k.toStringAsFixed(k >= 10 ? 0 : 1)}k';
  }
  return value.round().toString();
}

/// Безопасный максимум оси Y (чтобы fl_chart никогда не получал maxY == 0).
double computeNiceMaxY(double rawMax, {bool isCount = false}) {
  if (rawMax <= 0) return isCount ? 4.0 : 100.0;
  final target = rawMax * 1.18;
  if (isCount) {
    if (target <= 4) return 4.0;
    if (target <= 10) return (target.ceil()).toDouble();
    final step = math.pow(10, (math.log(target) / math.ln10).floor()).toDouble();
    final normalized = target / step;
    double nice;
    if (normalized <= 1.5) {
      nice = 1.5;
    } else if (normalized <= 2) {
      nice = 2;
    } else if (normalized <= 3) {
      nice = 3;
    } else if (normalized <= 5) {
      nice = 5;
    } else {
      nice = 10;
    }
    return nice * step;
  }

  final exp = (math.log(target) / math.ln10).floor();
  final magnitude = math.pow(10, exp).toDouble();
  final fraction = target / magnitude;
  double niceFraction;
  if (fraction <= 1.2) {
    niceFraction = 1.2;
  } else if (fraction <= 1.5) {
    niceFraction = 1.5;
  } else if (fraction <= 2.0) {
    niceFraction = 2.0;
  } else if (fraction <= 2.5) {
    niceFraction = 2.5;
  } else if (fraction <= 3.0) {
    niceFraction = 3.0;
  } else if (fraction <= 4.0) {
    niceFraction = 4.0;
  } else if (fraction <= 5.0) {
    niceFraction = 5.0;
  } else if (fraction <= 6.0) {
    niceFraction = 6.0;
  } else if (fraction <= 8.0) {
    niceFraction = 8.0;
  } else {
    niceFraction = 10.0;
  }
  return niceFraction * magnitude;
}

/// Точка на графике динамики за период (день или месяц).
class DynamicsBucket {
  final String key;
  final String shortLabel;
  final String fullLabel;
  double totalPrice;
  double paidCash;
  int ordersCount;

  DynamicsBucket({
    required this.key,
    required this.shortLabel,
    required this.fullLabel,
    this.totalPrice = 0,
    this.paidCash = 0,
    this.ordersCount = 0,
  });
}

class DynamicsSeries {
  final bool isMonthly;
  final List<DynamicsBucket> buckets;

  const DynamicsSeries({
    required this.isMonthly,
    required this.buckets,
  });
}

/// Строит временной ряд динамики: по дням если период <= 45 дней, иначе по месяцам.
DynamicsSeries buildDynamicsSeries({
  required List<Map<String, dynamic>> filteredOrders,
  required DateTimeRange? effectiveRange,
}) {
  DateTime? rangeStart = effectiveRange?.start;
  DateTime? rangeEnd = effectiveRange?.end;

  if (rangeStart == null || rangeEnd == null) {
    for (final data in filteredOrders) {
      final dt = getOrderAnalyticsDate(data);
      if (dt == null) continue;
      if (rangeStart == null || dt.isBefore(rangeStart)) rangeStart = dt;
      if (rangeEnd == null || dt.isAfter(rangeEnd)) rangeEnd = dt;
    }
  }

  if (rangeStart == null || rangeEnd == null) {
    return const DynamicsSeries(isMonthly: false, buckets: []);
  }

  final DateTime sDay = startOfDay(rangeStart);
  final DateTime eDay = startOfDay(rangeEnd);
  final int spanDays = eDay.difference(sDay).inDays + 1;
  final bool isMonthly = spanDays > 45;

  final Map<String, DynamicsBucket> map = {};
  final List<DynamicsBucket> ordered = [];

  if (!isMonthly) {
    final int safeSpan = math.max(1, math.min(spanDays, 46));
    for (int i = 0; i < safeSpan; i++) {
      final d = sDay.add(Duration(days: i));
      final key =
          '${d.year}-${d.month.toString().padLeft(2, '0')}-${d.day.toString().padLeft(2, '0')}';
      final shortLbl =
          '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}';
      final fullLbl =
          '${d.day.toString().padLeft(2, '0')}.${d.month.toString().padLeft(2, '0')}.${d.year}';
      final bucket = DynamicsBucket(
        key: key,
        shortLabel: shortLbl,
        fullLabel: fullLbl,
      );
      map[key] = bucket;
      ordered.add(bucket);
    }

    for (final data in filteredOrders) {
      final dt = getOrderAnalyticsDate(data);
      if (dt == null) continue;
      final key =
          '${dt.year}-${dt.month.toString().padLeft(2, '0')}-${dt.day.toString().padLeft(2, '0')}';
      final bucket = map[key];
      if (bucket == null) continue;
      bucket.totalPrice += getOrderTotalPrice(data);
      bucket.paidCash += getOrderPaidCash(data);
      bucket.ordersCount++;
    }
  } else {
    DateTime cursor = DateTime(sDay.year, sDay.month, 1);
    final DateTime endMonth = DateTime(eDay.year, eDay.month, 1);
    final bool multiYear = sDay.year != eDay.year;

    // Защита от некорректных дат (например, 1970 год в старой записи)
    int guard = 0;
    while (!cursor.isAfter(endMonth) && guard < 120) {
      guard++;
      final key = '${cursor.year}-${cursor.month.toString().padLeft(2, '0')}';
      final mShort = kMonthShortRu[cursor.month - 1];
      final mFull = kMonthFullRu[cursor.month - 1];
      final shortLbl = multiYear
          ? '$mShort ${(cursor.year % 100).toString().padLeft(2, '0')}'
          : mShort;
      final fullLbl = '$mFull ${cursor.year}';
      final bucket = DynamicsBucket(
        key: key,
        shortLabel: shortLbl,
        fullLabel: fullLbl,
      );
      map[key] = bucket;
      ordered.add(bucket);
      cursor = DateTime(cursor.year, cursor.month + 1, 1);
    }

    for (final data in filteredOrders) {
      final dt = getOrderAnalyticsDate(data);
      if (dt == null) continue;
      final key = '${dt.year}-${dt.month.toString().padLeft(2, '0')}';
      final bucket = map[key];
      if (bucket == null) continue;
      bucket.totalPrice += getOrderTotalPrice(data);
      bucket.paidCash += getOrderPaidCash(data);
      bucket.ordersCount++;
    }
  }

  return DynamicsSeries(isMonthly: isMonthly, buckets: ordered);
}

/// Данные сезонности по одному году (12 месяцев: индекс 0..11).
class YearSeasonalitySeries {
  final int year;
  final List<double> monthlyTotalPrice;
  final List<double> monthlyPaidCash;
  final List<int> monthlyOrdersCount;

  YearSeasonalitySeries({required this.year})
      : monthlyTotalPrice = List<double>.filled(12, 0.0),
        monthlyPaidCash = List<double>.filled(12, 0.0),
        monthlyOrdersCount = List<int>.filled(12, 0);

  double get yearTotalPrice =>
      monthlyTotalPrice.fold(0.0, (prev, el) => prev + el);
  double get yearPaidCash => monthlyPaidCash.fold(0.0, (prev, el) => prev + el);
  int get yearOrdersCount =>
      monthlyOrdersCount.fold(0, (prev, el) => prev + el);
}

/// Строит матрицу «Сезонность (Год к году)» по всем завершённым заказам.
List<YearSeasonalitySeries> buildYoYSeasonality(
  List<Map<String, dynamic>> allEligibleOrders,
) {
  final Map<int, YearSeasonalitySeries> byYear = {};

  for (final data in allEligibleOrders) {
    final dt = getOrderAnalyticsDate(data);
    if (dt == null) continue;
    final series = byYear.putIfAbsent(
      dt.year,
      () => YearSeasonalitySeries(year: dt.year),
    );
    final int mIdx = dt.month - 1;
    series.monthlyTotalPrice[mIdx] += getOrderTotalPrice(data);
    series.monthlyPaidCash[mIdx] += getOrderPaidCash(data);
    series.monthlyOrdersCount[mIdx] += 1;
  }

  final years = byYear.keys.toList()..sort();
  return years.map((y) => byYear[y]!).toList();
}

/// Статистика по категории услуг («Что нас кормит»).
class CategoryStat {
  final String name;
  final double totalRevenue;
  final double paidCash;
  final int ordersCount;
  final double sharePercent;

  const CategoryStat({
    required this.name,
    required this.totalRevenue,
    required this.paidCash,
    required this.ordersCount,
    required this.sharePercent,
  });
}

List<CategoryStat> buildCategoryStats(List<Map<String, dynamic>> orders) {
  final Map<String, _MutableCategoryAcc> map = {};
  double grandTotal = 0;

  for (final data in orders) {
    final cat = extractOrderCategory(data);
    final rev = getOrderTotalPrice(data);
    final paid = getOrderPaidCash(data);
    grandTotal += rev;

    final acc = map.putIfAbsent(cat, () => _MutableCategoryAcc(cat));
    acc.totalRevenue += rev;
    acc.paidCash += paid;
    acc.ordersCount++;
  }

  final list = map.values.toList()
    ..sort((a, b) {
      final cmp = b.totalRevenue.compareTo(a.totalRevenue);
      if (cmp != 0) return cmp;
      return b.ordersCount.compareTo(a.ordersCount);
    });

  final int totalOrders = orders.length;
  return list.map((acc) {
    final double share = grandTotal > 0.009
        ? (acc.totalRevenue / grandTotal) * 100.0
        : (totalOrders > 0 ? (acc.ordersCount / totalOrders) * 100.0 : 0.0);
    return CategoryStat(
      name: acc.name,
      totalRevenue: acc.totalRevenue,
      paidCash: acc.paidCash,
      ordersCount: acc.ordersCount,
      sharePercent: share,
    );
  }).toList();
}

class _MutableCategoryAcc {
  final String name;
  double totalRevenue = 0;
  double paidCash = 0;
  int ordersCount = 0;
  _MutableCategoryAcc(this.name);
}

/// KPI одного мастера / сотрудника за выбранный период.
class MasterKpiStat {
  final String key;
  final String name;
  final String phone;
  final int ordersCount;
  final double totalRevenue;
  final double paidCash;
  final double averageCheck;

  const MasterKpiStat({
    required this.key,
    required this.name,
    required this.phone,
    required this.ordersCount,
    required this.totalRevenue,
    required this.paidCash,
    required this.averageCheck,
  });
}

List<MasterKpiStat> buildMasterKpiStats(List<Map<String, dynamic>> orders) {
  final Map<String, _MutableMasterAcc> map = {};

  for (final data in orders) {
    final rawPhone = normalizeAnalyticsPhone(data['assigned_to']);
    final rawName = (data['assigned_name'] ?? '').toString().trim();
    final bool isStore = data['is_from_store'] == true;

    String key;
    String displayName;
    if (rawPhone.isNotEmpty) {
      key = rawPhone;
      displayName = rawName.isNotEmpty ? rawName : rawPhone;
    } else if (rawName.isNotEmpty) {
      key = 'name:${rawName.toLowerCase()}';
      displayName = rawName;
    } else if (isStore) {
      key = '_store_office';
      displayName = 'Магазин / Офис';
    } else {
      key = '_unassigned';
      displayName = 'Без мастера / Офис';
    }

    final acc = map.putIfAbsent(
      key,
      () => _MutableMasterAcc(key: key, name: displayName, phone: rawPhone),
    );
    if (rawName.isNotEmpty &&
        (acc.name == acc.phone || acc.name.startsWith('+'))) {
      acc.name = rawName;
    }
    acc.ordersCount++;
    acc.totalRevenue += getOrderTotalPrice(data);
    acc.paidCash += getOrderPaidCash(data);
  }

  final list = map.values.toList()
    ..sort((a, b) {
      final cmp = b.totalRevenue.compareTo(a.totalRevenue);
      if (cmp != 0) return cmp;
      return b.ordersCount.compareTo(a.ordersCount);
    });

  return list.map((acc) {
    final double avg =
        acc.ordersCount > 0 ? (acc.totalRevenue / acc.ordersCount) : 0.0;
    return MasterKpiStat(
      key: acc.key,
      name: acc.name,
      phone: acc.phone,
      ordersCount: acc.ordersCount,
      totalRevenue: acc.totalRevenue,
      paidCash: acc.paidCash,
      averageCheck: avg,
    );
  }).toList();
}

class _MutableMasterAcc {
  final String key;
  String name;
  final String phone;
  int ordersCount = 0;
  double totalRevenue = 0;
  double paidCash = 0;

  _MutableMasterAcc({
    required this.key,
    required this.name,
    required this.phone,
  });
}

/// Запись рейтинга «Топ-10 клиентов (LTV)».
class TopClientStat {
  final String clientId;
  final String phone;
  final String name;
  final double paidCash;
  final double totalOrderSum;
  final int ordersCount;
  final DateTime? lastOrderAt;

  const TopClientStat({
    required this.clientId,
    required this.phone,
    required this.name,
    required this.paidCash,
    required this.totalOrderSum,
    required this.ordersCount,
    this.lastOrderAt,
  });
}

bool _isPlaceholderClientName(String name) {
  final low = name.trim().toLowerCase();
  return low.isEmpty ||
      low == 'без имени' ||
      low == 'неизвестный клиент' ||
      low == 'неизвестный пользователь' ||
      low == 'клиент';
}

List<TopClientStat> buildTopClients(
  List<Map<String, dynamic>> orders, {
  int limit = 10,
}) {
  final Map<String, _MutableClientAcc> map = {};

  for (final data in orders) {
    final phone = normalizeAnalyticsPhone(data['phone']);
    final rawName = (data['client_name'] ?? '').toString().trim();

    if (phone.isEmpty && _isPlaceholderClientName(rawName)) continue;

    final String key =
        phone.isNotEmpty ? phone : 'name:${rawName.toLowerCase()}';
    final acc = map.putIfAbsent(
      key,
      () => _MutableClientAcc(
        clientId: phone.isNotEmpty ? phone : key,
        phone: phone,
        name: _isPlaceholderClientName(rawName)
            ? (phone.isNotEmpty ? phone : 'Без имени')
            : rawName,
      ),
    );

    if (!_isPlaceholderClientName(rawName) &&
        (_isPlaceholderClientName(acc.name) || acc.name == acc.phone)) {
      acc.name = rawName;
    }

    acc.ordersCount++;
    acc.paidCash += getOrderPaidCash(data);
    acc.totalOrderSum += getOrderTotalPrice(data);

    final dt = getOrderAnalyticsDate(data);
    if (dt != null &&
        (acc.lastOrderAt == null || dt.isAfter(acc.lastOrderAt!))) {
      acc.lastOrderAt = dt;
    }
  }

  final list = map.values.toList()
    ..sort((a, b) {
      final cmpPaid = b.paidCash.compareTo(a.paidCash);
      if (cmpPaid != 0) return cmpPaid;
      final cmpTotal = b.totalOrderSum.compareTo(a.totalOrderSum);
      if (cmpTotal != 0) return cmpTotal;
      return b.ordersCount.compareTo(a.ordersCount);
    });

  return list.take(limit).map((acc) {
    return TopClientStat(
      clientId: acc.clientId,
      phone: acc.phone,
      name: acc.name,
      paidCash: acc.paidCash,
      totalOrderSum: acc.totalOrderSum,
      ordersCount: acc.ordersCount,
      lastOrderAt: acc.lastOrderAt,
    );
  }).toList();
}

class _MutableClientAcc {
  final String clientId;
  final String phone;
  String name;
  double paidCash = 0;
  double totalOrderSum = 0;
  int ordersCount = 0;
  DateTime? lastOrderAt;

  _MutableClientAcc({
    required this.clientId,
    required this.phone,
    required this.name,
  });
}

// =============================================================================
// Блок 4: Персональная аналитика клиента «Сезонность и частота»
// =============================================================================

class ClientServiceStat {
  final String name;
  final int count;
  final double sharePercent;

  const ClientServiceStat({
    required this.name,
    required this.count,
    required this.sharePercent,
  });
}

class ClientFollowUpHint {
  final String title;
  final String message;
  final bool isUrgent;

  const ClientFollowUpHint({
    required this.title,
    required this.message,
    required this.isUrgent,
  });
}

class ClientSeasonalityAnalytics {
  /// 12 значений (индекс 0 = Янв .. 11 = Дек): количество визитов клиента.
  final List<int> monthlyCounts;

  /// 12 значений: сумма заказов по месяцам.
  final List<double> monthlyRevenue;

  /// Максимальное число обращений в одном месяце.
  final int maxMonthlyCount;

  /// Номера пиковых месяцев (1..12).
  final List<int> peakMonths;

  /// Всего учтённых визитов (не перенесённые, не отменённые, с датой).
  final int totalVisits;

  /// Количество уникальных дней визитов.
  final int uniqueVisitDays;

  /// Средний интервал между визитами (в днях), null если < 2 визитов в разные дни.
  final double? averageIntervalDays;

  /// Сколько дней прошло с последнего визита.
  final int? daysSinceLastVisit;

  /// Дата последнего визита.
  final DateTime? lastVisitDate;

  /// Умная подсказка «Повод написать», если сработало условие.
  final ClientFollowUpHint? followUpHint;

  /// Частые услуги/категории клиента (Топ-5).
  final List<ClientServiceStat> topServices;

  const ClientSeasonalityAnalytics({
    required this.monthlyCounts,
    required this.monthlyRevenue,
    required this.maxMonthlyCount,
    required this.peakMonths,
    required this.totalVisits,
    required this.uniqueVisitDays,
    required this.averageIntervalDays,
    required this.daysSinceLastVisit,
    required this.lastVisitDate,
    required this.followUpHint,
    required this.topServices,
  });
}

/// Рассчитывает персональную аналитику «Сезонность и частота» строго локально
/// по уже загруженным заказам клиента (0 запросов в Firestore).
ClientSeasonalityAnalytics buildClientSeasonalityAnalytics(
  List<QueryDocumentSnapshot> orderDocs, {
  DateTime? nowOverride,
}) {
  final now = nowOverride ?? DateTime.now();
  final today = startOfDay(now);

  final List<int> monthlyCounts = List<int>.filled(12, 0);
  final List<double> monthlyRevenue = List<double>.filled(12, 0.0);
  final Set<DateTime> uniqueDays = {};
  final Set<int> monthsVisitedThisYear = {};
  final Map<int, Set<int>> monthYearsMap = {};
  final Map<String, int> servicesMap = {};

  int totalVisits = 0;
  DateTime? lastVisitDate;

  for (final doc in orderDocs) {
    final data = doc.data() as Map<String, dynamic>;
    if (isOrderJustDelayed(data)) continue;
    final status = (data['status'] ?? '').toString();
    if (status == 'canceled') continue;

    final dt = getOrderAnalyticsDate(data);
    if (dt == null) continue;

    totalVisits++;
    final int mIdx = dt.month - 1;
    monthlyCounts[mIdx]++;
    if (status == 'completed') {
      monthlyRevenue[mIdx] += getOrderTotalPrice(data);
    }

    final dayOnly = startOfDay(dt);
    uniqueDays.add(dayOnly);

    if (dt.year == now.year) {
      monthsVisitedThisYear.add(dt.month);
    }
    monthYearsMap.putIfAbsent(dt.month, () => <int>{}).add(dt.year);

    if (lastVisitDate == null || dt.isAfter(lastVisitDate)) {
      lastVisitDate = dt;
    }

    final serviceLabel = extractClientServiceLabel(data);
    servicesMap[serviceLabel] = (servicesMap[serviceLabel] ?? 0) + 1;
  }

  int maxMonthly = 0;
  for (final c in monthlyCounts) {
    if (c > maxMonthly) maxMonthly = c;
  }

  final List<int> peakMonths = [];
  if (maxMonthly > 0) {
    for (int i = 0; i < 12; i++) {
      if (monthlyCounts[i] == maxMonthly) {
        peakMonths.add(i + 1);
      }
    }
  }

  final sortedDays = uniqueDays.toList()..sort();
  double? averageIntervalDays;
  if (sortedDays.length >= 2) {
    final int totalSpanDays =
        sortedDays.last.difference(sortedDays.first).inDays;
    averageIntervalDays = totalSpanDays / (sortedDays.length - 1);
  }

  int? daysSinceLastVisit;
  if (lastVisitDate != null) {
    final diff = today.difference(startOfDay(lastVisitDate)).inDays;
    daysSinceLastVisit = diff < 0 ? 0 : diff;
  }

  // Умная подсказка «Повод написать»
  ClientFollowUpHint? hint;
  final bool overdueByInterval = averageIntervalDays != null &&
      averageIntervalDays >= 7.0 &&
      daysSinceLastVisit != null &&
      daysSinceLastVisit > averageIntervalDays;

  // Проверяем, наступил ли или недавно прошёл пиковый месяц клиента без заказа в этом году
  int? missedPeakMonth;
  if (peakMonths.isNotEmpty &&
      (daysSinceLastVisit == null || daysSinceLastVisit >= 14)) {
    final int currentMonth = now.month;
    final int prevMonth = currentMonth == 1 ? 12 : currentMonth - 1;
    final List<int> candidates = [currentMonth, prevMonth];

    for (final m in candidates) {
      if (!peakMonths.contains(m)) continue;
      final yearsForM = monthYearsMap[m] ?? const <int>{};
      final bool hasHistoryBeforeCurrentYear =
          yearsForM.any((y) => y < now.year);
      final bool alreadyOrderedInCandidate =
          (m == currentMonth && monthsVisitedThisYear.contains(currentMonth)) ||
              (m == prevMonth &&
                  ((currentMonth > 1 &&
                          monthsVisitedThisYear.contains(prevMonth)) ||
                      (currentMonth == 1 &&
                          yearsForM.contains(now.year - 1) &&
                          (daysSinceLastVisit ?? 999) < 35)));

      if (hasHistoryBeforeCurrentYear && !alreadyOrderedInCandidate) {
        missedPeakMonth = m;
        break;
      }
    }
  }

  if (overdueByInterval &&
      averageIntervalDays != null &&
      daysSinceLastVisit != null &&
      missedPeakMonth != null) {
    final avgRounded = averageIntervalDays.round();
    hint = ClientFollowUpHint(
      title: 'Отличный повод написать!',
      message:
          'Прошло $daysSinceLastVisit дн. с последнего визита (обычно раз в ~$avgRounded дн.), '
          'а в ${kMonthInRu[missedPeakMonth - 1]} клиент традиционно обращается чаще всего — '
          'нового заказа пока не было.',
      isUrgent: true,
    );
  } else if (overdueByInterval &&
      averageIntervalDays != null &&
      daysSinceLastVisit != null) {
    final avgRounded = averageIntervalDays.round();
    hint = ClientFollowUpHint(
      title: 'Пора напомнить о себе',
      message:
          'С последнего визита прошло $daysSinceLastVisit дн., хотя в среднем клиент обращается раз в ~$avgRounded дн. '
          'Можно уточнить, всё ли исправно работает.',
      isUrgent: daysSinceLastVisit > (averageIntervalDays * 1.5),
    );
  } else if (missedPeakMonth != null) {
    final bool isCurrent = missedPeakMonth == now.month;
    hint = ClientFollowUpHint(
      title: 'Сезонный пик клиента',
      message: isCurrent
          ? 'В ${kMonthInRu[missedPeakMonth - 1]} клиент обычно обращается чаще всего, но в этом году заказа ещё не было.'
          : 'Прошёл пиковый месяц клиента (${kMonthFullRu[missedPeakMonth - 1].toLowerCase()}), а нового обращения не было. Хороший повод написать!',
      isUrgent: false,
    );
  }

  final serviceEntries = servicesMap.entries.toList()
    ..sort((a, b) => b.value.compareTo(a.value));
  final List<ClientServiceStat> topServices = serviceEntries.take(5).map((e) {
    final double share = totalVisits > 0 ? (e.value / totalVisits) * 100.0 : 0;
    return ClientServiceStat(
      name: e.key,
      count: e.value,
      sharePercent: share,
    );
  }).toList();

  return ClientSeasonalityAnalytics(
    monthlyCounts: monthlyCounts,
    monthlyRevenue: monthlyRevenue,
    maxMonthlyCount: maxMonthly,
    peakMonths: peakMonths,
    totalVisits: totalVisits,
    uniqueVisitDays: uniqueDays.length,
    averageIntervalDays: averageIntervalDays,
    daysSinceLastVisit: daysSinceLastVisit,
    lastVisitDate: lastVisitDate,
    followUpHint: hint,
    topServices: topServices,
  );
}
